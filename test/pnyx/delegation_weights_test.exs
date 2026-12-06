defmodule Pnyx.Delegations.WeightsTest do
  @moduledoc """
  Stage 3.5 weighted one-level delegation: derived weights.
  """
  use Pnyx.DataCase

  import Pnyx.AuthorsFixtures
  import Pnyx.DelegationsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.VotesFixtures

  alias Pnyx.Delegations.Weights
  alias Pnyx.Delegations.Delegation

  describe "weights/1" do
    setup do
      %{statement: statement_fixture()}
    end

    test "a direct voter counts as themselves", %{statement: statement} do
      voter = author_fixture()

      vote_fixture(%{author_id: voter.id, statement_id: statement.id, answer: :for, direct: true})

      assert Weights.weights(statement.id) == %{voter.id => 1}
    end

    test "a member silent on the statement is absent from the weights", %{statement: statement} do
      voter = author_fixture()
      silent = author_fixture()

      vote_fixture(%{author_id: voter.id, statement_id: statement.id, answer: :for, direct: true})

      weights = Weights.weights(statement.id)

      assert weights == %{voter.id => 1}
      refute Map.has_key?(weights, silent.id)
    end

    test "a silent delegator pulls their weight onto the delegate", %{statement: statement} do
      delegate = author_fixture()
      deleguee = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      vote_fixture(%{
        author_id: delegate.id,
        statement_id: statement.id,
        answer: :for,
        direct: true
      })

      assert Weights.weights(statement.id) == %{delegate.id => 2}
    end

    test "abstain activates the delegation like any other direct vote", %{statement: statement} do
      delegate = author_fixture()
      deleguee = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      vote_fixture(%{
        author_id: deleguee.id,
        statement_id: statement.id,
        answer: :abstain,
        direct: true
      })

      vote_fixture(%{
        author_id: delegate.id,
        statement_id: statement.id,
        answer: :against,
        direct: true
      })

      # The deleguee's own abstain keeps their weight; the delegate is back to 1.
      assert Weights.weights(statement.id) == %{delegate.id => 1, deleguee.id => 1}
    end

    test "a silent delegate leaves their weight dormant", %{statement: statement} do
      deleguee = author_fixture()
      delegate = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      # A third party votes; neither the delegate nor the deleguee is present.
      voter = author_fixture()
      vote_fixture(%{author_id: voter.id, statement_id: statement.id, answer: :for})

      weights = Weights.weights(statement.id)

      assert weights == %{voter.id => 1}
      refute Map.has_key?(weights, delegate.id)
      refute Map.has_key?(weights, deleguee.id)
    end

    test "weights accumulate across multiple delegators", %{statement: statement} do
      delegate = author_fixture()
      deleguee_one = author_fixture()
      deleguee_two = author_fixture()
      deleguee_three = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee_one.id, delegate_id: delegate.id})
      delegation_fixture(%{deleguee_id: deleguee_two.id, delegate_id: delegate.id})
      delegation_fixture(%{deleguee_id: deleguee_three.id, delegate_id: delegate.id})

      # One delegator votes directly, so only two weights flow to the delegate.
      vote_fixture(%{
        author_id: deleguee_one.id,
        statement_id: statement.id,
        answer: :against,
        direct: true
      })

      vote_fixture(%{
        author_id: delegate.id,
        statement_id: statement.id,
        answer: :for,
        direct: true
      })

      assert Weights.weights(statement.id) == %{delegate.id => 3, deleguee_one.id => 1}
    end

    test "A -> B -> C: A's weight goes to B only, C gets nothing from A", %{statement: statement} do
      author_a = author_fixture()
      author_b = author_fixture()
      author_c = author_fixture()

      # R4 (2026-10-02) makes this graph UNREACHABLE through the public create
      # path: B holds an incoming delegation (A -> B), so B's create of B -> C
      # cancels A -> B. The weights derivation must still honour one-level
      # semantics for any graph that reaches the table (legacy rows, direct
      # inserts, future scoped rows), so the rows are seeded directly here.
      Repo.insert!(
        Delegation.changeset(%Delegation{}, %{deleguee_id: author_a.id, delegate_id: author_b.id})
      )

      Repo.insert!(
        Delegation.changeset(%Delegation{}, %{deleguee_id: author_b.id, delegate_id: author_c.id})
      )

      # B and C both vote directly; A stays silent.
      vote_fixture(%{author_id: author_b.id, statement_id: statement.id, answer: :for, direct: true})
      vote_fixture(%{author_id: author_c.id, statement_id: statement.id, answer: :for, direct: true})

      weights = Weights.weights(statement.id)

      # A's weight lands on B (one level only). C's own direct vote is worth 1
      # (B voted directly, so B's weight does not flow on to C).
      assert weights == %{author_b.id => 2, author_c.id => 1}
    end

    test "weights do not leak across statements" do
      first_statement = statement_fixture()
      second_statement = statement_fixture()

      delegate = author_fixture()
      deleguee = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      vote_fixture(%{
        author_id: delegate.id,
        statement_id: first_statement.id,
        answer: :for,
        direct: true
      })

      vote_fixture(%{
        author_id: delegate.id,
        statement_id: second_statement.id,
        answer: :against,
        direct: true
      })

      # The deleguee is silent on both, so both statements carry weight 2.
      assert Weights.weights(first_statement.id) == %{delegate.id => 2}
      assert Weights.weights(second_statement.id) == %{delegate.id => 2}
    end
  end

  describe "weights/0" do
    test "returns statement-keyed weights for every direct vote" do
      first_statement = statement_fixture()
      second_statement = statement_fixture()

      delegate = author_fixture()
      deleguee = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      vote_fixture(%{
        author_id: delegate.id,
        statement_id: first_statement.id,
        answer: :for,
        direct: true
      })

      other = author_fixture()
      vote_fixture(%{author_id: other.id, statement_id: second_statement.id, answer: :against})

      weights = Weights.weights()

      assert weights[{first_statement.id, delegate.id}] == 2
      assert weights[{second_statement.id, other.id}] == 1
    end
  end

  describe "weight/2 and silent_delegator_count/2" do
    test "weight/2 returns 0 for a silent member and the derived weight otherwise" do
      statement = statement_fixture()
      delegate = author_fixture()
      deleguee = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for})

      assert Weights.weight(statement.id, delegate.id) == 2
      assert Weights.weight(statement.id, deleguee.id) == 0
    end

    test "silent_delegator_count/2 counts only delegators without a direct vote" do
      statement = statement_fixture()
      delegate = author_fixture()
      silent = author_fixture()
      direct = author_fixture()

      delegation_fixture(%{deleguee_id: silent.id, delegate_id: delegate.id})
      delegation_fixture(%{deleguee_id: direct.id, delegate_id: delegate.id})

      vote_fixture(%{author_id: direct.id, statement_id: statement.id, answer: :against})

      assert Weights.silent_delegator_count(statement.id, delegate.id) == 1
    end
  end

  describe "R4: cancelled delegators stop pulling weight" do
    test "after the deleguee delegates out, the pulled weight drops back to 1" do
      statement = statement_fixture()
      deleguee = author_fixture()
      delegator_one = author_fixture()
      delegator_two = author_fixture()
      new_delegate = author_fixture()

      # Two members delegate to `deleguee`, who votes directly: weight 3.
      delegation_fixture(%{deleguee_id: delegator_one.id, delegate_id: deleguee.id})
      delegation_fixture(%{deleguee_id: delegator_two.id, delegate_id: deleguee.id})

      vote_fixture(%{
        author_id: deleguee.id,
        statement_id: statement.id,
        answer: :for,
        direct: true
      })

      assert Weights.weights(statement.id) == %{deleguee.id => 3}

      # `deleguee` delegates outwards, which cancels both incoming rows (R4).
      assert {:ok, _} =
               Pnyx.Delegations.create_delegation(%{
                 deleguee_id: deleguee.id,
                 delegate_id: new_delegate.id
               })

      # The two cancelled delegators no longer pull weight through `deleguee`;
      # their weight is gone and the delegate is back to their own 1.
      assert Weights.weights(statement.id) == %{deleguee.id => 1}
    end
  end

  describe "D1/D2: standing delegation expiry" do
    setup do
      %{statement: statement_fixture()}
    end

    test "a future-dated standing row pulls weight normally", %{statement: statement} do
      delegate = author_fixture()
      deleguee = author_fixture()

      delegation_fixture(%{
        deleguee_id: deleguee.id,
        delegate_id: delegate.id,
        expires_at: DateTime.add(DateTime.utc_now(), 30, :day)
      })

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for, direct: true})

      assert Weights.weights(statement.id) == %{delegate.id => 2}
      assert Weights.silent_delegator_count(statement.id, delegate.id) == 1
    end

    test "an expired standing row yields weight 1 (no pull)", %{statement: statement} do
      delegate = author_fixture()
      deleguee = author_fixture()

      delegation_fixture(%{
        deleguee_id: deleguee.id,
        delegate_id: delegate.id,
        expires_at: DateTime.add(DateTime.utc_now(), -1, :day)
      })

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for, direct: true})

      # The row still exists but silently lapses: the delegate is back to 1.
      assert Repo.get_by(Delegation, deleguee_id: deleguee.id, delegate_id: delegate.id)
      assert Weights.weights(statement.id) == %{delegate.id => 1}
      assert Weights.silent_delegator_count(statement.id, delegate.id) == 0
    end

    test "a NULL legacy row keeps pulling forever", %{statement: statement} do
      delegate = author_fixture()
      deleguee = author_fixture()

      # Seed a legacy-style row: no expiry on record (bypasses the 4-month
      # default, which the context would set).
      Repo.insert!(
        Delegation.changeset(%Delegation{}, %{
          deleguee_id: deleguee.id,
          delegate_id: delegate.id,
          expires_at: nil
        })
      )

      assert Repo.get_by(Delegation, deleguee_id: deleguee.id, delegate_id: delegate.id).expires_at ==
               nil

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for, direct: true})

      assert Weights.weights(statement.id) == %{delegate.id => 2}
    end
  end

  describe "Lane D D2: question-scoped delegation weights" do
    setup do
      %{statement: statement_fixture()}
    end

    test "a scoped row pulls the weight onto the delegate on its statement only",
         %{statement: statement} do
      other_statement = statement_fixture()
      delegate = author_fixture()
      deleguee = author_fixture()

      statement_delegation_fixture(%{
        deleguee_id: deleguee.id,
        delegate_id: delegate.id,
        statement_id: statement.id
      })

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for, direct: true})
      vote_fixture(%{author_id: delegate.id, statement_id: other_statement.id, answer: :for, direct: true})

      assert Weights.weights(statement.id) == %{delegate.id => 2}
      # The scoped row does not leak: on another statement the delegate is 1.
      assert Weights.weights(other_statement.id) == %{delegate.id => 1}
      assert Weights.silent_delegator_count(statement.id, delegate.id) == 1
      assert Weights.silent_delegator_count(other_statement.id, delegate.id) == 0
    end

    test "a standing row still pulls on every statement (unchanged)", %{statement: statement} do
      other_statement = statement_fixture()
      delegate = author_fixture()
      deleguee = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for, direct: true})
      vote_fixture(%{author_id: delegate.id, statement_id: other_statement.id, answer: :for, direct: true})

      assert Weights.weights(statement.id) == %{delegate.id => 2}
      assert Weights.weights(other_statement.id) == %{delegate.id => 2}
    end

    test "standing + scoped rows to the same delegate both count (no double-row conflict)",
         %{statement: statement} do
      other_statement = statement_fixture()
      delegate = author_fixture()
      deleguee = author_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      statement_delegation_fixture(%{
        deleguee_id: deleguee.id,
        delegate_id: delegate.id,
        statement_id: statement.id
      })

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for, direct: true})
      vote_fixture(%{author_id: delegate.id, statement_id: other_statement.id, answer: :for, direct: true})

      # On the question both rows pull (two delegators) -> weight 3.
      assert Weights.weights(statement.id) == %{delegate.id => 3}
      assert Weights.silent_delegator_count(statement.id, delegate.id) == 2
      # On another statement only the standing row pulls -> weight 2.
      assert Weights.weights(other_statement.id) == %{delegate.id => 2}
      assert Weights.silent_delegator_count(other_statement.id, delegate.id) == 1
    end

    test "a scoped delegator who votes directly (incl. abstain) contributes nothing",
         %{statement: statement} do
      delegate = author_fixture()
      deleguee = author_fixture()

      statement_delegation_fixture(%{
        deleguee_id: deleguee.id,
        delegate_id: delegate.id,
        statement_id: statement.id
      })

      vote_fixture(%{
        author_id: deleguee.id,
        statement_id: statement.id,
        answer: :abstain,
        direct: true
      })

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for, direct: true})

      assert Weights.weights(statement.id) == %{delegate.id => 1, deleguee.id => 1}
      assert Weights.silent_delegator_count(statement.id, delegate.id) == 0
    end

    test "a two-level scoped chain counts one level only", %{statement: statement} do
      author_a = author_fixture()
      author_b = author_fixture()
      author_c = author_fixture()

      # Seed directly: a scoped create as a delegate would cancel incoming (R2),
      # so the A -> B -> C graph is unreachable through the public create path.
      Repo.insert!(
        Delegation.statement_changeset(%Delegation{}, %{
          deleguee_id: author_a.id,
          delegate_id: author_b.id,
          statement_id: statement.id
        })
      )

      Repo.insert!(
        Delegation.statement_changeset(%Delegation{}, %{
          deleguee_id: author_b.id,
          delegate_id: author_c.id,
          statement_id: statement.id
        })
      )

      vote_fixture(%{author_id: author_b.id, statement_id: statement.id, answer: :for, direct: true})
      vote_fixture(%{author_id: author_c.id, statement_id: statement.id, answer: :for, direct: true})

      # A's weight reaches B only; C's own direct vote stays 1.
      assert Weights.weights(statement.id) == %{author_b.id => 2, author_c.id => 1}
    end

    test "create_statement_delegation flows through the same weights consumer",
         %{statement: statement} do
      delegate = author_fixture()
      deleguee = author_fixture()

      assert {:ok, _} =
               Pnyx.Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee.id,
                 delegate_id: delegate.id,
                 statement_id: statement.id
               })

      vote_fixture(%{author_id: delegate.id, statement_id: statement.id, answer: :for, direct: true})

      assert Weights.weights(statement.id) == %{delegate.id => 2}
    end
  end
end
