defmodule Pnyx.Oidc.Provider do
  @moduledoc """
  A configured OIDC/OAuth2 identity provider.

  The package is organization-agnostic: an instance configures which
  providers may sign up members (name, issuer, credentials, scope, and the
  email-domain allowlist that is the membership gate). ORCID is one
  configured instance with provider_type `:orcid`, which enables its
  extra employments capture; every other provider is a `:standard` OIDC
  relying party.

  Credentials live in configuration/env (never in the DB); rows exist so
  admins can enable, disable, and review providers, and so the
  email-domain gate is data rather than code.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @provider_types [:standard, :orcid]

  schema "oidc_providers" do
    field :name, :string
    field :issuer, :string
    field :client_id, :string
    field :client_secret_env, :string
    field :scopes, {:array, :string}, default: ["openid", "email", "profile"]
    field :email_domains, {:array, :string}, default: []
    field :provider_type, Ecto.Enum, values: @provider_types, default: :standard
    field :enabled, :boolean, default: true
    field :redirect_uri, :string

    timestamps()
  end

  def provider_types, do: @provider_types

  def changeset(provider, attrs) do
    provider
    |> cast(attrs, [
      :name,
      :issuer,
      :client_id,
      :client_secret_env,
      :scopes,
      :email_domains,
      :provider_type,
      :enabled,
      :redirect_uri
    ])
    |> validate_required([:name, :issuer, :client_id, :provider_type])
    |> validate_format(:name, ~r/^[a-z0-9]+(-[a-z0-9]+)*$/,
      message: "must be a lowercase kebab-case slug"
    )
    |> validate_issuer()
    |> unique_constraint(:name)
  end

  # The issuer points at the discovery root; scheme + host required,
  # userinfo/query fragments rejected.
  defp validate_issuer(changeset) do
    validate_change(changeset, :issuer, fn :issuer, issuer ->
      case URI.new(issuer) do
        {:ok, %URI{scheme: scheme, host: host, path: path}}
        when scheme in ["http", "https"] and is_binary(host) and host != "" and path in [nil, "", "/"] ->
          []

        _ ->
          [issuer: "must be a bare origin, e.g. https://id.example.com"]
      end
    end)
  end
end
