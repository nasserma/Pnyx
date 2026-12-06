defmodule Pnyx.QuestionSimilarityTest do
  @moduledoc """
  Owner ruling 2026-12-05: a member's new question is compared with earlier
  questions using the database's trigram similarity function. At or above
  the threshold it waits for an operator's approval; below it, and for an
  operator's own questions, it opens as before.
  """
  use Pnyx.DataCase, async: false

  import Pnyx.AccountsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Opinions
  alias Pnyx.QuestionSimilarity
  alias Pnyx.Statements
  alias Pnyx.Statements.Statement
  alias Pnyx.Statements.StatementQueries
  alias Pnyx.Votes

  @east "Should the city build a new library on the east side?"
  @west "Should the city build a new library on the west side?"
  @buses "How many buses does the transit authority need next year?"

  defp vote_attrs(user, statement) do
    %{
      statement_id: statement.id,
      author_id: user.author_id,
      user_id: user.id,
      answer: :for,
      direct: true
    }
  end

  defp comment_attrs(user, statement) do
    %{
      content: "my position",
      author_id: user.author_id,
      user_id: user.id,
      statement_id: statement.id,
      verification_status: :endorsed,
      twin: false
    }
  end

  # A member's question only waits when an earlier question is similar, so
  # the baseline is created unless the test already made one.
  defp waiting_question(member, title \\ @west) do
    if is_nil(Statements.get_by(title: @east)) do
      statement_fixture(%{title: @east})
    end

    {:ok, question} = Statements.create_statement(%{title: title, user_id: member.id}, member)
    question
  end

  describe "the comparison" do
    test "returns the closest earlier questions with scores, closest first" do
      east = statement_fixture(%{title: @east})
      west = statement_fixture(%{title: @west})
      far = statement_fixture(%{title: @buses})

      results = Statements.find_similar_statements(@west)

      assert [
               %{statement: first, score: first_score},
               %{statement: second, score: second_score} | _
             ] = results

      assert first.id == west.id
      assert first_score >= second_score
      assert second.id in [east.id, far.id]
      assert Enum.all?(results, &(&1.score > 0))
      assert length(results) <= 3
    end

    test "leaves out the question named by except_id" do
      west = statement_fixture(%{title: @west})
      statement_fixture(%{title: @east})

      results = Statements.find_similar_statements(@west, except_id: west.id)

      refute Enum.any?(results, &(&1.statement.id == west.id))
      assert [%{statement: first} | _] = results
      assert first.title == @east
    end

    test "the comparison is the database trigram function" do
      statement_fixture(%{title: @east})

      assert [%{score: score}] = Statements.find_similar_statements(@east)
      assert is_float(score)
      assert score > 0.9
    end
  end

  describe "posing a question" do
    test "at the threshold it waits, stored waiting with no voting end time" do
      statement_fixture(%{title: @east})
      member = user_fixture()

      assert {:ok, question} =
               Statements.create_statement(%{title: @west, user_id: member.id}, member)

      stored = Statements.get_statement!(question.id)
      assert stored.approval_state == :waiting
      assert is_nil(stored.voting_closes_at)
      assert stored.requested_voting_period_days == 14
      refute Statement.open?(stored)
      assert Statement.waiting_for_approval?(stored)
    end

    test "below the threshold it opens as before" do
      statement_fixture(%{title: @east})
      member = user_fixture()

      assert {:ok, question} =
               Statements.create_statement(%{title: @buses, user_id: member.id}, member)

      stored = Statements.get_statement!(question.id)
      assert stored.approval_state == :open
      assert Statement.open?(stored)
      refute is_nil(stored.voting_closes_at)
    end

    test "an operator's question is never checked" do
      statement_fixture(%{title: @east})
      operator = admin_fixture()

      assert {:ok, question} =
               Statements.create_statement(%{title: @west, user_id: operator.id}, operator)

      stored = Statements.get_statement!(question.id)
      assert stored.approval_state == :open
      assert Statement.open?(stored)
      refute is_nil(stored.voting_closes_at)
    end

    test "the chosen voting period is remembered for the approval decision" do
      statement_fixture(%{title: @east})
      member = user_fixture()

      assert {:ok, question} =
               Statements.create_statement(
                 %{title: @west, user_id: member.id, voting_period_weeks: 6},
                 member
               )

      stored = Statements.get_statement!(question.id)
      assert stored.approval_state == :waiting
      assert stored.requested_voting_period_days == 42
      assert is_nil(stored.voting_closes_at)
    end
  end

  describe "editing a question's text" do
    test "an edit into a near-duplicate of an earlier question makes it wait" do
      statement_fixture(%{title: @east})
      member = user_fixture()

      {:ok, question} = Statements.create_statement(%{title: @buses, user_id: member.id}, member)
      assert question.approval_state == :open

      assert {:ok, edited} = Statements.update_statement(question, %{title: @west}, member)

      assert edited.approval_state == :waiting
      assert is_nil(edited.voting_closes_at)
      assert edited.requested_voting_period_days == 14

      stored = Statements.get_statement!(question.id)
      assert stored.approval_state == :waiting
      assert is_nil(stored.voting_closes_at)
      refute Statement.open?(stored)
    end

    test "an edit to a text unlike any other question stays open" do
      statement_fixture(%{title: @east})
      member = user_fixture()

      {:ok, question} = Statements.create_statement(%{title: @buses, user_id: member.id}, member)

      assert {:ok, edited} =
               Statements.update_statement(
                 question,
                 %{title: "Which colour should the new footbridge be painted?"},
                 member
               )

      assert edited.approval_state == :open
      refute is_nil(edited.voting_closes_at)
    end

    test "an operator's edit is never checked" do
      statement_fixture(%{title: @east})
      operator = admin_fixture()

      {:ok, question} =
        Statements.create_statement(%{title: @buses, user_id: operator.id}, operator)

      assert {:ok, edited} = Statements.update_statement(question, %{title: @west}, operator)
      assert edited.approval_state == :open
    end
  end

  describe "a question that is not open" do
    test "refuses votes and positions, and the stored rows stay empty" do
      member = user_fixture()
      waiting = waiting_question(member)

      assert {:error, :voting_closed} = Votes.create_vote(member, vote_attrs(member, waiting))
      assert Votes.list_votes(waiting.id) == []

      assert {:error, :voting_closed} = Opinions.create_comment(comment_attrs(member, waiting))
      assert Opinions.get_by(content: "my position") == nil
    end

    test "refuses votes and positions after it is declined" do
      member = user_fixture()
      operator = admin_fixture()
      {:ok, declined} = Statements.decline_statement(operator, waiting_question(member))

      assert declined.approval_state == :declined

      assert {:error, :voting_closed} = Votes.create_vote(member, vote_attrs(member, declined))
      assert Votes.list_votes(declined.id) == []

      assert {:error, :voting_closed} = Opinions.create_comment(comment_attrs(member, declined))
      assert Opinions.get_by(content: "my position") == nil
    end

    test "keeps its text frozen for a member edit" do
      member = user_fixture()
      waiting = waiting_question(member)

      assert {:error, :not_open} = Statements.update_statement(waiting, %{title: "Another"})
      assert Statements.get_statement!(waiting.id).title == @west
    end

    test "refuses a position attached to it, and no join row is written" do
      member = user_fixture()
      waiting = waiting_question(member)

      opinion =
        opinion_fixture(%{
          author_id: member.author_id,
          user_id: member.id,
          twin: false,
          verification_status: :endorsed
        })

      assert {:error, :voting_closed} = Opinions.add_opinion_to_statement(opinion, waiting)
      assert Pnyx.OpinionsStatements.get_opinion_statement(opinion.id, waiting.id) == nil

      assert {:error, :voting_closed} =
               Pnyx.OpinionsStatements.create_opinion_statement(%{
                 opinion_id: opinion.id,
                 statement_id: waiting.id,
                 user_id: member.id
               })

      assert Pnyx.OpinionsStatements.get_opinion_statement(opinion.id, waiting.id) == nil
    end
  end

  describe "the question lists" do
    test "leave out waiting and declined questions" do
      member = user_fixture()
      operator = admin_fixture()

      baseline = statement_fixture(%{title: @east})
      waiting = waiting_question(member)
      declined = waiting_question(member, "Should the city build a new library near the market?")

      {:ok, declined} = Statements.decline_statement(operator, declined)

      listed_ids = Enum.map(Statements.list_statements(), & &1.id)

      assert baseline.id in listed_ids
      refute waiting.id in listed_ids
      refute declined.id in listed_ids

      assert Statements.count() == 1

      newest_ids = Enum.map(StatementQueries.get_newest_statements(limit: 50), & &1.id)
      assert baseline.id in newest_ids
      refute waiting.id in newest_ids
      refute declined.id in newest_ids
    end
  end

  describe "a declined question" do
    test "re-opens when the author's new text is no longer similar" do
      member = user_fixture()
      operator = admin_fixture()

      waiting = waiting_question(member)
      {:ok, declined} = Statements.decline_statement(operator, waiting)

      # Still similar: it waits again.
      assert {:ok, still_waiting} =
               Statements.resubmit_statement(member, declined, %{"title" => "#{@west}?"})

      assert still_waiting.approval_state == :waiting
      assert is_nil(still_waiting.voting_closes_at)

      # Declined again, then a text unlike any earlier question: it opens
      # and its period starts now.
      {:ok, declined_again} = Statements.decline_statement(operator, still_waiting)

      before = DateTime.utc_now() |> DateTime.truncate(:second)

      assert {:ok, opened} =
               Statements.resubmit_statement(member, declined_again, %{"title" => @buses})

      assert opened.approval_state == :open
      assert DateTime.compare(opened.voting_closes_at, DateTime.add(before, 14, :day)) != :lt

      assert {:error, :not_declined} =
               Statements.resubmit_statement(member, opened, %{"title" => "Again"})
    end

    test "can only be resubmitted by its author" do
      member = user_fixture()
      other = user_fixture()
      operator = admin_fixture()

      {:ok, declined} = Statements.decline_statement(operator, waiting_question(member))

      assert {:error, :forbidden} =
               Statements.resubmit_statement(other, declined, %{"title" => @buses})
    end

    test "never takes the author from the submitted fields" do
      member = user_fixture()
      other = user_fixture()
      operator = admin_fixture()

      {:ok, declined} = Statements.decline_statement(operator, waiting_question(member))

      assert {:ok, resubmitted} =
               Statements.resubmit_statement(member, declined, %{
                 "title" => @buses,
                 "user_id" => other.id
               })

      assert resubmitted.user_id == member.id
      assert Statements.get_statement!(declined.id).user_id == member.id
    end
  end

  describe "text normalisation" do
    test "a zero-width character between letters scores the same as without" do
      statement_fixture(%{title: @east})

      assert [%{score: plain}] = Statements.find_similar_statements(@east, limit: 1)

      with_zero_width = String.replace(@east, "library", "lib\u200Brary")

      assert [%{score: zero_width}] =
               Statements.find_similar_statements(with_zero_width, limit: 1)

      assert zero_width > 0.9
      assert_in_delta(zero_width, plain, 0.0001)
    end

    test "case and doubled spaces do not change the score" do
      statement_fixture(%{title: @east})

      assert [%{score: plain}] = Statements.find_similar_statements(@east, limit: 1)

      assert [%{score: noisy}] =
               Statements.find_similar_statements(String.upcase(@east) <> "   ", limit: 1)

      assert_in_delta(noisy, plain, 0.0001)
    end

    test "a composed and a decomposed form of the same text score the same" do
      composed = "Should the café stay open later?"
      decomposed = "Should the cafe\u0301 stay open later?"

      statement_fixture(%{title: composed})

      assert [%{score: plain}] = Statements.find_similar_statements(composed, limit: 1)
      assert [%{score: other}] = Statements.find_similar_statements(decomposed, limit: 1)

      assert_in_delta(other, plain, 0.0001)
    end

    test "the stored text carries no invisible formatting characters" do
      assert {:ok, question} = Statements.create_statement(%{title: "A zero\u200Bwidth  title"})

      assert question.title == "A zerowidth title"
      assert Statements.get_statement!(question.id).title == "A zerowidth title"
    end

    test "the zero-width joiners are kept in the stored title" do
      persian = "می\u200Cرود به Delhi?"
      family = "Should 👨\u200D👩\u200D👧\u200D👦 pay?"

      assert {:ok, question} = Statements.create_statement(%{title: persian})
      assert question.title == persian
      assert Statements.get_statement!(question.id).title == persian

      assert {:ok, emoji} = Statements.create_statement(%{title: family})
      assert emoji.title == family
      assert Statements.get_statement!(emoji.id).title == family
    end

    test "characters that carry no meaning are still removed" do
      assert QuestionSimilarity.normalize_text("A\u200Bb\uFEFFc\u00ADd") == "Abcd"
      assert QuestionSimilarity.normalize_text("soft\u00ADhyphen") == "softhyphen"
    end

    test "a title that is not valid text is a form error and writes no row" do
      invalid = "ok " <> <<0xED, 0xA0, 0x80>>

      changeset = Statements.change_statement(%Statement{}, %{title: invalid})
      assert {"must be valid text", []} = changeset.errors[:title]

      before_count = Pnyx.Repo.aggregate(Statement, :count)

      assert {:error, %Ecto.Changeset{} = changeset} =
               Statements.create_statement(%{title: invalid})

      assert {"must be valid text", []} = changeset.errors[:title]
      assert Pnyx.Repo.aggregate(Statement, :count) == before_count
    end
  end

  describe "the threshold setting" do
    test "defaults to 0.45 when nothing overrides it" do
      assert QuestionSimilarity.threshold() == 0.45
    end

    test "a score the database rounds just below the threshold still holds" do
      # similarity() returns a single-precision real: an exact 0.45 arrives
      # from the database as this value.
      assert QuestionSimilarity.at_or_above_threshold?(0.44999998807907104)
      assert QuestionSimilarity.at_or_above_threshold?(0.45)

      refute QuestionSimilarity.at_or_above_threshold?(0.44)

      # A configured threshold goes through the same comparison.
      assert QuestionSimilarity.at_or_above_threshold?(0.6, 0.6)
      refute QuestionSimilarity.at_or_above_threshold?(0.5, 0.6)
    end

    test "is honoured from the application setting" do
      on_exit(fn -> Application.delete_env(:pnyx, :question_similarity_threshold) end)
      Application.put_env(:pnyx, :question_similarity_threshold, 0.99)

      statement_fixture(%{title: @east})
      member = user_fixture()

      assert {:ok, question} =
               Statements.create_statement(%{title: @west, user_id: member.id}, member)

      assert question.approval_state == :open
    end

    test "a malformed environment value falls back to the default" do
      assert QuestionSimilarity.threshold_from_env("0.6") == 0.6
      assert QuestionSimilarity.threshold_from_env("nonsense") == 0.45
      assert QuestionSimilarity.threshold_from_env("") == 0.45
      assert QuestionSimilarity.threshold_from_env(nil) == 0.45
    end

    test "a setting below 0.2 is malformed and the default is used" do
      on_exit(fn -> Application.delete_env(:pnyx, :question_similarity_threshold) end)

      for value <- [0.0, 0.05, 0.19] do
        Application.put_env(:pnyx, :question_similarity_threshold, value)
        assert QuestionSimilarity.threshold() == 0.45
      end

      Application.put_env(:pnyx, :question_similarity_threshold, 0.2)
      assert QuestionSimilarity.threshold() == 0.2

      assert QuestionSimilarity.threshold_from_env("0") == 0.45
      assert QuestionSimilarity.threshold_from_env("0.1") == 0.45
      assert QuestionSimilarity.threshold_from_env("0.19") == 0.45
      assert QuestionSimilarity.threshold_from_env("0.2") == 0.2
    end
  end
end
