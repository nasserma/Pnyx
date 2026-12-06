defmodule Pnyx.Oidc.Profile.Orcid do
  @moduledoc """
  ORCID implementation of the generic OIDC profile behaviour: OAuth2
  token exchange returning the ORCID iD as the subject, and the public
  employments section cached in `OrcidProfile` at signup. Employments are
  advisory only; the email-domain gate decides roles.
  """

  @behaviour Pnyx.Oidc.Profile

  require Logger

  alias Pnyx.Orcid.OrcidAPI

  @impl true
  def exchange(_provider, %{code: code, client_id: client_id, client_secret: client_secret, redirect_uri: redirect_uri}) do
    case OrcidAPI.exchange_code(code, client_id, client_secret, redirect_uri) do
      {:ok, %{orcid_id: orcid_id, name: name, access_token: token}} ->
        {:ok, %{subject: orcid_id, name: name, extras: %{access_token: token}}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def capture_extras(provider, %{subject: orcid_id, extras: %{access_token: token}} = profile)
      when is_binary(token) do
    employments =
      case OrcidAPI.fetch_employments(token, orcid_id) do
        {:ok, employments} -> employments
        {:error, reason} ->
          # Advisory fetch: never blocks authentication or registration.
          Logger.warning("ORCID employments fetch failed: #{reason}")
          []
      end

    %{profile | extras: %{orcid_id: orcid_id, employments: employments, provider_name: provider.name}}
  end

  def capture_extras(provider, %{subject: orcid_id} = profile) do
    %{profile | extras: %{orcid_id: orcid_id, employments: [], provider_name: provider.name}}
  end
end
