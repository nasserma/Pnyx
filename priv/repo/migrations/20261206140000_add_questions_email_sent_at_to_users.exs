defmodule Pnyx.Repo.Migrations.AddQuestionsEmailSentAtToUsers do
  use Ecto.Migration

  @moduledoc """
  Owner ruling 2026-12-06 (review/emailDigestDesign-2026-12-06.md,
  parts 2 and 3): the member record holds when the last email about
  questions was sent.

  `questions_email_sent_at` is written only after a successful send
  (see `Pnyx.Workers.QuestionEmailWorker`). It is the start of the
  ended-questions window of the member's next email; a member with no
  value has received none, so the first email covers the fourteen days
  before it. A member whose lists were empty at every run so far keeps
  the column empty.
  """

  def up do
    alter table(:users) do
      add :questions_email_sent_at, :utc_datetime
    end
  end

  def down do
    alter table(:users) do
      remove :questions_email_sent_at
    end
  end
end
