defmodule Pnyx.Repo.Migrations.AddApprovalStateToStatements do
  use Ecto.Migration

  @moduledoc """
  Owner ruling 2026-12-05: a question whose text closely resembles an
  earlier question is saved waiting for an operator's approval instead of
  opening for voting.

  `approval_state` is "open" for every existing row and for every question
  that is not waiting: "waiting" while an operator decides, "declined"
  after a refusal. `requested_voting_period_days` remembers the period the
  member chose when posing, so an approval starts the period from the
  moment of the decision.

  A waiting question has no voting end time, so `voting_closes_at` becomes
  nullable. The trigram index on the text column backs the similarity
  comparison; pg_trgm is enabled by an earlier migration.

  The statements are written with `IF NOT EXISTS` so a re-run over a
  partially applied attempt converges instead of failing on an object
  that is already there.
  """

  def up do
    execute("ALTER TABLE statements ADD COLUMN IF NOT EXISTS approval_state varchar(255) NOT NULL DEFAULT 'open'")

    execute("ALTER TABLE statements ADD COLUMN IF NOT EXISTS requested_voting_period_days integer")

    execute("ALTER TABLE statements ALTER COLUMN voting_closes_at DROP NOT NULL")

    execute("CREATE INDEX IF NOT EXISTS statements_approval_state_index ON statements (approval_state)")

    execute(
      "CREATE INDEX IF NOT EXISTS statements_title_trgm_index ON statements USING GIN (title gin_trgm_ops)"
    )
  end

  def down do
    execute("DROP INDEX IF EXISTS statements_title_trgm_index")
    execute("DROP INDEX IF EXISTS statements_approval_state_index")
    execute("ALTER TABLE statements DROP COLUMN IF EXISTS requested_voting_period_days")
    execute("ALTER TABLE statements DROP COLUMN IF EXISTS approval_state")
    execute("ALTER TABLE statements ALTER COLUMN voting_closes_at SET NOT NULL")
  end
end
