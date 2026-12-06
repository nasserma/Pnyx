defmodule Pnyx.Repo.Migrations.AddEmailChoicesToUsers do
  use Ecto.Migration

  @moduledoc """
  Owner ruling 2026-12-06 (review/emailDigestDesign-2026-12-06.md, part 1):
  a member chooses what email they receive about questions, and the choice
  lives on the member record.

  - `email_frequency` is one of none, daily, weekly, biweekly. Every
    existing member, and every new one, starts at none: no email is sent
    until the member chooses a frequency.
  - `email_open_question_lists` is one of activity, closing_date, both:
    which lists of open questions the email carries. Both is the default.
  - `email_include_ended_questions` says whether the email also carries
    the questions whose voting ended, each with its outcome. Included is
    the default.

  The check constraints keep the two text columns inside their allowed
  sets at the table too, not only in the changeset.
  """

  def up do
    execute(
      "ALTER TABLE users ADD COLUMN IF NOT EXISTS email_frequency varchar(255) NOT NULL DEFAULT 'none'"
    )

    execute(
      "ALTER TABLE users ADD COLUMN IF NOT EXISTS email_open_question_lists varchar(255) NOT NULL DEFAULT 'both'"
    )

    execute(
      "ALTER TABLE users ADD COLUMN IF NOT EXISTS email_include_ended_questions boolean NOT NULL DEFAULT true"
    )

    execute(
      "ALTER TABLE users ADD CONSTRAINT users_email_frequency_check CHECK (email_frequency IN ('none', 'daily', 'weekly', 'biweekly'))"
    )

    execute(
      "ALTER TABLE users ADD CONSTRAINT users_email_open_question_lists_check CHECK (email_open_question_lists IN ('activity', 'closing_date', 'both'))"
    )
  end

  def down do
    execute("ALTER TABLE users DROP CONSTRAINT IF EXISTS users_email_open_question_lists_check")
    execute("ALTER TABLE users DROP CONSTRAINT IF EXISTS users_email_frequency_check")
    execute("ALTER TABLE users DROP COLUMN IF EXISTS email_include_ended_questions")
    execute("ALTER TABLE users DROP COLUMN IF EXISTS email_open_question_lists")
    execute("ALTER TABLE users DROP COLUMN IF EXISTS email_frequency")
  end
end
