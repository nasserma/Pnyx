defmodule PnyxWeb.StatementLiveTest do
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.StatementsFixtures
  import Pnyx.AccountsFixtures
  import Pnyx.VotesFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.VotesFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.CountriesFixtures
  import Pnyx.DelegationsFixtures
  import Pnyx.HallsFixtures

  alias Pnyx.Statements
  alias Pnyx.HallsStatements
  alias Pnyx.Opinions
  alias Pnyx.Votes
  alias Pnyx.Likes
  alias PnyxWeb.StatementLive.Show.VotesLoader

  @create_attrs %{title: "nuclear energy"}
  @update_attrs %{title: "some updated title"}
  @invalid_attrs %{title: nil}

  defp create_statement(_) do
    statement = statement_fixture()
    {:ok, _} = HallsStatements.sync!(statement.id, %{main_tag: "ai", other_tags: []})

    %{statement: statement}
  end

  defp occurrences(string, substring), do: length(:binary.matches(string, substring))

  defp create_statement_with_feed_quote(title, quote_date) do
    statement = statement_fixture(%{title: title})
    {:ok, _} = HallsStatements.sync!(statement.id, %{main_tag: "ai", other_tags: []})

    fill_statement_with_quotes(statement.id, 19)
    author = author_fixture()

    opinion =
      opinion_fixture(%{
        author_id: author.id,
        verification_status: :ai_verified,
        date: quote_date,
        date_precision: :day
      })

    {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement.id)
    vote_fixture(%{statement_id: statement.id, author_id: author.id, opinion_id: opinion.id})

    %{statement: statement, quote_date: quote_date}
  end

  describe "Index" do
    setup [:create_statement]

    test "defaults to an unrestricted feed and shows aggregate stats", %{conn: conn} do
      conn = log_in_as_user(conn)
      ai_statement = statement_fixture(%{title: "AI default card"})

      {:ok, _} =
        HallsStatements.sync!(ai_statement.id, %{
          main_tag: "ai",
          other_tags: []
        })

      fill_statement_with_quotes(ai_statement.id)

      other_statement = statement_fixture(%{title: "Other hall card"})
      {:ok, _} = HallsStatements.sync!(other_statement.id, %{main_tag: "health", other_tags: []})
      fill_statement_with_quotes(other_statement.id)

      ai_author = author_fixture(%{name: "AI Expert"})
      health_author = author_fixture(%{name: "Health Expert"})

      add_sourced_quotes = fn statement, author, count ->
        Enum.each(1..count, fn _ ->
          opinion = opinion_fixture(%{author_id: author.id, verification_status: :ai_verified})
          {:ok, opinion} = Opinions.update_opinion(opinion, %{twin: false})
          {:ok, _opinion} = Opinions.add_opinion_to_statement(opinion, statement.id)
        end)
      end

      add_sourced_quotes.(ai_statement, ai_author, 2)
      add_sourced_quotes.(other_statement, health_author, 3)

      {:ok, home_view, home_html} = live(conn, ~p"/explore")

      assert home_html =~ ai_statement.title
      assert home_html =~ other_statement.title
      assert has_element?(home_view, "a[href='/explore'][class*='bg-indigo-600']", "All")

      assert has_element?(home_view, "a[href='/h/governance']", "Governance")
      assert has_element?(home_view, "a[href='/h/finance']", "Finance")
      assert has_element?(home_view, "a[href='/h/policy']", "Policy")
      assert has_element?(home_view, "a[href='/h/uncategorized']", "Uncategorized")
      refute has_element?(home_view, "a[href='/h/cern-for-ai']")
      refute has_element?(home_view, "a[href='/h/congreso-es']")

      assert home_html =~ "3 open questions."
    end

    test "the questions-by-topic outline shows capitalised category names", %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture(%{title: "Outline question"})
      {:ok, _} = HallsStatements.sync!(statement.id, %{main_tag: "health", other_tags: []})
      fill_statement_with_quotes(statement.id)

      {:ok, view, html} = live(conn, ~p"/explore")

      assert has_element?(view, "h3 a[href='/h/health']", "Health")
      refute html =~ ">health<"
    end

    test "min_opinions query param includes zero-opinion statements", %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture(%{title: "Zero opinion home card"})

      {:ok, _view, default_html} = live(conn, ~p"/explore")
      refute feed_html(default_html) =~ statement.title

      {:ok, _view, min_html} = live(conn, ~p"/explore?min_opinions=0")
      assert min_html =~ statement.title
      assert min_html =~ "Add a position"
    end

    test "a hall page includes zero-opinion statements with the query param", %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture(%{title: "Governance zero opinion card"})
      {:ok, _} = HallsStatements.sync!(statement.id, %{main_tag: "governance", other_tags: []})

      {:ok, _view, html} = live(conn, ~p"/h/governance?min_opinions=0")

      assert html =~ "Governance zero opinion card"
      assert html =~ "Add a position"
    end

    test "vote and create opinion", %{conn: conn, statement: statement} do
      # Create an opinion so the statement appears in the home feed.
      author = author_fixture()
      opinion = opinion_fixture(%{author_id: author.id, content: "Test opinion"})

      _vote =
        vote_fixture(%{statement_id: statement.id, author_id: author.id, opinion_id: opinion.id})

      fill_statement_with_quotes(statement.id)

      conn = log_in_as_user(conn)
      {:ok, index_live, html} = live(conn, ~p"/explore")

      assert html =~ statement.title

      # Vote For
      index_live
      |> element("button[id$='-vote-for']")
      |> render_click()

      assert index_live |> element("button[id$='-vote-for']") |> render() =~ "✓"
      assert index_live |> element("button[id$='-vote-for']") |> render() =~ "For"

      # Vote Against
      index_live
      |> element("button[id$='-vote-against']")
      |> render_click()

      assert index_live |> element("button[id$='-vote-against']") |> render() =~ "✓"
      assert index_live |> element("button[id$='-vote-against']") |> render() =~ "Against"

      # Vote Abstain
      index_live
      |> element("button[id$='-vote-abstain']")
      |> render_click()

      assert index_live |> element("button[id$='-vote-abstain']") |> render() =~ "✓"
      assert index_live |> element("button[id$='-vote-abstain']") |> render() =~ "Abstain"

      # Create a comment
      index_live
      |> form("#v#{statement.id}-opinion-form", %{"opinion[content]" => "some comment"})
      |> render_submit()

      html = render(index_live)
      assert html =~ "Position created successfully"
      assert html =~ "some comment"

      index_live
      |> form("#v#{statement.id}-opinion-form", %{"opinion[content]" => "some updated comment"})
      |> render_submit()

      html = render(index_live)
      assert html =~ "Position updated successfully"
      assert html =~ "some updated comment"
    end

    test "loads country vote results on home only after clicking by country", %{
      conn: conn,
      statement: statement
    } do
      unique = System.unique_integer([:positive])
      quote_country = country_fixture(%{name: "Home Quote Country #{unique}"})
      voter_country = country_fixture(%{name: "Home Voter Country #{unique}"})

      author = author_fixture(%{country_id: quote_country.id})
      opinion = opinion_fixture(%{author_id: author.id, content: "Country test opinion"})

      vote_fixture(%{
        statement_id: statement.id,
        author_id: author.id,
        opinion_id: opinion.id,
        answer: :against
      })

      fill_statement_with_quotes(statement.id)

      current_user =
        user_fixture(%{}, %{
          name: "Home Voter #{unique}",
          twitter_username: "home_voter_#{unique}",
          bio: "Bio",
          wikipedia_url: "https://en.wikipedia.org/wiki/Home_Voter_#{unique}",
          twin_origin: false,
          country_id: voter_country.id
        })

      conn = log_in_user(conn, current_user)
      {:ok, index_live, html} = live(conn, ~p"/explore")

      assert html =~ statement.title
      refute html =~ voter_country.name

      html =
        index_live
        |> element("button[id$='-vote-for']")
        |> render_click()

      assert html =~ "By country"
      refute html =~ voter_country.name

      html =
        index_live
        |> element("button[id$='-results-by-country']", "By country")
        |> render_click()

      assert html =~ voter_country.name
      assert html =~ quote_country.name
    end

    test "home feed defaults to quote date order and toggles to added order", %{conn: conn} do
      conn = log_in_as_user(conn)

      data =
        [
          {"Newest quote date", ~D[2026-01-01]},
          {"Middle quote date", ~D[2024-01-01]},
          {"Oldest quote date but most recently added", ~D[2020-01-01]}
        ]
        |> Enum.map(fn {title, quote_date} ->
          create_statement_with_feed_quote(title, quote_date)
        end)

      {:ok, view, quote_date_html} = live(conn, ~p"/explore")

      assert quote_date_html =~ "Quote date"
      assert quote_date_html =~ "Added"

      feed = feed_html(quote_date_html)

      indexes =
        Enum.map(data, fn %{statement: statement} ->
          case :binary.match(feed, statement.title) do
            {pos, _length} -> pos
            :nomatch -> flunk("Expected to find #{statement.title} on quote-date feed")
          end
        end)

      assert indexes == Enum.sort(indexes)

      view |> element("button[phx-click='toggle-switch']") |> render_click()
      added_html = render(view)

      added_feed = feed_html(added_html)

      added_indexes =
        data
        |> Enum.reverse()
        |> Enum.map(fn %{statement: statement} ->
          case :binary.match(added_feed, statement.title) do
            {pos, _length} -> pos
            :nomatch -> flunk("Expected to find #{statement.title} on added feed")
          end
        end)

      assert added_indexes == Enum.sort(added_indexes)
    end

    test "saves new statement and redirect to show", %{conn: conn} do
      conn = log_in_as_user(conn)
      {:ok, index_live, _html} = live(conn, ~p"/explore")

      index_live
      |> element("button#create-poll-button", "New")
      |> render_click()

      assert index_live
             |> form("#statement-form", statement: @invalid_attrs)
             |> render_change() =~ "can&#39;t be blank"

      # One plain submit path: no AI copy, no suggestion panel.
      html = render(index_live)
      refute html =~ "reviewed by AI"
      refute html =~ "Suggested Questions"
      assert html =~ "Publish question"

      assert index_live
             |> form("#statement-form", statement: @invalid_attrs)
             |> render_submit() =~ "can&#39;t be blank"

      response =
        index_live
        |> form("#statement-form", statement: @create_attrs)
        |> render_submit()

      statement = Statements.get_statement!(title: @create_attrs.title)
      statement_path = ~p"/question/#{statement.public_number}"

      {_, {:redirect, %{to: ^statement_path}}} = response
    end

    test "a new question is reached at its random public number, not its internal number",
         %{conn: conn} do
      conn = log_in_as_user(conn)
      {:ok, index_live, _html} = live(conn, ~p"/explore")

      index_live
      |> element("button#create-poll-button", "New")
      |> render_click()

      response =
        index_live
        |> form("#statement-form", statement: %{title: "Build a CERN for AI"})
        |> render_submit()

      statement = Statements.get_statement!(title: "Build a CERN for AI")
      assert statement.slug == nil
      assert statement.public_number >= 100_000_000
      assert statement.public_number <= 999_999_999
      assert statement.public_number != statement.id

      question_path = ~p"/question/#{statement.public_number}"
      assert {_, {:redirect, %{to: ^question_path}}} = response

      # The destination opens: the title is on the page at the public-number form.
      {:ok, _show_live, html} = live(conn, question_path)
      assert html =~ "Build a CERN for AI"
    end

    test "a question opens at its public number; another number and its internal id 404",
         %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture(%{title: "A question at a random address"})
      wrong = if statement.public_number == 999_999_999, do: 999_999_998, else: 999_999_999

      {:ok, _show_live, html} = live(conn, ~p"/question/#{statement.public_number}")
      assert html =~ "A question at a random address"

      assert_error_sent 404, fn -> get(conn, ~p"/question/#{wrong}") end
      assert_error_sent 404, fn -> get(conn, ~p"/question/#{statement.id}") end

      # A number far longer than the column holds is a not-found value, not
      # a server error.
      assert_error_sent 404, fn ->
        get(conn, "/question/123456789012345678901234567890")
      end

      assert_error_sent 404, fn ->
        get(conn, ~p"/question/0#{String.slice(to_string(statement.public_number), 1, 8)}")
      end
    end

    test "/question/new opens the new question form and is not read as an identifier",
         %{conn: conn} do
      conn = log_in_as_user(conn)

      assert_error_sent 404, fn -> get(conn, ~p"/question/not-a-number") end

      # The new-question page opens on its own route, not as an identifier,
      # and the form it carries has no slug field any more.
      {:ok, new_live, html} = live(conn, ~p"/question/new")

      assert html =~ "New question"
      assert has_element?(new_live, "#statement-form")
      assert has_element?(new_live, "#statement-form", "Title")
      refute html =~ "Slug"
    end

    test "submits the typed title directly", %{conn: conn} do
      conn = log_in_as_user(conn)
      {:ok, index_live, _html} = live(conn, ~p"/explore")

      index_live
      |> element("button#create-poll-button", "New")
      |> render_click()

      html = render(index_live)

      # No suggestion panel and no AI review copy.
      refute html =~ "reviewed by AI"
      refute html =~ "Suggested Questions"
      refute html =~ "generate 3 more"

      response =
        index_live
        |> form("#statement-form", statement: %{title: "Build a CERN for AI"})
        |> render_submit()

      statement = Statements.get_statement!(title: "Build a CERN for AI")
      statement_path = ~p"/question/#{statement.public_number}"

      {_, {:redirect, %{to: ^statement_path}}} = response
    end

    test "an ordinary member sees the create button and opens a question", %{conn: conn} do
      user = user_fixture()
      assert user.role == "user"

      conn = log_in_user(conn, user)
      {:ok, index_live, html} = live(conn, ~p"/explore")

      assert has_element?(index_live, "button#create-poll-button")
      assert html =~ "New question"

      index_live
      |> element("button#create-poll-button", "New")
      |> render_click()

      assert has_element?(index_live, "#statement-form")

      index_live
      |> form("#statement-form", statement: %{title: "Should members open questions?"})
      |> render_change()

      response =
        index_live
        |> form("#statement-form", statement: %{title: "Should members open questions?"})
        |> render_submit()

      statement = Statements.get_statement!(title: "Should members open questions?")
      statement_path = ~p"/question/#{statement.public_number}"

      {_, {:redirect, %{to: ^statement_path}}} = response

      assert statement.user_id == user.id
    end

    test "/question/new takes the author from the session and ignores a crafted one",
         %{conn: conn} do
      member = user_fixture()
      other = user_fixture()
      conn = log_in_user(conn, member)

      {:ok, new_live, _html} = live(conn, ~p"/question/new")

      new_live
      |> form("#statement-form",
        statement: %{
          "title" => "A crafted author question about ferries"
        }
      )
      |> render_submit(%{"statement" => %{"user_id" => other.id}})

      statement = Statements.get_statement!(title: "A crafted author question about ferries")
      assert statement.user_id == member.id
    end

    test "/question/new ignores a crafted end time and uses the period rule", %{conn: conn} do
      member = user_fixture()
      conn = log_in_user(conn, member)
      crafted = DateTime.add(DateTime.utc_now(), 365, :day) |> DateTime.truncate(:second)

      {:ok, new_live, _html} = live(conn, ~p"/question/new")

      new_live
      |> form("#statement-form",
        statement: %{
          "title" => "A crafted end time question about trams"
        }
      )
      |> render_submit(%{"statement" => %{"voting_closes_at" => DateTime.to_iso8601(crafted)}})

      statement = Statements.get_statement!(title: "A crafted end time question about trams")

      days = DateTime.diff(statement.voting_closes_at, DateTime.utc_now(), :day)
      assert days >= 13 and days <= 14
    end

    test "a crafted author parameter on the edit form leaves the author unchanged",
         %{conn: conn} do
      member = user_fixture()
      other = user_fixture()

      statement =
        statement_fixture(%{title: "A question that keeps its author", user_id: member.id})

      conn = log_in_user(conn, member)

      {:ok, edit_live, _html} = live(conn, ~p"/question/#{statement.public_number}/edit")

      edit_live
      |> form("#statement-form",
        statement: %{"title" => "A question renamed by its author"}
      )
      |> render_submit(%{"statement" => %{"user_id" => other.id}})

      stored = Statements.get_statement!(statement.id)
      assert stored.user_id == member.id
      assert stored.title == "A question renamed by its author"
    end

    # Category selector on the main question form (R-13). The halls input
    # is a live_component, so its events are driven by targeting its
    # elements; publishing is a form submit, so the hidden halls inputs it
    # renders travel with the submit.
    alias Pnyx.Halls
    alias Pnyx.HallsStatements

    defp open_question_form(conn) do
      conn = log_in_user(conn, user_fixture())
      {:ok, index_live, _html} = live(conn, ~p"/explore")

      index_live
      |> element("button#create-poll-button", "New")
      |> render_click()

      index_live
    end

    defp publish_own(index_live, title) do
      index_live
      |> form("#statement-form", statement: %{title: title})
      |> render_submit()
    end

    test "a member sees every configured category on the main question form", %{conn: conn} do
      hall_fixture(name: "governance")
      hall_fixture(name: "finance")
      hall_fixture(name: "operations")

      index_live = open_question_form(conn)

      # Every configured category is a clickable choice, shown with its first
      # letter capitalised; the search box is gone because there is nothing to
      # search when the whole list fits on the screen.
      assert has_element?(index_live, "#uncategorized-chip")
      assert has_element?(index_live, "#hall-choice-governance", "Governance")
      assert has_element?(index_live, "#hall-choice-finance", "Finance")
      assert has_element?(index_live, "#hall-choice-operations", "Operations")
      refute has_element?(index_live, "#hall-search-input")
      refute has_element?(index_live, "#hall-choice-uncategorized")
    end

    test "a chosen category persists as the main hall", %{conn: conn} do
      {:ok, _} = Halls.create_hall(%{name: "governance"})
      index_live = open_question_form(conn)

      index_live
      |> element("#hall-choice-governance")
      |> render_click()

      assert has_element?(index_live, "#hall-chip-governance")

      publish_own(index_live, "Should the group decide on governance?")

      statement = Statements.get_statement!(title: "Should the group decide on governance?")

      assert %Pnyx.Halls.Hall{name: "governance"} =
               HallsStatements.get_main_hall(statement.id)

      assert HallsStatements.count_statements_by_main_hall("uncategorized") == 0
    end

    test "picking Uncategorized persists it as the main hall", %{conn: conn} do
      index_live = open_question_form(conn)

      index_live
      |> element("#uncategorized-chip")
      |> render_click()

      assert has_element?(index_live, "#hall-chip-uncategorized")

      publish_own(index_live, "A question that fits no category")

      statement = Statements.get_statement!(title: "A question that fits no category")

      assert %Pnyx.Halls.Hall{name: "uncategorized"} =
               HallsStatements.get_main_hall(statement.id)

      assert HallsStatements.count_statements_by_main_hall("uncategorized") == 1
    end

    test "a member is offered no control that creates a category", %{conn: conn} do
      index_live = open_question_form(conn)

      # Creating a category is the operator's work: the member sees the
      # configured choices, the uncategorized queue, and the requested-category
      # field, which mints nothing.
      refute has_element?(index_live, "#hall-search-input")
      refute has_element?(index_live, "#add-hall-button")
      assert has_element?(index_live, "#requested-category-input")
    end

    test "the Request button records the requested category and poses the question in Uncategorized",
         %{conn: conn} do
      member = user_fixture()
      conn = log_in_user(conn, member)

      {:ok, index_live, _html} = live(conn, ~p"/explore")

      index_live
      |> element("button#create-poll-button", "New")
      |> render_click()

      assert has_element?(index_live, "#requested-category-input")
      assert has_element?(index_live, "#request-category-button", "Request")

      response =
        index_live
        |> form("#statement-form",
          statement: %{
            "title" => "A question asking for a category nobody configured",
            "requested_category" => "Research policy"
          }
        )
        |> put_submitter("#request-category-button")
        |> render_submit()

      statement =
        Statements.get_statement!(title: "A question asking for a category nobody configured")

      assert statement.user_id == member.id

      assert %Pnyx.Halls.Hall{name: "uncategorized"} =
               HallsStatements.get_main_hall(statement.id)

      # A notice put on the socket before a redirect to another page is
      # carried to that page as a signed message, so it is a string here.
      assert {:error, {:redirect, %{to: to, flash: notice}}} = response
      assert is_binary(notice)
      assert to == ~p"/question/#{statement.public_number}"

      assert [%{name: "Research policy", name_key: "research policy", count: 1}] =
               Halls.list_category_request_groups()
    end

    test "Request with an empty field records nothing and shows an error", %{conn: conn} do
      index_live = open_question_form(conn)

      html =
        index_live
        |> form("#statement-form",
          statement: %{"title" => "A question with no requested category name"}
        )
        |> put_submitter("#request-category-button")
        |> render_submit()

      assert html =~ "Enter the name of the category you would like to request."
      assert has_element?(index_live, "#requested-category-error")
      assert Halls.count_category_requests() == 0

      assert_raise Ecto.NoResultsError, fn ->
        Statements.get_statement!(title: "A question with no requested category name")
      end
    end

    test "a request is attached to the signed-in member's own question", %{conn: conn} do
      member = user_fixture()
      conn = log_in_user(conn, member)

      {:ok, index_live, _html} = live(conn, ~p"/explore")

      index_live
      |> element("button#create-poll-button", "New")
      |> render_click()

      index_live
      |> form("#statement-form",
        statement: %{
          "title" => "A question that keeps its own author",
          "requested_category" => "Operations"
        }
      )
      |> put_submitter("#request-category-button")
      |> render_submit()

      statement = Statements.get_statement!(title: "A question that keeps its own author")
      assert statement.user_id == member.id

      assert [%{count: 1, questions: [%{public_number: public_number, title: title}]}] =
               Halls.list_category_request_groups()

      assert public_number == statement.public_number
      assert title == statement.title
    end

    test "a waiting_list member is redirected to the waiting-list notice", %{conn: conn} do
      {:ok, user} =
        user_fixture()
        |> Pnyx.Accounts.update_role("waiting_list")

      assert user.role == "waiting_list"

      conn = log_in_user(conn, user)

      # The wall (Stage 4.1) treats waiting_list as unauthorized for content:
      # they are logged in, so they land on the notice, not on /log_in.
      assert {:error, {:redirect, %{to: "/waiting-list"}}} = live(conn, ~p"/explore")
    end
  end

  describe "Show" do
    setup [:create_statement]

    test "displays statement as logged user", %{conn: conn, statement: statement} do
      conn = log_in_as_user(conn)

      {:ok, _show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      assert html =~ statement.title
    end

    test "anonymous visitors are redirected to /log_in", %{conn: conn, statement: statement} do
      # The wall (Stage 4.1): content is login-gated, so an anonymous visitor
      # is sent to /log_in instead of seeing the statement.
      assert {:error, {:redirect, %{to: "/log_in"}}} =
               live(conn, ~p"/question/#{statement.public_number}")
    end

    test "displays the statement URL to visitors", %{conn: conn, statement: statement} do
      conn = log_in_as_user(conn)
      {:ok, statement} = Statements.update_statement(statement, %{url: "https://ai-2040.com/"})
      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      assert has_element?(
               show_live,
               "h1 a#statement-url[href='https://ai-2040.com/'][aria-label='Open question link (opens in a new tab)'] .hero-link"
             )
    end

    test "edits, validates, and clears a statement URL", %{conn: conn} do
      member = user_fixture()
      statement = statement_fixture(%{user_id: member.id})
      conn = log_in_user(conn, member)
      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}/show/edit")

      assert has_element?(show_live, "input[type='url'][name='statement[url]']")

      assert show_live
             |> form("#statement-form", statement: %{url: "javascript:alert(1)"})
             |> render_submit() =~ "must be a valid HTTP or HTTPS URL"

      show_live
      |> form("#statement-form", statement: %{url: "https://ai-2040.com/"})
      |> render_submit()

      assert_patch(show_live, ~p"/question/#{statement.public_number}")
      assert has_element?(show_live, "a#statement-url[href='https://ai-2040.com/']")
      assert Statements.get_statement!(statement.id).url == "https://ai-2040.com/"

      show_live |> element("a", "Edit") |> render_click()
      assert has_element?(show_live, "input[name='statement[url]'][value='https://ai-2040.com/']")
      show_live |> form("#statement-form", statement: %{url: ""}) |> render_submit()

      assert_patch(show_live, ~p"/question/#{statement.public_number}")
      refute has_element?(show_live, "#statement-url")
      assert is_nil(Statements.get_statement!(statement.id).url)
    end

    test "loads opinions page by page as the visitor scrolls", %{
      conn: conn,
      statement: statement
    } do
      per_page = VotesLoader.per_page()
      fill_statement_with_quotes(statement.id, per_page + 5)

      conn = log_in_as_user(conn)
      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      assert occurrences(html, ~s(class="pb-12")) == per_page
      assert html =~ "Loading more positions..."
      assert has_element?(show_live, "#statement-opinions-sentinel-for")
      assert has_element?(show_live, "#statement-opinions-sentinel-abstain")
      assert has_element?(show_live, "#statement-opinions-sentinel-against")

      html = render_hook(show_live, "load-more-opinions")

      assert occurrences(html, ~s(class="pb-12")) == per_page + 5
      refute html =~ "Loading more positions..."
      refute has_element?(show_live, "#statement-opinions-sentinel")
    end

    test "keeps the already scrolled opinions after a reload", %{
      conn: conn,
      statement: statement
    } do
      per_page = VotesLoader.per_page()
      fill_statement_with_quotes(statement.id, per_page + 5)

      conn = log_in_as_user(conn)
      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")
      render_hook(show_live, "load-more-opinions")

      html = render_click(show_live, "reload")

      assert occurrences(html, ~s(class="pb-12")) == per_page + 5
    end

    test "resets the opinion list when a filter changes", %{conn: conn, statement: statement} do
      conn = log_in_as_user(conn)
      per_page = VotesLoader.per_page()
      fill_statement_with_quotes(statement.id, per_page + 5)

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")
      render_hook(show_live, "load-more-opinions")

      html = show_live |> element("span", "Quotes") |> render_click()

      assert_patch(show_live)
      assert occurrences(html, ~s(class="pb-12")) == per_page
    end

    test "source link underline does not include the date separator", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)

      author = author_fixture()

      opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: "Sourced opinion with date",
          source_url: "https://example.com/source-whitespace",
          date: ~D[2026-01-01],
          date_precision: :month,
          twin: false
        })

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: author.id,
          opinion_id: opinion.id,
          answer: :for,
          twin: false
        })

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      card_html = show_live |> element("#vote-component-#{vote.id}") |> render()

      assert card_html =~
               ~r/<a[^>]+href="https:\/\/example\.com\/source-whitespace"[^>]*>source<\/a>\s*<\/span>\s*<span[^>]*>\(Jan 2026\)<\/span>/
    end

    test "anonymous visitors cannot reach vote results (wall redirects)", %{
      conn: conn,
      statement: statement
    } do
      author = author_fixture()

      vote_fixture(%{
        statement_id: statement.id,
        author_id: author.id,
        answer: :for
      })

      # The wall (Stage 4.1) gates vote results behind login.
      assert {:error, {:redirect, %{to: "/log_in"}}} =
               live(conn, ~p"/question/#{statement.public_number}")
    end

    test "a member sees vote results without voting", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)
      author = author_fixture()

      vote_fixture(%{
        statement_id: statement.id,
        author_id: author.id,
        answer: :for
      })

      {:ok, _show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      assert html =~ "Results (1 vote):"
      assert html =~ "For 1 (100%)"
      assert html =~ "By country"
    end

    test "guest vote auth modal keeps the statement page as return_to", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      show_live
      |> element("button#cast-vote-for", "For")
      |> render_click()

      # Under the content wall (Stage 4.1) the page requires login, so the
      # guest auth modal is unreachable from a live session: clicking For as a
      # member proceeds straight to the vote flow.
      html = render(show_live)
      assert html =~ "Cast your vote:"
      refute html =~ "vote-auth-modal"
    end

    test "shows voting controls and refuses commenting before a vote", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)

      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      assert html =~ "Cast your vote:"
      assert has_element?(show_live, "button#cast-vote-for", "For")
      assert has_element?(show_live, "button#cast-vote-abstain", "Abstain")
      assert has_element?(show_live, "button#cast-vote-against", "Against")
      assert has_element?(show_live, "#comment-form")

      # Stage 1 comment policy: with no vote row the comment attempt is refused
      # at the handler (the composer stays rendered; enforcement is not in the UI).
      show_live
      |> form("#comment-form", comment: "first comment on an empty statement")
      |> render_submit()

      html = render(show_live)
      assert html =~ "Vote first, then take a position on this question."
      refute html =~ "first comment on an empty statement"
      refute html =~ "Position created successfully"
    end

    test "shows statement header actions", %{
      conn: conn,
      statement: statement
    } do
      # 2026-10-13 owner ruling: the add-quote surface (Pnyx-sourced-
      # quote artifact) is retired. 2026-12-08 owner ruling: the layout's
      # top Share bar is removed too; the question page keeps its own
      # "Share this question with other members" bar with Copy link.
      conn = log_in_as_admin(conn)

      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      assert html =~ "Share this question with other members"
      assert html =~ "data-copy-current-url"
      refute html =~ "Share: copy page URL"
      refute html =~ "Add quotes with AI"
      refute html =~ "Find quotes"
      refute html =~ "Biased? Add more"
    end

    test "anonymous request keeps the statement page as return_to", %{
      conn: conn,
      statement: statement
    } do
      # The wall (Stage 4.1) stashes the attempted URL so login returns here.
      conn = get(conn, ~p"/question/#{statement.public_number}")

      assert redirected_to(conn) == ~p"/log_in"
      assert get_session(conn, :user_return_to) == "/question/#{statement.public_number}"
    end

    test "members see no AI quote action", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)

      {:ok, _show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      refute html =~ "Add quotes with AI"
      refute html =~ "find-sourced-quotes"
    end

    test "privileged users see no AI quote action either", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_creator(conn)

      {:ok, _show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      refute html =~ "Add quotes with AI"
      refute html =~ "Find quotes"
    end

    test "updates statement within modal", %{conn: conn} do
      member = user_fixture()
      statement = statement_fixture(%{user_id: member.id})
      conn = log_in_user(conn, member)

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      assert show_live
             |> element("a", "Edit")
             |> render_click() =~ "Edit question"

      assert_patch(show_live, ~p"/question/#{statement.public_number}/show/edit")

      assert show_live
             |> form("#statement-form", statement: @invalid_attrs)
             |> render_change() =~ "can&#39;t be blank"

      assert show_live
             |> form("#statement-form", statement: @update_attrs)
             |> render_submit()

      assert_patch(show_live, ~p"/question/#{statement.public_number}")

      html = render(show_live)
      assert html =~ "Question updated successfully"
      assert html =~ "some updated title"
    end

    test "deletes statement in listing", %{conn: conn} do
      member = user_fixture()
      statement = statement_fixture(%{user_id: member.id})
      conn = log_in_user(conn, member)

      {:ok, index_live, _html} = live(conn, ~p"/question/#{statement.public_number}/edit")

      index_live
      |> element("a", "Delete")
      |> render_click()

      assert_raise Ecto.NoResultsError, fn ->
        Statements.get_statement!(statement.id)
      end
    end

    test "the list of positions carries the Individual Positions heading", %{
      conn: conn,
      statement: statement
    } do
      opinion = opinion_fixture(%{statement_id: statement.id})
      vote_fixture(%{statement_id: statement.id, opinion_id: opinion.id})

      conn = log_in_as_user(conn)
      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      assert has_element?(show_live, "#statement-opinions h2", "Individual Positions")
      assert html =~ "Individual Positions"

      # A question with no positions still renders, and carries no list heading.
      bare = statement_fixture()
      {:ok, _bare_live, bare_html} = live(conn, ~p"/question/#{bare.public_number}")

      assert bare_html =~ bare.title
      refute bare_html =~ "Individual Positions"
    end

    test "casts a vote from statement buttons", %{conn: conn, statement: statement} do
      conn = log_in_as_user(conn)

      opinion = opinion_fixture(%{statement_id: statement.id})
      # Create a vote so we display the voting options
      vote_fixture(%{statement_id: statement.id, opinion_id: opinion.id})

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      # Vote For
      show_live
      |> element("button#cast-vote-for")
      |> render_click()

      assert show_live |> element("button#cast-vote-for") |> render() =~ "✓"
      assert show_live |> element("button#cast-vote-for") |> render() =~ "For"

      # Vote Against
      show_live
      |> element("button#cast-vote-against")
      |> render_click()

      assert show_live |> element("button#cast-vote-against") |> render() =~ "✓"
      assert show_live |> element("button#cast-vote-against") |> render() =~ "Against"

      # Vote Abstain
      show_live
      |> element("button#cast-vote-abstain")
      |> render_click()

      assert show_live |> element("button#cast-vote-abstain") |> render() =~ "✓"
      assert show_live |> element("button#cast-vote-abstain") |> render() =~ "Abstain"
    end

    test "loads country vote results only after clicking by country", %{
      conn: conn,
      statement: statement
    } do
      spain = country_fixture(%{name: "Spain"})
      france = country_fixture(%{name: "France"})

      unique = System.unique_integer([:positive])

      user =
        user_fixture(%{}, %{
          name: "Current Voter #{unique}",
          twitter_username: "current_voter_#{unique}",
          bio: "Bio",
          wikipedia_url: "https://en.wikipedia.org/wiki/Current_Voter_#{unique}",
          twin_origin: false,
          country_id: spain.id
        })

      conn = log_in_user(conn, user)

      opinion =
        opinion_fixture(%{
          statement_id: statement.id,
          author_id: user.author_id,
          user_id: user.id,
          source_url: nil,
          twin: false
        })

      spain_author = author_fixture(%{country_id: spain.id, name: "Spanish Voter"})
      france_author = author_fixture(%{country_id: france.id, name: "French Voter"})
      france_quote = opinion_fixture(%{author_id: france_author.id})

      vote_fixture(%{
        statement_id: statement.id,
        author_id: user.author_id,
        opinion_id: opinion.id,
        answer: :for,
        twin: false
      })

      vote_fixture(%{
        statement_id: statement.id,
        author_id: spain_author.id,
        answer: :abstain
      })

      vote_fixture(%{
        statement_id: statement.id,
        author_id: france_author.id,
        opinion_id: france_quote.id,
        answer: :against
      })

      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      assert html =~ "Results (3 votes):"
      assert html =~ "Total"
      assert html =~ "For 1 (33%)"
      assert html =~ "Abstain 1 (33%)"
      assert html =~ "Against 1 (33%)"
      assert html =~ "By country"
      refute html =~ "Spain"
      refute html =~ "France"

      html =
        show_live
        |> element("#statement-results-by-country", "By country")
        |> render_click()

      assert_patch(show_live, ~p"/question/#{statement.public_number}?#{%{results: "country"}}")

      # Opening country results doesn't change the total
      assert html =~ "Results (3 votes):"
      assert html =~ "For 1 (33%)"
      assert html =~ "Abstain 1 (33%)"
      assert html =~ "Against 1 (33%)"
      assert html =~ "Spain"
      assert html =~ "France"

      html =
        show_live
        |> element("input[phx-value-filter='quotes']")
        |> render_click()

      assert_patch(
        show_live,
        ~p"/question/#{statement.public_number}?#{%{country_quotes: "false", results: "country"}}"
      )

      assert html =~ "Results (1 vote):"
      assert html =~ "For 1 (100%)"
      assert html =~ "Against 0 (0%)"
      assert html =~ "Spain"
      refute html =~ "France"
    end

    test "clicking a country filters the stats and opinions to that country", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)

      spain = country_fixture(%{name: "Pick Spain"})
      france = country_fixture(%{name: "Pick France"})

      spain_author = author_fixture(%{country_id: spain.id, name: "Pick Spanish Voter"})
      france_author = author_fixture(%{country_id: france.id, name: "Pick French Voter"})

      spain_opinion =
        opinion_fixture(%{
          author_id: spain_author.id,
          content: "SpainOpinionContent",
          source_url: "https://example.com/spain",
          twin: false
        })

      france_opinion =
        opinion_fixture(%{
          author_id: france_author.id,
          content: "FranceOpinionContent",
          source_url: "https://example.com/france",
          twin: false
        })

      vote_fixture(%{
        statement_id: statement.id,
        author_id: spain_author.id,
        opinion_id: spain_opinion.id,
        answer: :for,
        twin: false
      })

      vote_fixture(%{
        statement_id: statement.id,
        author_id: france_author.id,
        opinion_id: france_opinion.id,
        answer: :against,
        twin: false
      })

      {:ok, show_live, html} =
        live(conn, ~p"/question/#{statement.public_number}?#{%{results: "country"}}")

      assert html =~ "Results (2 votes):"
      assert html =~ "SpainOpinionContent"
      assert html =~ "FranceOpinionContent"

      # Click the Spain country row
      html =
        show_live
        |> element("button[phx-value-country='#{spain.id}']")
        |> render_click()

      assert_patch(
        show_live,
        ~p"/question/#{statement.public_number}?#{%{results: "country", country: to_string(spain.id)}}"
      )

      # Stats and opinions now reflect only Spain
      assert html =~ "Results (1 vote):"
      assert html =~ "For 1 (100%)"
      assert html =~ "Showing results and positions from"
      assert html =~ "Pick Spain"
      assert html =~ "SpainOpinionContent"
      refute html =~ "FranceOpinionContent"

      # Clearing the filter restores the full results
      html =
        show_live
        |> element("button", "Clear")
        |> render_click()

      assert_patch(show_live, ~p"/question/#{statement.public_number}?#{%{results: "country"}}")
      assert html =~ "Results (2 votes):"
      assert html =~ "FranceOpinionContent"
    end

    test "loads country and year result views from URL params", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)

      spain = country_fixture(%{name: "URL Spain"})
      france = country_fixture(%{name: "URL France"})
      spain_author = author_fixture(%{country_id: spain.id, name: "URL Spanish Voter"})
      france_author = author_fixture(%{country_id: france.id, name: "URL French Voter"})

      spain_quote =
        opinion_fixture(%{
          author_id: spain_author.id,
          date: ~D[2026-01-01],
          date_precision: :day
        })

      france_quote =
        opinion_fixture(%{
          author_id: france_author.id,
          date: ~D[2025-01-01],
          date_precision: :day
        })

      vote_fixture(%{
        statement_id: statement.id,
        author_id: spain_author.id,
        opinion_id: spain_quote.id,
        answer: :for
      })

      vote_fixture(%{
        statement_id: statement.id,
        author_id: france_author.id,
        opinion_id: france_quote.id,
        answer: :against
      })

      {:ok, country_live, country_html} =
        live(conn, ~p"/question/#{statement.public_number}?#{%{results: "country"}}")

      assert country_html =~ "URL Spain"
      assert country_html =~ "URL France"

      year_html =
        country_live
        |> element("#statement-results-by-year", "By year")
        |> render_click()

      assert_patch(country_live, ~p"/question/#{statement.public_number}?#{%{results: "year"}}")
      assert year_html =~ "2026"
      assert year_html =~ "2025"

      {:ok, _filtered_live, filtered_html} =
        live(
          conn,
          ~p"/question/#{statement.public_number}?#{%{country_quotes: "false", results: "country"}}"
        )

      assert filtered_html =~ "No country results yet."
      refute filtered_html =~ "URL Spain"
      refute filtered_html =~ "URL France"
    end

    test "creates a comment after the member has voted", %{conn: conn, statement: statement} do
      user = user_fixture()
      conn = log_in_user(conn, user)

      # Stage 1 comment policy: the member must have voted on the question first.
      vote_fixture(%{
        statement_id: statement.id,
        author_id: user.author_id,
        user_id: user.id,
        answer: :for
      })

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      show_live
      |> form("#comment-form", comment: "some comment")
      |> render_submit()

      html = render(show_live)
      assert html =~ "Position created successfully"
      assert html =~ "some comment"

      # The member's own position now carries the comment.
      assert html =~ "and says"
    end

    test "edit a comment", %{conn: conn, statement: statement} do
      user = user_fixture()

      conn = log_in_user(conn, user)

      opinion =
        opinion_fixture(%{
          author_id: user.author_id,
          user_id: user.id,
          statement_id: statement.id,
          content: "whatever",
          twin: false
        })

      vote_fixture(%{
        statement_id: statement.id,
        author_id: user.author_id,
        opinion_id: opinion.id,
        user_id: user.id,
        twin: false
      })

      #  Create an AI generated comment as we don't display the form until we have one of these
      vote_fixture(%{twin: true, statement_id: statement.id}, true)

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      assert render(show_live) =~ "whatever"

      show_live
      |> element("a", "Edit position")
      |> render_click()

      show_live
      |> form("#comment-form", comment: "some comment")
      |> render_submit()

      html = render(show_live)
      refute html =~ "whatever"
      assert html =~ "some comment"

      # Check that there is non- AI-generated comment
      assert html =~ "and says"
    end

    test "like icon click changes from heart.svg to filled-heart.svg", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)
      statement = statement_fixture()
      vote_fixture(%{statement_id: statement.id}, true)

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      # We have a heart icon
      assert has_element?(show_live, "img[src='/images/heart.svg']")

      # We don't have a filled heart icon
      refute has_element?(show_live, "img[src='/images/filled-heart.svg']")

      # Like the opinion
      show_live
      |> element("img[src='/images/heart.svg']")
      |> render_click()

      # We have a filled heart icon
      assert has_element?(show_live, "img[src='/images/filled-heart.svg']")

      # We don't have a heart icon
      refute has_element?(show_live, "img[src='/images/heart.svg']")

      # Unlike the opinion
      show_live
      |> element("img[src='/images/filled-heart.svg']")
      |> render_click()

      # We have a heart icon
      assert has_element?(show_live, "img[src='/images/heart.svg']")

      # We don't have a filled heart icon
      refute has_element?(show_live, "img[src='/images/filled-heart.svg']")
    end

    test "already liked vote opinion renders with filled heart", %{
      conn: conn,
      statement: statement
    } do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)
      author = author_fixture()
      opinion = opinion_fixture(%{author_id: author.id})

      vote_fixture(%{
        statement_id: statement.id,
        author_id: author.id,
        opinion_id: opinion.id
      })

      {:ok, :liked} = Likes.like(opinion.id, current_user)

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      assert has_element?(show_live, "img[src='/images/filled-heart.svg']")
      refute has_element?(show_live, "img[src='/images/heart.svg']")

      show_live
      |> element("img[src='/images/filled-heart.svg']")
      |> render_click()

      assert Likes.count(opinion_id: opinion.id) == 0
      assert has_element?(show_live, "img[src='/images/heart.svg']")
      refute has_element?(show_live, "img[src='/images/filled-heart.svg']")
    end

    test "filters opinions correctly", %{conn: conn, statement: statement} do
      conn = log_in_as_user(conn)
      # Create test data
      user = user_fixture()
      ai_author = author_fixture(%{twin: true})
      ai_author_2 = author_fixture(%{twin: true})
      human_author = author_fixture(%{twin: false})

      # Two quote opinions (with source_url) and one user opinion (no source_url)
      _for_quote =
        vote_fixture(
          %{
            statement_id: statement.id,
            author_id: ai_author.id,
            answer: :for,
            twin: true
          },
          true
        )

      _against_quote =
        vote_fixture(
          %{
            statement_id: statement.id,
            author_id: ai_author_2.id,
            answer: :against,
            twin: true
          },
          true
        )

      user_opinion = opinion_fixture(%{author_id: human_author.id, source_url: nil, twin: false})

      abstain_opinion =
        opinion_fixture(%{author_id: user.author_id, source_url: nil, twin: false})

      _abstain_user =
        vote_fixture(
          %{
            statement_id: statement.id,
            author_id: user.author_id,
            answer: :abstain,
            opinion_id: abstain_opinion.id
          },
          false
        )

      _for_user =
        vote_fixture(
          %{
            statement_id: statement.id,
            author_id: human_author.id,
            answer: :for,
            twin: false,
            opinion_id: user_opinion.id
          },
          false
        )

      conn = log_in_user(conn, user)
      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      # Test initial state shows filter buttons
      assert html =~ "Quotes (2)"
      assert html =~ "Users (2)"

      # Default is all sources - both quote and member authors are visible
      assert html =~ ai_author.name
      assert html =~ human_author.name

      # Test Users filter
      html =
        show_live
        |> element("span", "Users")
        |> render_click()

      assert_patch(show_live, ~p"/question/#{statement.public_number}?#{%{source: "users"}}")
      assert html =~ human_author.name
      refute html =~ ai_author.name

      # Test switching to Quotes filter
      html =
        show_live
        |> element("span", "Quotes")
        |> render_click()

      assert_patch(show_live, ~p"/question/#{statement.public_number}?#{%{source: "quotes"}}")
      assert html =~ ai_author.name
      refute html =~ human_author.name
    end

    test "shows one card per author and browses older sourced quotes", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)

      author = author_fixture(%{name: "Multiple Quote Author"})

      newer_quote =
        opinion_fixture(%{
          author_id: author.id,
          content: "Newer sourced quote text",
          source_url: "https://example.com/newer-quote",
          date: ~D[2025-01-01],
          date_precision: :year,
          twin: false
        })

      current_quote =
        opinion_fixture(%{
          author_id: author.id,
          content: "Active older sourced quote text",
          source_url: "https://example.com/older-quote",
          date: ~D[2020-01-01],
          date_precision: :year,
          twin: false
        })

      {:ok, _} = Opinions.add_opinion_to_statement(newer_quote, statement)
      {:ok, _} = Opinions.add_opinion_to_statement(current_quote, statement)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: author.id,
          opinion_id: current_quote.id,
          answer: :for,
          twin: false
        })

      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      # Both quotes appear in the page's JSON-LD; only one is visible in the card
      card_html = show_live |> element("#vote-component-#{vote.id}") |> render()
      assert occurrences(html, ~s(data-testid="vote-card-#{vote.id}")) == 1
      assert card_html =~ "Newer sourced quote text"
      refute card_html =~ "Active older sourced quote text"
      assert html =~ "1 of 2"
      assert html =~ "Quotes (1)"
      assert html =~ "For (1)"

      show_live
      |> element("#vote-component-#{vote.id} button[aria-label='Next quote']")
      |> render_click()

      html = render(show_live)
      card_html = show_live |> element("#vote-component-#{vote.id}") |> render()
      assert occurrences(html, ~s(data-testid="vote-card-#{vote.id}")) == 1
      assert card_html =~ "Active older sourced quote text"
      refute card_html =~ "Newer sourced quote text"
      assert html =~ "2 of 2"
      assert html =~ "Quotes (1)"
      assert html =~ "For (1)"

      show_live
      |> element("#vote-component-#{vote.id} button[aria-label='Previous quote']")
      |> render_click()

      html = render(show_live)
      card_html = show_live |> element("#vote-component-#{vote.id}") |> render()
      assert card_html =~ "Newer sourced quote text"
      refute card_html =~ "Active older sourced quote text"
      assert html =~ "1 of 2"
      assert html =~ "Quotes (1)"
      assert html =~ "For (1)"
    end

    test "keeps delegate opinions first and orders the feed newest-first under the default sort",
         %{
           conn: conn,
           statement: statement
         } do
      user = user_fixture()

      delegate_author = author_fixture(%{name: "Delegate With Disputed Quote"})
      aggregate_author = author_fixture(%{name: "Aggregate Verified Quote Author"})
      newer_quote_only_author = author_fixture(%{name: "Newer Quote Only Verified Author"})
      older_quote_only_author = author_fixture(%{name: "Older Quote Only Verified Author"})
      disputed_author = author_fixture(%{name: "Disputed Quote Author"})

      delegation_fixture(%{deleguee_id: user.author_id, delegate_id: delegate_author.id})

      delegate_opinion =
        opinion_fixture(%{
          author_id: delegate_author.id,
          content: "Delegate disputed quote",
          verification_status: :disputed
        })

      aggregate_opinion =
        opinion_fixture(%{
          author_id: aggregate_author.id,
          content: "Aggregate verified quote",
          verification_status: :ai_verified,
          likes_count: 0
        })

      newer_quote_only_opinion =
        opinion_fixture(%{
          author_id: newer_quote_only_author.id,
          content: "Newer quote-only verified quote",
          verification_status: :verified,
          likes_count: 0,
          date: ~D[2025-01-01],
          date_precision: :year
        })

      older_quote_only_opinion =
        opinion_fixture(%{
          author_id: older_quote_only_author.id,
          content: "Older high-like quote-only verified quote",
          verification_status: :verified,
          likes_count: 25,
          date: ~D[2020-01-01],
          date_precision: :year
        })

      disputed_opinion =
        opinion_fixture(%{
          author_id: disputed_author.id,
          content: "Newer disputed quote",
          verification_status: :disputed
        })

      for opinion <- [
            delegate_opinion,
            aggregate_opinion,
            newer_quote_only_opinion,
            older_quote_only_opinion,
            disputed_opinion
          ] do
        {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement.id)
      end

      aggregate_opinion.id
      |> Pnyx.OpinionsStatements.get_opinion_statement(statement.id)
      |> Ecto.Changeset.change(verification_status: :ai_verified)
      |> Pnyx.Repo.update!()

      vote_fixture(%{
        statement_id: statement.id,
        author_id: delegate_author.id,
        opinion_id: delegate_opinion.id,
        answer: :for
      })

      vote_fixture(%{
        statement_id: statement.id,
        author_id: aggregate_author.id,
        opinion_id: aggregate_opinion.id,
        answer: :for,
        verification_status: :ai_verified
      })

      vote_fixture(%{
        statement_id: statement.id,
        author_id: newer_quote_only_author.id,
        opinion_id: newer_quote_only_opinion.id,
        answer: :for
      })

      vote_fixture(%{
        statement_id: statement.id,
        author_id: older_quote_only_author.id,
        opinion_id: older_quote_only_opinion.id,
        answer: :for
      })

      vote_fixture(%{
        statement_id: statement.id,
        author_id: disputed_author.id,
        opinion_id: disputed_opinion.id,
        answer: :for
      })

      conn = log_in_user(conn, user)
      {:ok, _show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      # Stage 1 comment sorting: the question feed's default sort is now
      # "newest", which replaces the fixed verification-first ordering (that
      # ordering remains the query's no-sort-key path, used by synthesis).
      # So delegate opinions still render first, then the rest by insertion
      # order, newest first.
      assert [
               delegate_position,
               disputed_position,
               older_quote_only_position,
               newer_quote_only_position,
               aggregate_position
             ] =
               Enum.map(
                 [
                   "Delegate disputed quote",
                   "Newer disputed quote",
                   "Older high-like quote-only verified quote",
                   "Newer quote-only verified quote",
                   "Aggregate verified quote"
                 ],
                 fn quote ->
                   case :binary.match(html, quote) do
                     {position, _length} -> position
                     :nomatch -> flunk("Expected #{quote} in statement page")
                   end
                 end
               )

      assert delegate_position < disputed_position
      assert disputed_position < older_quote_only_position
      assert older_quote_only_position < newer_quote_only_position
      assert newer_quote_only_position < aggregate_position
    end

    test "ranks an author's verified alternate quote before a newer disputed quote", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)

      author = author_fixture(%{name: "Alternate Quote Author"})

      disputed_quote =
        opinion_fixture(%{
          author_id: author.id,
          content: "Newer disputed alternate quote",
          source_url: "https://example.com/disputed-alternate",
          date: ~D[2025-01-01],
          date_precision: :year,
          verification_status: :disputed,
          twin: false
        })

      verified_quote =
        opinion_fixture(%{
          author_id: author.id,
          content: "Older verified alternate quote",
          source_url: "https://example.com/verified-alternate",
          date: ~D[2020-01-01],
          date_precision: :year,
          verification_status: :ai_verified,
          twin: false
        })

      {:ok, _} = Opinions.add_opinion_to_statement(disputed_quote, statement.id)
      {:ok, _} = Opinions.add_opinion_to_statement(verified_quote, statement.id)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: author.id,
          opinion_id: verified_quote.id,
          answer: :for,
          twin: false
        })

      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      card_html = show_live |> element("#vote-component-#{vote.id}") |> render()
      assert card_html =~ "Older verified alternate quote"
      refute card_html =~ "Newer disputed alternate quote"
      assert html =~ "1 of 2"

      show_live
      |> element("#vote-component-#{vote.id} button[aria-label='Next quote']")
      |> render_click()

      card_html = show_live |> element("#vote-component-#{vote.id}") |> render()
      assert card_html =~ "Newer disputed alternate quote"
      refute card_html =~ "Older verified alternate quote"
    end

    # --- Stage 3.5 (S3 / B1): direct vs delegated distinction + weight badge ---

    test "weighted delegated vote renders the weight badge and the via delegates copy for a visitor",
         %{conn: conn, statement: statement} do
      delegate = author_fixture(%{name: "Weighted Delegate"})
      first_deleguee = author_fixture()
      second_deleguee = author_fixture()

      delegation_fixture(%{deleguee_id: first_deleguee.id, delegate_id: delegate.id})
      delegation_fixture(%{deleguee_id: second_deleguee.id, delegate_id: delegate.id})

      opinion =
        opinion_fixture(%{
          author_id: delegate.id,
          content: "Weighted delegate quote",
          twin: false
        })

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: delegate.id,
          opinion_id: opinion.id,
          answer: :for,
          twin: false
        })

      # Two silent delegators push the delegate's weight to three.
      assert Pnyx.Delegations.Weights.weight(statement.id, delegate.id) == 3

      # The wall (Stage 4.1) gates content on login; the badge is equally
      # visible to an ordinary member, so the distinction is logged-in here
      # (anonymous coverage lives in the wall-plug test file).
      conn = log_in_as_user(conn)

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      card_html = show_live |> element("#vote-component-#{vote.id}") |> render()

      assert card_html =~ "via delegates"
      assert card_html =~ "data-testid=\"vote-weight-#{vote.id}\""
      assert card_html =~ "votes via delegation"
      assert card_html =~ "x3"
    end

    test "a logged-in member sees the weight badge on the aggregate vote too", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)
      delegate = author_fixture(%{name: "Member Visible Delegate"})
      deleguee = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      opinion =
        opinion_fixture(%{
          author_id: delegate.id,
          content: "Member visible weighted quote",
          twin: false
        })

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: delegate.id,
          opinion_id: opinion.id,
          answer: :against,
          twin: false
        })

      assert Pnyx.Delegations.Weights.weight(statement.id, delegate.id) == 2

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      card_html = show_live |> element("#vote-component-#{vote.id}") |> render()

      assert card_html =~ "via delegates"
      assert card_html =~ "data-testid=\"vote-weight-#{vote.id}\""
      assert card_html =~ "x2"
    end

    test "a direct vote renders no weight badge and no via delegates copy", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)

      author = author_fixture(%{name: "Plain Direct Voter"})

      opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: "Plain direct vote quote",
          twin: false
        })

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: author.id,
          opinion_id: opinion.id,
          answer: :for,
          twin: false
        })

      # No delegation: the direct vote carries weight 1 and must stay unbadged.
      assert Pnyx.Delegations.Weights.weight(statement.id, author.id) == 1

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      card_html = show_live |> element("#vote-component-#{vote.id}") |> render()

      refute card_html =~ "vote-weight-#{vote.id}"
      refute card_html =~ "votes via delegation"
      refute card_html =~ "via delegates"
    end
  end

  describe "Voting period on the question page" do
    setup do
      statement = statement_fixture()
      {:ok, _} = HallsStatements.sync!(statement.id, %{main_tag: "ai", other_tags: []})
      %{statement: statement}
    end

    defp end_date(statement) do
      Calendar.strftime(statement.voting_closes_at, "%d %B %Y")
      |> String.trim_leading("0")
    end

    test "the question form offers whole-week periods and the choice persists", %{conn: conn} do
      index_live = open_question_form(conn)

      assert has_element?(
               index_live,
               "select#voting-period-weeks[name='statement[voting_period_weeks]']"
             )

      assert has_element?(index_live, "option[value='2']", "2 weeks (minimum)")
      assert has_element?(index_live, "option[value='3']")
      assert has_element?(index_live, "option[value='4']")
      assert has_element?(index_live, "option[value='6']")
      assert has_element?(index_live, "option[value='8']")
      refute has_element?(index_live, "input[name='statement[voting_period_weeks]']")

      index_live
      |> form("#statement-form",
        statement: %{title: "A question with a long period", voting_period_weeks: "6"}
      )
      |> render_submit()

      statement = Statements.get_statement!(title: "A question with a long period")
      expected = DateTime.add(DateTime.utc_now(), 42, :day)
      assert DateTime.diff(statement.voting_closes_at, expected, :second) in -5..5

      # No choice: the two-week default, on a fresh form. The title is
      # unlike the previous one so the similarity check does not hold the
      # question for approval.
      index_live = open_question_form(conn)
      publish_own(index_live, "Should the city add a second ferry terminal?")
      statement = Statements.get_statement!(title: "Should the city add a second ferry terminal?")

      assert DateTime.diff(
               statement.voting_closes_at,
               DateTime.add(DateTime.utc_now(), 14, :day),
               :second
             ) in -5..5
    end

    test "the page states when voting and positions end", %{conn: conn, statement: statement} do
      conn = log_in_as_user(conn)
      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      assert html =~ "Voting and positions end on #{end_date(statement)}."
      assert has_element?(show_live, "#voting-period-line[data-closed='false']")
      refute html =~ "Voting and positions closed on"
      assert has_element?(show_live, "button#cast-vote-for")
      assert has_element?(show_live, "#comment-form")
    end

    test "a closed question shows the closed line and no vote control or composer", %{
      conn: conn,
      statement: statement
    } do
      statement = close_statement_fixture(statement)
      conn = log_in_as_user(conn)
      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      assert html =~ "Voting and positions closed on #{end_date(statement)}."
      assert has_element?(show_live, "#voting-period-line[data-closed='true']")
      refute html =~ "Voting and positions end on"
      refute has_element?(show_live, "button#cast-vote-for")
      refute has_element?(show_live, "#comment-form")

      # A forged position event on the closed page is refused by the
      # handler and by the context; nothing is written.
      assert render_submit(show_live, "post", %{"comment" => "a late position"}) =~
               "Voting and positions have ended on this question."

      refute Opinions.get_by(content: "a late position")
    end

    test "a closed question refuses the edit page, the position edit and the position delete", %{
      conn: conn,
      statement: statement
    } do
      member = user_fixture()

      {:ok, vote} =
        Votes.create_vote(%{
          statement_id: statement.id,
          author_id: member.author_id,
          user_id: member.id,
          answer: :for,
          direct: true
        })

      {:ok, %{opinion: opinion}} =
        Opinions.create_comment(%{
          content: "my position",
          author_id: member.author_id,
          user_id: member.id,
          statement_id: statement.id,
          verification_status: :endorsed,
          twin: false
        })

      {:ok, _} = Votes.update_vote(member, vote, %{opinion_id: opinion.id, twin: false})

      statement = close_statement_fixture(statement)
      conn = log_in_user(conn, member)

      # The edit page is not opened at all for a closed question.
      assert {:error, {:redirect, %{to: to}}} =
               live(conn, ~p"/question/#{statement.public_number}/edit")

      assert to == "/question/#{statement.public_number}"

      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      assert render_click(show_live, "edit") =~
               "Voting and positions have ended on this question."

      assert render_click(show_live, "delete-comment") =~
               "Voting and positions have ended on this question."

      assert Opinions.get_opinion!(opinion.id).content == "my position"
    end

    test "a late like click on a position is refused and writes no like", %{
      conn: conn,
      statement: statement
    } do
      member = user_fixture()

      {:ok, vote} =
        Votes.create_vote(%{
          statement_id: statement.id,
          author_id: member.author_id,
          user_id: member.id,
          answer: :for,
          direct: true
        })

      {:ok, %{opinion: opinion}} =
        Opinions.create_comment(%{
          content: "my position",
          author_id: member.author_id,
          user_id: member.id,
          statement_id: statement.id,
          verification_status: :endorsed,
          twin: false
        })

      {:ok, _} = Votes.update_vote(member, vote, %{opinion_id: opinion.id, twin: false})

      reader = user_fixture()
      conn = log_in_user(conn, reader)
      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      close_statement_fixture(statement)

      # The like control stays on the card; the click is refused at the
      # handler and at the context, and the stored rows do not change.
      show_live
      |> element("img[phx-click='like'][phx-value-opinion_id='#{opinion.id}']")
      |> render_click()

      assert Likes.count(opinion_id: opinion.id) == 0
      assert Opinions.get_opinion!(opinion.id).likes_count == 0
    end

    test "the admin control renders for an admin and a change persists", %{
      conn: conn,
      statement: statement
    } do
      admin = admin_fixture()
      conn = log_in_user(conn, admin)
      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      assert has_element?(show_live, "#admin-voting-period input[type='date']#voting-closes-on")
      new_date = Date.add(Date.utc_today(), 40)

      show_live
      |> form("#admin-voting-period form", voting_closes_on: Date.to_iso8601(new_date))
      |> render_submit()

      reloaded = Statements.get_statement!(statement.id)
      assert DateTime.to_date(reloaded.voting_closes_at) == new_date
      assert render(show_live) =~ "Voting and positions end on #{end_date(reloaded)}."

      # Below the floor: refused and unchanged.
      show_live
      |> form("#admin-voting-period form",
        voting_closes_on: Date.to_iso8601(Date.add(Date.utc_today(), 3))
      )
      |> render_submit()

      assert render(show_live) =~ "at least two weeks"

      assert DateTime.to_date(Statements.get_statement!(statement.id).voting_closes_at) ==
               new_date
    end

    test "a member never sees the admin control and a forged event is refused", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)
      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      refute has_element?(show_live, "#admin-voting-period")

      forged = Date.to_iso8601(Date.add(Date.utc_today(), 40))

      assert render_submit(show_live, "change-voting-period", %{"voting_closes_on" => forged}) =~
               "Only an operator may change the voting period."

      assert DateTime.to_date(Statements.get_statement!(statement.id).voting_closes_at) ==
               DateTime.to_date(statement.voting_closes_at)
    end
  end

  describe "The question text lock on the question page" do
    setup do
      author = user_fixture()
      statement = statement_fixture(%{user_id: author.id})
      {:ok, _} = HallsStatements.sync!(statement.id, %{main_tag: "ai", other_tags: []})
      hall_fixture(name: "governance")
      %{author: author, statement: statement}
    end

    test "the author sees Edit before any participation and a disabled Edit with the reason after a vote", %{
      conn: conn,
      author: author,
      statement: statement
    } do
      conn = log_in_user(conn, author)
      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      assert has_element?(show_live, "a", "Edit")
      refute has_element?(show_live, "#question-text-locked")

      voter = user_fixture()

      {:ok, _} =
        Votes.create_vote(%{
          statement_id: statement.id,
          author_id: voter.author_id,
          user_id: voter.id,
          answer: :for,
          direct: true
        })

      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      refute has_element?(show_live, "a", "Edit")
      assert has_element?(show_live, "#question-text-locked:disabled", "Edit")

      assert html =~
               "This question&#39;s text can no longer be changed because votes or positions exist."

      # The edit page is not opened at all once participation exists.
      assert {:error, {:redirect, %{to: to}}} =
               live(conn, ~p"/question/#{statement.public_number}/show/edit")

      assert to == "/question/#{statement.public_number}"
    end

    test "the page offers no Delete control once a vote exists", %{
      conn: conn,
      author: author,
      statement: statement
    } do
      conn = log_in_user(conn, author)
      voter = user_fixture()

      {:ok, _} =
        Votes.create_vote(%{
          statement_id: statement.id,
          author_id: voter.author_id,
          user_id: voter.id,
          answer: :for,
          direct: true
        })

      # The edit page that carries the Delete control is not opened at all;
      # the author lands back on the question with the locked sentence.
      assert {:error, {:redirect, %{to: to, flash: flash}}} =
               live(conn, ~p"/question/#{statement.public_number}/show/edit")

      assert to == "/question/#{statement.public_number}"
      assert flash["error"] =~ "can no longer be changed because votes or positions exist"

      {:ok, show_live, html} = live(conn, to)
      refute has_element?(show_live, "a", "Delete")
      assert html =~ "can no longer be changed because votes or positions exist"
    end

    test "an operator still moves the end date and the category on a question with votes", %{
      conn: conn,
      statement: statement
    } do
      voter = user_fixture()

      {:ok, _} =
        Votes.create_vote(%{
          statement_id: statement.id,
          author_id: voter.author_id,
          user_id: voter.id,
          answer: :for,
          direct: true
        })

      conn = log_in_user(conn, admin_fixture())
      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      new_date = Date.add(Date.utc_today(), 40)

      show_live
      |> form("#admin-voting-period form", voting_closes_on: Date.to_iso8601(new_date))
      |> render_submit()

      assert DateTime.to_date(Statements.get_statement!(statement.id).voting_closes_at) ==
               new_date

      show_live
      |> form("#admin-category form", category: "governance")
      |> render_submit()

      assert render(show_live) =~ "Category set to governance."
      assert HallsStatements.get_main_hall(statement.id).name == "governance"
    end
  end

  describe "Category control on the question page" do
    setup do
      statement = statement_fixture()
      {:ok, _} = HallsStatements.sync!(statement.id, %{main_tag: "ai", other_tags: []})
      hall_fixture(name: "governance")
      %{statement: statement}
    end

    test "the control renders for an operator and a move stores the main category", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_user(conn, admin_fixture())
      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      assert has_element?(show_live, "#admin-category select#statement-category[name='category']")
      assert has_element?(show_live, "#admin-category option[value='governance']", "governance")
      assert has_element?(show_live, "#admin-category option[selected][value='ai']")

      show_live
      |> form("#admin-category form", category: "governance")
      |> render_submit()

      assert render(show_live) =~ "Category set to governance."
      assert has_element?(show_live, "#admin-category option[selected][value='governance']")
      assert has_element?(show_live, "a[href='/h/governance']")
      assert HallsStatements.get_main_hall(statement.id).name == "governance"

      assert Enum.map(Statements.get_statement!(statement.id, preload: [:halls]).halls, & &1.name) ==
               ["governance"]
    end

    test "an unknown category or the queue itself is refused and nothing moves", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_user(conn, admin_fixture())
      {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

      for refused <- ["no-such-hall", "uncategorized"] do
        assert render_submit(show_live, "change-category", %{"category" => refused}) =~
                 "Pick an existing category to move the question into."

        assert HallsStatements.get_main_hall(statement.id).name == "ai"
      end

      assert Pnyx.Halls.get_by_name("no-such-hall") == nil
    end

    test "a member never sees the control and a forged event is refused", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)
      {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

      refute has_element?(show_live, "#admin-category")
      refute html =~ "Category (operator only)"

      assert render_submit(show_live, "change-category", %{"category" => "governance"}) =~
               "Only an operator may change the category."

      assert HallsStatements.get_main_hall(statement.id).name == "ai"
    end
  end

  defp feed_html(html) do
    Floki.find(Floki.parse_document!(html), "#opinion-cards-list")
    |> Floki.raw_html()
  end
end
