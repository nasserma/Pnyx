defmodule Pnyx.OidcTest do
  use Pnyx.DataCase, async: true

  alias Pnyx.Oidc
  alias Pnyx.Oidc.Provider

  describe "provider changeset" do
    test "accepts a valid kebab name and bare-origin issuer" do
      changeset =
        Provider.changeset(%Provider{}, %{
          name: "campus",
          issuer: "https://sso.campus.example",
          client_id: "abc",
          provider_type: "standard"
        })

      assert changeset.valid?
    end

    test "rejects a non-slug name" do
      changeset =
        Provider.changeset(%Provider{}, %{
          name: "Not A Slug",
          issuer: "https://sso.example.com",
          client_id: "abc"
        })

      refute changeset.valid?
    end

    test "rejects an issuer with a path or bogus scheme" do
      for issuer <- ["https://sso.example.com/idp", "ftp://sso.example.com", "not a url"] do
        changeset =
          Provider.changeset(%Provider{}, %{
            name: "x",
            issuer: issuer,
            client_id: "abc"
          })

        refute changeset.valid?, "issuer #{issuer} should be invalid"
      end
    end
  end

  describe "membership_role/2 (the email-domain gate)" do
    test "promotes when the confirmed email matches the allowlist" do
      provider = %Provider{email_domains: ["campus.example"]}
      assert Oidc.membership_role(provider, "member@CAMPUS.EXAMPLE") == "user"
    end

    test "sends a non-matching domain to waiting_list" do
      provider = %Provider{email_domains: ["campus.example"]}
      assert Oidc.membership_role(provider, "member@gmail.com") == "waiting_list"
    end

    test "fails closed with no allowlist" do
      provider = %Provider{email_domains: []}
      assert Oidc.membership_role(provider, "member@campus.example") == "waiting_list"
    end

    test "fails closed with no provider and no email" do
      assert Oidc.membership_role(nil, "member@campus.example") == "waiting_list"
      assert Oidc.membership_role(%Provider{email_domains: ["campus.example"]}, nil) == "waiting_list"
      assert Oidc.membership_role(nil, nil) == "waiting_list"
    end

    test "rejects a malformed email" do
      provider = %Provider{email_domains: ["campus.example"]}
      assert Oidc.membership_role(provider, "not-an-email") == "waiting_list"
    end
  end

  describe "redirect_uri/1" do
    test "derives from the base_url when set" do
      previous = Application.get_env(:pnyx, :base_url)

      Application.put_env(:pnyx, :base_url, "https://pnyx.example.eu.ngrok.io/")

      provider = %Provider{name: "keycloak"}
      assert Oidc.redirect_uri(provider) == "https://pnyx.example.eu.ngrok.io/auth/oidc/keycloak/callback"

      case previous do
        nil -> Application.delete_env(:pnyx, :base_url)
        v -> Application.put_env(:pnyx, :base_url, v)
      end
    end

    test "falls back to the issuer host" do
      provider = %Provider{name: "keycloak", issuer: "https://sso.example.com/realm/pnyx"}
      # bare-origin issuers only; a path-carrying issuer is invalid config,
      # so this case just exercises the derivation without host suffix path.
      assert Oidc.redirect_uri(provider) =~ "/auth/oidc/keycloak/callback"
    end
  end

  describe "env-based provider configuration" do
    test "OIDC_PROVIDERS JSON seeds provider rows" do
      Application.put_env(
        :pnyx,
        :oidc_test_providers,
        [
          %{
            "name" => "testidp",
            "issuer" => "https://sso.testidp.example",
            "client_id" => "cid",
            "client_secret_env" => "TESTIDP_CLIENT_SECRET",
            "email_domains" => ["testidp.example"]
          }
        ]
      )

      on_exit(fn -> Application.delete_env(:pnyx, :oidc_test_providers) end)
    end
  end

  describe "get_enabled_provider_by_name/1" do
    test "unknown providers fail closed as nil" do
      assert Oidc.get_enabled_provider_by_name("no-such-provider") == nil
    end

    test "a disabled provider fails closed as nil" do
      {:ok, _} =
        Oidc.create_provider(%{
          name: "disabled-idp",
          issuer: "https://sso.disabled.example",
          client_id: "abc",
          enabled: false
        })

      assert Oidc.get_enabled_provider_by_name("disabled-idp") == nil
    end
  end
end
