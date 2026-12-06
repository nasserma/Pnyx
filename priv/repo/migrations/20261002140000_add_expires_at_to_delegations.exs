defmodule Pnyx.Repo.Migrations.AddExpiresAtToDelegations do
  use Ecto.Migration

  @moduledoc """
  D1/D2 (ruled 2026-10-02): standing delegations are time-limited, never
  indefinite. A delegation row is ACTIVE when `expires_at` is NULL or in the
  future; past `expires_at` it silently lapses (the row stays, the weight
  derivation stops counting it — audit-free, recomputed per query).

  `expires_at` is nullable on purpose. Every row that existed before this
  migration keeps `expires_at = NULL`, which means "no expiry on record".
  NULL is treated as active forever, so this migration is a no-op for the
  existing data: no legacy member loses their vote, and the currently open
  questions keep the delegations they already had. Only rows created through
  the context create path after this migration carry the 4-month default;
  NULL is never offered to new members.
  """
  def change do
    alter table(:delegations) do
      add :expires_at, :utc_datetime, null: true
    end
  end
end
