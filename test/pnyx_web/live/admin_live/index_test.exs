defmodule PnyxWeb.AdminLive.IndexTest do
  @moduledoc """
  Owner ruling 2026-12-06: `/admin` is the one operator administration page
  and lists the four sections in a fixed order, each with a one-line
  description and a link to its page.

  Owner ruling 2026-12-08: the three approval sections are action queues
  and each shows the number of items waiting, taken from the same count
  query its worklist page reads. The queue named Uncategorized is called
  Uncategorized Questions on this page and on its own page; the category a
  member picks when posing a question keeps the name Uncategorized.
  """
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Accounts
  alias Pnyx.AdminQueues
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

  defp text_of(view, selector) do
    view
    |> element(selector)
    |> render()
    |> String.replace(~r/<[^>]*>/, "")
    |> String.trim()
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
          {"#admin-section-uncategorized", "/admin/uncategorized", "Uncategorized Questions"},
          {"#admin-section-membership-approvals", "/admin/approvals", "Membership"},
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

    test "each approval section shows the number its worklist page lists, on mixed data", %{
      conn: conn
    } do
      conn = log_in_as_admin(conn)

      # Items in each of the three queues.
      uncategorized_statement!("Should the city add a second recycling depot?")
      uncategorized_statement!("Should the library open on Sundays?")
      question = waiting_question()
      waiting_list_user!()

      # Questions and accounts that look similar and are not in a queue:
      # an open question filed in a real hall, an approved member, an
      # operator and a blocked account.
      filed = statement_fixture(%{title: "Should the city pave the market square?"})
      {:ok, _} = HallsStatements.sync!(filed.id, %{main_tag: "transport", other_tags: []})
      member = user_fixture()
      _operator = admin_fixture()
      {:ok, _blocked} = Accounts.update_role(user_fixture(), "blocked")

      {:ok, view, _html} = live(conn, ~p"/admin")

      # The numbers on the page are the three queue sizes, and each one
      # equals the length of the list its worklist page reads.
      # A question posed with no category chosen is filed in the
      # uncategorized queue, as it is for members. The earlier question a
      # waiting question needs (see waiting_question/0) is one of those, so
      # the queue here holds three: the two above and that earlier one.
      assert AdminQueues.counts() == %{
               question_approvals: 1,
               uncategorized_questions: 3,
               membership_approvals: 1
             }

      assert length(Statements.list_statements_waiting_for_approval()) == 1

      assert length(HallsStatements.list_statements_by_main_hall(Halls.uncategorized_hall())) ==
               3

      assert length(Accounts.list_waiting_list_users()) == 1

      for {selector, number} <- [
            {"#question-approvals-count", 1},
            {"#uncategorized-count", 3},
            {"#membership-approvals-count", 1}
          ] do
        assert text_of(view, selector) == Integer.to_string(number)
      end

      # The question in the queue is the one the worklist carries, and the
      # approved member is not counted.
      assert question.approval_state == :waiting
      refute Enum.any?(Accounts.list_waiting_list_users(), &(&1.id == member.id))

      # Operators is a settings surface, not a queue: no number beside it.
      refute text_of(view, "#admin-section-operators h2") =~ ~r/[0-9]/
    end

    test "the sections still carry their links with the queue renamed", %{conn: conn} do
      conn = log_in_as_admin(conn)
      {:ok, view, _html} = live(conn, ~p"/admin")

      assert href_of(view, "#admin-section-uncategorized h2 a") == "/admin/uncategorized"
      assert text_of(view, "#admin-section-uncategorized h2 a") == "Uncategorized Questions"
    end

    # Owner instruction 2026-12-08: the section is called Membership, and
    # the number beside it is the number waiting that its page counts.
    test "the Membership section carries the new name and the waiting number", %{conn: conn} do
      conn = log_in_as_admin(conn)
      waiting_list_user!()
      {:ok, view, _html} = live(conn, ~p"/admin")

      assert href_of(view, "#admin-section-membership-approvals h2 a") == "/admin/approvals"
      assert text_of(view, "#admin-section-membership-approvals h2 a") == "Membership"
      assert text_of(view, "#membership-approvals-count") == "1"

      {:ok, _membership_view, membership_html} = live(conn, ~p"/admin/approvals")
      assert membership_html =~ ~s(id="membership-waiting-count")
    end
  end
end
