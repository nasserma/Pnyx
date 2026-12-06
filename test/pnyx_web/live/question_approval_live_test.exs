defmodule PnyxWeb.QuestionApprovalLiveTest do
  @moduledoc """
  Owner ruling 2026-12-05: a question waiting for approval, or declined,
  says so at the top of its page, and its author can change the text of a
  declined question and submit it again.
  """
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Statements

  @east "Should the city build a new library on the east side?"
  @west "Should the city build a new library on the west side?"
  @buses "How many buses does the transit authority need next year?"

  defp waiting_question(member) do
    statement_fixture(%{title: @east})
    {:ok, question} = Statements.create_statement(%{title: @west, user_id: member.id}, member)
    question
  end

  describe "a waiting question's page" do
    test "states the state and names the closest earlier question", %{conn: conn} do
      member = user_fixture()
      question = waiting_question(member)
      earlier = Statements.get_by(title: @east)

      {:ok, view, html} = conn |> log_in_user(member) |> live(~p"/question/#{question.public_number}")

      assert html =~ "Waiting for approval"
      assert has_element?(view, "#approval-state")
      assert has_element?(view, "#approval-state a[href='/question/#{earlier.public_number}']", earlier.title)
      refute has_element?(view, "#cast")
      refute has_element?(view, "#resubmit-question")
    end
  end

  describe "a declined question's page" do
    test "states the refusal and lets its author submit a new text", %{conn: conn} do
      member = user_fixture()
      operator = admin_fixture()
      {:ok, declined} = Statements.decline_statement(operator, waiting_question(member))

      {:ok, view, html} = conn |> log_in_user(member) |> live(~p"/question/#{declined.public_number}")

      assert html =~ "Not approved"
      assert has_element?(view, "#resubmit-question")

      html =
        view
        |> form("#resubmit-question", %{statement: %{title: @buses}})
        |> render_submit()

      refute html =~ "Not approved"
      assert html =~ "Your question is open for voting."

      stored = Statements.get_statement!(declined.id)
      assert stored.approval_state == :open
      assert stored.title == @buses
      refute is_nil(stored.voting_closes_at)
    end

    test "shows no resubmit form to another member", %{conn: conn} do
      member = user_fixture()
      other = user_fixture()
      operator = admin_fixture()
      {:ok, declined} = Statements.decline_statement(operator, waiting_question(member))

      {:ok, view, html} = conn |> log_in_user(other) |> live(~p"/question/#{declined.public_number}")

      assert html =~ "Not approved"
      refute has_element?(view, "#resubmit-question")
    end
  end
end
