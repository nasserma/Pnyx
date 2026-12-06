defmodule PnyxWeb.AdminLive.QuestionsTest do
  @moduledoc """
  Owner ruling 2026-12-05: the operator's waiting list at `/admin/questions`
  shows each held question with its poser and the closest earlier questions,
  and offers Approve (opens it now, for the period the member asked for,
  never below two weeks) and Decline (not approved; the author may resubmit).
  """
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Statements

  @east "Should the city build a new library on the east side?"
  @west "Should the city build a new library on the west side?"

  # A member's question only waits when an earlier question is similar, so
  # the baseline is created here every time.
  defp waiting_question(member, attrs \\ %{}) do
    statement_fixture(%{title: @east})

    {:ok, question} =
      Statements.create_statement(
        attrs |> Enum.into(%{title: @west, user_id: member.id}),
        member
      )

    question
  end

  defp seconds_near?(stored_at, expected) do
    DateTime.diff(stored_at, expected, :second) in -5..5
  end

  describe "access control" do
    test "redirects a signed-in member home with an operator-needed flash", %{conn: conn} do
      conn = log_in_as_user(conn)

      assert {:error,
              {:redirect,
               %{to: "/", flash: %{"error" => "This surface requires an operator account."}}}} =
               live(conn, ~p"/admin/questions")
    end

    test "redirects an anonymous visitor to log in", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/log_in"}}} = live(conn, ~p"/admin/questions")
    end

    test "an operator renders the empty list", %{conn: conn} do
      conn = log_in_as_admin(conn)
      {:ok, view, html} = live(conn, ~p"/admin/questions")

      assert has_element?(view, "h1", "Question Approvals")
      assert html =~ "Nothing waiting for approval."
    end
  end

  describe "the waiting list" do
    setup %{conn: conn} do
      %{conn: log_in_as_admin(conn)}
    end

    test "shows the text, who posed it, when, and the closest earlier question", %{conn: conn} do
      member = user_fixture()
      question = waiting_question(member)
      {:ok, view, html} = live(conn, ~p"/admin/questions")

      assert html =~ question.title
      assert html =~ member.email
      assert html =~ "Posed by"
      assert has_element?(view, "#waiting-question-#{question.id}")

      assert has_element?(
               view,
               "#waiting-question-#{question.id} a[href='/question/#{Statements.get_by(title: @east).public_number}']"
             )

      # The score is shown next to the link.
      assert html =~ "Closest earlier questions"
    end
  end

  describe "approve" do
    setup %{conn: conn} do
      %{conn: log_in_as_admin(conn)}
    end

    test "opens the question now, for the period the member asked for", %{conn: conn} do
      member = user_fixture()
      question = waiting_question(member, %{voting_period_weeks: 3})

      assert question.approval_state == :waiting
      assert question.requested_voting_period_days == 21

      {:ok, view, _html} = live(conn, ~p"/admin/questions")

      before = DateTime.utc_now() |> DateTime.truncate(:second)

      html =
        view
        |> element("#waiting-question-#{question.id} button[phx-click='approve']")
        |> render_click()

      assert html =~ "Nothing waiting for approval."
      refute html =~ question.title

      stored = Statements.get_statement!(question.id)
      assert stored.approval_state == :open
      assert stored.requested_voting_period_days == nil
      refute is_nil(stored.voting_closes_at)
      assert DateTime.compare(stored.voting_closes_at, DateTime.add(before, 21, :day)) != :lt
      assert seconds_near?(stored.voting_closes_at, DateTime.add(before, 21, :day))
    end

    test "the default period is two weeks from the approval", %{conn: conn} do
      member = user_fixture()
      question = waiting_question(member)

      {:ok, view, _html} = live(conn, ~p"/admin/questions")
      before = DateTime.utc_now() |> DateTime.truncate(:second)

      view
      |> element("#waiting-question-#{question.id} button[phx-click='approve']")
      |> render_click()

      stored = Statements.get_statement!(question.id)
      assert stored.approval_state == :open
      assert DateTime.compare(stored.voting_closes_at, DateTime.add(before, 14, :day)) != :lt
      assert seconds_near?(stored.voting_closes_at, DateTime.add(before, 14, :day))
    end

    test "a second decision on the same question changes nothing", %{conn: conn} do
      member = user_fixture()
      question = waiting_question(member)

      {:ok, view, _html} = live(conn, ~p"/admin/questions")

      view
      |> element("#waiting-question-#{question.id} button[phx-click='approve']")
      |> render_click()

      approved = Statements.get_statement!(question.id)

      # The row is gone from the list, so a stale button is exercised as a
      # direct event: the context refuses it and the stored end time stays.
      html = render_click(view, "approve", %{"id" => question.id})

      assert html =~ "That question is no longer waiting for approval."
      assert Statements.get_statement!(question.id).voting_closes_at == approved.voting_closes_at
    end
  end

  describe "decline" do
    setup %{conn: conn} do
      %{conn: log_in_as_admin(conn)}
    end

    test "marks the question declined and leaves it out of the list", %{conn: conn} do
      member = user_fixture()
      question = waiting_question(member)

      {:ok, view, _html} = live(conn, ~p"/admin/questions")

      html =
        view
        |> element("#waiting-question-#{question.id} button[phx-click='decline']")
        |> render_click()

      assert html =~ "Nothing waiting for approval."

      stored = Statements.get_statement!(question.id)
      assert stored.approval_state == :declined
      assert is_nil(stored.voting_closes_at)
    end
  end
end
