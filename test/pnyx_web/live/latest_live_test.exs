defmodule PnyxWeb.LatestLiveTest do
  use PnyxWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.VotesFixtures
  import PnyxWeb.ConnCase

  alias Pnyx.Opinions
  alias Pnyx.Accounts
  alias Pnyx.Opinions.Opinion
  alias Pnyx.OpinionsStatements.OpinionStatement
  alias Pnyx.Repo

  defp add_opinion(statement, author, attrs) do
    opinion =
      attrs
      |> Keyword.put(:author_id, author.id)
      |> Keyword.put(:verification_status, :ai_verified)
      |> opinion_fixture()

    {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement.id)

    from(os in OpinionStatement,
      where: os.opinion_id == ^opinion.id and os.statement_id == ^statement.id
    )
    |> Repo.update_all(set: [verification_status: :ai_verified])

    vote_fixture(
      Map.merge(
        %{
          statement_id: statement.id,
          author_id: author.id,
          opinion_id: opinion.id,
          verification_status: :ai_verified
        },
        Map.new(attrs)
      )
    )
  end

  describe "new page" do
    test "renders the feed of newest opinions", %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture(title: "AI Safety Statement")
      author = author_fixture(%{name: "Ada Lovelace"})

      add_opinion(statement, author,
        content: "A very recent opinion",
        answer: :for,
        date: ~D[2026-01-01],
        date_precision: :day
      )

      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ "Where does the organization stand?"
      assert html =~ "AI Safety Statement"
      assert html =~ "A very recent opinion"
      assert html =~ "Ada Lovelace"
      assert html =~ "Active questions"
      refute html =~ ">more</a>"
    end

    test "hides the subscription link for a logged-in subscriber", %{conn: conn} do
      user = user_fixture()
      {:ok, user} = Accounts.welcome_update(user, %{newsletter: true})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/")

      refute has_element?(view, ~s(a[href="/subscribe"]), "Subscribe to news")
    end

    test "shows only the newest opinion per statement, not one per answer", %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture(title: "One Opinion Statement")
      for_author = author_fixture()
      against_author = author_fixture()
      newest_author = author_fixture()

      add_opinion(statement, for_author,
        content: "Older for opinion",
        answer: :for,
        date: ~D[2024-01-01],
        date_precision: :day
      )

      add_opinion(statement, against_author,
        content: "Older against opinion",
        answer: :against,
        date: ~D[2024-02-01],
        date_precision: :day
      )

      add_opinion(statement, newest_author,
        content: "Newest abstain opinion",
        answer: :abstain,
        date: ~D[2026-01-01],
        date_precision: :day
      )

      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ "Newest abstain opinion"
      refute html =~ "Older for opinion"
      refute html =~ "Older against opinion"
    end

    test "shows a quote only once when it is linked to multiple statements", %{conn: conn} do
      conn = log_in_as_user(conn)
      first_statement = statement_fixture(title: "First linked statement")
      second_statement = statement_fixture(title: "Second linked statement")
      author = author_fixture()

      opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: "One quote linked to multiple statements",
          verification_status: :ai_verified,
          date: ~D[2026-01-01],
          date_precision: :day
        })

      {:ok, _} = Opinions.add_opinion_to_statement(opinion, first_statement.id)
      {:ok, _} = Opinions.add_opinion_to_statement(opinion, second_statement.id)

      for statement <- [first_statement, second_statement] do
        from(os in OpinionStatement,
          where: os.opinion_id == ^opinion.id and os.statement_id == ^statement.id
        )
        |> Repo.update_all(set: [verification_status: :ai_verified])

        vote_fixture(%{
          statement_id: statement.id,
          author_id: author.id,
          opinion_id: opinion.id,
          verification_status: :ai_verified
        })
      end

      {:ok, view, html} = live(conn, ~p"/")

      assert length(Regex.scan(~r/One quote linked to multiple statements/, html)) == 1
    end

    test "orders statements by the date of the opinion", %{conn: conn} do
      conn = log_in_as_user(conn)
      older_statement = statement_fixture(title: "Older opinion statement")
      newer_statement = statement_fixture(title: "Newer opinion statement")

      add_opinion(older_statement, author_fixture(),
        content: "Older dated opinion",
        answer: :for,
        date: ~D[2020-01-01],
        date_precision: :day
      )

      add_opinion(newer_statement, author_fixture(),
        content: "Newer dated opinion",
        answer: :for,
        date: ~D[2026-06-18],
        date_precision: :day
      )

      {:ok, _view, html} = live(conn, ~p"/")

      newer_position = html |> :binary.match("Newer dated opinion") |> elem(0)
      older_position = html |> :binary.match("Older dated opinion") |> elem(0)
      assert newer_position < older_position
    end

    test "groups the cards under date headers", %{conn: conn} do
      conn = log_in_as_user(conn)
      today_statement = statement_fixture(title: "Today statement")
      old_statement = statement_fixture(title: "Old statement")

      add_opinion(today_statement, author_fixture(),
        content: "Fresh opinion",
        answer: :for,
        date: Date.utc_today(),
        date_precision: :day
      )

      add_opinion(old_statement, author_fixture(),
        content: "Ancient opinion",
        answer: :for,
        date: ~D[1963-08-28],
        date_precision: :day
      )

      {:ok, _view, html} = live(conn, ~p"/")

      # The feed groups by when positions were added, not by quote date:
      # both positions land in today's bucket.
      assert html =~ ~s(id="latest-date-group-0")
      assert html =~ "Today"
      assert html =~ "Fresh opinion"
      assert html =~ "Ancient opinion"

      feed = feed_html(html)
      # Added-order feed is newest-first: "Ancient opinion" was added after
      # "Fresh opinion", so it renders first regardless of its 1963 quote date.
      ancient_position = feed |> :binary.match("Ancient opinion") |> elem(0)
      fresh_position = feed |> :binary.match("Fresh opinion") |> elem(0)
      assert ancient_position < fresh_position
    end

    test "orders positions by when they were added and shows added timestamps", %{conn: conn} do
      conn = log_in_as_user(conn)
      recently_added_statement = statement_fixture(title: "Recently added old quote")
      earlier_added_statement = statement_fixture(title: "Earlier added new quote")

      recent_opinion =
        add_opinion(recently_added_statement, author_fixture(),
          content: "Old quote added recently",
          answer: :for,
          date: ~D[2020-01-01],
          date_precision: :day
        )

      earlier_opinion =
        add_opinion(earlier_added_statement, author_fixture(),
          content: "New quote added earlier",
          answer: :against,
          date: Date.utc_today(),
          date_precision: :day
        )

      one_hour_ago =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-60 * 60, :second)
        |> NaiveDateTime.truncate(:second)

      eight_days_ago =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-8 * 86_400, :second)
        |> NaiveDateTime.truncate(:second)

      from(o in Opinion, where: o.id == ^recent_opinion.opinion_id)
      |> Repo.update_all(set: [inserted_at: one_hour_ago])

      from(o in Opinion, where: o.id == ^earlier_opinion.opinion_id)
      |> Repo.update_all(set: [inserted_at: eight_days_ago])

      {:ok, _view, html} = live(conn, ~p"/")

      refute html =~ "Quote date"

      feed = feed_html(html)
      recently_added_position =
        feed |> :binary.match("Recently added old quote") |> elem(0)

      earlier_added_position =
        feed |> :binary.match("Earlier added new quote") |> elem(0)
      assert recently_added_position < earlier_added_position

      # In the first hour after UTC midnight, the one-hour-ago fixture lands
      # on yesterday's date and legitimately buckets as "Yesterday".
      expected_recent_bucket =
        if NaiveDateTime.to_date(one_hour_ago) == Date.utc_today(),
          do: "Today",
          else: "Yesterday"

      assert html =~ expected_recent_bucket
      assert html =~ "Added 1h ago"
      assert html =~ "Added 8d ago"
    end

    test "shows the author's statements and votes under the opinion", %{conn: conn} do
      conn = log_in_as_user(conn)
      author = author_fixture(%{name: "Grace Hopper"})

      featured_statement = statement_fixture(title: "Featured Statement")
      other_statement = statement_fixture(title: "Other Voted Statement")

      add_opinion(featured_statement, author,
        content: "Featured newest opinion",
        answer: :for,
        date: ~D[2026-02-01],
        date_precision: :day
      )

      # A plain vote (without opinion) on another statement: it should be
      # listed under the author's statements and votes.
      vote_fixture(%{
        statement_id: other_statement.id,
        author_id: author.id,
        answer: :against
      })

      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ "Grace Hopper · questions &amp; votes"
      assert html =~ "Other Voted Statement"
      assert html =~ "Against"
      assert html =~ "See all of Grace Hopper"

      # The feed card for the statement with an opinion vote renders once
      # within the feed column (it may also appear in the Active list).
      feed = Floki.find(Floki.parse_document!(html), "#latest-opinion-cards")
      feed_html = Floki.raw_html(feed)
      assert length(Regex.scan(~r/Featured Statement/, feed_html)) == 1
      assert length(Regex.scan(~r/Other Voted Statement/, feed_html)) == 1
    end

    test "logged out users are redirected to /log_in before the feed renders", %{conn: conn} do
      statement = statement_fixture(title: "Guest Actions Statement")
      author = author_fixture()

      add_opinion(statement, author,
        content: "Guest actions opinion",
        answer: :for,
        date: ~D[2026-01-01],
        date_precision: :day
      )

      # The wall (Stage 4.1) sends anonymous visitors to /log_in, so the feed
      # and its like/comment/x/delegate actions never render for them.
      assert {:error, {:redirect, %{to: "/log_in"}}} = live(conn, ~p"/")
    end

    test "shows the like, comment and delegate actions for logged in users", %{conn: conn} do
      statement = statement_fixture(title: "Logged In Actions Statement")
      author = author_fixture()

      add_opinion(statement, author,
        content: "Logged in actions opinion",
        answer: :for,
        date: ~D[2026-01-01],
        date_precision: :day
      )

      conn = log_in_user(conn, user_fixture())
      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ "/images/comment.svg"
      assert html =~ "/images/heart.svg"
      assert html =~ "Delegate"
    end
  end

  @position_text "A position written on the question page"

  describe "positions a member writes through the question page" do
    # The composer on the question page is the member write path: vote
    # first, then post the position. Recent positions reads a position
    # through its `opinions_statements` link to the question, so the write
    # path has to leave that link row behind for the position to reach the
    # home page at all.

    test "lists the position with its author", %{conn: conn} do
      {conn, member, _show_live} = write_position_through_question_page(conn)

      {:ok, _view, html} = live(conn, ~p"/")

      feed = feed_html(html)
      assert feed =~ @position_text
      assert feed =~ author_name(member)
    end

    test "keeps an edited position once, with its current text", %{conn: conn} do
      {conn, _member, show_live} = write_position_through_question_page(conn)

      show_live
      |> element("a", "Edit position")
      |> render_click()

      show_live
      |> form("#comment-form", comment: "The edited position")
      |> render_submit()

      html = render(show_live)
      assert html =~ "The edited position"
      refute html =~ @position_text

      {:ok, _view, html} = live(conn, ~p"/")

      feed = feed_html(html)
      assert length(Regex.scan(~r/The edited position/, feed)) == 1
      refute feed =~ @position_text
    end

    test "drops a deleted position", %{conn: conn} do
      {conn, _member, show_live} = write_position_through_question_page(conn)

      {:ok, _view, html} = live(conn, ~p"/")
      assert feed_html(html) =~ @position_text

      show_live
      |> element("a[phx-click='delete-comment']", "Delete position")
      |> render_click()

      assert render(show_live) =~ "Your position has been cleared."

      {:ok, _view, html} = live(conn, ~p"/")
      refute feed_html(html) =~ @position_text
    end
  end

  describe "positions on questions that take no member participation" do
    # A position stays stored on its question when the question stops taking
    # member participation. Such a position is not listed, and the home page
    # still renders.

    test "a position on a question past its voting end time is not listed", %{
      conn: conn
    } do
      conn = log_in_as_user(conn)
      statement = statement_fixture(title: "Closed voting statement")

      add_opinion(statement, author_fixture(),
        content: "Position after voting ended",
        answer: :for,
        date: ~D[2026-01-01],
        date_precision: :day
      )

      close_statement_fixture(statement)

      {:ok, _view, html} = live(conn, ~p"/")

      refute feed_html(html) =~ "Position after voting ended"
      refute feed_html(html) =~ "Closed voting statement"
    end

    test "a position on a waiting question is not listed and the page renders", %{
      conn: conn
    } do
      conn = log_in_as_user(conn)
      statement = statement_fixture(title: "Waiting statement")

      add_opinion(statement, author_fixture(),
        content: "Position on a waiting question",
        answer: :for,
        date: ~D[2026-01-01],
        date_precision: :day
      )

      {:ok, _waiting} =
        Repo.update(Ecto.Changeset.change(statement, approval_state: :waiting))

      {:ok, _view, html} = live(conn, ~p"/")

      refute feed_html(html) =~ "Position on a waiting question"
      assert html =~ "No positions yet."
    end

    test "a position on a declined question is not listed and the page renders", %{
      conn: conn
    } do
      conn = log_in_as_user(conn)
      statement = statement_fixture(title: "Declined statement")

      add_opinion(statement, author_fixture(),
        content: "Position on a declined question",
        answer: :for,
        date: ~D[2026-01-01],
        date_precision: :day
      )

      {:ok, waiting} =
        Repo.update(Ecto.Changeset.change(statement, approval_state: :waiting))

      {:ok, _declined} = Pnyx.Statements.decline_statement(admin_fixture(), waiting)

      {:ok, _view, html} = live(conn, ~p"/")

      refute feed_html(html) =~ "Position on a declined question"
      assert html =~ "No positions yet."
    end

    test "a delegation mirror vote does not put another member's name on the writer's position",
         %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture(title: "Mirrored statement")
      writer = author_fixture(%{name: "Mirrored Writer"})

      opinion =
        add_opinion(statement, writer,
          content: "Position written by the writer",
          answer: :for,
          date: ~D[2026-01-01],
          date_precision: :day
        )

      # The delegator holds the writer's position as a synthesized mirror: a
      # vote row they did not cast, stored after the writer's own.
      delegator = author_fixture(%{name: "Mirroring Delegator"})

      vote_fixture(%{
        statement_id: statement.id,
        author_id: delegator.id,
        opinion_id: opinion.opinion_id,
        answer: :for,
        direct: false
      })

      {:ok, _view, html} = live(conn, ~p"/")

      feed = feed_html(html)
      assert feed =~ "Position written by the writer"
      assert feed =~ "Mirrored Writer"
      refute feed =~ "Mirroring Delegator"
    end
  end

  # Vote, then post the position through the question page composer, the
  # way a member does. Returns the logged-in connection, the member and
  # the mounted question page.
  defp write_position_through_question_page(conn) do
    member = user_fixture()
    statement = statement_fixture(title: "Member position question")
    conn = log_in_user(conn, member)

    {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

    show_live
    |> element("button#cast-vote-for")
    |> render_click()

    show_live
    |> form("#comment-form", comment: @position_text)
    |> render_submit()

    assert render(show_live) =~ "Position created successfully"

    {conn, member, show_live}
  end

  defp author_name(%{author_id: author_id}) do
    Pnyx.Authors.get_author!(author_id).name
  end

  defp feed_html(html) do
    Floki.find(Floki.parse_document!(html), "#latest-opinion-cards")
    |> Floki.raw_html()
  end
end
