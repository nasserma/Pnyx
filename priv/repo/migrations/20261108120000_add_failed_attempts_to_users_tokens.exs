defmodule Pnyx.Repo.Migrations.AddFailedAttemptsToUsersTokens do
  use Ecto.Migration

  def change do
    # P1 fix (2026-11-08): confirmation codes must not be indefinitely
    # brute-forceable. Every wrong six-digit attempt increments this
    # counter; the fifth failure deletes the token (see
    # Pnyx.Accounts.register_failed_confirmation_attempt/1).
    alter table(:users_tokens) do
      add :failed_attempts, :integer, null: false, default: 0
    end
  end
end
