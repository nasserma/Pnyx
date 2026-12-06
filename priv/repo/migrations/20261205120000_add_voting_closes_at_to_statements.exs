defmodule Pnyx.Repo.Migrations.AddVotingClosesAtToStatements do
  use Ecto.Migration

  @moduledoc """
  Owner ruling 2026-12-05: every question has a voting and positions
  period of at least two weeks, stored as the moment voting closes.

  Existing questions had no end date. They receive two weeks counted
  from the moment the change is applied: the backfill sets the end time
  to the later of (creation time plus fourteen days) and (the moment the
  migration runs plus fourteen days), so no existing question is closed
  by the backfill and none lands below the floor.
  """

  def up do
    alter table(:statements) do
      add :voting_closes_at, :utc_datetime
    end

    execute(backfill_sql())

    alter table(:statements) do
      modify :voting_closes_at, :utc_datetime, null: false
    end
  end

  def down do
    alter table(:statements) do
      remove :voting_closes_at
    end
  end

  # Kept as a public function so the test suite can run the same
  # backfill statement against a row and read the result back. Every
  # row has no end date when this runs: the column was added in the
  # same migration, right before.
  def backfill_sql do
    """
    UPDATE statements
    SET voting_closes_at = GREATEST(
      inserted_at + interval '14 days',
      (now() AT TIME ZONE 'UTC') + interval '14 days'
    )
    """
  end
end
