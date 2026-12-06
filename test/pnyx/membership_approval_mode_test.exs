defmodule Pnyx.MembershipApprovalModeTest do
  @moduledoc """
  The `:membership_approval_mode` feature flag (Wave 1 alpha).

  With the flag off (package default) `Oidc.membership_role/2` keeps the
  historical email-domain behavior. With the flag on, every registration
  lands `waiting_list` regardless of domain, and the matched domain
  travels as an informational signal for the approval worklist.

  `async: false` because these tests toggle a global application-env
  feature flag; ExUnit never runs a sync module concurrently with any
  other test, so the toggle cannot leak into another module.
  """

  use Pnyx.DataCase, async: false

  alias Pnyx.{Accounts, Oidc}
  alias Pnyx.Oidc.Provider

  setup do
    previous = Application.get_env(:pnyx, :feature_flags, %{})
    on_exit(fn -> Application.put_env(:pnyx, :feature_flags, previous) end)
    %{previous_flags: previous}
  end

  defp put_flag(flag, value) do
    current = Application.get_env(:pnyx, :feature_flags, %{})
    Application.put_env(:pnyx, :feature_flags, Map.put(current, flag, value))
  end

  describe "FeatureFlags defaults" do
    test "membership_approval_mode is off in the package default" do
      refute Pnyx.FeatureFlags.default_flags()[:membership_approval_mode]
    end
  end

  describe "membership_role/2 with :membership_approval_mode off" do
    test "keeps the historical domain-promotion behavior" do
      put_flag(:membership_approval_mode, false)
      provider = %Provider{email_domains: ["example.com"]}

      assert Oidc.membership_role(provider, "member@example.com") == "user"
      assert Oidc.membership_role(provider, "member@gmail.com") == "waiting_list"
    end

    test "still fails closed with no provider, no email, or no allowlist" do
      put_flag(:membership_approval_mode, false)

      assert Oidc.membership_role(nil, "member@example.com") == "waiting_list"
      assert Oidc.membership_role(%Provider{email_domains: ["example.com"]}, nil) == "waiting_list"
      assert Oidc.membership_role(%Provider{email_domains: []}, "member@example.com") ==
               "waiting_list"
    end
  end

  describe "membership_role/2 with :membership_approval_mode on" do
    test "sends every registration to waiting_list regardless of domain" do
      put_flag(:membership_approval_mode, true)
      provider = %Provider{email_domains: ["example.com"]}

      assert Oidc.membership_role(provider, "member@example.com") == "waiting_list"
      assert Oidc.membership_role(provider, "member@gmail.com") == "waiting_list"
      assert Oidc.membership_role(nil, "member@example.com") == "waiting_list"
      assert Oidc.membership_role(provider, nil) == "waiting_list"
    end

    test "matched_domain still reports the allowlisted domain as a signal" do
      put_flag(:membership_approval_mode, true)
      provider = %Provider{email_domains: ["example.com"]}

      assert Oidc.matched_domain(provider, "member@example.com") == "example.com"
      assert Oidc.matched_domain(provider, "member@Example.com") == "example.com"
      assert Oidc.matched_domain(provider, "member@gmail.com") == nil
      assert Oidc.matched_domain(nil, "member@example.com") == nil
      assert Oidc.matched_domain(provider, nil) == nil
    end
  end

  describe "the confirmation-time gate with :membership_approval_mode on" do
    test "a matching-domain registration still lands waiting_list" do
      put_flag(:membership_approval_mode, true)

      {:ok, _} =
        Oidc.create_provider(%{
          name: "approval-idp",
          issuer: "https://sso.example.com",
          client_id: "abc",
          email_domains: ["example.com"]
        })

      {:ok, %{user: user}} =
        Accounts.oidc_register_user(
          %{"provider_subject" => "sub-approval"},
          %{"name" => "Approval Member"},
          Oidc.get_provider_by_name("approval-idp"),
          nil
        )

      {:ok, user} =
        user
        |> Ecto.Changeset.change(email: "member@example.com")
        |> Pnyx.Repo.update()

      {:ok, confirmed} = Accounts.confirm_user_email(user)

      assert confirmed.role == "waiting_list"
      assert confirmed.email_confirmed_at
    end
  end
end
