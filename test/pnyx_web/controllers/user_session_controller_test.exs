# Magic-link tests retired 2026-10-04 with the local-signup/magic-link
# surface (closed-instance ruling). Password login POST /log_in tests kept.

defmodule PnyxWeb.UserSessionControllerTest do
  use PnyxWeb.ConnCase, async: true

  alias Pnyx.Repo
  alias Pnyx.Accounts
  alias Pnyx.Accounts.UserToken
  alias Pnyx.RateLimiter
  import Pnyx.AccountsFixtures
  import Pnyx.StatementsFixtures
  import Phoenix.LiveViewTest
  import Ecto.Changeset
  import Swoosh.TestAssertions

  alias Pnyx.Votes

  setup do
    %{user: user_fixture()}
  end

  describe "GET /log_in" do
  end

  describe "POST /log_in" do
    test "rejects a valid password after the durable identity limit is exhausted", %{
      conn: conn
    } do
      password = valid_user_password()
      email = unique_user_email()
      {:ok, %{user: user}} = Accounts.register_user(%{"email" => email, "password" => password})

      for _ <- 1..10 do
        assert RateLimiter.allowed?(:password_login_identity, user.email, 10, 15 * 60)
      end

      conn =
        conn
        |> post(~p"/log_in", %{"user" => %{"email" => user.email, "password" => password}})
        |> fetch_flash()

      assert redirected_to(conn) == ~p"/log_in"
      refute get_session(conn, :user_token)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid email or password"
    end

    # R-7 fix (2026-11-15): the blocked/spam flash is only reachable with a
    # VALID password. user_fixture accounts are X-registered and carry no
    # hashed password, so these arms register through the password path.
    test "prevents login for user with spam role and a valid password", %{conn: conn} do
      password = valid_user_password()
      {:ok, %{user: user}} = Accounts.register_user(%{"email" => unique_user_email(), "password" => password})

      {:ok, blocked_user} =
        user
        |> change(role: "spam")
        |> Repo.update()

      conn =
        conn
        |> post(~p"/log_in", %{
          "user" => %{"email" => blocked_user.email, "password" => password}
        })
        |> fetch_flash()

      assert redirected_to(conn) == ~p"/log_in"
      refute get_session(conn, :user_token)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Your account has been blocked by the instance operators. If you believe this is a mistake, contact the instance administrator."
    end

    test "prevents login for user with blocked role and a valid password", %{conn: conn} do
      password = valid_user_password()
      {:ok, %{user: user}} = Accounts.register_user(%{"email" => unique_user_email(), "password" => password})

      {:ok, blocked_user} =
        user
        |> change(role: "blocked")
        |> Repo.update()

      conn =
        conn
        |> post(~p"/log_in", %{
          "user" => %{"email" => blocked_user.email, "password" => password}
        })
        |> fetch_flash()

      assert redirected_to(conn) == ~p"/log_in"
      refute get_session(conn, :user_token)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Your account has been blocked by the instance operators. If you believe this is a mistake, contact the instance administrator."
    end

    # R-7 fix (2026-11-15): moderation status is only disclosed after the
    # password validates. A blocked account with a WRONG password must read
    # exactly like any other failed attempt.
    test "blocked account with a wrong password gets the generic invalid response", %{
      conn: conn
    } do
      password = valid_user_password()
      {:ok, %{user: user}} = Accounts.register_user(%{"email" => unique_user_email(), "password" => password})

      {:ok, blocked_user} =
        user
        |> change(role: "blocked")
        |> Repo.update()

      conn =
        conn
        |> post(~p"/log_in", %{
          "user" => %{"email" => blocked_user.email, "password" => "definitely not the password"}
        })
        |> fetch_flash()

      assert redirected_to(conn) == ~p"/log_in"
      refute get_session(conn, :user_token)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid email or password"
    end

    test "spam account with a wrong password gets the generic invalid response", %{
      conn: conn
    } do
      password = valid_user_password()
      {:ok, %{user: user}} = Accounts.register_user(%{"email" => unique_user_email(), "password" => password})

      {:ok, blocked_user} =
        user
        |> change(role: "spam")
        |> Repo.update()

      conn =
        conn
        |> post(~p"/log_in", %{
          "user" => %{"email" => blocked_user.email, "password" => "definitely not the password"}
        })
        |> fetch_flash()

      assert redirected_to(conn) == ~p"/log_in"
      refute get_session(conn, :user_token)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid email or password"
    end

    test "unknown email and blocked-account wrong password are indistinguishable", %{conn: conn} do
      password = valid_user_password()
      {:ok, %{user: user}} = Accounts.register_user(%{"email" => unique_user_email(), "password" => password})

      {:ok, blocked_user} =
        user
        |> change(role: "blocked")
        |> Repo.update()

      conn_unknown =
        conn
        |> post(~p"/log_in", %{
          "user" => %{"email" => unique_user_email(), "password" => "definitely not the password"}
        })
        |> fetch_flash()

      conn_blocked_wrong =
        conn
        |> post(~p"/log_in", %{
          "user" => %{"email" => blocked_user.email, "password" => "definitely not the password"}
        })
        |> fetch_flash()

      assert Phoenix.Flash.get(conn_unknown.assigns.flash, :error) ==
               Phoenix.Flash.get(conn_blocked_wrong.assigns.flash, :error)
    end

    test "redirects to form return_to after successful login", %{conn: conn} do
      password = valid_user_password()
      email = unique_user_email()
      {:ok, %{user: user}} = Accounts.register_user(%{"email" => email, "password" => password})

      conn =
        post(conn, ~p"/log_in", %{
          "user" => %{
            "email" => user.email,
            "password" => password,
            "return_to" => "/p/ai-alignment-public-deliberation"
          }
        })

      assert redirected_to(conn) == "/p/ai-alignment-public-deliberation"
      assert get_session(conn, :user_token)
    end
  end

  # E-1 mirror (2026-11-08): the password-login POST carried the same
  # consume-on-proceed defect fixed in AccountCompletionController by
  # e9bd9b6f — the identity and IP buckets sat in one `and` chain, so a
  # refusal at either burned a slot in the other. These arms drive real
  # requests and then read both buckets back through the limiter's public
  # API: all ten identity slots (or all fifty IP slots) must still be there.
  describe "POST /log_in rate-limit buckets" do
    defp with_ip(conn, ip), do: %{conn | remote_ip: ip}

    test "a shared-IP refusal leaves the member's identity budget untouched", %{conn: conn} do
      shared_ip = {198, 51, 100, 23}
      ip_key = "198.51.100.23"
      password = valid_user_password()
      email = unique_user_email()
      {:ok, %{user: user}} = Accounts.register_user(%{"email" => email, "password" => password})

      # The shared window is filled through the limiter's own public API.
      for _ <- 1..50 do
        assert RateLimiter.allowed?(:password_login_ip, ip_key, 50, 15 * 60)
      end

      conn =
        conn
        |> with_ip(shared_ip)
        |> post(~p"/log_in", %{"user" => %{"email" => user.email, "password" => password}})
        |> fetch_flash()

      assert redirected_to(conn) == ~p"/log_in"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid email or password"
      refute get_session(conn, :user_token)

      # The refusal never consumed the identity bucket: ten slots remain, the
      # eleventh call is the one that trips.
      for _ <- 1..10 do
        assert RateLimiter.allowed?(:password_login_identity, user.email, 10, 15 * 60)
      end

      refute RateLimiter.allowed?(:password_login_identity, user.email, 10, 15 * 60)
    end

    test "an identity refusal leaves the shared IP budget untouched", %{conn: conn} do
      ip = {198, 51, 100, 24}
      ip_key = "198.51.100.24"
      password = valid_user_password()
      email = unique_user_email()
      {:ok, %{user: user}} = Accounts.register_user(%{"email" => email, "password" => password})

      for _ <- 1..10 do
        assert RateLimiter.allowed?(:password_login_identity, user.email, 10, 15 * 60)
      end

      conn =
        conn
        |> with_ip(ip)
        |> post(~p"/log_in", %{"user" => %{"email" => user.email, "password" => password}})
        |> fetch_flash()

      assert redirected_to(conn) == ~p"/log_in"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid email or password"
      refute get_session(conn, :user_token)

      # All fifty shared slots survive the identity refusal.
      for _ <- 1..50 do
        assert RateLimiter.allowed?(:password_login_ip, ip_key, 50, 15 * 60)
      end

      refute RateLimiter.allowed?(:password_login_ip, ip_key, 50, 15 * 60)
    end
  end

  describe "POST /users/live_login" do
    test "stores registration_return_to for live registration login", %{conn: conn, user: user} do
      token = Accounts.generate_live_login_token(user)

      conn =
        post(conn, ~p"/users/live_login", %{
          "token" => token,
          "return_to" => "/p/ai-alignment-public-deliberation"
        })

      assert json_response(conn, 200) == %{"success" => true}
      assert get_session(conn, :registration_return_to) == "/p/ai-alignment-public-deliberation"
      assert get_session(conn, :user_token)
    end
  end

  describe "DELETE /log_out" do
    test "logs the user out", %{conn: conn, user: user} do
      conn = conn |> log_in_user(user) |> delete(~p"/log_out")
      assert redirected_to(conn) == ~p"/"
      refute get_session(conn, :user_token)
    end

    test "succeeds even if the user is not logged in", %{conn: conn} do
      conn = delete(conn, ~p"/log_out")
      assert redirected_to(conn) == ~p"/"
      refute get_session(conn, :user_token)
    end
  end
end
