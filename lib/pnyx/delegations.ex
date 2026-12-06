defmodule Pnyx.Delegations do
  @moduledoc """
  The Delegations context: standing (global) and question-scoped delegation
  between member authors, plus the weight and vote consequences of each write.

  ## Live invariants

    * **Standing-only synthesis.** `delegate_ids_by_deleguee_id/1` (and its
      alias `standing_delegate_ids_by_deleguee_id/1`) reads only rows with
      `statement_id IS NULL`. That read feeds delegated-vote synthesis, so a
      question-scoped row must never appear there — a scoped row that could
      synthesize mirror votes on every question would leak its delegate's
      positions across the whole site. Scoped rows still pull weight on their
      own statement (`Delegations.Weights` reads the delegation table
      directly).
    * **One active standing row per member.** `create_delegation/1` supersedes
      ALL of the member's previous standing rows — active AND lapsed —
      (delete plus per-pair weight refresh) inside the same transaction that
      inserts the new row, so a member holds at most one standing delegation
      and a re-delegation never collides with a surviving lapsed row's
      unique `(delegate_id, deleguee_id, NULL)` tuple. Question-scoped rows
      are separate and capped at one active row per (member, statement).
    * **Lapsed rows are kept until superseded.** `expires_at` (4 months by
      default; NULL means legacy/no expiry and stays active) lapses a row
      silently: it stops pulling weight and stops routing synthesized
      votes, but the row itself stays as the member's renewal trail and is
      listed by `list_standing_delegations_with_expiry/1` with `active:
      false`. The trail lasts until the member's next standing create,
      which supersedes it (R-3, 2026-11-15: the Renew-refusal remedy
      "re-delegate from the delegate's page" must actually work — the
      create used to replace only ACTIVE rows and re-delegating to a
      delegate with a surviving lapsed row tripped the unique index).
    * **Renewal never mints a second active row.** `renew_delegation/2`
      re-stamps the standing row's 4-month window. Renewing a LAPSED row is
      refused with `{:error, :another_active_delegation}` when another active
      standing row exists (a pair that can now only be legacy data, since a
      fresh create supersedes the whole trail): under the one-active model
      the member re-delegates from the delegate's page (a create-replace),
      which is the ruled flow. Renewing an already-active row is idempotent
      and always allowed.
    * **Standing writes are serialized by advisory lock (R-4 2026-11-15,
      G3 2026-11-15).** `create_delegation/1` takes a transactional
      advisory lock (`pg_advisory_xact_lock`) on BOTH author ids — the
      deleguee and the delegate — in ASCENDING id order, and
      `renew_delegation/2` locks the deleguee, BEFORE reading or deleting
      competing rows. The create's both-ascending lock pair gives every
      pair of opposing creates (A -> B racing B -> A) one total lock
      order, so they serialize instead of deadlocking — and the one-level
      cycle check runs INSIDE that locked transaction (G3), so the two
      opposing creates cannot both pass a pre-transaction check and mint
      a two-cycle; the second one now sees the first's committed row.
      The one-active-standing guard is a serialized decision rather than
      a racy check-then-act: two concurrent creates/renews cannot both
      pass and mint two active standing rows (the unique index is per
      pair only, so it does not bar that by itself).
    * **Flag refusal at the context (universal, 2026-11-15 R-14 fix).**
      With `:delegation_enabled` off, EVERY delegation write refuses with
      `{:error, :delegation_disabled}` from the context itself:
      `create_delegation/1`, `create_statement_delegation/1`,
      `renew_delegation/2`, `update_delegation/2` (which could otherwise
      re-stamp `expires_at` while disabled) and the delete paths
      (`delete_delegation/1`, `delete_statement_delegation/1`). Handlers
      keep their own check so the UI hides the affordance, but no caller
      can mint, revive, re-stamp, or remove a delegation row while the
      feature is disabled. Reads are unaffected by the flag.

  ## Other guards

  R4 delegate-asceticism (a member with incoming delegations dissolves them
  when they delegate out), the one-level two-cycle guard, operator
  non-delegation, and self-delegation are enforced on the create paths; see
  the comments on the individual functions.
  """

  import Ecto.Query, warn: false
  alias Pnyx.Repo

  alias Pnyx.Delegations.Delegation
  alias Pnyx.DelegationVotes
  alias Pnyx.Accounts.User

  @doc """
  Returns the list of delegations.

  ## Examples

      iex> list_delegations()
      [%Delegation{}, ...]

  """
  def list_delegations do
    Repo.all(Delegation)
  end

  def list_delegation_ids(deleguee_id: deleguee_id) do
    Repo.all(from d in Delegation, where: d.deleguee_id == ^deleguee_id, select: d.delegate_id)
  end

  # D1/D2 (2026-10-02): "the members I currently vote through" — lapsed rows
  # drop out, so the delegated-vote loader and the weight refresh stop routing
  # through an expired delegate. NULL keeps a row active (legacy rows).
  # 2026-11-08 review fix: STANDING-ONLY. This read feeds delegated-vote
  # synthesis (DelegationVotes), so a question-scoped row must never appear
  # here — a scoped row that could synthesize mirror votes on every question
  # would leak its delegate's positions across the whole site. Scoped rows
  # still pull WEIGHT on their own statement (Delegations.Weights reads the
  # delegation table directly). The scoped presentation read below
  # (standing_delegate_ids_by_deleguee_id/1) shares this shape.
  def delegate_ids_by_deleguee_id(deleguee_id) do
    now = DateTime.utc_now()

    Repo.all(
      from d in Delegation,
        where: d.deleguee_id == ^deleguee_id,
        where: is_nil(d.statement_id),
        where: is_nil(d.expires_at) or d.expires_at > ^now,
        select: d.delegate_id
    )
  end

  def deleguee_ids_by_delegate_id(delegate_id) do
    Repo.all(from d in Delegation, where: d.delegate_id == ^delegate_id, select: d.deleguee_id)
  end

  @doc """
  Gets a single delegation.

  Raises `Ecto.NoResultsError` if the Delegation does not exist.

  ## Examples

      iex> get_delegation!(123)
      %Delegation{}

      iex> get_delegation!(456)
      ** (Ecto.NoResultsError)

  """
  def get_delegation!(id), do: Repo.get!(Delegation, id)

  # D1 (ruled 2026-10-02): a standing delegation lasts 4 months at creation.
  # There is no "indefinite" option for new rows; renewal re-sets the window.
  @standing_delegation_months 4

  @doc """
  Creates a delegation.

  ## Examples

      iex> create_delegation(%{field: value})
      {:ok, %Delegation{}}

      iex> create_delegation(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_delegation(attrs \\ %{}) do
    # 2026-11-08 review fix (handler-AND-data-layer rule): the context write
    # itself refuses when the :delegation_enabled feature flag is off, so no
    # caller (LiveView handlers, PendingActions.process_staged, direct context
    # callers) can mint a delegation while the feature is disabled. Handlers
    # keep their own flag check so the UI also hides the affordance.
    with :ok <- ensure_delegation_enabled() do
      do_create_delegation(attrs)
    end
  end

  defp do_create_delegation(attrs) do
    changeset =
      %Delegation{}
      |> Delegation.changeset(put_default_expiry(attrs))
      |> validate_operator_not_delegating()

    # R4 (delegate-asceticism): an attribute/DB guard rejection (self-delegation
    # or operator non-delegation) is returned as-is, before the transaction
    # opens, so no incoming delegations are ever cancelled for a create that
    # cannot land. Both surface as changeset errors: the UI renders
    # changeset error fields, but a bare %Ecto.Changeset{} with no attached
    # error gives callers nothing to display. The CYCLE check is NOT here
    # anymore — it moved inside the locked Multi (G3) below, because a
    # pre-transaction check is a check-then-act two opposing creates can
    # both win; the scoped create path keeps its pre-transaction check.
    if changeset.valid? do
      deleguee_id = Ecto.Changeset.get_field(changeset, :deleguee_id)
      delegate_id = Ecto.Changeset.get_field(changeset, :delegate_id)

      # Single-delegation rule (owner ruling 2026-10-05): a member delegates
      # their vote to ONE person. Delegating again supersedes the previous
      # standing delegation(s) — active AND lapsed, the member's whole
      # standing trail — rather than adding a second outgoing row. Replaced
      # via the same Multi so the weight refresh sees one consistent
      # transition.
      #
      # R-4 (2026-11-15): the replace-then-insert is serialized against
      # every other standing write by this deleguee via a transactional
      # advisory lock taken as the FIRST step of the transaction. Without
      # it, two concurrent creates to DIFFERENT delegates could both pass
      # the delete phase and both insert — the unique index is per
      # (delegate, deleguee, scope) pair, so it does not bar two active
      # standing rows to different delegates.
      #
      # G3 (2026-11-15): the create locks BOTH author ids (deleguee AND
      # delegate) in ASCENDING id order. A lock on the deleguee alone
      # serializes same-member writes, but two OPPOSING creates (A -> B
      # racing B -> A) lock different keys and used to interleave past
      # the pre-transaction cycle check, both inserting — a two-cycle.
      # Locking the pair ascending gives every opposing pair one total
      # lock order, so they serialize instead of deadlocking on each
      # other's locks; the cycle check then runs inside the same
      # transaction (below) and the second create sees the first's row.
      Ecto.Multi.new()
      |> Ecto.Multi.run(:serialize_standing_writes, fn repo, _changes ->
        lock_standing_create_writes(repo, deleguee_id, delegate_id)
      end)
      |> Ecto.Multi.run(:check_cycle, fn _repo, _changes ->
        check_no_delegation_cycle(changeset)
      end)
      |> Ecto.Multi.run(:cancel_incoming, fn _repo, _changes ->
        cancel_incoming_delegations(deleguee_id)
      end)
      |> Ecto.Multi.run(:replace_outgoing, fn _repo, _changes ->
        replace_outgoing_delegations(deleguee_id)
      end)
      |> Ecto.Multi.insert(:delegation, changeset)
      |> Ecto.Multi.run(:refresh_new_delegation, fn _repo, %{delegation: delegation} ->
        DelegationVotes.update_delegated_votes(%{
          deleguee_id: delegation.deleguee_id,
          delegate_id: delegation.delegate_id
        })

        {:ok, :ok}
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{delegation: delegation}} ->
          {:ok, delegation}

        {:error, :delegation, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}

        {:error, _step, reason, _changes} ->
          {:error, reason}
      end
    else
      {:error, changeset}
    end
  end

  # D1/D2 default-expiry placement: the 4-month window is set in the CONTEXT
  # create path, not in the schema changeset. Rationale: the schema changeset is
  # shared with `update_delegation/2`, whose only legitimate writes are the
  # expiry itself (renewal) — a changeset-level default would silently re-stamp
  # every update that did not pass `expires_at`, and it would also hit direct
  # changeset callers (MCP tools, fixtures) that should stay explicit. The
  # context is the same choke point R4/S5 already use, and it is where "new
  # standing delegation = 4 months" is a real product rule. An explicit
  # `:expires_at` in attrs (including `nil`, the legacy/test escape hatch)
  # wins over the default.
  # Operator non-participation extends to delegating (owner ruling
  # 2026-10-05: "I was able to delegate... even though I do not have a
  # vote" was an operator-session delegation): an operator account holds no
  # delegation, so operator weight never enters a member's tally. Checked
  # via the deleguee's author -> user role; delegation is a USER act.
  # Wired as a changeset error on :deleguee_id ("operator accounts cannot
  # delegate"), matching the self-delegation and cycle rejections in the
  # same function: an error attached to the changeset, not a boolean folded
  # into the valid? condition (which produced a bare {:error, %Ecto.Changeset{}}
  # with no error field — un-displayable in the UI and unmatchable in tests).
  defp validate_operator_not_delegating(changeset) do
    deleguee_id = Ecto.Changeset.get_field(changeset, :deleguee_id)

    # nil deleguee_id is already failed by validate_required — the role lookup
    # would raise on `author_id: nil` in get_by, so pass the changeset through
    # and let the required-field error surface on its own.
    if is_nil(deleguee_id) do
      changeset
    else
      case Pnyx.Accounts.get_user_by_author_id(deleguee_id) do
        %{role: "admin"} ->
          Ecto.Changeset.add_error(
            changeset,
            :deleguee_id,
            "operator accounts cannot delegate"
          )

        _ ->
          changeset
      end
    end
  end

  defp put_default_expiry(attrs) do
    attrs = attrs |> Enum.into(%{}) |> normalize_expiry_key()

    case Map.fetch(attrs, :expires_at) do
      {:ok, _} ->
        attrs

      :error ->
        Map.put(attrs, :expires_at, add_months(DateTime.utc_now(), @standing_delegation_months))
    end
  end

  defp normalize_expiry_key(attrs) do
    case Map.pop(attrs, "expires_at") do
      {nil, attrs} -> attrs
      {value, attrs} -> Map.put(attrs, :expires_at, value)
    end
  end

  # D1/D2 (ruled 2026-10-02): renewal re-sets the window to 4 months from now.
  # Idempotent: renewing re-stamps the same row, and a missing delegation
  # reports {:ok, :not_found} rather than crashing (matches delete_delegation).
  # 2026-11-08 review fix (handler-AND-data-layer rule): the context write
  # refuses with the flag off, before the row is read or re-stamped.
  #
  # E-6 (2026-11-08 adversarial review of c8ec8f2d): renewing a LAPSED row can
  # otherwise mint a SECOND active standing delegation. The unique index is
  # per (delegate, member, statement scope), so it does not bar two ACTIVE
  # standing rows to DIFFERENT delegates; `replace_outgoing_delegations/1`
  # deletes active rows only; and the profile renders a Renew control for
  # every expiry-bearing (i.e. also lapsed) row. Sequence: delegate to A, let
  # A lapse, re-delegate to B (A's lapsed row survives as the renewal trail),
  # Renew on A -> A and B both active. Resolved with the standing-only model's
  # own semantics: REFUSE the lapsed-row renewal with
  # `{:error, :another_active_delegation}`. The ruled one-active flow is a
  # create-replace from the delegate's page (delegating again replaces the
  # active row), so refusal costs the member nothing they cannot do through
  # the documented path, and it cannot produce a state the model forbids.
  @doc """
  Renews the member's STANDING delegation to `delegate_id`: resets the 4-month
  window from now and returns the re-stamped row.

  Idempotent: renewing an already-active row re-stamps the same row, and a
  member with no standing row to `delegate_id` gets `{:ok, :not_found}`
  (matching `delete_delegation/1`).

  A LAPSED row is only revived when the member holds no other active standing
  delegation; otherwise the call is refused with
  `{:error, :another_active_delegation}` (the member re-delegates from the
  delegate's page instead). Question-scoped rows carry no expiry and are never
  renewed here.
  """
  def renew_delegation(%User{} = user, delegate_id) do
    renew_delegation(%{deleguee_id: user.author_id, delegate_id: delegate_id})
  end

  # R-4 (2026-11-15): the whole renewal — lock, single-active competitor
  # check, re-stamp, synthesis refresh — runs inside ONE transaction whose
  # first act is the per-deleguee advisory lock, so a concurrent create or
  # renewal by the same member cannot interleave with the check-then-act
  # (two lapsed renewals to different delegates could otherwise both pass
  # `ensure_no_competing_active_standing/2` and both re-stamp, leaving two
  # active standing rows the per-pair unique index does not bar).
  def renew_delegation(%{deleguee_id: deleguee_id, delegate_id: delegate_id}) do
    with :ok <- ensure_delegation_enabled() do
      Repo.transaction(fn ->
        lock_deleguee_standing_writes(Repo, deleguee_id)

        case standing_delegation(deleguee_id, delegate_id) do
          nil ->
            {:ok, :not_found}

          delegation ->
            do_renew_standing_delegation(deleguee_id, delegation)
        end
      end)
      |> case do
        {:ok, result} -> result
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp do_renew_standing_delegation(deleguee_id, %Delegation{} = delegation) do
    with :ok <- ensure_no_competing_active_standing(deleguee_id, delegation) do
      # E-6 follow-up (2026-11-08): reviving a LAPSED row puts the
      # delegate back into `delegate_ids_by_deleguee_id/1`, but the
      # synthesis pass that would have written the member's mirror
      # votes only runs on create. So a renewal used to leave every
      # mirror vote on the delegate's statements stale (or absent)
      # until some unrelated statement write refreshed it. The revive
      # therefore performs the same DelegationVotes update the
      # create-replace path does; refreshing an already-active row is
      # a no-op recompute, so it stays idempotent.
      was_lapsed? = not standing_active?(delegation)

      case renew_standing_row(delegation) do
        {:ok, %Delegation{} = renewed} ->
          if was_lapsed? do
            DelegationVotes.update_delegated_votes(%{
              deleguee_id: renewed.deleguee_id,
              delegate_id: renewed.delegate_id
            })
          end

          {:ok, renewed}

        {:ok, :not_found} = missing ->
          missing
      end
    end
  end

  # G3 (2026-11-15): the re-stamp races a concurrent Remove of the same
  # row — the delete paths take no advisory lock, so a delete can commit
  # between this transaction's read and the UPDATE, and Repo.update
  # would raise Ecto.StaleEntryError out of the member's renewal. The
  # row being gone means renewal has nothing to renew: the idempotent
  # {:ok, :not_found} shape already documented for a missing row, and
  # the surrounding transaction commits (nothing was written) instead
  # of bubbling a raised 500.
  defp renew_standing_row(delegation) do
    delegation
    |> Delegation.changeset(%{
      expires_at: add_months(DateTime.utc_now(), @standing_delegation_months)
    })
    |> Repo.update()
  rescue
    Ecto.StaleEntryError -> {:ok, :not_found}
  end

  # R-4 (2026-11-15): transactional advisory lock serializing every
  # standing-delegation write by one deleguee (creates AND renewals). The
  # two-int form namespaces the lock to this context so it cannot collide
  # with another component's advisory locks; the lock is released
  # automatically at transaction end (commit or rollback), so it can never
  # leak past the Multi/transaction that took it.
  @deleguee_standing_lock_namespace 89_231

  defp lock_deleguee_standing_writes(repo, deleguee_id) do
    {:ok, _result} =
      repo.query("SELECT pg_advisory_xact_lock($1, $2)", [
        @deleguee_standing_lock_namespace,
        deleguee_id
      ])

    {:ok, :ok}
  end

  # G3 (2026-11-15): the standing CREATE locks BOTH author ids — the
  # deleguee and the delegate — in ASCENDING id order. The deleguee lock
  # alone serializes same-member writes (R-4), but two OPPOSING creates
  # (A -> B racing B -> A) take different single locks and used to
  # interleave past the pre-transaction cycle check, both inserting a
  # two-cycle. Taking the same sorted pair in every create gives all
  # opposing pairs ONE total lock order (the sorted pair is identical
  # from both sides), so the two creates serialize — no deadlock, and
  # the loser's in-transaction cycle check then refuses. Same namespace
  # as the deleguee-only lock: a create and a renew by the same member
  # still contend on the deleguee key, and a renew (single lock) can
  # never be part of a circular wait. Self-delegation never reaches the
  # Multi (schema changeset rejects it first), so the two ids are
  # distinct here; Enum.uniq guards the degenerate case anyway.
  defp lock_standing_create_writes(repo, deleguee_id, delegate_id) do
    [deleguee_id, delegate_id]
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.each(fn author_id ->
      {:ok, _result} =
        repo.query("SELECT pg_advisory_xact_lock($1, $2)", [
          @deleguee_standing_lock_namespace,
          author_id
        ])
    end)

    {:ok, :ok}
  end

  # G3 (2026-11-15): the standing create's cycle check, run INSIDE the
  # locked Multi (after both author locks, before any cancel/replace/
  # insert). The old pre-transaction check was a check-then-act two
  # opposing creates could both win; under the lock pair the second
  # create always sees the first's committed reverse row and refuses.
  # The refusal is the same changeset error the UI and tests already
  # render (`:delegate_id` / "would create a delegation cycle"), and it
  # aborts the Multi BEFORE cancel_incoming — R4's asceticism posture
  # (a refused create never dissolves the deleguee's incoming rows)
  # is preserved. The scoped create keeps the pre-transaction
  # changeset check (`validate_no_delegation_cycle/1`).
  defp check_no_delegation_cycle(changeset) do
    deleguee_id = Ecto.Changeset.get_field(changeset, :deleguee_id)
    delegate_id = Ecto.Changeset.get_field(changeset, :delegate_id)

    # Same unscoped reverse lookup as the pre-transaction guard (R-17):
    # a question-scoped reverse row creates the same graph cycle, and
    # exists? never raises on a legacy pair.
    if not is_nil(deleguee_id) and not is_nil(delegate_id) and
         Repo.exists?(
           from d in Delegation,
             where: d.deleguee_id == ^delegate_id and d.delegate_id == ^deleguee_id
         ) do
      {:error,
       Ecto.Changeset.add_error(
         changeset,
         :delegate_id,
         "would create a delegation cycle"
       )}
    else
      {:ok, :ok}
    end
  end

  # Renewal is a STANDING-only write, so the lookup is scoped to
  # `statement_id IS NULL`. This is also what keeps the read safe: a member may
  # hold both a standing and a question-scoped row to the same delegate (the
  # unique index is per scope), and an unscoped `get_by`/`one` would raise
  # `Ecto.MultipleResultsError`. At most one standing row can exist per
  # (member, delegate) because of that index.
  defp standing_delegation(deleguee_id, delegate_id) do
    Repo.one(
      from d in Delegation,
        where:
          d.deleguee_id == ^deleguee_id and d.delegate_id == ^delegate_id and
            is_nil(d.statement_id)
    )
  end

  # Only a LAPSED target is guarded: re-stamping an already-active row is a
  # plain renewal and cannot create a second active row. Scoped rows are not
  # counted — the single-active rule is about standing rows.
  defp ensure_no_competing_active_standing(deleguee_id, %Delegation{} = delegation) do
    cond do
      standing_active?(delegation) ->
        :ok

      competing_active_standing?(deleguee_id, delegation.delegate_id) ->
        {:error, :another_active_delegation}

      true ->
        :ok
    end
  end

  defp standing_active?(%Delegation{expires_at: nil}), do: true

  defp standing_active?(%Delegation{expires_at: expires_at}),
    do: DateTime.compare(expires_at, DateTime.utc_now()) == :gt

  defp competing_active_standing?(deleguee_id, delegate_id) do
    now = DateTime.utc_now()

    Repo.exists?(
      from d in Delegation,
        where:
          d.deleguee_id == ^deleguee_id and d.delegate_id != ^delegate_id and
            is_nil(d.statement_id) and (is_nil(d.expires_at) or d.expires_at > ^now)
    )
  end

  defp ensure_delegation_enabled do
    if Pnyx.FeatureFlags.enabled?(:delegation_enabled),
      do: :ok,
      else: {:error, :delegation_disabled}
  end

  # D2: the My-delegates page lists each outgoing delegation with its expiry.
  # Returned rows are keyed by delegate_id; `expires_at` is nil for legacy rows.
  def list_delegations_with_expiry(deleguee_id) do
    from(d in Delegation,
      where: d.deleguee_id == ^deleguee_id,
      select: %{
        delegate_id: d.delegate_id,
        expires_at: d.expires_at,
        active: is_nil(d.expires_at) or d.expires_at > ^DateTime.utc_now()
      }
    )
    |> Repo.all()
  end

  # Lane D P2-9: standing-only expiry view for the profile page (the
  # My-delegates section). Scoped rows are per-question and carry no expiry.
  # Legacy standing rows (expiry NULL) list with `active: true, expires_at:
  # nil` so the UI can label them "legacy, no expiry".
  # 2026-11-08 review fix: LAPSED rows are listed too, with `active: false`.
  # The lapsed row is the member's renewal trail (weights.ex: a lapsed row
  # silently stops pulling but stays so the member can renew it — the
  # member-guide promise); listing it is what makes the profile's Renew
  # control reachable. Weight pulls still drop lapsed rows (delegate_ids/
  # weights read the active predicate themselves).
  def list_standing_delegations_with_expiry(deleguee_id) do
    now = DateTime.utc_now()

    from(d in Delegation,
      where: d.deleguee_id == ^deleguee_id,
      where: is_nil(d.statement_id),
      select: %{
        delegate_id: d.delegate_id,
        expires_at: d.expires_at,
        active: is_nil(d.expires_at) or d.expires_at > ^now
      }
    )
    |> Repo.all()
  end

  # D2: the "who delegates to you" list, with each delegator's expiry.
  def list_incoming_delegations_with_expiry(delegate_id) do
    from(d in Delegation,
      where: d.delegate_id == ^delegate_id,
      select: %{
        deleguee_id: d.deleguee_id,
        expires_at: d.expires_at,
        active: is_nil(d.expires_at) or d.expires_at > ^DateTime.utc_now()
      }
    )
    |> Repo.all()
  end

  # R4 (delegate-asceticism, ruled 2026-10-02): a member holding INCOMING
  # delegations may not create an outgoing delegation. Attempting one cancels
  # every delegation they received outright — the rows are deleted, not
  # reassigned to the new delegate, and their weight flows nowhere through the
  # new delegate. This runs inside the create transaction, before the new row
  # is inserted, so a rejected insert rolls the cancellation back with it.
  #
  # The read (which pairs to refresh) and the delete both happen inside the
  # transaction, so the weight refresh below reflects exactly the rows this
  # step removed. `Repo.delete_all` with a `delegate_id == deleguee_id`
  # predicate is the cleanest correct form here: it is the context's own
  # bulk-delete path, it is a no-op when there are no incoming rows, and it
  # keeps the whole cancel-insert-refresh sequence in one atomic Multi.
  #
  # Ordering: cancel (delete + per-pair weight refresh) first, then insert the
  # new row, then refresh the new delegation. Deleting first means every
  # refresh sees the final graph; the cancelled delegators have no delegation
  # left, so their pulled weight drops back to their own 1 (or they vanish
  # from the tally entirely if they have no direct vote).
  # Single-delegation rule (owner ruling 2026-10-05): a deleguee holds at
  # most one standing outgoing delegation. ALL previous standing rows FROM
  # this deleguee — active AND lapsed — are deleted (with weight refresh)
  # before the new one lands. R-3 (2026-11-15): the replace used to spare
  # LAPSED rows, so re-delegating to a delegate whose lapsed row survived
  # hit the surviving row's NULLS NOT DISTINCT unique tuple and rolled the
  # create back with a generic error — exactly the "re-delegate from their
  # page" remedy the Renew-refusal flash advises. A fresh standing create is
  # the member's ruling on "who holds my standing delegation", so it
  # supersedes the whole previous trail, lapsed rows included.
  defp replace_outgoing_delegations(deleguee_id) do
    # Lane D D1: standing-only — a standing re-delegation must not clobber the
    # member's question-scoped rows (those are replaced per-question by
    # `replace_scoped_delegations/2`). The single-delegation rule remains
    # "one standing outgoing row, active or lapsed".
    replaced =
      Repo.all(
        from d in Delegation,
          where: d.deleguee_id == ^deleguee_id and is_nil(d.statement_id),
          select: %{deleguee_id: d.deleguee_id, delegate_id: d.delegate_id}
      )

    {deleted_count, _} =
      Repo.delete_all(
        from d in Delegation,
          where: d.deleguee_id == ^deleguee_id and is_nil(d.statement_id)
      )

    # Weight refresh: the old delegate loses the silent weight the deleguee
    # contributed (if the deleguee was silent on any statement).
    Enum.each(replaced, fn %{delegate_id: old_delegate_id} ->
      DelegationVotes.update_delegated_votes(%{
        deleguee_id: deleguee_id,
        delegate_id: old_delegate_id
      })
    end)

    {:ok, deleted_count}
  end

  # Lane D D1: the scoped counterpart of `replace_outgoing_delegations/1`.
  # The single-delegation rule, applied per question: a member holds at most
  # one ACTIVE scoped row per statement. Re-delegating on the same question
  # replaces the previous active scoped row (lapsed rows stay for the renewal
  # trail), and the weight refresh is scoped to that one statement. Standing
  # rows are never touched here.
  defp replace_scoped_delegations(deleguee_id, statement_id) do
    now = DateTime.utc_now()

    {deleted_count, _} =
      Repo.delete_all(
        from d in Delegation,
          where:
            d.deleguee_id == ^deleguee_id and d.statement_id == ^statement_id and
              (is_nil(d.expires_at) or d.expires_at > ^now)
      )

    if deleted_count > 0 do
      DelegationVotes.update_author_statement_delegated_votes(%{
        author_id: deleguee_id,
        statement_id: statement_id
      })
    end

    {:ok, deleted_count}
  end

  defp cancel_incoming_delegations(deleguee_id) do
    incoming =
      Repo.all(
        from d in Delegation,
          where: d.delegate_id == ^deleguee_id,
          select: %{deleguee_id: d.deleguee_id, delegate_id: d.delegate_id}
      )

    {cancelled_count, _} =
      Repo.delete_all(from d in Delegation, where: d.delegate_id == ^deleguee_id)

    Enum.each(incoming, fn %{deleguee_id: delegator_id, delegate_id: inheritor_id} ->
      DelegationVotes.update_delegated_votes(%{
        deleguee_id: delegator_id,
        delegate_id: inheritor_id
      })
    end)

    {:ok, cancelled_count}
  end

  # Stage 3.5 (S5): the delegation graph is one-level, so a new A -> B
  # delegation is rejected when B -> A already exists (a two-cycle).
  #
  # G3 (2026-11-15): this PRE-TRANSACTION changeset check now serves the
  # scoped create path (and the direct changeset callers it guards) only —
  # the standing create moved its cycle check inside the locked Multi
  # (`check_no_delegation_cycle/1`), because a pre-transaction check is a
  # check-then-act two opposing standing creates can both win under the
  # advisory locks. It stays for the scoped path as the only backstop for
  # direct changeset callers (MCP tools, fixtures, `update_delegation/2`)
  # that bypass the context transaction, and because re-adding a cycle is
  # a data-integrity bug we never want to be reachable.
  #
  # This guard lives here, in the context create function, because it needs a
  # database read and because every caller funnels through it — UI events,
  # MCP tools, pending actions, and test fixtures all reach the repo via
  # `create_delegation/1` (or `/2`). Placing it in the form would leave the
  # MCP and fixture paths able to mint a cycle. The self-delegation guard is a
  # pure attribute check and lives in the schema changeset instead, so it also
  # covers `update_delegation/2`.
  defp validate_no_delegation_cycle(changeset) do
    deleguee_id = Ecto.Changeset.get_field(changeset, :deleguee_id)
    delegate_id = Ecto.Changeset.get_field(changeset, :delegate_id)

    # R-17 (2026-11-15): the reverse-delegation lookup deliberately stays
    # UNscoped by statement_id — a question-scoped reverse row creates the
    # same graph cycle and must not be missed — but it is an EXISTS read,
    # not a get_by: a legacy standing+scoped pair to the same delegate
    # would raise Ecto.MultipleResultsError on get_by, and exists? is all
    # the guard needs.
    if not is_nil(deleguee_id) and not is_nil(delegate_id) and
         Repo.exists?(
           from d in Delegation,
             where: d.deleguee_id == ^delegate_id and d.delegate_id == ^deleguee_id
         ) do
      Ecto.Changeset.add_error(
        changeset,
        :delegate_id,
        "would create a delegation cycle"
      )
    else
      changeset
    end
  end

  def create_delegation(%User{} = current_user, delegate_id) do
    with {:ok, delegation} <-
           create_delegation(%{deleguee_id: current_user.author_id, delegate_id: delegate_id}) do
      {:ok, delegation}
    end
  end

  # Lane D D1 (2026-10-03): question-scoped delegation.
  #
  # A scoped row is active only on its question. It reuses the standing path's
  # guards (self-delegation is a schema check; the cycle and operator
  # non-delegation checks live in this context) and the R2
  # delegate-asceticism rule — choosing to delegate while holding incoming
  # delegations dissolves them, exactly as for a standing create. Weight
  # refresh is scoped to the one statement (single-statement refresh helper).

  @doc """
  Creates a question-scoped delegation for `user` (via `%User{}` or a params
  map with `:deleguee_id`) to `delegate_id` on `statement_id`.

  Idempotent: re-delegating on the same question replaces the member's
  previous active scoped row (the same replace-then-insert shape as the
  standing path), so calling it twice leaves exactly one scoped row.

  With `:delegation_enabled` off, refuses with `{:error, :delegation_disabled}`
  (2026-11-15 R-14 fix: the flag-off posture is that EVERY delegation write
  is refused, this writer included).
  """
  def create_statement_delegation(%User{} = user, delegate_id, statement_id) do
    create_statement_delegation(%{
      deleguee_id: user.author_id,
      delegate_id: delegate_id,
      statement_id: statement_id
    })
  end

  def create_statement_delegation(%{
        deleguee_id: deleguee_id,
        delegate_id: delegate_id,
        statement_id: statement_id
      }) do
    with :ok <- ensure_delegation_enabled() do
      do_create_statement_delegation(%{
        deleguee_id: deleguee_id,
        delegate_id: delegate_id,
        statement_id: statement_id
      })
    end
  end

  defp do_create_statement_delegation(%{
         deleguee_id: deleguee_id,
         delegate_id: delegate_id,
         statement_id: statement_id
       }) do
    changeset =
      %Delegation{}
      |> Delegation.statement_changeset(%{
        deleguee_id: deleguee_id,
        delegate_id: delegate_id,
        statement_id: statement_id
      })
      |> validate_no_delegation_cycle()
      |> validate_operator_not_delegating()

    # R4 (delegate-asceticism): a rejected create is returned as-is, before the
    # transaction opens, so no incoming delegations are ever cancelled for a
    # scoped create that cannot land (same posture as `create_delegation/1`).
    if changeset.valid? do
      deleguee_id = Ecto.Changeset.get_field(changeset, :deleguee_id)
      statement_id = Ecto.Changeset.get_field(changeset, :statement_id)

      Ecto.Multi.new()
      |> Ecto.Multi.run(:cancel_incoming, fn _repo, _changes ->
        cancel_incoming_delegations(deleguee_id)
      end)
      |> Ecto.Multi.run(:replace_scoped, fn _repo, _changes ->
        replace_scoped_delegations(deleguee_id, statement_id)
      end)
      |> Ecto.Multi.insert(:delegation, changeset)
      |> Ecto.Multi.run(:refresh_new_delegation, fn _repo, %{delegation: delegation} ->
        # Lane D D1: refresh the weight for THIS statement only (the global
        # path uses the all-statement `update_delegated_votes/1`).
        DelegationVotes.update_author_statement_delegated_votes(%{
          author_id: delegation.deleguee_id,
          statement_id: delegation.statement_id
        })

        {:ok, :ok}
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{delegation: delegation}} ->
          {:ok, delegation}

        {:error, :delegation, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}

        {:error, _step, reason, _changes} ->
          {:error, reason}
      end
    else
      {:error, changeset}
    end
  end

  @doc """
  Updates a delegation.

  With `:delegation_enabled` off, refuses with `{:error, :delegation_disabled}`
  (2026-11-15 R-14 fix): an update can re-stamp `expires_at`, which would
  revive or extend a delegation while the feature is disabled — a write
  like any other. No production caller exists today (renewal goes through
  `renew_delegation/2`); tests run with the flag on.

  ## Examples

      iex> update_delegation(delegation, %{field: new_value})
      {:ok, %Delegation{}}

      iex> update_delegation(delegation, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_delegation(%Delegation{} = delegation, attrs) do
    with :ok <- ensure_delegation_enabled() do
      delegation
      |> Delegation.changeset(attrs)
      |> Repo.update()
    end
  end

  @doc """
  Deletes a delegation.

  Idempotent: deleting a delegation that no longer exists reports
  `{:ok, :not_found}` instead of crashing on a nil row.

  With `:delegation_enabled` off, refuses with `{:error, :delegation_disabled}`
  and removes nothing (2026-11-15 R-14 fix): removal is a delegation write,
  and the flag-off posture is that every delegation write is refused. Every
  web caller is already handler-gated; the context gate is the backstop for
  direct callers.

  The member-facing Remove surfaces (profile page, opinion page, vote
  component) are standing-delegation controls, and the profile's renewal
  trail lists LAPSED rows, so the lookup deliberately has NO active-expiry
  predicate — a lapsed standing row must remain removable. R-17
  (2026-11-15): the lookup is a deterministic single-row read (ordered,
  limited) rather than `get_by`, so a legacy standing+scoped pair to the
  same delegate resolves instead of raising `Ecto.MultipleResultsError`;
  the STANDING row wins the tie because every caller of this function is
  a standing-delegation affordance.

  ## Examples

      iex> delete_delegation(%{deleguee_id: 1, delegate_id: 2})
      {:ok, %Delegation{}}

      iex> delete_delegation(%{deleguee_id: 3, delegate_id: 4})
      {:ok, :not_found}
  """
  def delete_delegation(%{deleguee_id: deleguee_id, delegate_id: delegate_id}) do
    with :ok <- ensure_delegation_enabled() do
      # Standing rows first (is_nil DESC puts statement_id NULL first), then
      # by id: deterministic under a legacy pair, never MultipleResultsError.
      case Repo.one(
             from d in Delegation,
               where: d.deleguee_id == ^deleguee_id and d.delegate_id == ^delegate_id,
               order_by: [desc: is_nil(d.statement_id), asc: d.id],
               limit: 1
           ) do
        nil ->
          {:ok, :not_found}

        delegation ->
          # G3 (2026-11-15): delete by id, not by the struct. The row can be
          # deleted between the lookup above and the delete (the delete
          # paths take no advisory lock; a racing Remove of the same row
          # lands first), and `Repo.delete/1` would then raise
          # Ecto.StaleEntryError out of the member's Remove. delete_all
          # races cleanly: zero rows means the member's intent is already
          # satisfied — the idempotent {:ok, :not_found} the second Remove
          # already returns — instead of a 500.
          case Repo.delete_all(from d in Delegation, where: d.id == ^delegation.id) do
            {0, _} ->
              {:ok, :not_found}

            {_count, _} ->
              DelegationVotes.update_delegated_votes(%{
                deleguee_id: delegation.deleguee_id,
                delegate_id: delegation.delegate_id
              })

              {:ok, delegation}
          end
      end
    end
  end

  def delete_delegation(%User{} = current_user, delegate_id) do
    with {:ok, delegation} <-
           delete_delegation(%{deleguee_id: current_user.author_id, delegate_id: delegate_id}) do
      {:ok, delegation}
    end
  end

  @doc """
  Deletes a question-scoped delegation (Lane D D1).

  Accepts a `%User{}` or a params map carrying `:deleguee_id`, plus the
  `delegate_id` and `statement_id`. Idempotent: a missing scoped row reports
  `{:ok, :not_found}` (matching `delete_delegation/1`). Only the scoped row
  for that statement is removed — standing rows and other statements' scoped
  rows are untouched — and the weight refresh is scoped to that statement.

  With `:delegation_enabled` off, refuses with `{:error, :delegation_disabled}`
  and removes nothing (2026-11-15 R-14 fix: every delegation write is
  refused, the scoped delete included — no production caller exists, so
  this is a backstop, not a behavior change).
  """
  def delete_statement_delegation(%User{} = user, delegate_id, statement_id) do
    delete_statement_delegation(%{
      deleguee_id: user.author_id,
      delegate_id: delegate_id,
      statement_id: statement_id
    })
  end

  def delete_statement_delegation(%{deleguee_id: deleguee_id}, delegate_id, statement_id) do
    delete_statement_delegation(%{
      deleguee_id: deleguee_id,
      delegate_id: delegate_id,
      statement_id: statement_id
    })
  end

  def delete_statement_delegation(%{
        deleguee_id: deleguee_id,
        delegate_id: delegate_id,
        statement_id: statement_id
      })
      when not is_nil(statement_id) do
    with :ok <- ensure_delegation_enabled() do
      case Repo.get_by(Delegation,
             deleguee_id: deleguee_id,
             delegate_id: delegate_id,
             statement_id: statement_id
           ) do
        nil ->
          {:ok, :not_found}

        delegation ->
          case Repo.delete(delegation) do
            {:ok, deleted} ->
              DelegationVotes.update_author_statement_delegated_votes(%{
                author_id: deleted.deleguee_id,
                statement_id: deleted.statement_id
              })

              {:ok, deleted}

            {:error, changeset} ->
              {:error, changeset}
          end
      end
    end
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking delegation changes.

  ## Examples

      iex> change_delegation(delegation)
      %Ecto.Changeset{data: %Delegation{}}

  """
  def change_delegation(%Delegation{} = delegation, attrs \\ %{}) do
    Delegation.changeset(delegation, attrs)
  end

  @doc """
  Adds calendar months to a `DateTime`, clamping the day to the target month's
  length (Jan 31 + 4 months -> May 31; Nov 30 + 4 months -> Mar 30). Used to set
  and renew the standing-delegation window (D1). `DateTime.add/4` only supports
  fixed units, so month arithmetic is done on the calendar explicitly.
  """
  @spec add_months(DateTime.t(), integer()) :: DateTime.t()
  def add_months(%DateTime{} = datetime, months) when is_integer(months) do
    total = datetime.year * 12 + (datetime.month - 1) + months
    year = div(total, 12)
    month = rem(total, 12) + 1
    day = min(datetime.day, Calendar.ISO.days_in_month(year, month))

    %{datetime | year: year, month: month, day: day}
  end

  @doc """
  Returns true when the deleguee holds an ACTIVE STANDING delegation to the
  delegate.

  R-17 (2026-11-15): the read means "currently delegating" at every caller
  (the profile/opinion-page Delegating badges and the staged-action skip in
  `PendingActions.create_delegations/2`), so it is scoped to
  `statement_id IS NULL` AND the active-expiry predicate — a LAPSED row
  does not count (it routes no votes and pulls no weight, so the badge
  would lie, and a staged delegation intent for that delegate must retry as
  a create-replace rather than be treated as satisfied), and a
  question-scoped row never lights the standing badge. An EXISTS read, so
  a legacy standing+scoped pair cannot crash it.
  """
  def delegating?(deleguee_id, delegate_id) do
    now = DateTime.utc_now()

    Repo.exists?(
      from d in Delegation,
        where:
          d.deleguee_id == ^deleguee_id and d.delegate_id == ^delegate_id and
            is_nil(d.statement_id) and (is_nil(d.expires_at) or d.expires_at > ^now)
    )
  end

  # R-17 (2026-11-15): the same standing + active scoping as `delegating?/2`,
  # as a deterministic single-row read (a bare get_by would raise on a legacy
  # standing+scoped pair). No in-tree callers today; kept as the context's
  # "current delegation to X" read with the same semantics as the badge.
  def get_delegation(%User{} = user, delegate_id) do
    now = DateTime.utc_now()

    Repo.one(
      from d in Delegation,
        where:
          d.deleguee_id == ^user.author_id and d.delegate_id == ^delegate_id and
            is_nil(d.statement_id) and (is_nil(d.expires_at) or d.expires_at > ^now),
        order_by: [asc: d.id],
        limit: 1
    )
  end

  # Lane D D3 (2026-10-03): presentation reads for the statement-page scoped
  # control. These EXTEND the D1 surface; the D1 write paths above are
  # untouched.

  @doc """
  Returns the member's question-scoped delegation row on `statement_id`, or nil.

  A member holds at most one ACTIVE scoped row per statement (the
  replace-then-insert shape in `create_statement_delegation/1`), so the
  statement page reads this single row to render the "Delegating (this
  question)" scoped state.
  """
  def get_statement_delegation(deleguee_id, statement_id) do
    Repo.get_by(Delegation, deleguee_id: deleguee_id, statement_id: statement_id)
  end

  @doc """
  Returns the STANDING (global) delegate ids for `deleguee_id`.

  Lane D D3: the per-card global "Delegating" affordance must reflect only
  standing rows (`statement_id IS NULL`), so a question-scoped row never
  lights up the global badge; the two are rendered distinctly. Expiry
  semantics match `delegate_ids_by_deleguee_id/1` (lapsed rows do not pull).
  Since the 2026-11-08 review fix the two reads are the same query:
  standing-only, active-only.
  """
  def standing_delegate_ids_by_deleguee_id(deleguee_id),
    do: delegate_ids_by_deleguee_id(deleguee_id)

  @doc """
  Counts the delegations received by `deleguee_id` (rows where they are the
  delegate) — the members who would be cancelled by an R4 outgoing create.
  """
  def count_incoming_delegations(deleguee_id) do
    Repo.aggregate(from(d in Delegation, where: d.delegate_id == ^deleguee_id), :count, :id)
  end

  @doc """
  Returns true when `deleguee_id` holds any incoming delegation, i.e. an
  outgoing create would cancel other members (R4).
  """
  def has_incoming_delegations?(deleguee_id), do: count_incoming_delegations(deleguee_id) > 0
end
