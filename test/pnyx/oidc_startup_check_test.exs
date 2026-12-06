defmodule Pnyx.OidcStartupCheckTest do
  @moduledoc """
  Owner ruling 2026-12-05: the application start runs
  `Pnyx.Oidc.verify_seeded!/0`, which raises when the environment
  names a sign-in provider and the provider table holds none, and when a
  registered provider cannot yield a usable redirect URI (none at all, or
  one on the provider's own host). Boots that name no provider pass through
  untouched.
  """
  # Not async: the check reads OIDC_PROVIDERS from the (global) system
  # environment, so the tests serialize behind it and restore on exit.
  use Pnyx.DataCase, async: false

  alias Pnyx.Oidc
  alias Pnyx.Oidc.Provider
  alias Pnyx.Repo

  @redirect_uri "https://pnyx.boot.example/auth/oidc/boot-idp/callback"

  @provider %{
    "name" => "boot-idp",
    "issuer" => "https://sso.boot.example",
    "client_id" => "cid",
    "client_secret_env" => "BOOT_IDP_CLIENT_SECRET",
    "redirect_uri" => @redirect_uri
  }

  setup do
    previous = System.get_env("OIDC_PROVIDERS")
    previous_base_url = Application.get_env(:pnyx, :base_url)

    on_exit(fn ->
      if previous do
        System.put_env("OIDC_PROVIDERS", previous)
      else
        System.delete_env("OIDC_PROVIDERS")
      end

      if previous_base_url do
        Application.put_env(:pnyx, :base_url, previous_base_url)
      else
        Application.delete_env(:pnyx, :base_url)
      end
    end)

    # A stored row must never borrow the provider's host for its callback.
    Application.delete_env(:pnyx, :base_url)
    :ok
  end

  test "raises when a provider is configured but none is registered" do
    System.put_env("OIDC_PROVIDERS", Jason.encode!([@provider]))

    assert Oidc.providers_configured?()
    assert Oidc.list_providers() == []

    assert_raise RuntimeError,
                 ~r/names a sign-in provider but the provider table holds none/,
                 fn ->
                   Oidc.verify_seeded!()
                 end
  end

  test "passes when the configured provider is registered with a redirect URI" do
    System.put_env("OIDC_PROVIDERS", Jason.encode!([@provider]))
    {:ok, _} = Oidc.create_provider(@provider)

    assert Oidc.verify_seeded!() == :ok
  end

  test "passes when BASE_URL derives a redirect URI off the provider's host" do
    attrs = Map.delete(@provider, "redirect_uri")
    System.put_env("OIDC_PROVIDERS", Jason.encode!([attrs]))
    {:ok, _} = Oidc.create_provider(attrs)
    Application.put_env(:pnyx, :base_url, "https://pnyx.boot.example")

    assert Oidc.verify_seeded!() == :ok
  end

  test "raises when the redirect URI would be on the issuer's own host" do
    attrs = Map.delete(@provider, "redirect_uri")
    System.put_env("OIDC_PROVIDERS", Jason.encode!([attrs]))
    {:ok, _} = Oidc.create_provider(attrs)

    assert_raise RuntimeError, ~r/would send the provider the redirect URI/, fn ->
      Oidc.verify_seeded!()
    end
  end

  test "raises when the stored row yields no usable redirect URI" do
    # A row the changeset would refuse (a malformed issuer), inserted raw: the
    # boot check is the last line of defence, so it must refuse this too.
    %Provider{
      name: "boot-broken",
      issuer: "not a url",
      client_id: "cid",
      provider_type: :standard,
      enabled: true
    }
    |> Repo.insert!()

    System.put_env(
      "OIDC_PROVIDERS",
      Jason.encode!([%{"name" => "boot-broken", "issuer" => "not a url", "client_id" => "cid"}])
    )

    assert_raise RuntimeError, ~r/has no usable redirect URI/, fn ->
      Oidc.verify_seeded!()
    end
  end

  test "passes when no provider is configured, as in development and test boots" do
    System.delete_env("OIDC_PROVIDERS")

    refute Oidc.providers_configured?()
    assert Oidc.verify_seeded!() == :ok
  end
end
