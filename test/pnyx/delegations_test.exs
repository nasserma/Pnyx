defmodule Pnyx.DelegationsTest do
  use Pnyx.DataCase

  describe "delegations" do
    import Pnyx.DelegationsFixtures

    alias Pnyx.Delegations
    alias Pnyx.Delegations.Delegation
    alias Pnyx.AuthorsFixtures

    @invalid_attrs %{delegate_id: nil, deleguee_id: nil}

    test "list_delegations/0 returns all delegations" do
      delegation = delegation_fixture()
      assert Delegations.list_delegations() == [delegation]
    end

    test "get_delegation!/1 returns the delegation with given id" do
      delegation = delegation_fixture()
      assert Delegations.get_delegation!(delegation.id) == delegation
    end

    test "create_delegation/1 with valid data creates a delegation" do
      delegate_id = AuthorsFixtures.author_fixture().id
      deleguee_id = AuthorsFixtures.author_fixture().id

      valid_attrs = %{delegate_id: delegate_id, deleguee_id: deleguee_id}

      assert {:ok, %Delegation{delegate_id: ^delegate_id, deleguee_id: ^deleguee_id}} =
               Delegations.create_delegation(valid_attrs)
    end

    test "create_delegation/1 with invalid data returns error changeset" do
      assert {:error, %Ecto.Changeset{}} = Delegations.create_delegation(@invalid_attrs)
    end

    test "update_delegation/2 with valid data updates the delegation" do
      delegation = delegation_fixture()
      update_attrs = %{}

      assert {:ok, %Delegation{}} = Delegations.update_delegation(delegation, update_attrs)
    end

    test "update_delegation/2 with invalid data returns error changeset" do
      delegation = delegation_fixture()

      assert {:error, %Ecto.Changeset{}} =
               Delegations.update_delegation(delegation, @invalid_attrs)

      assert delegation == Delegations.get_delegation!(delegation.id)
    end

    test "delete_delegation/1 deletes the delegation" do
      delegation = delegation_fixture()
      assert {:ok, %Delegation{}} = Delegations.delete_delegation(delegation)
      assert_raise Ecto.NoResultsError, fn -> Delegations.get_delegation!(delegation.id) end
    end

    test "delete_delegation/1 is idempotent when the delegation is already gone" do
      delegation = delegation_fixture()
      assert {:ok, %Delegation{}} = Delegations.delete_delegation(delegation)

      assert Delegations.delete_delegation(%{
               deleguee_id: delegation.deleguee_id,
               delegate_id: delegation.delegate_id
             }) == {:ok, :not_found}
    end

    test "change_delegation/1 returns a delegation changeset" do
      delegation = delegation_fixture()
      assert %Ecto.Changeset{} = Delegations.change_delegation(delegation)
    end

    test "create_delegation/1 refuses a self-delegation (A -> A)" do
      author_id = AuthorsFixtures.author_fixture().id

      assert {:error, changeset} =
               Delegations.create_delegation(%{deleguee_id: author_id, delegate_id: author_id})

      assert %{delegate_id: ["cannot delegate to yourself"]} = errors_on(changeset)
      refute Repo.get_by(Delegation, deleguee_id: author_id, delegate_id: author_id)
    end

    test "create_delegation/1 refuses a two-cycle (A -> B then B -> A)" do
      author_a = AuthorsFixtures.author_fixture().id
      author_b = AuthorsFixtures.author_fixture().id

      assert {:ok, %Delegation{}} =
               Delegations.create_delegation(%{deleguee_id: author_a, delegate_id: author_b})

      assert {:error, changeset} =
               Delegations.create_delegation(%{deleguee_id: author_b, delegate_id: author_a})

      assert %{delegate_id: ["would create a delegation cycle"]} = errors_on(changeset)
      refute Repo.get_by(Delegation, deleguee_id: author_b, delegate_id: author_a)
    end

    # Single-delegation rule (owner ruling 2026-10-05): re-delegating to the
    # same delegate replaces the row (old active row deleted in the same
    # transaction, then a fresh insert) — an idempotent replace, not a
    # unique-index error. The unique index remains as a race guard for
    # genuinely concurrent inserts.
    test "create_delegation/1 to the same delegate replaces idempotently" do
      deleguee_id = AuthorsFixtures.author_fixture().id
      delegate_id = AuthorsFixtures.author_fixture().id

      attrs = %{deleguee_id: deleguee_id, delegate_id: delegate_id}

      assert {:ok, %Delegation{} = first} = Delegations.create_delegation(attrs)
      assert {:ok, %Delegation{} = second} = Delegations.create_delegation(attrs)

      assert second.inserted_at >= first.inserted_at

      import Ecto.Query

      rows =
        Repo.all(from d in Delegation, where: d.deleguee_id == ^deleguee_id)

      assert length(rows) == 1
    end
  end

  describe "R4: incoming delegations cancel on redelegation" do
    alias Pnyx.AuthorsFixtures
    alias Pnyx.Delegations
    alias Pnyx.Delegations.Delegation
    alias Pnyx.Repo

    test "an outgoing create cancels exactly the deleguee's incoming rows and creates the new one" do
      delegator_one = AuthorsFixtures.author_fixture().id
      delegator_two = AuthorsFixtures.author_fixture().id
      deleguee = AuthorsFixtures.author_fixture().id
      new_delegate = AuthorsFixtures.author_fixture().id

      # Two members delegate to `deleguee` (their rows point at `deleguee`).
      assert {:ok, %Delegation{}} =
               Delegations.create_delegation(%{deleguee_id: delegator_one, delegate_id: deleguee})

      assert {:ok, %Delegation{}} =
               Delegations.create_delegation(%{deleguee_id: delegator_two, delegate_id: deleguee})

      # A third, unrelated delegation must survive untouched.
      survivor = AuthorsFixtures.author_fixture().id

      assert {:ok, %Delegation{}} =
               Delegations.create_delegation(%{deleguee_id: survivor, delegate_id: delegator_one})

      incoming_before =
        Repo.aggregate(from(d in Delegation, where: d.delegate_id == ^deleguee), :count, :id)

      assert incoming_before == 2
      assert Delegations.count_incoming_delegations(deleguee) == 2

      # `deleguee` now tries to delegate outwards to a third member.
      assert {:ok, %Delegation{} = created} =
               Delegations.create_delegation(%{deleguee_id: deleguee, delegate_id: new_delegate})

      # The new outgoing row exists.
      assert created.deleguee_id == deleguee
      assert created.delegate_id == new_delegate

      # Exactly the two incoming rows are gone; the new row exists; the
      # unrelated third delegation survives.
      incoming_after =
        Repo.aggregate(from(d in Delegation, where: d.delegate_id == ^deleguee), :count, :id)

      assert incoming_after == 0
      assert Delegations.count_incoming_delegations(deleguee) == 0

      refute Repo.get_by(Delegation, deleguee_id: delegator_one, delegate_id: deleguee)
      refute Repo.get_by(Delegation, deleguee_id: delegator_two, delegate_id: deleguee)
      assert Repo.get_by(Delegation, deleguee_id: deleguee, delegate_id: new_delegate)

      assert Repo.get_by(Delegation, deleguee_id: survivor, delegate_id: delegator_one)
    end

    test "a deleguee with zero incoming delegations creates normally" do
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      assert Delegations.count_incoming_delegations(deleguee) == 0

      assert {:ok, %Delegation{deleguee_id: ^deleguee, delegate_id: ^delegate}} =
               Delegations.create_delegation(%{deleguee_id: deleguee, delegate_id: delegate})

      # Nothing was cancelled and the delegation landed.
      assert Delegations.count_incoming_delegations(deleguee) == 0
      assert Delegations.delegating?(deleguee, delegate)
    end

    test "a rejected create (cycle) does not cancel the deleguee's incoming delegations" do
      delegator = AuthorsFixtures.author_fixture().id
      deleguee = AuthorsFixtures.author_fixture().id

      # delegator -> deleguee exists, so deleguee -> delegator is a two-cycle.
      assert {:ok, %Delegation{}} =
               Delegations.create_delegation(%{deleguee_id: delegator, delegate_id: deleguee})

      assert {:error, changeset} =
               Delegations.create_delegation(%{deleguee_id: deleguee, delegate_id: delegator})

      assert %{delegate_id: ["would create a delegation cycle"]} = errors_on(changeset)

      # The invalid create must not have dissolved the incoming row.
      assert Delegations.count_incoming_delegations(deleguee) == 1
      assert Repo.get_by(Delegation, deleguee_id: delegator, delegate_id: deleguee)
    end

    test "has_incoming_delegations?/1 reflects the incoming rows" do
      deleguee = AuthorsFixtures.author_fixture().id

      refute Delegations.has_incoming_delegations?(deleguee)

      assert {:ok, %Delegation{}} =
               Delegations.create_delegation(%{
                 deleguee_id: AuthorsFixtures.author_fixture().id,
                 delegate_id: deleguee
               })

      assert Delegations.has_incoming_delegations?(deleguee)
    end
  end

  describe "D1/D2: standing delegation expiry" do
    alias Pnyx.AuthorsFixtures
    alias Pnyx.Delegations
    alias Pnyx.Delegations.Delegation
    alias Pnyx.StatementsFixtures
    alias Pnyx.VotesFixtures
    alias Pnyx.Votes.Vote

    test "a fresh context-created row carries the 4-month default" do
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, %Delegation{} = delegation} =
               Delegations.create_delegation(%{deleguee_id: deleguee, delegate_id: delegate})

      assert %DateTime{} = delegation.expires_at

      # Within a minute of "now + 4 calendar months" (clamped-day arithmetic).
      expected = Delegations.add_months(DateTime.utc_now(), 4)
      assert abs(DateTime.diff(delegation.expires_at, expected, :second)) < 60
    end

    test "an explicit expires_at overrides the default (including nil)" do
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id
      explicit = DateTime.truncate(DateTime.add(DateTime.utc_now(), 3, :day), :second)

      assert {:ok, %Delegation{} = delegation} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 expires_at: explicit
               })

      assert delegation.expires_at == explicit

      # nil is honoured too — the legacy-escape-hatch path (used to seed a row
      # with no expiry on record).
      other_deleguee = AuthorsFixtures.author_fixture().id

      assert {:ok, %Delegation{expires_at: nil}} =
               Delegations.create_delegation(%{
                 deleguee_id: other_deleguee,
                 delegate_id: delegate,
                 expires_at: nil
               })
    end

    test "renew_delegation/2 extends the window by 4 months and is idempotent" do
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      # Start from an already-expired row.
      assert {:ok, _} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 expires_at: DateTime.add(DateTime.utc_now(), -10, :day)
               })

      assert {:ok, %Delegation{} = renewed} =
               Delegations.renew_delegation(%{deleguee_id: deleguee, delegate_id: delegate})

      expected = Delegations.add_months(DateTime.utc_now(), 4)
      assert abs(DateTime.diff(renewed.expires_at, expected, :second)) < 60
      assert DateTime.compare(renewed.expires_at, DateTime.utc_now()) == :gt

      # Idempotent: renewing again re-stamps the same row rather than erroring
      # or creating a second one.
      assert {:ok, %Delegation{} = renewed_again} =
               Delegations.renew_delegation(%{deleguee_id: deleguee, delegate_id: delegate})

      assert renewed_again.id == renewed.id

      assert Delegations.delegate_ids_by_deleguee_id(deleguee) == [delegate]
    end

    test "renew_delegation/2 reports {:ok, :not_found} for a missing row" do
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      assert Delegations.renew_delegation(%{deleguee_id: deleguee, delegate_id: delegate}) ==
               {:ok, :not_found}
    end

    # E-6 follow-up (2026-11-08): reviving a lapsed row re-activates it, but
    # the synthesis pass that writes the member's mirror votes only ran on
    # create — so a renewed delegation left the delegate's statements showing
    # a stale (or absent) mirror vote until some unrelated write refreshed it.
    # The renewal now performs the same DelegationVotes update as the
    # create-replace path.
    test "renewing a lapsed row refreshes the delegate's mirror vote" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture()
      delegate = AuthorsFixtures.author_fixture()

      VotesFixtures.vote_fixture(%{
        author_id: delegate.id,
        statement_id: statement.id,
        answer: :against,
        direct: true
      })

      # A lapsed row pulls nothing, so the member holds no mirror vote.
      assert {:ok, %Delegation{}} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee.id,
                 delegate_id: delegate.id,
                 expires_at: DateTime.add(DateTime.utc_now(), -5, :day)
               })

      refute Repo.get_by(Vote, author_id: deleguee.id, statement_id: statement.id)

      assert {:ok, %Delegation{}} =
               Delegations.renew_delegation(%{
                 deleguee_id: deleguee.id,
                 delegate_id: delegate.id
               })

      # The revive refreshes synthesis in the same call: the member's mirror
      # vote follows the delegate's answer, as a non-direct vote.
      mirror = Repo.get_by(Vote, author_id: deleguee.id, statement_id: statement.id)
      assert mirror, "renewal must write the member's delegated mirror vote"
      assert mirror.answer == :against
      refute mirror.direct
    end

    # E-6 (2026-11-08 adversarial review of c8ec8f2d): the profile renders a
    # Renew control for every expiry-bearing row, LAPSED rows included, and
    # pressing it on a lapsed row used to re-stamp it and leave TWO active
    # standing delegations (the unique index is per pair, so it does not bar
    # that). Renewal of a lapsed row must refuse while another active
    # standing row exists; the ruled one-active flow is a create-replace
    # from the delegate's page. R-3 (2026-11-15): a fresh create now
    # supersedes the whole standing trail, so the context can no longer
    # MINT this lapsed+active pair — it survives only as legacy (pre-R-3)
    # data, which is why the lapsed row is seeded directly here.
    test "renew_delegation/2 refuses a lapsed row when another active standing row exists" do
      deleguee = AuthorsFixtures.author_fixture().id
      old_delegate = AuthorsFixtures.author_fixture().id
      new_delegate = AuthorsFixtures.author_fixture().id

      # The member's current standing delegation (context create).
      assert {:ok, active_row} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: new_delegate
               })

      # A lapsed row to an older delegate — the legacy pair shape, seeded
      # directly (the renewal trail a pre-R-3 create left behind).
      lapsed_at =
        DateTime.add(DateTime.utc_now(), -5, :day) |> DateTime.truncate(:second)

      {:ok, lapsed_row} =
        Repo.insert(
          Delegation.changeset(%Delegation{}, %{
            deleguee_id: deleguee,
            delegate_id: old_delegate,
            expires_at: lapsed_at
          })
        )

      assert Delegations.delegate_ids_by_deleguee_id(deleguee) == [new_delegate]

      # Renew on the lapsed row is refused...
      assert Delegations.renew_delegation(%{deleguee_id: deleguee, delegate_id: old_delegate}) ==
               {:error, :another_active_delegation}

      # ...nothing was re-stamped, and there is still exactly ONE active
      # standing row — the member's current delegate.
      assert Delegations.get_delegation!(lapsed_row.id).expires_at == lapsed_at
      assert Delegations.get_delegation!(active_row.id).expires_at == active_row.expires_at
      assert Delegations.delegate_ids_by_deleguee_id(deleguee) == [new_delegate]

      standing = Delegations.list_standing_delegations_with_expiry(deleguee)

      assert standing |> Enum.filter(& &1.active) |> Enum.map(& &1.delegate_id) == [new_delegate]
      assert length(standing) == 2

      # The active row can still be renewed (idempotent re-stamp) while the
      # older lapsed row exists — the guard only bars reviving the lapsed one.
      assert {:ok, %Delegation{id: renewed_id}} =
               Delegations.renew_delegation(%{deleguee_id: deleguee, delegate_id: new_delegate})

      assert renewed_id == active_row.id
      assert Delegations.get_delegation!(lapsed_row.id).expires_at == lapsed_at
      assert Delegations.delegate_ids_by_deleguee_id(deleguee) == [new_delegate]
    end

    # A standing and a question-scoped row to the SAME delegate can coexist
    # (the unique index is per statement scope). Renewal is a standing-only
    # write, so it must target the standing row rather than raising
    # Ecto.MultipleResultsError on the pair.
    test "renew_delegation/2 targets the standing row when a scoped row to the same delegate exists" do
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id
      statement = Pnyx.StatementsFixtures.statement_fixture()

      assert {:ok, standing_row} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 expires_at: DateTime.add(DateTime.utc_now(), -5, :day)
               })

      assert {:ok, scoped_row} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 statement_id: statement.id
               })

      assert {:ok, %Delegation{} = renewed} =
               Delegations.renew_delegation(%{deleguee_id: deleguee, delegate_id: delegate})

      assert renewed.id == standing_row.id
      assert renewed.statement_id == nil
      assert DateTime.compare(renewed.expires_at, DateTime.utc_now()) == :gt

      # The scoped row is untouched (it carries no expiry).
      assert Delegations.get_delegation!(scoped_row.id).expires_at == nil
    end

    # Single-delegation rule (owner ruling 2026-10-05): a member holds one
    # standing delegation. R-3 (2026-11-15): a fresh create supersedes the
    # whole trail, so an active+lapsed pair is legacy data — the lapsed row
    # is seeded directly, the shape only pre-R-3 rows can hold.
    test "list_delegations_with_expiry/1 reports expiry and active state" do
      deleguee = AuthorsFixtures.author_fixture().id
      active_delegate = AuthorsFixtures.author_fixture().id
      lapsed_delegate = AuthorsFixtures.author_fixture().id

      # The member's current (active) delegation.
      assert {:ok, _} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: active_delegate,
                 expires_at: DateTime.add(DateTime.utc_now(), 5, :day)
               })

      # A lapsed row to an older delegate — legacy shape, seeded directly.
      Repo.insert!(
        Delegation.changeset(%Delegation{}, %{
          deleguee_id: deleguee,
          delegate_id: lapsed_delegate,
          expires_at:
            DateTime.add(DateTime.utc_now(), -5, :day) |> DateTime.truncate(:second)
        })
      )

      rows = Delegations.list_delegations_with_expiry(deleguee)
      by_delegate = Map.new(rows, &{&1.delegate_id, &1})

      assert by_delegate[active_delegate].active == true
      assert by_delegate[lapsed_delegate].active == false
    end

    # 2026-11-08 review fix: the profile's standing list must include LAPSED
    # rows (marked `active: false`) so the member sees their renewal trail and
    # the profile Renew control is reachable — matching weights.ex's "a lapsed
    # row silently stops pulling; the row itself is left in place so the
    # member can renew it" and the member-guide promise. R-3 (2026-11-15): a
    # fresh create now supersedes the whole trail, so the lapsed row is seeded
    # directly (the legacy shape) instead of minted via the context.
    test "list_standing_delegations_with_expiry/1 lists lapsed rows with active: false" do
      deleguee = AuthorsFixtures.author_fixture().id
      active_delegate = AuthorsFixtures.author_fixture().id
      lapsed_delegate = AuthorsFixtures.author_fixture().id

      # The member's current (active) delegation.
      assert {:ok, active_row} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: active_delegate,
                 expires_at: DateTime.add(DateTime.utc_now(), 5, :day)
               })

      # A lapsed row to an older delegate — legacy shape, seeded directly.
      lapsed_at = DateTime.add(DateTime.utc_now(), -5, :day) |> DateTime.truncate(:second)

      {:ok, lapsed_row} =
        Repo.insert(
          Delegation.changeset(%Delegation{}, %{
            deleguee_id: deleguee,
            delegate_id: lapsed_delegate,
            expires_at: lapsed_at
          })
        )

      rows = Delegations.list_standing_delegations_with_expiry(deleguee)
      by_delegate = Map.new(rows, &{&1.delegate_id, &1})

      assert by_delegate[active_delegate].active == true
      assert by_delegate[active_delegate].expires_at == active_row.expires_at

      # The lapsed row is LISTED (renewal trail) but marked inactive.
      assert by_delegate[lapsed_delegate].active == false
      assert by_delegate[lapsed_delegate].expires_at == lapsed_row.expires_at

      assert DateTime.compare(by_delegate[lapsed_delegate].expires_at, DateTime.utc_now()) ==
               :lt

      # The lapsed row still does not route votes (the active predicate in
      # delegate_ids_by_deleguee_id drops it).
      assert Delegations.delegate_ids_by_deleguee_id(deleguee) == [active_delegate]
    end

    test "an expired row drops out of the active delegate ids" do
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, _} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 expires_at: DateTime.add(DateTime.utc_now(), -1, :day)
               })

      # The row exists, but the vote path no longer routes through it.
      assert Delegations.delegate_ids_by_deleguee_id(deleguee) == []

      assert {:ok, _} =
               Delegations.renew_delegation(%{deleguee_id: deleguee, delegate_id: delegate})

      assert Delegations.delegate_ids_by_deleguee_id(deleguee) == [delegate]
    end

    # R-3 (2026-11-15 review fix): a fresh standing create supersedes the
    # member's WHOLE previous standing trail — lapsed rows included. The
    # documented remedy for the lapsed-Renew refusal ("re-delegate from
    # their page") used to fail for the same delegate: the lapsed row
    # survived the replace and its NULLS NOT DISTINCT unique tuple rejected
    # the insert with a generic changeset error.
    test "create_delegation/1 supersedes a surviving lapsed row (the Renew-refusal remedy works)" do
      deleguee = AuthorsFixtures.author_fixture().id
      old_delegate = AuthorsFixtures.author_fixture().id
      new_delegate = AuthorsFixtures.author_fixture().id

      # Delegate to A, then let A's row lapse in place (renewal trail).
      assert {:ok, lapsed_row} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: old_delegate,
                 expires_at: DateTime.add(DateTime.utc_now(), 5, :day)
               })

      lapsed_at = DateTime.add(DateTime.utc_now(), -5, :day) |> DateTime.truncate(:second)
      {:ok, _} = Repo.update(Ecto.Changeset.change(lapsed_row, expires_at: lapsed_at))

      # Delegate to B: the create supersedes the whole trail, lapsed A included.
      assert {:ok, _} =
               Delegations.create_delegation(%{deleguee_id: deleguee, delegate_id: new_delegate})

      assert Delegations.list_standing_delegations_with_expiry(deleguee)
             |> Enum.map(& &1.delegate_id) == [new_delegate]

      # The advised remedy: re-delegate to A from A's page. Must succeed
      # (used to trip the surviving lapsed row's unique tuple) and leave
      # exactly ONE active standing row.
      assert {:ok, %Delegation{} = revived} =
               Delegations.create_delegation(%{deleguee_id: deleguee, delegate_id: old_delegate})

      assert DateTime.compare(revived.expires_at, DateTime.utc_now()) == :gt
      assert Delegations.delegate_ids_by_deleguee_id(deleguee) == [old_delegate]

      assert Delegations.list_standing_delegations_with_expiry(deleguee)
             |> Enum.filter(& &1.active)
             |> Enum.map(& &1.delegate_id) == [old_delegate]

      # The superseded trail is gone: one standing row in total.
      import Ecto.Query

      assert Repo.aggregate(from(d in Delegation, where: d.deleguee_id == ^deleguee), :count, :id) ==
               1
    end

    # R-3, direct form: re-delegating over one's own lapsed row (no
    # intervening re-delegation) is the same supersede — the create must not
    # collide with the lapsed row's unique tuple.
    test "create_delegation/1 re-delegates over its own lapsed row" do
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, lapsed_row} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 expires_at: DateTime.add(DateTime.utc_now(), 5, :day)
               })

      lapsed_at = DateTime.add(DateTime.utc_now(), -5, :day) |> DateTime.truncate(:second)
      {:ok, _} = Repo.update(Ecto.Changeset.change(lapsed_row, expires_at: lapsed_at))

      assert {:ok, %Delegation{} = revived} =
               Delegations.create_delegation(%{deleguee_id: deleguee, delegate_id: delegate})

      assert revived.id != lapsed_row.id
      assert DateTime.compare(revived.expires_at, DateTime.utc_now()) == :gt

      import Ecto.Query

      assert Repo.aggregate(from(d in Delegation, where: d.deleguee_id == ^deleguee), :count, :id) ==
               1

      assert Delegations.delegate_ids_by_deleguee_id(deleguee) == [delegate]
    end

    # R-17 (2026-11-15 review fix): the reads that mean "currently
    # delegating" are scoped standing + active. A lapsed row must not read
    # as delegating (it routes no votes), and a question-scoped row must
    # never light the standing affordance.
    test "delegating?/2 is false for a lapsed standing row and ignores scoped rows" do
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id
      statement = StatementsFixtures.statement_fixture()

      assert {:ok, _lapsed} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 expires_at: DateTime.add(DateTime.utc_now(), -5, :day)
               })

      refute Delegations.delegating?(deleguee, delegate)

      # Renewal reactivates the row; delegating? is true again.
      assert {:ok, _} =
               Delegations.renew_delegation(%{deleguee_id: deleguee, delegate_id: delegate})

      assert Delegations.delegating?(deleguee, delegate)

      # A scoped-only row never counts as standing delegating.
      other = AuthorsFixtures.author_fixture().id

      assert {:ok, _} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: other,
                 statement_id: statement.id
               })

      refute Delegations.delegating?(deleguee, other)
    end

    # R-17: a legacy standing+scoped pair to the same delegate must not
    # crash any read. delegating? is an exists? read, get_delegation an
    # ordered one-row read, and the cycle guard an exists? — all three
    # resolve instead of raising Ecto.MultipleResultsError.
    test "a legacy standing+scoped pair does not crash the coherence reads" do
      statement = StatementsFixtures.statement_fixture()
      user = Pnyx.AccountsFixtures.user_fixture()
      deleguee = user.author_id
      delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, standing} =
               Delegations.create_delegation(%{deleguee_id: deleguee, delegate_id: delegate})

      assert {:ok, _} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 statement_id: statement.id
               })

      assert Delegations.delegating?(deleguee, delegate)
      assert Delegations.get_delegation(user, delegate).id == standing.id

      # The pair in the REVERSE direction: the cycle guard must refuse a
      # create over it without crashing on the two matching rows.
      assert {:error, changeset} =
               Delegations.create_delegation(%{deleguee_id: delegate, delegate_id: deleguee})

      assert %{delegate_id: ["would create a delegation cycle"]} = errors_on(changeset)
    end

    # R-17: delete_delegation/1 is the member's Remove. It has NO active
    # predicate (the profile's renewal trail lists LAPSED rows and each
    # carries a Remove control) and resolves a legacy standing+scoped pair
    # deterministically — the STANDING row wins, matching every caller
    # (profile, opinion page, vote component are standing affordances).
    test "delete_delegation/1 removes a lapsed standing row and prefers the standing row under a legacy pair" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture().id
      lapsed_delegate = AuthorsFixtures.author_fixture().id
      pair_delegate = AuthorsFixtures.author_fixture().id

      # A lapsed standing row stays removable (renewal-trail Remove).
      lapsed_at = DateTime.add(DateTime.utc_now(), -5, :day) |> DateTime.truncate(:second)

      {:ok, lapsed} =
        Repo.insert(
          Delegation.changeset(%Delegation{}, %{
            deleguee_id: deleguee,
            delegate_id: lapsed_delegate,
            expires_at: lapsed_at
          })
        )

      assert {:ok, deleted} =
               Delegations.delete_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: lapsed_delegate
               })

      assert deleted.id == lapsed.id
      assert Repo.aggregate(
               from(d in Delegation, where: d.deleguee_id == ^deleguee and d.delegate_id == ^lapsed_delegate),
               :count,
               :id
             ) == 0

      # A standing + scoped pair to the same delegate: the Remove deletes the
      # standing row and leaves the scoped row alone.
      assert {:ok, standing} =
               Delegations.create_delegation(%{deleguee_id: deleguee, delegate_id: pair_delegate})

      assert {:ok, scoped} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: pair_delegate,
                 statement_id: statement.id
               })

      assert {:ok, deleted} =
               Delegations.delete_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: pair_delegate
               })

      assert deleted.id == standing.id
      assert Repo.get_by(Delegation, deleguee_id: deleguee, delegate_id: pair_delegate).id ==
               scoped.id
    end
  end

  describe "Lane D D1: statement-scoped delegation" do
    alias Pnyx.AccountsFixtures
    alias Pnyx.AuthorsFixtures
    alias Pnyx.Delegations
    alias Pnyx.Delegations.Delegation
    alias Pnyx.StatementsFixtures

    test "create_statement_delegation/1 writes a scoped row, not a standing row" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, %Delegation{statement_id: statement_id}} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 statement_id: statement.id
               })

      assert statement_id == statement.id

      assert Repo.get_by(Delegation,
               deleguee_id: deleguee,
               delegate_id: delegate,
               statement_id: statement.id
             )

      refute Repo.exists?(
               from d in Delegation,
                 where:
                   d.deleguee_id == ^deleguee and d.delegate_id == ^delegate and
                     is_nil(d.statement_id)
             )
    end

    test "create_statement_delegation/3 takes a user and scopes to the user's author" do
      user = AccountsFixtures.user_fixture()
      delegate = AuthorsFixtures.author_fixture()
      statement = StatementsFixtures.statement_fixture()

      assert {:ok, %Delegation{deleguee_id: deleguee_id, statement_id: statement_id}} =
               Delegations.create_statement_delegation(user, delegate.id, statement.id)

      assert deleguee_id == user.author_id
      assert statement_id == statement.id
    end

    test "re-delegating the same question is an idempotent replace (one row)" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture().id
      first = AuthorsFixtures.author_fixture().id
      second = AuthorsFixtures.author_fixture().id

      assert {:ok, _} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: first,
                 statement_id: statement.id
               })

      assert {:ok, _} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: second,
                 statement_id: statement.id
               })

      import Ecto.Query

      rows =
        Repo.all(
          from d in Delegation,
            where: d.deleguee_id == ^deleguee and d.statement_id == ^statement.id,
            select: d.delegate_id
        )

      assert rows == [second]
    end

    test "a standing row and a scoped row to the same delegate coexist (NULLS NOT DISTINCT)" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, _} =
               Delegations.create_delegation(%{deleguee_id: deleguee, delegate_id: delegate})

      assert {:ok, _} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 statement_id: statement.id
               })

      import Ecto.Query

      assert Repo.aggregate(
               from(d in Delegation,
                 where: d.deleguee_id == ^deleguee and d.delegate_id == ^delegate
               ),
               :count,
               :id
             ) == 2

      assert Repo.get_by(Delegation,
               deleguee_id: deleguee,
               delegate_id: delegate,
               statement_id: statement.id
             )

      assert Repo.exists?(
               from d in Delegation,
                 where:
                   d.deleguee_id == ^deleguee and d.delegate_id == ^delegate and
                     is_nil(d.statement_id)
             )
    end

    test "a duplicate scoped insert is rejected by the unique index (race guard)" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, _} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 statement_id: statement.id
               })

      duplicate =
        Delegation.statement_changeset(%Delegation{}, %{
          deleguee_id: deleguee,
          delegate_id: delegate,
          statement_id: statement.id
        })

      assert {:error, %Ecto.Changeset{valid?: false}} = Repo.insert(duplicate)
    end

    # NULLS NOT DISTINCT: two standing rows (statement_id NULL) to the same
    # delegate are a duplicate. Under Postgres' default NULLS DISTINCT the
    # second insert would succeed and the race guard would be lost for
    # standing rows.
    test "a duplicate standing insert (NULL statement_id) is rejected" do
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      Repo.insert!(
        Delegation.changeset(%Delegation{}, %{deleguee_id: deleguee, delegate_id: delegate})
      )

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Repo.insert(
                 Delegation.changeset(%Delegation{}, %{
                   deleguee_id: deleguee,
                   delegate_id: delegate
                 })
               )

      import Ecto.Query

      assert Repo.aggregate(
               from(d in Delegation,
                 where: d.deleguee_id == ^deleguee and d.delegate_id == ^delegate
               ),
               :count,
               :id
             ) == 1
    end

    test "delete_statement_delegation/1 removes only the scoped row" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture().id
      scoped_delegate = AuthorsFixtures.author_fixture().id
      standing_delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, _} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: scoped_delegate,
                 statement_id: statement.id
               })

      assert {:ok, _} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: standing_delegate
               })

      assert {:ok, %Delegation{}} =
               Delegations.delete_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: scoped_delegate,
                 statement_id: statement.id
               })

      refute Repo.get_by(Delegation,
               deleguee_id: deleguee,
               delegate_id: scoped_delegate,
               statement_id: statement.id
             )

      assert Repo.exists?(
               from d in Delegation,
                 where:
                   d.deleguee_id == ^deleguee and d.delegate_id == ^standing_delegate and
                     is_nil(d.statement_id)
             )
    end

    test "delete_statement_delegation is idempotent when the row is gone" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      assert Delegations.delete_statement_delegation(%{
               deleguee_id: deleguee,
               delegate_id: delegate,
               statement_id: statement.id
             }) == {:ok, :not_found}
    end

    test "create_statement_delegation refuses a self-delegation (A -> A)" do
      statement = StatementsFixtures.statement_fixture()
      author_id = AuthorsFixtures.author_fixture().id

      assert {:error, changeset} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: author_id,
                 delegate_id: author_id,
                 statement_id: statement.id
               })

      assert %{delegate_id: ["cannot delegate to yourself"]} = errors_on(changeset)

      refute Repo.get_by(Delegation,
               deleguee_id: author_id,
               delegate_id: author_id,
               statement_id: statement.id
             )
    end

    test "create_statement_delegation refuses a two-cycle" do
      statement = StatementsFixtures.statement_fixture()
      author_a = AuthorsFixtures.author_fixture().id
      author_b = AuthorsFixtures.author_fixture().id

      assert {:ok, %Delegation{}} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: author_a,
                 delegate_id: author_b,
                 statement_id: statement.id
               })

      assert {:error, changeset} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: author_b,
                 delegate_id: author_a,
                 statement_id: statement.id
               })

      assert %{delegate_id: ["would create a delegation cycle"]} = errors_on(changeset)

      refute Repo.get_by(Delegation,
               deleguee_id: author_b,
               delegate_id: author_a,
               statement_id: statement.id
             )
    end

    test "an operator account cannot create a scoped delegation" do
      operator = AccountsFixtures.user_fixture()
      {:ok, _} = Pnyx.Accounts.update_role(operator, "admin")
      operator = Repo.reload!(operator)

      delegate = AuthorsFixtures.author_fixture()
      statement = StatementsFixtures.statement_fixture()

      assert {:error, changeset} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: operator.author_id,
                 delegate_id: delegate.id,
                 statement_id: statement.id
               })

      assert "operator accounts cannot delegate" in errors_on(changeset).deleguee_id
    end

    test "R2: a scoped create cancels the deleguee's incoming delegations" do
      statement = StatementsFixtures.statement_fixture()
      delegator_one = AuthorsFixtures.author_fixture().id
      delegator_two = AuthorsFixtures.author_fixture().id
      deleguee = AuthorsFixtures.author_fixture().id
      new_delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, %Delegation{}} =
               Delegations.create_delegation(%{deleguee_id: delegator_one, delegate_id: deleguee})

      assert {:ok, %Delegation{}} =
               Delegations.create_delegation(%{deleguee_id: delegator_two, delegate_id: deleguee})

      assert Delegations.count_incoming_delegations(deleguee) == 2

      assert {:ok, %Delegation{}} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: new_delegate,
                 statement_id: statement.id
               })

      assert Delegations.count_incoming_delegations(deleguee) == 0
      refute Repo.get_by(Delegation, deleguee_id: delegator_one, delegate_id: deleguee)
      refute Repo.get_by(Delegation, deleguee_id: delegator_two, delegate_id: deleguee)

      assert Repo.get_by(Delegation,
               deleguee_id: deleguee,
               delegate_id: new_delegate,
               statement_id: statement.id
             )
    end

    test "a standing re-delegation does not clobber the member's scoped row" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture().id
      scoped_delegate = AuthorsFixtures.author_fixture().id
      global_delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, _} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: scoped_delegate,
                 statement_id: statement.id
               })

      assert {:ok, _} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: global_delegate
               })

      assert Repo.get_by(Delegation,
               deleguee_id: deleguee,
               delegate_id: scoped_delegate,
               statement_id: statement.id
             )

      assert Repo.exists?(
               from d in Delegation,
                 where:
                   d.deleguee_id == ^deleguee and d.delegate_id == ^global_delegate and
                     is_nil(d.statement_id)
             )
    end
  end

  describe "Lane D D3: statement-scoped presentation reads" do
    alias Pnyx.AuthorsFixtures
    alias Pnyx.Delegations
    alias Pnyx.Delegations.Delegation
    alias Pnyx.StatementsFixtures

    test "get_statement_delegation/2 returns the member's scoped row, nil otherwise" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id
      other_statement = StatementsFixtures.statement_fixture().id

      assert Delegations.get_statement_delegation(deleguee, statement.id) == nil

      assert {:ok, %{delegate_id: ^delegate}} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 statement_id: statement.id
               })

      assert %{delegate_id: ^delegate, statement_id: statement_id} =
               Delegations.get_statement_delegation(deleguee, statement.id)

      assert statement_id == statement.id

      # The scoped row is not visible on another question.
      assert Delegations.get_statement_delegation(deleguee, other_statement) == nil
    end

    test "standing_delegate_ids_by_deleguee_id/1 excludes scoped rows (standing-only)" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture().id
      standing_delegate = AuthorsFixtures.author_fixture().id
      scoped_delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, _} =
               Delegations.create_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: standing_delegate
               })

      assert {:ok, _} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: scoped_delegate,
                 statement_id: statement.id
               })

      # Standing-only read sees just the standing row; the all-rows read sees
      # both (the scoped row is not mistaken for a standing one).
      assert Delegations.standing_delegate_ids_by_deleguee_id(deleguee) == [standing_delegate]
      # 2026-11-08 review fix: delegate_ids_by_deleguee_id/1 is standing-only
      # too — it feeds delegated-vote synthesis, so a scoped row must never
      # ride it (it would synthesize mirror votes across every question).
      assert Delegations.delegate_ids_by_deleguee_id(deleguee) == [standing_delegate]
    end

    test "the UI-facing create is idempotent under a replayed duplicate (one scoped row)" do
      statement = StatementsFixtures.statement_fixture()
      deleguee = AuthorsFixtures.author_fixture().id
      delegate = AuthorsFixtures.author_fixture().id

      assert {:ok, _} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 statement_id: statement.id
               })

      # A second create for the same (deleguee, delegate, statement) — the
      # shape a replayed/raced UI event produces — replaces rather than
      # duplicates, so the NULLS NOT DISTINCT unique index never sees a
      # duplicate pair from the public path.
      assert {:ok, _} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: deleguee,
                 delegate_id: delegate,
                 statement_id: statement.id
               })

      assert Repo.aggregate(
               from(d in Delegation,
                 where: d.deleguee_id == ^deleguee and d.statement_id == ^statement.id
               ),
               :count,
               :id
             ) == 1
    end
  end
end
