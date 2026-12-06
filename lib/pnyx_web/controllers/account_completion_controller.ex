defmodule PnyxWeb.AccountCompletionController do
  use PnyxWeb, :controller

  import Phoenix.Component, only: [to_form: 2]

  alias Pnyx.Accounts
  alias Pnyx.Accounts.User
  alias Pnyx.RateLimiter
  alias Pnyx.RateLimiter.RateLimit
  alias Pnyx.Repo
  alias PnyxWeb.ReturnTo
  alias PnyxWeb.UserAuth

  # Plain string: ~p cannot be evaluated at module level (VerifiedRoutes
  # resolves inside functions).
  @email_path "/account-completion/email"

  # Fixed windows shared by both completion POSTs.
  @code_window 3_600
  @code_account_limit 5
  @code_ip_limit 30
  @confirm_window 15 * 60
  @confirm_account_limit 10
  @confirm_ip_limit 50

  # The OIDC self-registration completion surface. A provider account is
  # created with no email, so `Accounts.sign_up_complete?/1` is false and
  # the browser pipeline sends the member here instead of to /log_in.
  # The page collects an address, delivers the existing six-digit
  # confirmation code, and accepts it; the membership gate (waiting_list
  # -> user when the confirmed address matches the provider allowlist)
  # fires inside `Accounts.confirm_user_with_code/2`.
  def email(conn, params) do
    user = conn.assigns.current_user

    if Accounts.sign_up_complete?(user) do
      # Already complete: never bounce back through the referrer (which is
      # this page when the member followed a link from it).
      redirect(conn, to: ReturnTo.sanitize(params["return_to"]) || ~p"/")
    else
      render(conn, :email, completion_assigns(user, params))
    end
  end

  # P1/P2 fix (2026-11-08): both completion POST endpoints are rate limited
  # with the DB-backed fixed-window limiter (house pattern: see
  # UserSessionController). The code request is capped per-account (5 codes
  # per hour) and per-IP so it cannot bomb arbitrary addresses or exhaust
  # SMTP; the confirm attempt is capped per-account and per-IP, and wrong
  # codes additionally count against the token itself (see
  # Accounts.register_failed_confirmation_attempt/1) so the six-digit code
  # cannot be brute-forced by waiting out the rate-limit window.
  def request_code(conn, params) do
    user = conn.assigns.current_user

    if within_limits?(rate_limit_buckets(conn, user, :request_code)) do
      do_request_code(conn, params, user)
    else
      refuse(conn, "You have requested too many codes. Try again in a while.")
    end
  end

  defp do_request_code(conn, params, user) do
    email = submitted_email(params) || user.email

    with {:ok, %{user: user, email: _email}} <-
           Accounts.request_confirmation_code(
             user,
             email,
             fn _code -> url(~p"/account-completion/email") end
           ) do
      conn
      |> put_flash(
        :info,
        "We sent a six-digit code to #{user.email}. Enter it below to confirm your email."
      )
      |> redirect(to: @email_path)
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:email, completion_assigns(user, params, changeset))

      {:error, :already_confirmed} ->
        conn
        |> put_flash(:info, "Your email is already confirmed.")
        |> redirect(to: ~p"/")

      {:error, _reason} ->
        conn
        |> put_flash(:error, "We could not send a code. Try again in a moment.")
        |> redirect(to: @email_path)
    end
  end

  def confirm(conn, params) do
    user = conn.assigns.current_user

    if within_limits?(rate_limit_buckets(conn, user, :confirm)) do
      do_confirm(conn, params, user)
    else
      refuse(conn, "Too many attempts. Wait a while before trying again.")
    end
  end

  # E-1 fix (2026-11-08): the buckets for a POST are PRE-FLIGHTED read-only
  # and CONSUMED only once every bucket has room, so a refusal at either
  # bucket leaves both counters untouched. The previous `and` chain consumed
  # the per-account bucket before the per-IP bucket could refuse, which let
  # one member behind a shared address (campus NAT) drain every other
  # member's own budget without a code ever being delivered to them.
  #
  # The shared per-IP bucket is ordered first: if two concurrent requests
  # both pass the pre-flight and the second consume then trips, the slot
  # lost is a shared one rather than the member's own quota.
  defp rate_limit_buckets(conn, user, :request_code) do
    [
      {:completion_code_ip, client_ip(conn), @code_ip_limit, @code_window},
      {:completion_code_account, user.id, @code_account_limit, @code_window}
    ]
  end

  defp rate_limit_buckets(conn, user, :confirm) do
    [
      {:completion_confirm_ip, client_ip(conn), @confirm_ip_limit, @confirm_window},
      {:completion_confirm_account, user.id, @confirm_account_limit, @confirm_window}
    ]
  end

  defp within_limits?(buckets) do
    Enum.all?(buckets, &bucket_has_room?/1) and
      Enum.all?(buckets, fn {scope, key, limit, window_seconds} ->
        RateLimiter.allowed?(scope, key, limit, window_seconds)
      end)
  end

  # The read-only half of the limiter's fixed window, mirroring
  # `RateLimiter.check/4`'s bucket arithmetic: one row per
  # (scope, hashed key, window bucket), and a request may proceed while the
  # stored count is below the limit. The limiter exposes only consuming
  # checks, so the pre-flight reads the row through the limiter's own
  # public key normalization — the hash and bucket start must stay in step
  # with `check/4`. If they drift the pre-flight reads an empty bucket and
  # the consume below still enforces the cap, so the degradation is back to
  # the pre-fix behaviour (a refused request consuming a slot), never an
  # admitted request over the limit.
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

  defp refuse(conn, message) do
    conn
    |> put_flash(:error, message)
    |> redirect(to: @email_path)
  end

  defp do_confirm(conn, params, user) do
    code = params |> submitted_code() |> String.trim()

    case Accounts.confirm_user_with_code(user, code) do
      {:ok, confirmed} ->
        # Confirming moves the account out of waiting_list, and
        # `Accounts.update_role/2` invalidates every session token when the
        # role changes — including this one. Re-authenticate the member on
        # the fresh account state before sending them on.
        conn
        |> UserAuth.log_in_user_without_redirect(confirmed)
        |> put_flash(:info, confirmation_flash(confirmed))
        |> redirect(to: ReturnTo.sanitize(params["return_to"]) || ~p"/")

      {:error, _reason} ->
        conn
        |> put_flash(:error, "That code is not valid. Check the code in your email and try again.")
        |> redirect(to: @email_path)
    end
  end

  defp completion_assigns(user, params, email_changeset \\ nil) do
    step = if user.email && !change_requested?(params), do: :code, else: :email

    # Only a rejected submission renders changeset errors; a pristine form
    # starts from the member's current value (or blank).
    email_form =
      case email_changeset do
        %Ecto.Changeset{} = changeset ->
          to_form(changeset, as: :completion)

        nil ->
          to_form(%{"email" => user.email || ""}, as: :completion)
      end

    %{
      user: user,
      step: step,
      email_form: email_form,
      code_form: to_form(%{"code" => ""}, as: :completion),
      return_to: ReturnTo.sanitize(params["return_to"])
    }
  end

  # The code step is the default once an email is on file; ?change=1 goes
  # back to the email form so a typo is not a dead end.
  defp change_requested?(params), do: params["change"] not in [nil, "", "0", "false"]

  # A member who already has an (unconfirmed) address can ask for a new
  # code without rewriting it; the context compares the submitted address
  # with the stored one inside the same locked transaction that issues the
  # code, so the address written and the code mailed always agree.

  defp submitted_email(%{"completion" => %{"email" => email}}), do: presence(email)
  defp submitted_email(%{"email" => email}), do: presence(email)
  defp submitted_email(_params), do: nil

  defp presence(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp presence(_value), do: nil

  defp submitted_code(%{"completion" => %{"code" => code}}) when is_binary(code), do: code
  defp submitted_code(_params), do: ""

  defp confirmation_flash(%User{role: "user"}),
    do: "Your email is confirmed and your account is ready."

  # An operator is bound at sign-in from the deployment list and never waits
  # for the membership approval (owner ruling 2026-12-05), so the operator
  # is told the account is ready, not that membership is pending.
  defp confirmation_flash(%User{role: "admin"}),
    do: "Your email is confirmed and your account is ready."

  defp confirmation_flash(%User{}),
    do: "Your email is confirmed. Your membership is pending approval."

  defp client_ip(%Plug.Conn{remote_ip: remote_ip}) do
    remote_ip
    |> :inet.ntoa()
    |> to_string()
  end
end
