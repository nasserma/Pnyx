defmodule Pnyx.DelegationTallyTest do
  @moduledoc """
  Stage 3.5 weighted tally: `VoteFrequencies.get_weighted/1` and the
  sub-quorum/headcount data it feeds.
  """
  use Pnyx.DataCase

  import Pnyx.AuthorsFixtures
  import Pnyx.DelegationsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.VotesFixtures

  alias Pnyx.Votes.VoteFrequencies

  describe "get_weighted/1" do
    setup do
      %{statement: statement_fixture()}
    end

    test "matches the unweighted tally when nobody delegates", %{statement: statement} do
      first = author_fixture()
      second = author_fixture()
      third = author_fixture()

      vote_fixture(%{author_id: first.id, statement_id: statement.id, answer: :for})
      vote_fixture(%{author_id: second.id, statement_id: statement.id, answer: :for})
      vote_fixture(%{author_id: third.id, statement_id: statement.id, answer: :against})

      assert VoteFrequencies.get_weighted(statement.id) == %{
               for: {2, 67},
               abstain: {0, 0},
               against: {1, 33}
             }
    end

    test "a silent delegator's weight follows the delegate's answer", %{statement: statement} do
      delegate = author_fixture()
      deleguee = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for})

      # Headcount is one direct vote, weighted total is two. (The stored
      # delegated mirror vote the delegation side effect writes is ignored by
      # the weighted tally, which counts only direct votes.)
      assert VoteFrequencies.get_weighted(statement.id) == %{
               for: {2, 100},
               abstain: {0, 0},
               against: {0, 0}
             }

      assert Pnyx.Votes.count_by(statement_id: statement.id, direct: true) == 1
    end

    # Split semantics (previously reachable with two simultaneous delegates)
    # are structurally impossible since the single-delegation rule
    # (owner ruling 2026-10-05): a member holds ONE active delegation.
    # The DelegationVotes split handling remains as defense in depth for
    # legacy rows; this test pins the reachable surface: one delegate whose
    # answer changes keeps the deleguee's mirror vote in sync.
    test "a mirror vote tracks the single delegate's answer", %{statement: statement} do
      deleguee = author_fixture()
      delegate = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for})

      assert {:ok, _} =
               Pnyx.DelegationVotes.update_author_statement_delegated_votes(
                 deleguee.id,
                 statement.id
               )

      assert %{answer: :for} =
               Pnyx.Votes.get_by(statement_id: statement.id, author_id: deleguee.id)
    end

    test "a delegated mirror vote is kept (not deleted) across refreshes", %{
      statement: statement
    } do
      deleguee = author_fixture()
      delegate = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      existing =
        vote_fixture(%{
          author_id: deleguee.id,
          statement_id: statement.id,
          answer: :for,
          direct: false
        })

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for})

      assert {:ok, _} =
               Pnyx.DelegationVotes.update_author_statement_delegated_votes(
                 deleguee.id,
                 statement.id
               )

      # The refresh never deletes a standing mirror vote.
      assert Pnyx.Votes.get_vote(existing.id)
    end

    test "a direct vote pulls the delegator's weight back to themselves", %{statement: statement} do
      delegate = author_fixture()
      deleguee = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      vote_fixture(%{author_id: deleguee.id, statement_id: statement.id, answer: :against})
      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for})

      # Each direct vote carries weight 1; no weight flows to the delegate.
      assert VoteFrequencies.get_weighted(statement.id) == %{
               for: {1, 50},
               abstain: {0, 0},
               against: {1, 50}
             }
    end

    test "keeps the %{response => {count, pct}} shape the callers render", %{statement: statement} do
      author = author_fixture()
      vote_fixture(%{author_id: author.id, statement_id: statement.id, answer: :abstain})

      weighted = VoteFrequencies.get_weighted(statement.id)

      assert %{for: {0, 0}, abstain: {1, 100}, against: {0, 0}} = weighted

      assert Enum.all?(weighted, fn {_response, value} ->
               match?({count, pct} when is_integer(count) and is_integer(pct), value)
             end)
    end
  end

  describe "Lane D D2: question-scoped delegation in the weighted tally" do
    test "a scoped delegation weighs the delegate's answer on that question only" do
      statement = statement_fixture()
      other_statement = statement_fixture()
      delegate = author_fixture()
      deleguee = author_fixture()

      statement_delegation_fixture(%{
        deleguee_id: deleguee.id,
        delegate_id: delegate.id,
        statement_id: statement.id
      })

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for})

      assert VoteFrequencies.get_weighted(statement.id) == %{
               for: {2, 100},
               abstain: {0, 0},
               against: {0, 0}
             }

      # The scoped delegation is silent on another question.
      assert VoteFrequencies.get_weighted(other_statement.id) == %{
               for: {0, 0},
               abstain: {0, 0},
               against: {0, 0}
             }
    end
  end

  # 2026-11-08 review fix: delegated-vote synthesis is STANDING-ONLY. A
  # question-scoped row pulls weight on its own statement (weights query,
  # above) but must never synthesize mirror votes — through any synthesis
  # path — on other questions.
  describe "standing-only delegated-vote synthesis (2026-11-08)" do
    test "a question-scoped delegation does not synthesize mirror votes on other questions" do
      statement = statement_fixture()
      other_statement = statement_fixture()
      delegate = author_fixture()
      deleguee = author_fixture()

      statement_delegation_fixture(%{
        deleguee_id: deleguee.id,
        delegate_id: delegate.id,
        statement_id: statement.id
      })

      # The delegate votes directly on ANOTHER question.
      vote_fixture(%{author_id: delegate.id, statement_id: other_statement.id, answer: :for})

      # Both synthesis paths read standing rows only: no mirror vote may be
      # minted for the deleguee on the other question out of the scoped row.
      # (The per-statement refresh falls through to its delete-if-absent
      # path, which reports the delete_all envelope — we only care that no
      # vote row is written.)
      Pnyx.DelegationVotes.update_delegated_votes(%{
        deleguee_id: deleguee.id,
        delegate_id: delegate.id
      })

      Pnyx.DelegationVotes.update_author_statement_delegated_votes(
        deleguee.id,
        other_statement.id
      )

      refute Pnyx.Votes.get_by(statement_id: other_statement.id, author_id: deleguee.id)
    end
  end

  describe "a frozen question's delegated rows" do
    test "are unchanged when a standing delegation changes after the close" do
      statement = statement_fixture()
      deleguee = author_fixture()
      delegate = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      delegate_vote =
        vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for})

      assert {:ok, _} =
               Pnyx.DelegationVotes.update_author_statement_delegated_votes(
                 deleguee.id,
                 statement.id
               )

      mirror = Pnyx.Votes.get_by(statement_id: statement.id, author_id: deleguee.id)
      assert %{answer: :for, direct: false} = mirror

      # The question closes; the delegate's answer then changes the way a
      # stale row outlives the close (a direct write, since the context
      # refuses a vote change on a closed question).
      closed = close_statement_fixture(statement)
      assert Pnyx.Statements.Statement.voting_closed?(closed)

      assert {:ok, _} = Pnyx.Repo.update(Ecto.Changeset.change(delegate_vote, answer: :against))

      # The refresh leaves the closed question's rows exactly as they were.
      assert :ok =
               Pnyx.DelegationVotes.update_author_statement_delegated_votes(
                 deleguee.id,
                 statement.id
               )

      assert %{answer: :for, direct: false} =
               Pnyx.Votes.get_by(statement_id: statement.id, author_id: deleguee.id)

      assert %{answer: :for} = Pnyx.Votes.get_vote(mirror.id)
    end
  end
end
