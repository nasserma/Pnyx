defmodule Pnyx.Oidc do
  @moduledoc """
  The generic OIDC provider context: provider registry, discovery
  caching, and the membership gate.

  Membership rule (owner ruling): anyone may self-signup with verified
  external credentials; admins never create accounts (they may disable
  or modify). Admission runs at email-confirmation time
  (`membership_role/2`) with two modes:

  - Default (`:membership_approval_mode` off): a signup becomes a full
    "user" only when the confirmed email's domain is on the provider's
    `email_domains` allowlist; every other signup lands in
    `waiting_list` pending review.
  - Approval mode (`:membership_approval_mode` on): EVERY registration
    lands `waiting_list` regardless of domain — admission is entirely
    an operator decision on the `/admin/approvals` worklist, and the
    matched allowlisted domain travels only as an informational
    signal on the worklist.

  Both modes fail closed: a nil email or a provider with no configured
  domains can never promote directly.
  """

  import Ecto.Query, warn: false
  alias Pnyx.Repo
  alias Pnyx.Oidc.Provider
  alias Pnyx.Cache
  alias Pnyx.FeatureFlags

  ## Providers

  def list_providers do
    Repo.all(from p in Provider, order_by: p.name)
  end

  @doc "Configured and enabled providers, for the login UI."
  def list_enabled_providers do
    Repo.all(from p in Provider, where: p.enabled, order_by: p.name)
  end

  @doc """
  Finds an enabled provider by its URL slug. Disabled and unknown
  providers fail closed identically: the caller must not distinguish.
  """
  @spec get_enabled_provider_by_name(String.t()) :: Provider.t() | nil
  def get_enabled_provider_by_name(name) do
    Repo.one(from p in Provider, where: p.name == ^name and p.enabled)
  end

  def get_provider!(id), do: Repo.get!(Provider, id)

  def get_provider_by_name(name), do: Repo.get_by(Provider, name: name)

  def create_provider(attrs) do
    %Provider{}
    |> Provider.changeset(attrs)
    |> Repo.insert()
  end

  def update_provider(%Provider{} = provider, attrs) do
    provider
    |> Provider.changeset(attrs)
    |> Repo.update()
  end

  def delete_provider(%Provider{} = provider), do: Repo.delete(provider)

  @doc """
  Idempotently ensures provider rows exist for configured providers,
  seeding from OIDC_PROVIDERS env JSON or the legacy ORCID_* vars.
  Used at boot/seeding time, not per request.
  """
  def ensure_seeded do
    case providers_from_env() do
      [] -> ensure_legacy_orcid()
      providers -> ensure_each(providers)
    end
  end

  @doc """
  True when the environment names a sign-in provider: the
  `OIDC_PROVIDERS` JSON list holds at least one well-formed entry, or
  the legacy `ORCID_*` configuration is present. Development and test
  boots name none, so the startup check below leaves them alone.
  """
  @spec providers_configured?() :: boolean()
  def providers_configured? do
    providers_from_env() != [] or legacy_orcid_configured?()
  end

  @doc """
  Startup check (owner ruling 2026-12-05): raises when the environment
  names a sign-in provider and the provider table holds none, so a
  deployment that skipped the seeding step fails at boot instead of
  serving a sign-in page that cannot work. Returns `:ok` when no
  provider is configured or when the table holds one.

  The check reads the provider table, so it cannot run in
  `config/runtime.exs` with the other required-variable checks: it runs
  once in the application start sequence, right after the repository
  is up.
  """
  @spec verify_seeded!() :: :ok
  def verify_seeded! do
    providers = list_providers()

    if providers_configured?() and providers == [] do
      raise """
      The environment names a sign-in provider but the provider table holds none.
      The provider seeding step was skipped. Run it before boot:
          bin/pnyx eval 'Pnyx.Release.seed_sign_in()'
      """
    end

    providers
    |> Enum.filter(& &1.enabled)
    |> Enum.each(&verify_redirect_uri!/1)

    :ok
  end

  # Every enabled provider must be able to hand its provider a redirect URI
  # this instance controls. A nil URI, or one on the provider's own host,
  # can never match what is registered at the provider: the operator hit
  # exactly that failure on a fresh instance (the issuer-host fallback put
  # the provider's host in the redirect_uri), so boot refuses instead of
  # serving a login page that cannot complete.
  defp verify_redirect_uri!(%Provider{} = provider) do
    uri = redirect_uri(provider)

    cond do
      not usable_uri?(uri) ->
        raise """
        The sign-in provider "#{provider.name}" has no usable redirect URI: none is stored
        on its row and none can be derived. Set ORCID_CALLBACK_URL (legacy ORCID path),
        BASE_URL, or the "redirect_uri" key of that provider's OIDC_PROVIDERS entry, then
        re-run the provider seeding step:
            bin/pnyx eval 'Pnyx.Release.seed_sign_in()'
        """

      same_host?(uri, provider.issuer) ->
        raise """
        The sign-in provider "#{provider.name}" would send the provider the redirect URI
        #{uri}, which is on the provider's own host (#{provider.issuer}). No provider can
        redirect back to itself, so that URI can never match what is registered. Set
        ORCID_CALLBACK_URL (legacy ORCID path), BASE_URL, or the "redirect_uri" key of
        that provider's OIDC_PROVIDERS entry to this instance's address, then re-run the
        provider seeding step:
            bin/pnyx eval 'Pnyx.Release.seed_sign_in()'
        """

      true ->
        :ok
    end
  end

  # A derived URI can be a string with no host (a malformed issuer), which is
  # as unusable as a nil one and takes the same refusal.
  defp usable_uri?(uri_string) when is_binary(uri_string) do
    case URI.new(uri_string) do
      {:ok, %URI{host: host}} when is_binary(host) and host != "" -> true
      _ -> false
    end
  end

  defp usable_uri?(_uri), do: false

  defp same_host?(uri_string, issuer) do
    with {:ok, %URI{host: host}} when is_binary(host) <- URI.new(uri_string),
         {:ok, %URI{host: issuer_host}} when is_binary(issuer_host) <- URI.new(issuer) do
      String.downcase(host) == String.downcase(issuer_host)
    else
      _ -> false
    end
  end

  defp ensure_each(providers) do
    Enum.each(providers, fn attrs ->
      case get_provider_by_name(attrs["name"]) do
        nil ->
          create_provider(attrs)

        %Provider{} = existing ->
          update_provider(existing, update_attrs(attrs))
      end
    end)
  end

  # The update of an existing row writes every key the environment drives,
  # scopes and the redirect URI included, so a row seeded before those keys
  # existed (or seeded by an older release) is brought in line instead of
  # keeping a NULL redirect URI. A key the environment leaves unset is NOT
  # written: a redirect URI already stored survives a re-seed, so dropping
  # the variable cannot silently un-fix a working row.
  defp update_attrs(attrs) do
    %{
      "issuer" => attrs["issuer"],
      "client_id" => attrs["client_id"],
      "client_secret_env" => attrs["client_secret_env"],
      "email_domains" => attrs["email_domains"],
      "scopes" => attrs["scopes"]
    }
    |> maybe_put("redirect_uri", attrs["redirect_uri"])
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  # Backward compatibility for deployments using the legacy ORCID_* env
  # vars: they seed the same "orcid" Provider entry the generic flow reads.
  defp legacy_orcid_configured? do
    not is_nil(Application.get_env(:pnyx, :orcid_client_id))
  end

  # The legacy ORCID row takes its redirect URI from ORCID_CALLBACK_URL and
  # its scopes from ORCID_SCOPES (space or comma separated). Both are written
  # on create and on the update of an existing row. Unset scopes fall back to
  # the set the pilot runs with: `openid` for the token exchange and
  # `/authenticate` for the ORCID iD. The employments capture needs
  # `/read-limited`, but it is an advisory extra that degrades to an empty
  # list (Pnyx.Oidc.Profile.Orcid.capture_extras/2), never a blocker,
  # so it is not in the default set.
  @orcid_default_scopes ["openid", "/authenticate"]

  defp ensure_legacy_orcid do
    if legacy_orcid_configured?() do
      ensure_each([
        %{
          "name" => "orcid",
          "issuer" => Application.get_env(:pnyx, :orcid_base_url, "https://orcid.org"),
          "client_id" => Application.get_env(:pnyx, :orcid_client_id),
          "client_secret_env" => "ORCID_CLIENT_SECRET",
          "provider_type" => "orcid",
          "email_domains" => [],
          "scopes" => orcid_scopes_from_env(),
          "redirect_uri" => env_value("ORCID_CALLBACK_URL"),
          "enabled" => true
        }
      ])
    end
  end

  defp orcid_scopes_from_env do
    case env_value("ORCID_SCOPES") do
      nil ->
        @orcid_default_scopes

      raw ->
        case String.split(raw, [",", " ", "\t"], trim: true) do
          [] -> @orcid_default_scopes
          scopes -> scopes
        end
    end
  end

  # A blank variable is treated as unset, never stored as "".
  defp env_value(name) do
    case System.get_env(name) do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> nil
          trimmed -> trimmed
        end

      _ ->
        nil
    end
  end

  # Providers configured through JSON env: a list of objects each with
  # name/issuer/client_id/client_secret (or client_secret_env), and optional
  # email_domains, scopes, provider_type, enabled, and redirect_uri. The
  # redirect_uri must be this instance's callback address
  # (https://<instance-host>/auth/oidc/<name>/callback); when it is absent
  # the URI is derived from BASE_URL, and boot refuses a provider whose URI
  # would land on the provider's own host. Both scopes and redirect_uri are
  # written on create and on the update of an existing row. Malformed
  # entries are skipped rather than crashing boot.
  defp providers_from_env do
    with raw when is_binary(raw) <- System.get_env("OIDC_PROVIDERS"),
         {:ok, decoded} <- Jason.decode(raw),
         true <- is_list(decoded) do
      decoded
      |> Enum.filter(&map?/1)
      |> Enum.map(&normalize_env_provider/1)
      |> Enum.reject(&is_nil/1)
    else
      _ -> []
    end
  end

  defp map?(%{}), do: true
  defp map?(_), do: false

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_value), do: nil

  defp normalize_env_provider(%{} = raw) do
    with name when is_binary(name) and name != "" <- raw["name"],
         issuer when is_binary(issuer) and issuer != "" <- raw["issuer"],
         client_id when is_binary(client_id) and client_id != "" <- raw["client_id"] do
      secret_env =
        raw["client_secret_env"] ||
          "OIDC_#{String.upcase(String.replace(name, "-", "_"))}_CLIENT_SECRET"

      %{
        "name" => String.downcase(String.replace(name, "_", "-")),
        "issuer" => issuer,
        "client_id" => client_id,
        "client_secret_env" => secret_env,
        "email_domains" => List.wrap(raw["email_domains"] || []),
        "provider_type" => raw["provider_type"] || "standard",
        "scopes" => List.wrap(raw["scopes"] || ["openid", "email", "profile"]),
        "redirect_uri" => blank_to_nil(raw["redirect_uri"]),
        "enabled" => Map.get(raw, "enabled", true)
      }
    else
      _ ->
        nil
    end
  end

  ## Discovery

  @doc """
  Authorization/token/userinfo endpoints for a provider, from
  discovery (cached 6h), with the provider's optional config override.
  """
  @spec endpoints(Provider.t()) ::
          {:ok, %{authorize: String.t(), token: String.t(), userinfo: String.t() | nil}}
          | {:error, String.t()}
  def endpoints(%Provider{issuer: issuer} = provider) do
    Cache.fetch({:oidc_discovery, provider.name}, :timer.hours(6), fn ->
      discover(issuer, provider)
    end)
  end

  defp discover(issuer, provider) do
    case Req.get("#{trim_slash(issuer)}/.well-known/openid-configuration") do
      {:ok, %Req.Response{status: 200, body: %{"authorization_endpoint" => ae} = body}}
      when is_binary(ae) and ae != "" ->
        {:ok,
         %{
           authorize: body["authorization_endpoint"],
           token: body["token_endpoint"],
           userinfo: body["userinfo_endpoint"],
           scopes_supported: body["scopes_supported"]
         }}

      # Non-discovery providers: fall back to well-known ORCID/oauth2 paths
      # overridden from env on the Provider row.
      {:ok, %Req.Response{status: status}} ->
        {:error, "discovery failed with status #{status} for #{issuer}"}

      {:error, reason} ->
        {:error, "discovery request failed for #{provider.name}: #{inspect(reason)}"}
    end
  end

  ## Client secret resolution

  @doc """
  Resolves the provider's client secret from env.
  """
  @spec client_secret(Provider.t()) :: String.t() | nil
  def client_secret(%Provider{client_secret_env: env}) when is_binary(env) do
    case System.get_env(env) do
      secret when is_binary(secret) and secret != "" -> secret
      _ -> nil
    end
  end

  def client_secret(_provider), do: nil

  @doc """
  Redirect URI for a provider: the stored override, else derived from
  the endpoint base and the provider name.
  """
  @spec redirect_uri(Provider.t()) :: String.t() | nil
  def redirect_uri(%Provider{redirect_uri: uri}) when is_binary(uri) and uri != "", do: uri

  def redirect_uri(%Provider{name: name, issuer: issuer}) do
    base = Application.get_env(:pnyx, :base_url)

    case {base, issuer} do
      {base, _} when is_binary(base) and base != "" ->
        "#{String.trim_trailing(base, "/")}/auth/oidc/#{name}/callback"

      {_, issuer} when is_binary(issuer) ->
        # A malformed issuer yields nil rather than raising: the startup check
        # turns that into a message naming the provider and the variable to
        # set, which a raw URI.Error from the derivation would not.
        case URI.new(issuer) do
          {:ok, %URI{scheme: scheme, host: host}} when is_binary(host) and host != "" ->
            "#{scheme}://#{host}/auth/oidc/#{name}/callback"

          _ ->
            nil
        end

      _ ->
        nil
    end
  end

  ## Membership gate

  @doc """
  The domain of `email` when it is on the provider's `email_domains`
  allowlist, else `nil`.

  Informational signal only: it records WHY a registration would have
  been promoted, and the approval worklist surfaces it. Membership is
  never granted from this value directly.
  """
  @spec matched_domain(Provider.t() | nil, String.t() | nil) :: String.t() | nil
  def matched_domain(%Provider{email_domains: domains}, email)
      when is_list(domains) and is_binary(email) do
    case String.split(String.downcase(email), "@", parts: 2) do
      [_local, domain] when is_binary(domain) and domain != "" ->
        if domain in Enum.map(domains, &String.downcase/1), do: domain, else: nil

      _ ->
        nil
    end
  end

  def matched_domain(_provider, _email), do: nil

  @doc """
  The membership gate at email-confirmation time.

  With `:membership_approval_mode` off (the package default) this keeps
  the historical email-domain behavior: `user` when the confirmed
  email's domain is on the provider's allowlist, else `waiting_list`.
  With the flag on, EVERY registration lands `waiting_list` regardless
  of domain — admission becomes an operator decision on the approval
  worklist, and the matched domain travels as an informational signal.

  Fail closed: a nil email or a provider without any configured domains
  can never promote directly.
  """
  @spec membership_role(Provider.t() | nil, String.t() | nil) :: binary()
  def membership_role(provider, email) do
    cond do
      FeatureFlags.enabled?(:membership_approval_mode) -> "waiting_list"
      matched_domain(provider, email) -> "user"
      true -> "waiting_list"
    end
  end

  defp trim_slash(issuer), do: String.trim_trailing(issuer, "/")
end
