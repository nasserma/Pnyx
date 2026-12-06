defmodule Pnyx.Delegations.Delegation do
  @moduledoc """
  The Delegation schema.
  """

  use Ecto.Schema
  import Ecto.Changeset

  # Lane D D1 (2026-10-03): every standing/global row has a NULL
  # `statement_id`; a question-scoped row carries the question id. A member
  # may hold both a standing and a question-scoped row to the same delegate
  # (the unique index is NULLS NOT DISTINCT across the three columns).
  @delegation_unique_index :delegations_delegate_id_deleguee_id_index

  schema "delegations" do
    field :deleguee_id, :id
    field :delegate_id, :id

    # D1/D2 (ruled 2026-10-02): standing delegations expire. NULL means
    # "no expiry on record" (legacy rows) and is treated as active forever;
    # a future value pulls until it passes, then lapses silently.
    field :expires_at, :utc_datetime

    # Lane D D1 (2026-10-03): NULL = standing/global; set = question-scoped.
    field :statement_id, :id

    timestamps()
  end

  @doc """
  Changeset for a standing/global delegation (the original path, unchanged).

  `statement_id` is intentionally not cast here: a standing delegation is
  globally scoped, and a caller cannot accidentally attach a question scope
  through this path. Use `statement_changeset/2` for a question-scoped row.
  """
  def changeset(delegation, attrs) do
    delegation
    |> cast(attrs, [:deleguee_id, :delegate_id, :expires_at])
    |> validate_required([:deleguee_id, :delegate_id])
    |> validate_no_self_delegation()
    |> unique_constraint(:deleguee_id, name: @delegation_unique_index)
    |> unique_constraint(:delegate_id, name: @delegation_unique_index)
  end

  @doc """
  Changeset for a question-scoped delegation (Lane D D1).

  `statement_id` is required and carried through; the row is active only on
  that question. Guards (self-delegation here; cycle/operator in the context)
  are shared with the standing path — this changeset only adds the scope.
  """
  def statement_changeset(delegation, attrs) do
    delegation
    |> cast(attrs, [:deleguee_id, :delegate_id, :expires_at, :statement_id])
    |> validate_required([:deleguee_id, :delegate_id, :statement_id])
    |> validate_no_self_delegation()
    |> unique_constraint(:deleguee_id, name: @delegation_unique_index)
    |> unique_constraint(:delegate_id, name: @delegation_unique_index)
    |> unique_constraint(:statement_id, name: @delegation_unique_index)
  end

  # Stage 3.5 (S5): a delegation to oneself (A -> A) is structurally invalid.
  #
  # The check lives in the schema changeset because every write path — UI
  # events, MCP tools, pending actions, fixtures, and `update_delegation/2` —
  # funnels through `changeset/2`, and it is a pure attribute comparison that
  # needs no database read. A guard in the context create function would miss
  # direct changeset callers and the update path.
  defp validate_no_self_delegation(changeset) do
    deleguee_id = get_field(changeset, :deleguee_id)
    delegate_id = get_field(changeset, :delegate_id)

    if not is_nil(deleguee_id) and deleguee_id == delegate_id do
      add_error(changeset, :delegate_id, "cannot delegate to yourself")
    else
      changeset
    end
  end
end
