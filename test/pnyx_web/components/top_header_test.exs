defmodule PnyxWeb.TopHeaderTest do
  @moduledoc """
  The Admin item (owner ruling 2026-12-06): one link named Admin in the
  desktop header, the mobile header and the footer, leading to the Admin
  page. The four administration pages are reached from that page, not from
  the navigation. Members and signed-out visitors never see the item.

  Owner ruling 2026-12-08: for an operator session the item carries a badge
  with the total waiting in the three approval queues, and nothing is shown
  at zero.
  """
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Accounts
  alias Pnyx.Halls
  alias Pnyx.HallsStatements
  alias Pnyx.Statements

  @badge_ids ["admin-queue-badge-desktop", "admin-queue-badge-mobile", "admin-queue-badge-footer"]

  @east "Should the city build a new library on the east side?"
  @west "Should the city build a new library on the west side?"

  @admin_paths [
    "/admin/approvals",
    "/admin/questions",
    "/admin/uncategorized",
    "/admin/operators"
  ]

  setup do
    statement = statement_fixture()
    {:ok, _} = HallsStatements.sync!(statement.id, %{main_tag: "ai", other_tags: []})
    %{statement: statement}
  end

  defp waiting_list_account! do
    {:ok, user} = Accounts.update_role(user_fixture(), "waiting_list")
    user
  end

  # A member's question only waits when an earlier question is similar.
  defp waiting_question! do
    member = user_fixture()
    statement_fixture(%{title: @east})
    {:ok, question} = Statements.create_statement(%{title: @west, user_id: member.id}, member)
    question
  end

  defp uncategorized_question! do
    statement = statement_fixture(%{title: "Where should the new market stand?"})

    {:ok, _} =
      HallsStatements.sync!(statement.id, %{main_tag: Halls.uncategorized_hall(), other_tags: []})

    statement
  end

  defp href_of(view, selector) do
    html = view |> element(selector) |> render()
    [_, href] = Regex.run(~r/href="([^"]+)"/, html)
    href
  end

  describe "the Admin item in the navigation" do
    test "renders once for an operator and leads to the Admin page", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_user(conn, admin_fixture())
      {:ok, view, _html} = live(conn, ~p"/question/#{statement.public_number}")

      for id <- ["admin-menu-desktop", "admin-menu-mobile"] do
        assert has_element?(view, "##{id}[href='/admin']", "Admin")
      end

      assert has_element?(view, "#admin-menu-footer a[href='/admin']", "Admin")

      # The four separate administration links are gone from every copy.
      for id <- ["admin-menu-desktop", "admin-menu-mobile", "admin-menu-footer"],
          path <- @admin_paths do
        refute has_element?(view, "##{id} a[href='#{path}']")
      end

      # Each copy leads to the Admin page, and that page carries the four
      # sections.
      for selector <- [
            "#admin-menu-desktop",
            "#admin-menu-mobile",
            "#admin-menu-footer a"
          ] do
        {:ok, admin_view, admin_html} = live(conn, href_of(view, selector))

        assert admin_html =~ "Admin"

        assert admin_view |> element("#admin-section-question-approvals") |> render() =~
                 "Question Approvals"
      end
    end

    test "is absent for a member", %{conn: conn, statement: statement} do
      conn = log_in_as_user(conn)
      {:ok, view, html} = live(conn, ~p"/question/#{statement.public_number}")

      refute has_element?(view, "#admin-menu-desktop")
      refute has_element?(view, "#admin-menu-mobile")
      refute has_element?(view, "#admin-menu-footer")
      refute html =~ "/admin"
    end

    test "is absent for a signed-out visitor", %{conn: conn} do
      # The content wall sends a signed-out visitor to the login page; the
      # informational pages are the doors that stay open and carry the
      # same header and footer.
      conn = get(conn, ~p"/about")
      html = html_response(conn, 200)
      assert html =~ "About"

      refute html =~ "admin-menu-desktop"
      refute html =~ "admin-menu-mobile"
      refute html =~ "admin-menu-footer"
      refute html =~ "/admin"
    end
  end

  describe "the waiting badge (owner ruling 2026-12-08)" do
    test "an operator sees the total of the three queues beside the Admin item", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_user(conn, admin_fixture())
      waiting_list_account!()
      waiting_question!()
      uncategorized_question!()

      {:ok, view, _html} = live(conn, ~p"/question/#{statement.public_number}")

      # The badge is the sum of the three queues, each taken as the length
      # of the list its worklist page reads.
      total =
        length(Accounts.list_waiting_list_users()) +
          length(Statements.list_statements_waiting_for_approval()) +
          length(HallsStatements.list_statements_by_main_hall(Halls.uncategorized_hall()))

      assert total >= 3

      for id <- @badge_ids do
        assert has_element?(view, "##{id}", Integer.to_string(total))
      end
    end

    test "nothing is shown at zero", %{conn: conn, statement: statement} do
      conn = log_in_user(conn, admin_fixture())

      {:ok, view, _html} = live(conn, ~p"/question/#{statement.public_number}")

      # The Admin item itself is present; only the badge is held back.
      assert has_element?(view, "#admin-menu-desktop")
      assert has_element?(view, "#admin-menu-footer a[href='/admin']")

      for id <- @badge_ids do
        refute has_element?(view, "##{id}")
      end
    end

    test "a member sees the Admin item and no badge", %{conn: conn, statement: statement} do
      conn = log_in_as_user(conn)
      uncategorized_question!()

      {:ok, view, _html} = live(conn, ~p"/question/#{statement.public_number}")

      for id <- @badge_ids do
        refute has_element?(view, "##{id}")
      end

      refute view |> element("header") |> render() =~ "admin-queue-badge"
    end

    test "a signed-out visitor sees no badge", %{conn: conn} do
      uncategorized_question!()

      html = conn |> get(~p"/about") |> html_response(200)

      refute html =~ "admin-queue-badge"
    end
  end

  describe "Help in place of About (owner ruling 2026-12-06)" do
    test "a signed-in member sees Help in the header and the footer, and no About", %{
      conn: conn,
      statement: statement
    } do
      conn = log_in_as_user(conn)
      {:ok, view, _html} = live(conn, ~p"/question/#{statement.public_number}")

      header = view |> element("header") |> render()

      # Both copies, desktop and mobile, and no About anywhere in the header.
      assert link_count(header, "/help") == 2
      assert header =~ "Help"
      assert link_count(header, "/about") == 0

      assert has_element?(view, "footer a[href='/help']", "Help")
    end

    test "a signed-out visitor keeps About and sees no Help and no FAQ menu item", %{conn: conn} do
      html = conn |> get(~p"/about") |> html_response(200)
      header = header_html(html)

      # Owner ruling 2026-12-06: the FAQ lives inside Help and is not a
      # separate menu item; the public FAQ page stays reachable by address.
      assert link_count(header, "/about") == 2
      assert link_count(header, "/faq") == 0
      refute header =~ "/help"

      # The footer renders on a public page that sets a page title.
      footer =
        conn
        |> get(~p"/contact")
        |> html_response(200)
        |> Floki.parse_document!()
        |> Floki.find("footer")
        |> Floki.raw_html()

      assert footer =~ "Terms"
      refute footer =~ "/help"
    end
  end

  defp header_html(html) do
    html |> Floki.parse_document!() |> Floki.find("header") |> Floki.raw_html()
  end

  defp link_count(html, path) do
    length(Regex.scan(~r/href="#{Regex.escape(path)}"/, html))
  end
end
