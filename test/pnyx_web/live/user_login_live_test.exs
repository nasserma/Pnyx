# Owner ruling 2026-12-05: the email-and-password form is hidden while an
# external sign-in provider is enabled. The password POST stays; an operator
# reaches the form by typing /log_in?local=1, which renders it with
# operator-only text.
defmodule PnyxWeb.UserLoginLiveTest do
  use PnyxWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures

  alias Pnyx.Accounts
  alias Pnyx.Oidc

  defp create_provider!(name, enabled \\ true) do
    {:ok, provider} =
      Oidc.create_provider(%{
        name: name,
        issuer: "https://sso.example.com",
        client_id: "cid",
        client_secret_env: "SSO_CLIENT_SECRET",
        scopes: ["openid"],
        enabled: enabled
      })

    provider
  end

  describe "GET /log_in" do
    test "renders the password form when no provider is enabled", %{conn: conn} do
      assert Oidc.list_enabled_providers() == []

      {:ok, view, html} = live(conn, ~p"/log_in")

      assert has_element?(view, "#login_form")
      assert html =~ "or use your password"
      assert html =~ "Log in to account"
      assert html =~ "the password form is for"
      refute html =~ "Operators only"
    end

    test "hides the password form and keeps the provider button when a provider is enabled",
         %{conn: conn} do
      create_provider!("testsso")

      {:ok, view, html} = live(conn, ~p"/log_in")

      refute has_element?(view, "#login_form")
      refute html =~ ~s(type="password")
      refute html =~ "or use your password"
      refute html =~ "Log in to account"
      refute html =~ "Operators only"

      assert has_element?(view, ~s(a[href="/auth/oidc/testsso"]))
      assert html =~ "Continue with testsso"
    end

    test "a disabled provider does not hide the password form", %{conn: conn} do
      create_provider!("testsso", false)

      {:ok, view, _html} = live(conn, ~p"/log_in")

      assert has_element?(view, "#login_form")
      refute has_element?(view, ~s(a[href="/auth/oidc/testsso"]))
    end

    test "local=1 shows the operator-only form and still signs an account in with a password",
         %{conn: conn} do
      create_provider!("testsso")
      password = valid_user_password()

      {:ok, %{user: user}} =
        Accounts.register_user(%{"email" => unique_user_email(), "password" => password})

      {:ok, view, html} = live(conn, ~p"/log_in?local=1")

      assert has_element?(view, "#login_form")
      assert html =~ "Operators only"
      assert html =~ "Members sign in with"
      assert html =~ "Continue with testsso"

      form = form(view, "#login_form", user: %{email: user.email, password: password})
      conn = submit_form(form, conn)

      assert redirected_to(conn) == ~p"/"
      assert get_session(conn, :user_token)
    end
  end
end
