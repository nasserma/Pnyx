defmodule Pnyx.Repo.Migrations.CreateOidcProviders do
  use Ecto.Migration

  def change do
    create table(:oidc_providers) do
      add :name, :string, null: false
      add :issuer, :string, null: false
      add :client_id, :string, null: false
      add :client_secret_env, :string
      add :scopes, {:array, :string}, default: ["openid", "email", "profile"]
      add :email_domains, {:array, :string}, default: []
      add :provider_type, :string, null: false, default: "standard"
      add :enabled, :boolean, default: true, null: false
      add :redirect_uri, :string

      timestamps()
    end

    create unique_index(:oidc_providers, [:name])
  end
end
