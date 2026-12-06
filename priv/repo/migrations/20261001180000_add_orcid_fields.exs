defmodule Pnyx.Repo.Migrations.AddOrcidFields do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :orcid_id, :string
    end

    alter table(:authors) do
      add :orcid_id, :string
    end

    create unique_index(:users, [:orcid_id], where: "orcid_id IS NOT NULL")
    create unique_index(:authors, [:orcid_id], where: "orcid_id IS NOT NULL")

    create table(:orcid_profiles) do
      add :orcid_id, :string, null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :employments, :map, default: %{}
      add :affiliation_verified_at, :utc_datetime

      timestamps()
    end

    create unique_index(:orcid_profiles, [:orcid_id])
    create index(:orcid_profiles, [:user_id])
  end
end