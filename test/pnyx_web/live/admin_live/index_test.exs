defmodule PnyxWeb.AdminLive.IndexTest do
  @moduledoc """
  Owner ruling 2026-12-06: `/admin` is the one operator administration page
  and lists the four sections in a fixed order, each with a one-line
  description and a link to its page. A count appears beside a heading only
  where the section's own page already has a count query.
  """
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Accounts
  alias Pnyx.Halls
  alias Pnyx.HallsStatements
  alias Pnyx.Statements

  @east "Should the city build a new library on the east side?"
  @west "Should the city build a new library on the west side?"

  defp uncategorized_statement!(title) do
    statement = statement_fixture(%{title: title})

    {:ok, _} =
      HallsStatements.sync!(statement.id, %{
        main_tag: Halls.uncategorized_hall(),
        other_tags: []
      })

    statement
  end

  # A member's question only waits when an earlier question is similar.
  defp waiting_question do
    member = user_fixture()
    statement_fixture(%{title: @east})
    {:ok, question} = Statements.create_statement(%{title: @west, user_id: member.id}, member)
    question
  end

  defp waiting_list_user! do
    {:ok, user} = Accounts.update_role(user_fixture(), "waiting_list")
    user
  end

  defp href_of(view, selector) do
    html = view |> element(selector) |> render()
    [_, href] = Regex.run(~r/href="([^"]+)"/, html)
    href
  end

  describe "access control" do
    test "redirects a signed-in member home with an operator-needed flash", %{conn: conn} do
      conn = log_in_as_user(conn)

      assert {:error,
              {:redirect,
               %{to: "/", flash: %{"error" => "This surface requires an operator account."}}}} =
               live(conn, ~p"/admin")
    end

    test "redirects an anonymous visitor to log in", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/log_in"}}} = live(conn, ~p"/admin")
    end
  end

  describe "the sections" do
    test "an operator sees the four sections in order, and each link opens its page", %{
      conn: conn
    } do
      conn = log_in_as_admin(conn)
      {:ok, view, html} = live(conn, ~p"/admin")

      assert has_element?(view, "h1", "Admin")

      sections =
        [
          {"#admin-section-question-approvals", "/admin/questions", "Question Approvals"},
          {"#admin-section-uncategorized", "/admin/uncategorized", "Uncategorized"},
          {"#admin-section-membership-approvals", "/admin/approvals", "Membership Approvals"},
          {"#admin-section-operators", "/admin/operators", "Operators"}
        ]

      # The order on the page is the ruled order.
      offsets =
        Enum.map(sections, fn {id, _path, _name} ->
          {position, _length} = :binary.match(html, String.trim_leading(id, "#"))
          position
        end)

      assert offsets == Enum.sort(offsets)

      for {id, path, name} <- sections do
        href = href_of(view, "#{id} h2 a")
        assert href == path
        assert view |> element("#{id} h2") |> render() =~ name

        # Drive the link to its destination.
        {:ok, _destination, destination_html} = live(conn, href)
        assert destination_html =~ name
      end
    end

    test "shows a count only where the section page already has one", %{conn: conn} do
      conn = log_in_as_admin(conn)
      uncategorized_statement!("Should the city add a second recycling depot?")
      uncategorized_statement!("Should the library open on Sundays?")
      waiting_question()
      waiting_list_user!()

      {:ok, view, _html} = live(conn, ~p"/admin")

      # Uncategorized reuses the worklist's own count query.
      assert view |> element("#uncategorized-count") |> render() =~ "2"

      # The waiting-question queue and the membership waiting list have no
      # count query, so their headings carry no number even with rows in
      # those queues.
      for id <- [
            "#admin-section-question-approvals",
            "#admin-section-membership-approvals",
            "#admin-section-operators"
          ] do
        heading_text =
          view
          |> element("#{id} h2")
          |> render()
          |> String.replace(~r/<[^>]*>/, "")
          |> String.trim()

        refute heading_text =~ ~r/[0-9]/
      end
    end
  end
end
