defmodule Pnyx.Repo.Migrations.CreateFoundingOperators do
  use Ecto.Migration

  # The founding operators (owner ruling 2026-12-05, revised): the
  # provider-plus-identifier entries that were declared in
  # `OPERATOR_OIDC_IDS` at the instance's FIRST production start. Keyed by
  # both parts, so an account need not exist yet and the same identifier at
  # a different provider is a different person. Never rewritten once a row
  # is present.
  #
  # The alpha instance is reset, so the table is changed here, in its
  # original create migration, rather than by a follow-up migration.
  def change do
    create table(:founding_operators) do
      add :provider, :string, null: false
      add :identifier, :string, null: false

      timestamps()
    end

    create unique_index(:founding_operators, [:provider, :identifier])
  end
end
