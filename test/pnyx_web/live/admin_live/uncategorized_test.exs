defmodule PnyxWeb.AdminLive.UncategorizedTest do
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.HallsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Halls
  alias Pnyx.HallsStatements

  defp uncategorized_statement!(title) do
    statement = statement_fixture(%{title: title})

    {:ok, _} =
      HallsStatements.sync!(statement.id, %{
        main_tag: Halls.uncategorized_hall(),
        other_tags: []
      })

    statement
  end

  describe "access control" do
    test "redirects a member (authenticated) home with an operator-needed flash", %{conn: conn} do
      conn = log_in_as_user(conn)

      # Authenticated member hitting an operator surface: redirected home
      # with an explanatory flash (not re-prompted to log in; logging in
      # cannot help).
      assert {:error,
              {:redirect,
               %{to: "/", flash: %{"error" => "This surface requires an operator account."}}}} =
               live(conn, ~p"/admin/uncategorized")
    end

    test "an admin renders the worklist", %{conn: conn} do
      conn = log_in_as_admin(conn)
      {:ok, view, html} = live(conn, ~p"/admin/uncategorized")

      assert has_element?(view, "h1", "Uncategorized Questions")
      assert page_title(view) =~ "Uncategorized Questions"
      assert html =~ "Nothing waiting for review."
    end
  end

  describe "the worklist" do
    setup %{conn: conn} do
      hall_fixture(name: "governance")
      %{conn: log_in_as_admin(conn)}
    end

    test "lists uncategorized questions and moves one into a real hall", %{conn: conn} do
      statement = uncategorized_statement!("Worklist move me")
      hall_fixture(name: "finance")

      {:ok, view, html} = live(conn, ~p"/admin/uncategorized")

      assert html =~ statement.title
      assert html =~ "1 question waiting for review."

      # Open the move form
      html = view |> element("#recategorize-#{statement.id}") |> render_click()

      assert has_element?(view, "#hall-select-#{statement.id}")
      assert has_element?(view, "#confirm-recategorize-#{statement.id}")

      # Submit the move: governance is one of the destination halls
      view
      |> element("#recategorize-form-#{statement.id}")
      |> render_submit(%{"statement_id" => statement.id, "hall" => "governance"})

      html = render(view)

      assert html =~ "Question moved to governance."
      refute html =~ statement.title
      assert HallsStatements.count_statements_by_main_hall("uncategorized") == 0
      assert %Pnyx.Halls.Hall{name: "governance"} = HallsStatements.get_main_hall(statement.id)
    end

    test "refuses to move a question into the uncategorized queue itself", %{conn: conn} do
      statement = uncategorized_statement!("Queue is not a destination")

      {:ok, view, _html} = live(conn, ~p"/admin/uncategorized")

      view |> element("#recategorize-#{statement.id}") |> render_click()

      view
      |> element("#recategorize-form-#{statement.id}")
      |> render_submit(%{"statement_id" => statement.id, "hall" => "uncategorized"})

      html = render(view)

      assert html =~ "Pick a hall to move the question into."
      assert html =~ statement.title
      assert HallsStatements.count_statements_by_main_hall("uncategorized") == 1
    end

    test "refuses to move a question into a hall that does not exist", %{conn: conn} do
      statement = uncategorized_statement!("Cannot mint from the worklist")

      {:ok, view, _html} = live(conn, ~p"/admin/uncategorized")

      view |> element("#recategorize-#{statement.id}") |> render_click()

      view
      |> element("#recategorize-form-#{statement.id}")
      |> render_submit(%{"statement_id" => statement.id, "hall" => "no-such-hall"})

      html = render(view)

      assert html =~ "Pick a hall to move the question into."
      assert Halls.get_by_name("no-such-hall") == nil
    end
  end
end
