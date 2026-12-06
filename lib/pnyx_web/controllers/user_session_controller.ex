defmodule PnyxWeb.UserSessionController do
  use PnyxWeb, :controller

  alias Pnyx.Accounts
  alias PnyxWeb.UserAuth
  alias Pnyx.Accounts.Permissions
  alias Pnyx.RateLimiter
  alias Pnyx.RateLimiter.RateLimit
  alias Pnyx.Repo
  alias PnyxWeb.ReturnTo

  # Fixed windows for the password-login POST: per-identity (the account
  # being targeted) and per-IP (the shared address in front of it).
  @login_window 15 * 60
  @identity_limit 10
  @ip_limit 50

  def create(conn, %{"_action" => "registered"} = params) do
    create(conn, params, "Account created successfully!")
  end

  def create(conn, %{"_action" => "password_updated"} = params) do
    conn
    |> put_session(:user_return_to, ~p"/settings")
    |> create(params, "Password updated successfully!")
  end

  def create(conn, params) do
    create(conn, params, nil)
  end

  defp create(conn, %{"user" => user_params}, info) do
    %{"email" => email, "password" => password} = user_params

    # E-1 mirror (2026-11-08, same defect fixed in AccountCompletionController
    # by e9bd9b6f): both buckets are PRE-FLIGHTED read-only and consumed only
    # once every bucket has room, so a refusal at either one leaves the other
    # counter untouched. The previous `and` chain consumed the identity bucket
    # before the shared-IP bucket could refuse, which let one address (campus
    # NAT, a proxy) drain a member's own login budget without ever knowing
    # the password. The shared per-IP bucket is listed first so a concurrent
    # race loses a shared slot rather than the member's own quota.
    buckets = [
      {:password_login_ip, client_ip(conn), @ip_limit, @login_window},
      {:password_login_identity, email, @identity_limit, @login_window}
    ]

    login_allowed? = within_limits?(buckets)

    cond do
      not login_allowed? ->
        conn
        |> put_flash(:error, "Invalid email or password")
        |> put_flash(:email, String.slice(email, 0, 160))
        |> redirect(to: ~p"/log_in")

      user = Accounts.get_user_by_email_and_password(email, password) ->
        if Permissions.blocked?(user) do
          # R-7 fix (2026-11-15): blocked/moderation status is disclosed only
          # after the password validates. A blocked account with a WRONG
          # password falls through to the generic refusal below, exactly like
          # an unknown address - the login POST is no longer an
          # account-existence or moderation-status oracle without valid
          # credentials.
          conn
          |> put_flash(:error, blocked_account_message())
          |> redirect(to: ~p"/log_in")
        else
          handle_pending_actions(user, user_params["pending_actions"])

          conn =
            conn
            |> maybe_put_user_return_to(user_params["return_to"])
            |> then(fn conn -> if info, do: put_flash(conn, :info, info), else: conn end)

          UserAuth.log_in_user(conn, user, user_params)
        end

      true ->
        # In order to prevent user enumeration attacks, don't disclose whether the email is registered.
        conn
        |> put_flash(:error, "Invalid email or password")
        |> put_flash(:email, String.slice(email, 0, 160))
        |> redirect(to: ~p"/log_in")
    end
  end

  defp handle_pending_actions(user, pending_json) do
    Pnyx.PendingActions.process(user, pending_json)
  end

  def delete(conn, _params) do
    UserAuth.log_out_user(conn)
  end

  def live_login(conn, %{"token" => token} = params) do
    case Accounts.consume_live_login_token(token) do
      {:ok, user} ->
        conn
        |> UserAuth.log_in_user_without_redirect(user)
        |> maybe_put_registration_return_to(params["return_to"])
        |> json(%{success: true})

      :error ->
        conn
        |> put_status(:unauthorized)
        |> json(%{success: false})
    end
  end

  def live_login(conn, _params) do
    conn
    |> put_status(:bad_request)
    |> json(%{success: false})
  end

  defp maybe_put_user_return_to(conn, return_to) do
    case ReturnTo.sanitize(return_to) do
      nil -> conn
      path -> put_session(conn, :user_return_to, path)
    end
  end

  defp maybe_put_registration_return_to(conn, return_to) do
    case ReturnTo.sanitize(return_to) do
      nil -> conn
      path -> put_session(conn, :registration_return_to, path)
    end
  end

  defp blocked_account_message do
    if Pnyx.Legal.contact_configured?() do
      "Your account has been blocked by the instance operators. If you believe this is a mistake, contact #{Pnyx.Legal.contact()}."
    else
      "Your account has been blocked by the instance operators. If you believe this is a mistake, contact the instance administrator."
    end
  end

  defp within_limits?(buckets) do
    Enum.all?(buckets, &bucket_has_room?/1) and
      Enum.all?(buckets, fn {scope, key, limit, window_seconds} ->
        RateLimiter.allowed?(scope, key, limit, window_seconds)
      end)
  end

  # The read-only half of the limiter's fixed window, mirroring
  # `RateLimiter.check/4`'s bucket arithmetic (same helper as
  # AccountCompletionController's): one row per (scope, hashed key, window
  # bucket), and a request may proceed while the stored count is below the
  # limit. The limiter exposes only consuming checks, so the pre-flight reads
  # the row through the limiter's own public key normalization — the hash and
  # bucket start must stay in step with `check/4`. If they drift the
  # pre-flight reads an empty bucket and the consume in `within_limits?/1`
  # still enforces the cap, so the degradation is back to the pre-fix
  # behaviour (a refused request consuming a slot), never an admitted
  # request over the limit.
  defp bucket_has_room?({scope, key, limit, window_seconds}) do
    bucket_start =
      DateTime.utc_now()
      |> DateTime.truncate(:second)
      |> DateTime.to_unix()
      |> div(window_seconds)
      |> Kernel.*(window_seconds)
      |> DateTime.from_unix!()
      |> DateTime.to_naive()

    RateLimit
    |> Repo.get_by(
      scope: to_string(scope),
      key_hash: :crypto.hash(:sha256, RateLimiter.normalize_identity(key)),
      bucket_start: bucket_start
    )
    |> case do
      nil -> true
      %RateLimit{count: count} -> count < limit
    end
  end

  defp client_ip(%Plug.Conn{remote_ip: remote_ip}) do
    remote_ip
    |> :inet.ntoa()
    |> to_string()
  end
end
