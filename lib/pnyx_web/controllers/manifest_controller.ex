defmodule PnyxWeb.ManifestController do
  @moduledoc """
  Serves `/manifest.webmanifest`.

  The base manifest is the static file in `priv/static`; this controller adds
  the one field that must follow the instance's configuration:
  `auth_hosts`, the hosts of the enabled sign-in providers.

  The provider's issuer host stands in for the provider's host: no discovery
  request runs here, so a provider outage can never break the manifest, and
  the value is the same for the standard providers, whose authorization
  endpoint lives on the issuer host. A provider whose issuer is not a
  parsable https-style address is skipped rather than served.

  The Pnyx Participate app reads `auth_hosts` from the descriptor and keeps
  the sign-in round trip of exactly those hosts inside the app, so a member
  signs in without leaving the app.
  """

  use PnyxWeb, :controller

  alias Pnyx.Oidc
  alias Pnyx.Oidc.Provider

  def show(conn, _params) do
    manifest =
      base_manifest()
      |> Map.put("auth_hosts", auth_hosts())

    conn
    |> put_resp_header("content-type", "application/manifest+json")
    |> send_resp(200, Jason.encode!(manifest))
  end

  defp base_manifest do
    path = Path.join(:code.priv_dir(:pnyx), "static/manifest.webmanifest")

    path
    |> File.read!()
    |> Jason.decode!()
  end

  defp auth_hosts do
    Oidc.list_enabled_providers()
    |> Enum.map(&issuer_host/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp issuer_host(%Provider{issuer: issuer}) when is_binary(issuer) do
    case URI.parse(issuer) do
      %{host: host} when is_binary(host) and host != "" -> host
      _ -> nil
    end
  end

  defp issuer_host(_provider), do: nil
end
