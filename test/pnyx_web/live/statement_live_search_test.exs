defmodule PnyxWeb.StatementLiveSearchTest do
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.StatementsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.AccountsFixtures

  describe "StatementLive search via URL params" do
    test "renders search results on /explore when search param is present", %{conn: conn} do
      member = user_fixture(%{}, %{bio: "plain member bio"})
      conn = log_in_user(conn, member)
      _statement = statement_fixture(title: "AI Safety Bill")
      _other_statement = statement_fixture(title: "Tax Reform")

      # The default tab is chosen by which category has matches; force the
      # statements tab so the assertion targets the statements list itself
      # (a Faker bio accidentally matching "AI" would otherwise flip the
      # default to delegates and hide it, seed-dependent).
      {:ok, _view, html} =
        live(conn, ~p"/explore?search=AI&tab=statements", on_error: :warn)

      assert html =~ "<b>AI</b> Safety Bill"
      refute html =~ "Tax Reform"
    end

    test "selects correct tab based on param", %{conn: conn} do
      conn = log_in_as_user(conn)
      # Create an author to ensure authors tab has content if needed, but we force tab via param
      author_fixture(name: "Isaac Asimov")

      {:ok, _view, html} = live(conn, ~p"/explore?search=Asimov&tab=delegates", on_error: :warn)

      # Check if delegates tab is active (assuming class "bg-blue-100" or similar indicates active state,
      # but simpler is to check if author is listed)
      assert html =~ "Isaac <b>Asimov</b>"
    end

    test "the halls tab shows the capitalised category name", %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture(title: "Health hall question")
      {:ok, _} = Pnyx.HallsStatements.sync!(statement.id, %{main_tag: "health", other_tags: []})

      {:ok, _view, html} = live(conn, ~p"/explore?search=health&tab=halls", on_error: :warn)

      assert html =~ "h/<span><b>Health</b></span>"
    end
  end

  describe "StatementLive search via /explore params" do
    test "renders search results on /explore when search param is present", %{conn: conn} do
      member = user_fixture(%{}, %{bio: "plain member bio"})
      conn = log_in_user(conn, member)
      _statement = statement_fixture(title: "AI Safety Bill")
      _other_statement = statement_fixture(title: "Tax Reform")

      # The default tab is chosen by which category has matches; force the
      # statements tab so the assertion targets the statements list itself
      # (a Faker bio accidentally matching "AI" would otherwise flip the
      # default to delegates and hide it, seed-dependent).
      {:ok, _view, html} =
        live(conn, ~p"/explore?search=AI&tab=statements", on_error: :warn)

      assert html =~ "<b>AI</b> Safety Bill"
      refute html =~ "Tax Reform"
    end

    test "selects correct tab on /explore based on param", %{conn: conn} do
      conn = log_in_as_user(conn)
      author_fixture(name: "Isaac Asimov")

      {:ok, _view, html} = live(conn, ~p"/explore?search=Asimov&tab=delegates", on_error: :warn)

      assert html =~ "Isaac <b>Asimov</b>"
    end

    test "loads more quote results on /explore", %{conn: conn} do
      conn = log_in_as_user(conn)
      for index <- 1..21 do
        opinion_fixture(content: "AI quote #{index}")
      end

      {:ok, view, html} = live(conn, ~p"/explore?search=AI", on_error: :warn)

      assert html =~ "Positions (21)"
      assert html =~ "search-results-sentinel"
      assert length(Regex.scan(~r/<b>AI<\/b> quote \d+/, html)) == 20

      html = render_hook(view, "load-more-search")

      assert html =~ "Positions (21)"
      refute html =~ "search-results-sentinel"
      assert length(Regex.scan(~r/<b>AI<\/b> quote \d+/, html)) == 21
    end

    test "loads more delegate results for the active tab", %{conn: conn} do
      # Fixture bios/usernames are Faker-random and the delegates search
      # counts ILIKE matches across name/username/twitter/bio, so a random
      # bio containing "ai" would inflate the expected totals (order- and
      # seed-dependent). Pin every fixture field the search can match —
      # including the logged-in user's own author record.
      conn = log_in_with_pinned_author(conn)

      for index <- 1..21 do
        author_fixture(%{
          name: "AI Delegate #{index}",
          bio: "Delegate bio #{index}",
          twitter_username: "aidelegate#{index}",
          username: "aidelegate#{index}"
        })
      end

      {:ok, view, html} = live(conn, ~p"/explore?search=AI&tab=delegates", on_error: :warn)

      assert html =~ "Delegates (21)"
      assert html =~ "search-results-sentinel"
      assert length(Regex.scan(~r/<b>AI<\/b> Delegate \d+/, html)) == 20

      html = render_hook(view, "load-more-search")

      assert html =~ "Delegates (21)"
      refute html =~ "search-results-sentinel"
      assert length(Regex.scan(~r/<b>AI<\/b> Delegate \d+/, html)) == 21
    end
  end
  defp log_in_with_pinned_author(conn) do
    user = Pnyx.AccountsFixtures.user_fixture(%{}, %{
        name: "Search Tester",
        twitter_username: "searchtester#{System.unique_integer()}",
        bio: "Pinned search-tester bio without matched terms",
        wikipedia_url: "https://en.wikipedia.org/wiki/Search_Tester"
      })

    {:ok, user} = Pnyx.Accounts.update_role(user, "user")
    log_in_user(conn, user)
  end

end
