defmodule Pnyx.Repo.Migrations.AddOidcFields do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :provider, :string
      add :provider_subject, :string
    end

    create unique_index(:users, [:provider, :provider_subject],
             where: "provider IS NOT NULL AND provider_subject IS NOT NULL"
           )
  end
end
