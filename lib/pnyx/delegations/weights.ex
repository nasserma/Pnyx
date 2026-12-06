defmodule Pnyx.Delegations.Weights do
  @moduledoc """
  Derives one-level weighted delegation weights.

  Ruled semantics (Stage 3.5): the weight of a member's direct vote on
  statement `q` is

      1 + count of delegators (one level) who did not cast a direct vote on q

  A member who casts a direct vote on `q` (any answer, including abstain)
  counts as themselves and their delegation is inactive for `q`. A delegate
  who is silent on `q` activates nothing (their weight sits dormant). The
  delegation graph is one level: `A -> B -> C` sends `A`'s weight to `B`
  only, never to `C`.

  Weights are always *derived* from votes + delegations; nothing is stored.
  That keeps `votes` as the single source of truth and avoids a tally column
  that can drift from reality.
  """

  import Ecto.Query, warn: false

  alias Pnyx.Repo
  alias Pnyx.Delegations.Delegation
  alias Pnyx.Votes.Vote

  @doc """
  Returns `%{author_id => weight}` for every author with a direct vote on
  the given statement.

  Authors without a direct vote on the statement are absent (they count as
  silent delegators, not as voters). The returned weights are always `>= 1`.
  """
  @spec weights(number()) :: %{number() => pos_integer()}
  def weights(statement_id) do
    from(v in Vote,
      where: v.statement_id == ^statement_id and v.direct == true,
      left_join: s in subquery(silent_delegator_counts(statement_id)),
      on: s.delegate_id == v.author_id,
      select: {v.author_id, coalesce(s.count, 0) + 1}
    )
    |> Repo.all()
    |> Map.new()
  end

  # One level only: counts delegations whose deleguee has no direct vote on
  # the statement, grouped by the delegate who inherits the weight.
  #
  # D1/D2 (ruled 2026-10-02): only ACTIVE standing delegations count — a row
  # is active when `expires_at` is NULL (legacy, no expiry on record) or in
  # the future. A lapsed row silently stops pulling; the row itself is left
  # in place so the member can renew it.
  #
  # Lane D D2 (2026-10-03): a question-scoped row counts as well — but only on
  # ITS statement. Both row kinds fold into this one silent-delegator query
  # (no parallel tally): standing rows (`statement_id IS NULL`) pull on every
  # statement; scoped rows (`statement_id = q`) pull on `q` only. A member
  # holding both a standing and a scoped row to the same delegate contributes
  # twice on `q` (the NULLS NOT DISTINCT index allows the two rows), once on
  # every other statement. One-level semantics are unchanged: the query groups
  # by `delegate_id` directly, so `A -> B -> C` still sends A's weight to B
  # only.
  defp silent_delegator_counts(statement_id) do
    now = DateTime.utc_now()

    from(d in Delegation,
      left_join: dv in Vote,
      on:
        dv.author_id == d.deleguee_id and dv.statement_id == ^statement_id and
          dv.direct == true,
      where: is_nil(dv.id),
      where: is_nil(d.statement_id) or d.statement_id == ^statement_id,
      where: is_nil(d.expires_at) or d.expires_at > ^now,
      group_by: d.delegate_id,
      select: %{delegate_id: d.delegate_id, count: count(d.id)}
    )
  end

  @doc """
  Returns `%{{statement_id, author_id} => weight}` for every direct vote in
  the database, keyed by statement so weights never leak across statements.

  This is the organization-wide readout used when a caller needs every
  statement at once; per-statement callers should use `weights/1`.
  """
  @spec weights() :: %{{number(), number()} => pos_integer()}
  def weights do
    from(v in Vote, where: v.direct == true, select: v.statement_id, distinct: true)
    |> Repo.all()
    |> Enum.reduce(%{}, fn statement_id, acc ->
      statement_weights =
        statement_id
        |> weights()
        |> Map.new(fn {author_id, weight} -> {{statement_id, author_id}, weight} end)

      Map.merge(acc, statement_weights)
    end)
  end

  @doc """
  Returns the weight of a single author's direct vote on a statement.

  Returns `0` when the author has no direct vote on the statement (a silent
  delegator contributes weight to their delegate rather than carrying any of
  their own).
  """
  @spec weight(number(), number()) :: non_neg_integer()
  def weight(statement_id, author_id) do
    Map.get(weights(statement_id), author_id, 0)
  end

  @doc """
  Returns the number of delegators (one level) who did not cast a direct vote
  on the statement — i.e. the extra weight a delegate's own direct vote
  carries.
  """
  @spec silent_delegator_count(number(), number()) :: non_neg_integer()
  def silent_delegator_count(statement_id, delegate_id) do
    now = DateTime.utc_now()

    from(d in Delegation,
      left_join: v in Vote,
      on: v.author_id == d.deleguee_id and v.statement_id == ^statement_id and v.direct == true,
      where: d.delegate_id == ^delegate_id and is_nil(v.id),
      # Lane D D2: the same standing-or-scoped fold as `silent_delegator_counts/1`.
      where: is_nil(d.statement_id) or d.statement_id == ^statement_id,
      # D1/D2: lapsed rows (expires_at in the past) do not pull weight; NULL
      # keeps pulling (legacy rows have no expiry on record).
      where: is_nil(d.expires_at) or d.expires_at > ^now,
      select: count(d.id)
    )
    |> Repo.one()
  end
end
