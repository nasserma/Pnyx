defmodule Pnyx.Oidc.Profile do
  @moduledoc """
  Behaviour for provider-specific profile capture inside the generic OIDC
  flow.

  No provider email is trusted. For EVERY provider type the exchange
  captures only the `sub` (plus an optional display name); the member
  then completes an email manually on the account-completion surface
  and confirms it with a six-digit code (see `Pnyx.Accounts`).
  The `:orcid` type keeps its special extras: the /read-limited
  employments fetch, the OrcidProfile cache, affiliation recording,
  and the iD-format regex.
  """

  @callback exchange(provider :: map(), params :: map()) ::
              {:ok, %{subject: String.t(), name: String.t() | nil, extras: map() | nil}}
              | {:error, term}

  @callback capture_extras(provider :: map(), profile :: map()) :: map()

  def exchange(provider, params) do
    impl(provider).exchange(provider, params)
  end

  def capture_extras(provider, profile) do
    impl(provider).capture_extras(provider, profile)
  end

  defp impl(%{provider_type: :orcid}), do: Pnyx.Oidc.Profile.Orcid
  defp impl(_), do: Pnyx.Oidc.Profile.Standard
end

defmodule Pnyx.Oidc.Profile.Standard do
  @moduledoc """
  Standard OIDC profile: token exchange, then the `sub` and an optional
  display name from the ID token payload. No email is captured here —
  email completion is manual for every provider (see the behaviour's
  moduledoc).
  """

  @behaviour Pnyx.Oidc.Profile

  require Logger

  @impl true
  def exchange(_provider, %{
        token_endpoint: token_endpoint,
        code: code,
        client_id: client_id,
        client_secret: client_secret,
        redirect_uri: redirect_uri
      }) do
    options =
      [
        url: token_endpoint,
        form: %{
          "client_id" => client_id,
          "client_secret" => client_secret,
          "grant_type" => "authorization_code",
          "code" => code,
          "redirect_uri" => redirect_uri
        },
        headers: [{"accept", "application/json"}]
      ] ++ Application.get_env(:pnyx, :oidc_req_options, [])

    case Req.post(options) do
      {:ok, %Req.Response{status: 200, body: %{"sub" => sub} = token}} when is_binary(sub) ->
        name = token["name"] || token["preferred_username"]
        {:ok, %{subject: sub, name: name, extras: %{id_token: token["id_token"], access_token: token["access_token"]}}}

      {:ok, %Req.Response{status: status, body: body}} ->
        Logger.warning("OIDC token exchange failed: status=#{status} body=#{inspect(body)}")
        {:error, :token_exchange_failed}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def capture_extras(_provider, profile), do: profile
end
