defmodule Pnyx.QuestionEmailTest do
  @moduledoc """
  The email about questions, built from the member's own choices
  (design of record, review/emailDigestDesign-2026-12-06.md, parts 1
  and 2): the open questions in the order or orders the member chose,
  the ended questions with their outcome when the member includes them,
  one link to the instance per question, and no name in any email.
  """

  use Pnyx.DataCase

  import Ecto.Query, only: [from: 2]
  import Swoosh.TestAssertions
  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.HallsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.VotesFixtures

  alias Pnyx.Accounts
  alias Pnyx.Accounts.UserNotifier
  alias Pnyx.Authors
  alias Pnyx.Opinions
  alias Pnyx.Opinions.Opinion
  alias Pnyx.Repo
  alias Pnyx.Statements
  alias Pnyx.Statements.Statement
  alias Pnyx.Votes.Vote

  defp member(attrs) do
    {:ok, user} = user_fixture() |> Accounts.update_email_choices(Map.new(attrs))
    user
  end

  defp set_closes_at(%Statement{} = statement, %DateTime{} = at) do
    Repo.update_all(
      from(s in Statement, where: s.id == ^statement.id),
      set: [voting_closes_at: DateTime.truncate(at, :second)]
    )

    Statements.get_statement!(statement.id)
  end

  defp days_from_now(days), do: DateTime.add(DateTime.utc_now(), days, :day)

  # The stored time of a vote or a position is moved so the activity
  # order and the ended window are fixed. The two writes are the ones
  # the suite makes outside the context for a question's activity.
  defp backdated_at(days_ago) do
    NaiveDateTime.utc_now()
    |> NaiveDateTime.add(-days_ago * 86_400)
    |> NaiveDateTime.truncate(:second)
  end

  defp backdate_vote(%Vote{} = vote, days_ago) do
    Repo.update_all(from(v in Vote, where: v.id == ^vote.id),
      set: [inserted_at: backdated_at(days_ago), updated_at: backdated_at(days_ago)]
    )

    vote
  end

  defp backdate_opinion(%Opinion{} = opinion, days_ago) do
    Repo.update_all(from(o in Opinion, where: o.id == ^opinion.id),
      set: [inserted_at: backdated_at(days_ago), updated_at: backdated_at(days_ago)]
    )

    opinion
  end

  defp position(statement, author_id, days_ago \\ 0) do
    {:ok, opinion} =
      opinion_fixture(%{author_id: author_id})
      |> backdate_opinion(days_ago)
      |> Opinions.add_opinion_to_statement(statement)

    opinion
  end

  # A question with six votes by six authors: three for, one against,
  # two abstain. It is open when the rows are written; the caller then
  # ends it with `end_question/2`.
  defp question_with_votes(title) do
    statement = statement_fixture(title: title)
    {statement, votes_for(statement)}
  end

  defp votes_for(statement) do
    for answer <- [:for, :for, :for, :against, :abstain, :abstain] do
      vote_fixture(statement_id: statement.id, answer: answer)
    end
  end

  defp end_question(%Statement{} = statement, days_ago),
    do: set_closes_at(statement, days_from_now(-days_ago))

  defp body(user) do
    {:ok, email} = UserNotifier.build_question_email(user)
    email.text_body
  end

  # The titles in the order they are listed, across every numbered list.
  defp listed_titles(text) do
    Regex.scan(~r{^\d+\. (.+)$}m, text, capture: :all_but_first) |> List.flatten()
  end

  defp question_link(question), do: "/question/#{question.public_number}"

  describe "the open questions in the member's chosen order" do
    test "by activity: the latest vote or position first, a question with neither last" do
      older = statement_fixture(title: "Older vote")
      newer = statement_fixture(title: "Newer vote")
      positioned = statement_fixture(title: "Only a position")
      statement_fixture(title: "Nothing yet")

      backdate_vote(vote_fixture(statement_id: older.id), 3)
      backdate_vote(vote_fixture(statement_id: newer.id), 1)
      position(positioned, author_fixture().id, 2)

      text = member(%{"email_open_question_lists" => "activity"}) |> body()

      assert listed_titles(text) == ["Newer vote", "Only a position", "Older vote", "Nothing yet"]
      assert text =~ "Open questions, most recently active first\n"
      refute text =~ "soonest to close first"
    end

    test "by closing date: soonest to end first" do
      statement_fixture(title: "Closes first") |> set_closes_at(days_from_now(16))
      statement_fixture(title: "Closes second") |> set_closes_at(days_from_now(20))
      statement_fixture(title: "Closes last") |> set_closes_at(days_from_now(25))

      text = member(%{"email_open_question_lists" => "closing_date"}) |> body()

      assert listed_titles(text) == ["Closes first", "Closes second", "Closes last"]
      assert text =~ "Open questions, soonest to close first\n"
      refute text =~ "most recently active first"
    end

    test "both: two lists, one in each order, activity first" do
      late_activity = statement_fixture(title: "Late activity") |> set_closes_at(days_from_now(20))
      early_activity = statement_fixture(title: "Early activity") |> set_closes_at(days_from_now(16))

      backdate_vote(vote_fixture(statement_id: late_activity.id), 1)
      backdate_vote(vote_fixture(statement_id: early_activity.id), 3)

      text = member(%{"email_open_question_lists" => "both"}) |> body()

      assert listed_titles(text) == ["Late activity", "Early activity", "Early activity", "Late activity"]

      activity_heading = :binary.match(text, "most recently active first")
      closing_heading = :binary.match(text, "soonest to close first")
      assert activity_heading < closing_heading
    end

    test "each listed question carries its category, its end date and one link" do
      hall_fixture(%{name: "ai-risk"})
      statement = statement_fixture(title: "Linked question", halls: ["ai-risk"], main_hall: "ai-risk")

      text = member(%{"email_open_question_lists" => "closing_date"}) |> body()

      assert text =~ "Linked question\n   Category: ai-risk\n   Voting ends: "
      assert length(Regex.scan(~r{#{question_link(statement)}\b}, text)) == 1
    end

    test "a question waiting for approval and an ended question are not open" do
      waiting = statement_fixture(title: "Waiting question")

      Repo.update_all(from(s in Statement, where: s.id == ^waiting.id),
        set: [approval_state: "waiting", voting_closes_at: nil]
      )

      statement_fixture(title: "Ended question") |> close_statement_fixture()
      statement_fixture(title: "The one open question")

      text =
        member(%{
          "email_open_question_lists" => "activity",
          "email_include_ended_questions" => "false"
        })
        |> body()

      assert listed_titles(text) == ["The one open question"]
      refute text =~ "Ended question"
      refute text =~ "Waiting question"
    end
  end

  describe "the ended questions" do
    test "a member without the ended view does not receive it" do
      {ended, _votes} = question_with_votes("Ended question")
      end_question(ended, 1)
      open = statement_fixture(title: "Still open")

      text =
        member(%{"email_open_question_lists" => "closing_date", "email_include_ended_questions" => "false"})
        |> body()

      refute text =~ "Ended question"
      refute text =~ "Questions whose voting ended"
      refute text =~ "For:"
      refute text =~ question_link(ended)
      assert listed_titles(text) == ["Still open"]
      assert text =~ question_link(open)
    end

    test "the outcome figures match the rows written" do
      {ended, votes} = question_with_votes("Ended with figures")
      voter_author_id = Repo.get!(Vote, hd(votes).id).author_id

      # Two positions: one by an author who also voted, one by a new
      # author, so seven members took part in all.
      position(ended, voter_author_id)
      position(ended, author_fixture().id)
      ended = end_question(ended, 2)

      text = member(%{"email_open_question_lists" => "closing_date"}) |> body()

      assert text =~ "Ended with figures\n   Voting ended: "
      assert text =~ "\n   For: 3\n   Against: 1\n   Abstain: 2\n   Members who took part: 7\n   Positions written: 2\n"
      assert text =~ "Questions whose voting ended since "
      assert length(Regex.scan(~r{#{question_link(ended)}\b}, text)) == 1
    end

    test "the first email covers the fourteen days before it" do
      inside = statement_fixture(title: "Ended ten days ago") |> end_question(10)
      outside = statement_fixture(title: "Ended twenty days ago") |> end_question(20)

      text = member(%{"email_open_question_lists" => "closing_date"}) |> body()

      assert text =~ "Ended ten days ago"
      refute text =~ "Ended twenty days ago"
      assert text =~ question_link(inside)
      refute text =~ question_link(outside)
    end

    test "a question whose voting has not ended yet is not in the ended view" do
      statement_fixture(title: "Ends tomorrow") |> set_closes_at(days_from_now(1))

      text = member(%{"email_open_question_lists" => "activity"}) |> body()

      refute text =~ "Questions whose voting ended"
      assert text =~ "Ends tomorrow"
    end

    test "the ended questions are listed most recently ended first" do
      statement_fixture(title: "Ended a day ago") |> end_question(1)
      statement_fixture(title: "Ended five days ago") |> end_question(5)
      statement_fixture(title: "Ended three days ago") |> end_question(3)

      text = member(%{"email_open_question_lists" => "closing_date"}) |> body()

      assert listed_titles(text) == ["Ended a day ago", "Ended three days ago", "Ended five days ago"]
    end
  end

  describe "who is named" do
    test "an operator's email carries the counts and no name" do
      {ended, votes} = question_with_votes("Ended for the operator")
      {:ok, operator} = user_fixture() |> Accounts.update_role("admin")
      {:ok, operator} = Accounts.update_email_choices(operator, %{"email_frequency" => "daily"})

      writer = position(ended, author_fixture().id)
      end_question(ended, 1)

      text = body(operator)

      assert text =~ "\n   For: 3\n   Against: 1\n   Abstain: 2\n   Members who took part: 7\n   Positions written: 1\n"

      for vote <- votes do
        refute text =~ Authors.get_author!(vote_author_id(vote)).name
      end

      refute text =~ Authors.get_author!(writer.author_id).name
      assert operator.role == "admin"
    end

    test "a member's email names nobody either" do
      {ended, votes} = question_with_votes("Ended for the member")
      end_question(ended, 1)

      text = member(%{"email_open_question_lists" => "activity"}) |> body()

      assert text =~ "Members who took part: 6"
      for vote <- votes do
        refute text =~ Authors.get_author!(vote_author_id(vote)).name
      end
    end
  end

  describe "when there is nothing to write about" do
    test "no email is built when both lists are empty" do
      member = member(%{"email_open_question_lists" => "both"})

      assert {:error, :nothing_to_send} = UserNotifier.build_question_email(member)
      assert {:error, :nothing_to_send} = UserNotifier.deliver_question_email(member)
      refute_email_sent()
    end

    test "a member without the ended view and no open question receives nothing" do
      {ended, _votes} = question_with_votes("Ended unseen")
      end_question(ended, 1)

      member =
        member(%{"email_open_question_lists" => "activity", "email_include_ended_questions" => "false"})

      assert {:error, :nothing_to_send} = UserNotifier.build_question_email(member)
    end
  end

  describe "delivery" do
    test "the email goes to the member as plain text with one subject" do
      open = statement_fixture(title: "Delivered question")
      member = member(%{"email_open_question_lists" => "closing_date"})

      assert {:ok, email} = UserNotifier.deliver_question_email(member)

      assert [{"", address}] = email.to
      assert address == member.email
      assert email.subject == "Questions on Pnyx"
      assert is_nil(email.html_body)

      assert_email_sent(
        to: member.email,
        subject: "Questions on Pnyx",
        text_body: ~r/Questions on Pnyx.*Delivered question.*#{question_link(open)}/s
      )
    end
  end

  defp vote_author_id(%Vote{} = vote), do: Repo.get!(Vote, vote.id).author_id
end
