defmodule PnyxWeb.StatementControllerTest do
  use PnyxWeb.ConnCase, async: true

  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures

  alias NimbleCSV.RFC4180, as: CSV
  alias Pnyx.Opinions
  alias Pnyx.OpinionsStatements
  alias Pnyx.OpinionStatementVerifications
  alias Pnyx.Verifications
  alias Pnyx.Votes
  alias Pnyx.VoteVerifications

  describe "GET /question/:id/quotes.csv" do
    test "downloads the statement quotes with their latest verifications", %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture()

      author =
        author_fixture(%{
          name: "Jane Doe",
          bio: "Physicist",
          twitter_username: "janedoe",
          wikipedia_url: "https://en.wikipedia.org/wiki/Jane_Doe"
        })

      opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: ~s(A quote with "quotes", commas, and\na newline),
          source_url: "https://example.com/article",
          date: ~D[2023-05-10],
          date_precision: :day
        })

      {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement.id)

      {:ok, vote} =
        Votes.create_vote(%{
          author_id: author.id,
          statement_id: statement.id,
          opinion_id: opinion.id,
          answer: :against
        })

      user = admin_fixture()

      # Two quote verifications: only the latest one must be exported.
      # Role redesign C1 (2026-10-04): verification rows are data-layer
      # history; inserted directly (no actor may write them anymore).
      insert_row = fn schema, attrs ->
        {:ok, _} = struct(schema) |> schema.changeset(attrs) |> Pnyx.Repo.insert()
      end

      insert_row.(Pnyx.Verifications.Verification, %{
        opinion_id: opinion.id,
        user_id: user.id,
        status: :unverifiable,
        comment: "old quote comment"
      })

      insert_row.(Pnyx.Verifications.Verification, %{
        opinion_id: opinion.id,
        user_id: user.id,
        status: :verified,
        comment: "source checked"
      })

      Pnyx.Verifications.update_opinion_verification_status(opinion.id)

      opinion_statement = OpinionsStatements.get_opinion_statement(opinion.id, statement.id)

      insert_row.(
        Pnyx.OpinionStatementVerifications.OpinionStatementVerification,
        %{
          opinion_statement_id: opinion_statement.id,
          user_id: user.id,
          status: :ai_verified,
          comment: "on topic"
        }
      )

      Pnyx.OpinionStatementVerifications.update_opinion_statement_verification_status(
        opinion_statement.id
      )

      insert_row.(Pnyx.VoteVerifications.VoteVerification, %{
        vote_id: vote.id,
        opinion_id: opinion.id,
        user_id: user.id,
        status: :verified,
        comment: "answer confirmed"
      })

      Pnyx.VoteVerifications.update_vote_verification_status(vote.id)

      conn = get(conn, ~p"/question/#{statement.public_number}/quotes.csv")

      assert [content_type] = get_resp_header(conn, "content-type")
      assert content_type =~ "text/csv"

      assert [disposition] = get_resp_header(conn, "content-disposition")

      assert disposition =~
               ~r/attachment; filename="pnyx-question-#{statement.public_number}-\d{8}-\d{6}\.csv"/

      body = response(conn, 200)

      assert [headers, [cc_by_notice], [quotation_notice], row] =
               CSV.parse_string(body, skip_headers: false)

      assert cc_by_notice =~ "CC BY 4.0"
      assert cc_by_notice =~ "Pnyx annotations"
      assert quotation_notice =~ "Excluded from the license"
      assert quotation_notice =~ "quote text and author bios"

      assert headers == [
               "statement_title",
               "statement_id",
               "statement_url",
               "opinion_id",
               "opinion_url",
               "author",
               "author_url",
               "author_bio",
               "author_x_url",
               "author_wikipedia_url",
               "quote",
               "vote",
               "quote_date",
               "quote_date_precision",
               "source_url",
               "source_text",
               "quote_verification_status",
               "quote_verification_comment",
               "quote_verification_date",
               "relevance_verification_status",
               "relevance_verification_comment",
               "relevance_verification_date",
               "vote_verification_status",
               "vote_verification_comment",
               "vote_verification_date"
             ]

      today = Date.utc_today() |> Date.to_iso8601()

      assert row == [
               statement.title,
               to_string(statement.id),
               url(~p"/question/#{statement.public_number}"),
               to_string(opinion.id),
               url(~p"/c/#{opinion.id}"),
               "Jane Doe",
               url(~p"/x/janedoe"),
               "Physicist",
               "https://x.com/janedoe",
               "https://en.wikipedia.org/wiki/Jane_Doe",
               ~s(A quote with "quotes", commas, and\na newline),
               "against",
               "2023-05-10",
               "day",
               "https://example.com/article",
               "",
               "verified",
               "source checked",
               today,
               "ai_verified",
               "on topic",
               today,
               "verified",
               "answer confirmed",
               today
             ]

      refute body =~ "old quote comment"
    end

    test "excludes user opinions without a source", %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture()
      author = author_fixture()

      opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: "an unsourced user opinion",
          source_url: nil
        })

      {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement.id)

      {:ok, _} =
        Votes.create_vote(%{
          author_id: author.id,
          statement_id: statement.id,
          opinion_id: opinion.id,
          answer: :for
        })

      conn = get(conn, ~p"/question/#{statement.public_number}/quotes.csv")

      body = response(conn, 200)

      assert [_headers, [_cc_by_notice], [_quotation_notice]] =
               CSV.parse_string(body, skip_headers: false)

      refute body =~ "an unsourced user opinion"
    end

    test "returns 404 for an unknown public number", %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture()
      unknown = if statement.public_number == 999_999_999, do: 999_999_998, else: 999_999_999

      assert_error_sent 404, fn ->
        get(conn, ~p"/question/#{unknown}/quotes.csv")
      end
    end

    test "returns 404 for the internal row number, which is not an address", %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture()

      assert_error_sent 404, fn ->
        get(conn, ~p"/question/#{statement.id}/quotes.csv")
      end
    end

    test "returns 404 for a value that is not a number", %{conn: conn} do
      conn = log_in_as_user(conn)

      assert_error_sent 404, fn ->
        get(conn, "/question/not-a-number/quotes.csv")
      end
    end
  end

  describe "old question links redirect permanently to the public number form" do
    test "/p/<slug> resolves the stored slug and answers 301 to /question/<public number>", %{
      conn: conn
    } do
      statement = statement_fixture() |> store_slug("old-readable-link")

      conn = get(conn, "/p/old-readable-link")

      assert redirected_to(conn, :moved_permanently) == ~p"/question/#{statement.public_number}"
      assert conn.status == 301
    end

    test "/p/<internal id> answers 404: the internal number is not an address", %{conn: conn} do
      statement = statement_fixture()

      assert_error_sent 404, fn -> get(conn, "/p/#{statement.id}") end
    end

    test "/p/<slug>/edit answers 301 to /question/<id>/edit", %{conn: conn} do
      statement = statement_fixture() |> store_slug("old-readable-link")

      assert get(conn, "/p/old-readable-link/edit") |> redirected_to(:moved_permanently) ==
               ~p"/question/#{statement.public_number}/edit"
    end

    test "/p/<slug>/show/edit answers 301 to /question/<id>/show/edit", %{conn: conn} do
      statement = statement_fixture() |> store_slug("old-readable-link")

      assert get(conn, "/p/old-readable-link/show/edit") |> redirected_to(:moved_permanently) ==
               ~p"/question/#{statement.public_number}/show/edit"
    end

    test "/p/<slug>/quotes.csv answers 301 to /question/<id>/quotes.csv", %{conn: conn} do
      statement = statement_fixture() |> store_slug("old-readable-link")

      assert get(conn, "/p/old-readable-link/quotes.csv") |> redirected_to(:moved_permanently) ==
               ~p"/question/#{statement.public_number}/quotes.csv"
    end

    test "/v/<slug> answers 301 to /question/<id>", %{conn: conn} do
      statement = statement_fixture() |> store_slug("old-readable-link")

      assert get(conn, "/v/old-readable-link") |> redirected_to(:moved_permanently) ==
               ~p"/question/#{statement.public_number}"
    end

    test "/p/new answers 301 to /question/new", %{conn: conn} do
      assert get(conn, "/p/new") |> redirected_to(:moved_permanently) == ~p"/question/new"
    end

    test "the redirect comes before the login wall, so a logged-out visitor follows it", %{
      conn: conn
    } do
      statement = statement_fixture() |> store_slug("old-readable-link")

      assert get(conn, "/p/old-readable-link") |> redirected_to(:moved_permanently) ==
               ~p"/question/#{statement.public_number}"
    end

    test "an old link whose slug matches no question answers 404", %{conn: conn} do
      assert_error_sent 404, fn -> get(conn, "/p/never-stored-anywhere") end
    end

    test "an old link whose id matches no question answers 404", %{conn: conn} do
      assert_error_sent 404, fn -> get(conn, "/p/999_999_999") end
    end
  end
end
