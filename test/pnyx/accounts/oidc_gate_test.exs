defmodule Pnyx.Accounts.OidcGateTest do
  use Pnyx.DataCase, async: true

  alias Pnyx.{Accounts, Oidc}
  alias Pnyx.Accounts.User

  describe "the confirmation-time membership gate" do
    test "a user linked to a provider earns the user role when the confirmed email matches the domain allowlist" do
      {:ok, _} =
        Oidc.create_provider(%{
          name: "allowlist-idp",
          issuer: "https://sso.example.com",
          client_id: "abc",
          email_domains: ["example.com"]
        })

      {:ok, %{user: user}} =
        Accounts.oidc_register_user(
          %{"provider_subject" => "sub-1"},
          %{"name" => "Member One"},
          Oidc.get_provider_by_name("allowlist-idp"),
          nil
        )

      # Registration never grants membership; the gate decides at confirmation.
      assert user.role == "waiting_list"
      assert is_nil(user.email_confirmed_at)

      # The email lands later and confirms with a matching domain:
      {:ok, user} =
        user
        |> Ecto.Changeset.change(email: "member@example.com")
        |> Pnyx.Repo.update()

      {:ok, confirmed} = Accounts.confirm_user_email(user)

      assert confirmed.role == "user"
      assert confirmed.email_confirmed_at
    end

    test "a user whose confirmed email is off the allowlist lands in waiting_list" do
      {:ok, _} =
        Oidc.create_provider(%{
          name: "narrow-idp",
          issuer: "https://sso.narrow.example",
          client_id: "abc",
          email_domains: ["narrow.example"]
        })

      {:ok, %{user: user}} =
        Accounts.oidc_register_user(
          %{"provider_subject" => "sub-2"},
          %{"name" => "Member Two"},
          Oidc.get_provider_by_name("narrow-idp"),
          nil
        )

      {:ok, user} =
        user
        |> Ecto.Changeset.change(email: "member@gmail.com")
        |> Pnyx.Repo.update()

      {:ok, confirmed} = Accounts.confirm_user_email(user)
      assert confirmed.role == "waiting_list"
    end

    test "an explicitly granted privileged role is not demoted by the gate" do
      {:ok, _} =
        Oidc.create_provider(%{
          name: "already-idp",
          issuer: "https://sso.already.example",
          client_id: "abc",
          email_domains: []
        })

      {:ok, %{user: user}} =
        Accounts.oidc_register_user(
          %{"provider_subject" => "sub-3"},
          %{"name" => "Member Three"},
          Oidc.get_provider_by_name("already-idp"),
          nil
        )

      {:ok, user} =
        user
        |> Ecto.Changeset.change(role: "admin", email: "member@anything.example")
        |> Pnyx.Repo.update()

      {:ok, confirmed} = Accounts.confirm_user_email(user)
      assert confirmed.role == "admin"
    end

    test "a stale waiting_list struct cannot un-block a row the operator already denied" do
      # Lane B regression (adversarial review 2026-11-15): the confirm
      # flow holds a struct read as "waiting_list"; an operator deny
      # commits "blocked" on the row between the read and the gate's
      # role write. The gate re-reads the row FOR UPDATE and refuses —
      # the deny must never be reversed into a membership grant.
      {:ok, _} =
        Oidc.create_provider(%{
          name: "deny-race-idp",
          issuer: "https://sso.deny.example",
          client_id: "abc",
          email_domains: ["example.com"]
        })

      {:ok, %{user: user}} =
        Accounts.oidc_register_user(
          %{"provider_subject" => "sub-deny"},
          %{"name" => "Member Deny Race"},
          Oidc.get_provider_by_name("deny-race-idp"),
          nil
        )

      {:ok, user} =
        user
        |> Ecto.Changeset.change(email: "member@example.com")
        |> Pnyx.Repo.update()

      # The operator's deny lands on a fresh read of the row (the
      # production deny path), while `user` stays the stale struct the
      # confirmation flow is about to use.
      {:ok, _denied} =
        Accounts.update_role(Pnyx.Repo.get!(User, user.id), "blocked")

      assert Pnyx.Repo.get!(User, user.id).role == "blocked"

      # Confirming the allowlist email through the stale struct would
      # grant "user" if the gate trusted it. It must refuse.
      {:ok, confirmed} = Accounts.confirm_user_email(user)
      assert confirmed.email_confirmed_at

      fresh = Pnyx.Repo.get!(User, user.id)
      assert fresh.role == "blocked"
      refute fresh.role == "user"
    end

    test "an operator-approved member is not demoted by an off-allowlist confirmation" do
      # Lane B regression: role "user" is outside the gate's writable
      # set. A member the operator already approved keeps the role even
      # when their confirmed email is off the provider allowlist — the
      # old gate silently rewrote "user" back to "waiting_list".
      {:ok, _} =
        Oidc.create_provider(%{
          name: "approved-idp",
          issuer: "https://sso.approved.example",
          client_id: "abc",
          email_domains: ["approved.example"]
        })

      {:ok, %{user: user}} =
        Accounts.oidc_register_user(
          %{"provider_subject" => "sub-approved"},
          %{"name" => "Member Approved"},
          Oidc.get_provider_by_name("approved-idp"),
          nil
        )

      # The operator approves the member off the waiting list...
      {:ok, user} =
        user
        |> Ecto.Changeset.change(role: "user", email: "member@approved.example")
        |> Pnyx.Repo.update()

      # ...and the member then confirms an off-allowlist email: the
      # gate would grade it "waiting_list", which must NOT stick.
      {:ok, user} =
        user
        |> Ecto.Changeset.change(email: "member@gmail.com")
        |> Pnyx.Repo.update()

      {:ok, confirmed} = Accounts.confirm_user_email(user)
      assert confirmed.role == "user"
      assert confirmed.email_confirmed_at

      assert Pnyx.Repo.get!(User, user.id).role == "user"
    end

    test "a non-OIDC user's confirmation is untouched by the gate" do
      user = Pnyx.AccountsFixtures.user_fixture(%{}, %{}, false)

      {:ok, confirmed} = Accounts.confirm_user_email(user)
      assert confirmed.role == user.role
    end
  end
end
