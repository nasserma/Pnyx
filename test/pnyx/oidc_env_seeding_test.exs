defmodule Pnyx.OidcEnvSeedingTest do
  @moduledoc """
  Provider seeding reads the redirect URI and the scopes from the deployment
  environment, on create and on the update of an existing row. A fresh
  instance seeded the orcid row with a NULL redirect URI and the wrong scope
  set, so the first sign-in hit the provider's invalid_request page; these
  tests pin the environment contract that replaced it.
  """
  # Not async: seeding reads the global system environment, so the tests
  # serialize and restore every variable they touch.
  use Pnyx.DataCase, async: false

  alias Pnyx.Oidc
  alias Pnyx.Oidc.Provider

  @env_vars ~w(OIDC_PROVIDERS ORCID_CALLBACK_URL ORCID_SCOPES ORCID_CLIENT_SECRET)

  setup do
    previous = Map.new(@env_vars, fn name -> {name, System.get_env(name)} end)
    previous_client = Application.get_env(:pnyx, :orcid_client_id)

    on_exit(fn ->
      Enum.each(previous, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)

      if previous_client do
        Application.put_env(:pnyx, :orcid_client_id, previous_client)
      else
        Application.delete_env(:pnyx, :orcid_client_id)
      end
    end)

    # The legacy path is selected by the configured client id, which
    # config/runtime.exs reads from ORCID_CLIENT_ID in dev and prod.
    Application.put_env(:pnyx, :orcid_client_id, "test-client-id")
    System.delete_env("OIDC_PROVIDERS")
    :ok
  end

  defp seed_orcid_env(callback, scopes \\ nil) do
    System.put_env("ORCID_CALLBACK_URL", callback)

    case scopes do
      nil -> System.delete_env("ORCID_SCOPES")
      value -> System.put_env("ORCID_SCOPES", value)
    end
  end

  describe "the legacy ORCID row" do
    test "stores ORCID_CALLBACK_URL and a comma-separated ORCID_SCOPES on create" do
      seed_orcid_env("https://pnyx.example.test/auth/orcid/callback", "openid, /authenticate")

      Oidc.ensure_seeded()

      provider = Oidc.get_provider_by_name("orcid")
      assert provider.redirect_uri == "https://pnyx.example.test/auth/orcid/callback"
      assert provider.scopes == ["openid", "/authenticate"]
    end

    test "accepts space-separated scopes" do
      seed_orcid_env("https://pnyx.example.test/auth/orcid/callback", "openid /authenticate")

      Oidc.ensure_seeded()

      assert Oidc.get_provider_by_name("orcid").scopes == ["openid", "/authenticate"]
    end

    test "unset scopes fall back to the set the pilot runs with" do
      seed_orcid_env("https://pnyx.example.test/auth/orcid/callback")

      Oidc.ensure_seeded()

      assert Oidc.get_provider_by_name("orcid").scopes == ["openid", "/authenticate"]
    end

    test "a blank variable is treated as unset, never stored as an empty value" do
      seed_orcid_env("   ", "  ")

      Oidc.ensure_seeded()

      provider = Oidc.get_provider_by_name("orcid")
      assert is_nil(provider.redirect_uri)
      assert provider.scopes == ["openid", "/authenticate"]
    end

    test "the update of an existing row writes the scopes and the redirect URI" do
      {:ok, _} =
        Oidc.create_provider(%{
          name: "orcid",
          issuer: "https://orcid.org",
          client_id: "old-client",
          client_secret_env: "ORCID_CLIENT_SECRET",
          provider_type: "orcid",
          email_domains: [],
          scopes: ["/read-limited"],
          redirect_uri: nil
        })

      seed_orcid_env("https://pnyx.example.test/auth/orcid/callback", "openid /authenticate")

      Oidc.ensure_seeded()

      provider = Oidc.get_provider_by_name("orcid")
      assert provider.redirect_uri == "https://pnyx.example.test/auth/orcid/callback"
      assert provider.scopes == ["openid", "/authenticate"]
    end

    test "a blank redirect URI on update leaves the stored value in place" do
      {:ok, _} =
        Oidc.create_provider(%{
          name: "orcid",
          issuer: "https://orcid.org",
          client_id: "old-client",
          client_secret_env: "ORCID_CLIENT_SECRET",
          provider_type: "orcid",
          email_domains: [],
          redirect_uri: "https://kept.example.test/auth/orcid/callback"
        })

      seed_orcid_env("")

      Oidc.ensure_seeded()

      assert Oidc.get_provider_by_name("orcid").redirect_uri ==
               "https://kept.example.test/auth/orcid/callback"
    end
  end

  describe "an OIDC_PROVIDERS entry" do
    defp json_provider(redirect_uri, scopes) do
      Jason.encode!([
        %{
          "name" => "idp",
          "issuer" => "https://sso.idp.example",
          "client_id" => "cid",
          "client_secret_env" => "IDP_CLIENT_SECRET",
          "email_domains" => [],
          "scopes" => scopes,
          "redirect_uri" => redirect_uri
        }
      ])
    end

    test "writes redirect_uri and scopes on create" do
      System.put_env(
        "OIDC_PROVIDERS",
        json_provider("https://pnyx.example.test/auth/oidc/idp/callback", ["openid", "email"])
      )

      Oidc.ensure_seeded()

      provider = Oidc.get_provider_by_name("idp")
      assert provider.redirect_uri == "https://pnyx.example.test/auth/oidc/idp/callback"
      assert provider.scopes == ["openid", "email"]
    end

    test "writes both on the update of an existing row" do
      System.put_env(
        "OIDC_PROVIDERS",
        json_provider("https://old.example.test/auth/oidc/idp/callback", ["openid"])
      )

      Oidc.ensure_seeded()

      System.put_env(
        "OIDC_PROVIDERS",
        json_provider("https://new.example.test/auth/oidc/idp/callback", ["openid", "profile"])
      )

      Oidc.ensure_seeded()

      provider = Oidc.get_provider_by_name("idp")
      assert provider.redirect_uri == "https://new.example.test/auth/oidc/idp/callback"
      assert provider.scopes == ["openid", "profile"]
    end

    test "a blank redirect_uri is treated as unset on create" do
      System.put_env("OIDC_PROVIDERS", json_provider("  ", ["openid"]))

      Oidc.ensure_seeded()

      assert is_nil(Oidc.get_provider_by_name("idp").redirect_uri)
    end
  end
end
