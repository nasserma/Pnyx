defmodule PnyxWeb.AccountCompletionEmailTest do
  @moduledoc """
  Route-level tests for the OIDC self-registration email completion surface.

  A provider identity is registered with no email — exactly what
  `OidcAuthController` does — and the journey is followed over HTTP: the
  incomplete account must reach the completion page rather than loop
  between the sign-up plug and /log_in, request a six-digit code, receive
  it through the test mailer, and confirm it. Role assignment stays with
  the existing confirmation-time membership gate.

  `async: false` because the approval-mode test toggles the global
  `:membership_approval_mode` feature flag.
  """

  use PnyxWeb.ConnCase, async: false

  import Ecto.Query
  import ExUnit.CaptureLog

  alias Pnyx.{Accounts, Oidc, RateLimiter, Repo}
  alias Pnyx.Accounts.UserToken

  @completion_path "/account-completion/email"

  defp create_provider!(email_domains) do
    {:ok, provider} =
      Oidc.create_provider(%{
        name: "campus-idp",
        issuer: "https://sso.campus.example",
        client_id: "cid",
        scopes: ["openid", "email", "profile"],
        email_domains: email_domains,
        enabled: true
      })

    provider
  end

  defp register_incomplete_user!(email_domains \\ ["campus.example"]) do
    [user] = register_incomplete_users!(1, email_domains)
    user
  end

  # One provider, N provider identities: the per-IP arms need several
  # members (each with its own account bucket) behind the same address.
  defp register_incomplete_users!(count, email_domains \\ ["campus.example"]) do
    provider = create_provider!(email_domains)

    for index <- 1..count do
      {:ok, %{user: user}} =
        Accounts.oidc_register_user(
          %{"provider_subject" => "test-subject-#{index}", "email" => nil},
          %{"name" => "Test Member #{index}"},
          provider,
          nil
        )

      user
    end
  end

  # A chosen peer address for the request. The limiter keys its shared
  # bucket on `conn.remote_ip`, and Phoenix's recycle (run by every
  # ConnTest dispatch) preserves it across the chained requests below.
  defp with_ip(conn, ip), do: %{conn | remote_ip: ip}

  # Fills a fixed-window bucket through the limiter's own API — no stub and
  # no monkeypatch: the window is genuinely exhausted for that key.
  defp exhaust_bucket!(scope, key, limit, window_seconds) do
    for _ <- 1..limit do
      assert RateLimiter.allowed?(scope, key, limit, window_seconds)
    end

    :ok
  end

  # Note: no recycle/1 — it rebuilds the conn from cookies only and would
  # drop the in-memory test session set by log_in_user/2 before the first
  # request. Chaining requests on one conn carries the session cookie.
  defp submit_email(conn, email) do
    post(conn, "/account-completion/request-code", %{"completion" => %{"email" => email}})
  end

  defp submit_code(conn, code) do
    post(conn, "/account-completion/confirm", %{"completion" => %{"code" => code}})
  end

  defp take_confirmation_email do
    assert_received {:email, email}
    email
  end

  # Drains every confirmation email currently in the test mailbox so a
  # refute_received below proves the NEXT request delivered nothing.
  defp drain_confirmation_emails do
    receive do
      {:email, _email} -> drain_confirmation_emails()
    after
      0 -> :ok
    end
  end

  # Ages the member's delivered code past the validity window.
  defp expire_confirmation_code!(user) do
    expired_at = NaiveDateTime.utc_now() |> NaiveDateTime.add(-2, :day)

    {1, nil} =
      from(token in UserToken,
        where: token.user_id == ^user.id and token.context == "confirm"
      )
      |> Repo.update_all(set: [inserted_at: expired_at])

    :ok
  end

  defp code_from(%{text_body: body}) do
    [_, code] = Regex.run(~r/code is: (\d{6})/, body)
    code
  end

  defp put_flag(flag, value) do
    current = Application.get_env(:pnyx, :feature_flags, %{})
    Application.put_env(:pnyx, :feature_flags, Map.put(current, flag, value))
  end

  setup do
    previous = Application.get_env(:pnyx, :feature_flags, %{})
    on_exit(fn -> Application.put_env(:pnyx, :feature_flags, previous) end)

    # Confirmation codes are stored as slow salted PBKDF2 derivations; a low
    # iteration count keeps this route suite fast. Restored on exit, so
    # config/test.exs is untouched; the production count is exercised once in
    # Pnyx.Accounts.UserTokenConfirmationCodeTest.
    previous_iterations = Application.get_env(:pnyx, :confirmation_code_iterations)
    Application.put_env(:pnyx, :confirmation_code_iterations, 1_000)

    on_exit(fn ->
      case previous_iterations do
        nil -> Application.delete_env(:pnyx, :confirmation_code_iterations)
        value -> Application.put_env(:pnyx, :confirmation_code_iterations, value)
      end
    end)

    :ok
  end

  describe "the completion journey" do
    test "an incomplete provider account is sent to the completion page, not to log_in",
         %{conn: conn} do
      user = register_incomplete_user!()

      conn = conn |> log_in_user(user) |> get("/explore")

      assert redirected_to(conn) == @completion_path
    end

    test "the page renders the email form for an account with no email", %{conn: conn} do
      user = register_incomplete_user!()

      conn = conn |> log_in_user(user) |> get(@completion_path)

      body = html_response(conn, 200)
      assert body =~ "Add and confirm your email to finish creating your account"
      assert body =~ ~s(action="/account-completion/request-code")
      assert body =~ ~s(name="completion[email]")
    end

    test "requesting a code writes the email, delivers six digits, and shows the code form",
         %{conn: conn} do
      user = register_incomplete_user!()
      conn = conn |> log_in_user(user)

      conn = submit_email(conn, "member@campus.example")

      assert redirected_to(conn) == @completion_path

      stored = Accounts.get_user!(user.id)
      assert stored.email == "member@campus.example"
      refute stored.email_confirmed_at

      email = take_confirmation_email()
      assert email.to == [{"", "member@campus.example"}]
      assert code_from(email) =~ ~r/^\d{6}$/
      assert email.text_body =~ "account completion page"
      refute email.text_body =~ "sign-up page"

      body = conn |> get(@completion_path) |> html_response(200)
      assert body =~ "member@campus.example"
      assert body =~ ~s(action="/account-completion/confirm")
      assert body =~ ~s(name="completion[code]")
    end

    test "a wrong code fails generically and leaves the account incomplete", %{conn: conn} do
      user = register_incomplete_user!()
      conn = conn |> log_in_user(user) |> submit_email("member@campus.example")
      _email = take_confirmation_email()

      conn = submit_code(conn, "000000")

      assert redirected_to(conn) == @completion_path
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "not valid"

      stored = Accounts.get_user!(user.id)
      refute stored.email_confirmed_at
      assert stored.role == "waiting_list"
      refute Accounts.sign_up_complete?(stored)

      body = conn |> get(@completion_path) |> html_response(200)
      assert body =~ "That code is not valid"
    end

    test "an expired code is rejected and the account stays incomplete", %{conn: conn} do
      user = register_incomplete_user!()
      conn = conn |> log_in_user(user) |> submit_email("member@campus.example")
      code = code_from(take_confirmation_email())

      :ok = expire_confirmation_code!(user)

      conn = submit_code(conn, code)

      assert redirected_to(conn) == @completion_path
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "not valid"

      stored = Accounts.get_user!(user.id)
      refute stored.email_confirmed_at
      assert stored.role == "waiting_list"
      refute Accounts.sign_up_complete?(stored)
    end

    test "the correct code confirms the email, applies the gate, and lands the member home",
         %{conn: conn} do
      user = register_incomplete_user!()
      conn = conn |> log_in_user(user) |> submit_email("member@campus.example")
      code = code_from(take_confirmation_email())

      conn = submit_code(conn, code)

      assert redirected_to(conn) == "/"

      stored = Accounts.get_user!(user.id)
      assert stored.role == "user"
      assert stored.email_confirmed_at
      assert Accounts.sign_up_complete?(stored)

      # The gate invalidates the old session tokens when the role changes;
      # the confirmation response carries a working session, so the member
      # reaches the content surface instead of the login page.
      assert conn |> get("/explore") |> html_response(200)
    end

    test "an operator who confirms the email is told the account is ready, not that approval is pending",
         %{conn: conn} do
      user = register_incomplete_user!()
      {:ok, operator} = Accounts.update_role(user, "admin")
      conn = conn |> log_in_user(operator) |> submit_email("operator@campus.example")
      code = code_from(take_confirmation_email())

      conn = submit_code(conn, code)

      assert redirected_to(conn) == "/"
      assert get_flash(conn, :info) == "Your email is confirmed and your account is ready."
      assert Accounts.get_user!(user.id).role == "admin"
    end

    test "confirmation honors a sanitized return_to", %{conn: conn} do
      user = register_incomplete_user!()
      conn = conn |> log_in_user(user) |> submit_email("member@campus.example")
      code = code_from(take_confirmation_email())

      conn =
        post(conn, "/account-completion/confirm", %{
          "completion" => %{"code" => code},
          "return_to" => "/explore"
        })

      assert redirected_to(conn) == "/explore"
    end

    test "confirmation drops an off-origin return_to", %{conn: conn} do
      user = register_incomplete_user!()
      conn = conn |> log_in_user(user) |> submit_email("member@campus.example")
      code = code_from(take_confirmation_email())

      conn =
        post(conn, "/account-completion/confirm", %{
          "completion" => %{"code" => code},
          "return_to" => "https://example.com/phish"
        })

      assert redirected_to(conn) == "/"
    end

    test "an off-allowlist address confirms but stays in the waiting list", %{conn: conn} do
      user = register_incomplete_user!()
      conn = conn |> log_in_user(user) |> submit_email("member@gmail.com")
      code = code_from(take_confirmation_email())

      conn = submit_code(conn, code)

      assert redirected_to(conn) == "/"

      stored = Accounts.get_user!(user.id)
      assert stored.email_confirmed_at
      assert stored.role == "waiting_list"
      assert Accounts.sign_up_complete?(stored)

      # Signup is complete, so the wall sends them to the notice, not back
      # into the completion form.
      assert conn |> get("/") |> redirected_to() == "/waiting-list"
    end

    test "with membership_approval_mode on, the correct code still lands waiting_list",
         %{conn: conn} do
      put_flag(:membership_approval_mode, true)
      user = register_incomplete_user!()
      conn = conn |> log_in_user(user) |> submit_email("member@campus.example")
      code = code_from(take_confirmation_email())

      conn = submit_code(conn, code)

      assert redirected_to(conn) == "/"

      stored = Accounts.get_user!(user.id)
      assert stored.email_confirmed_at
      assert stored.role == "waiting_list"
    end
  end

  describe "abuse caps (P1/P2 fix 2026-11-08)" do
    test "a code is invalidated after five wrong attempts", %{conn: conn} do
      user = register_incomplete_user!()
      conn = conn |> log_in_user(user) |> submit_email("member@campus.example")
      code = code_from(take_confirmation_email())

      # Four wrong codes leave the token alive...
      for _ <- 1..4, do: submit_code(conn, "000000")

      assert Repo.get_by(UserToken, user_id: user.id, context: "confirm")

      # ...the fifth wrong code kills it: the correct code is now rejected.
      conn = submit_code(conn, "000000")
      assert redirected_to(conn) == @completion_path

      refute Repo.get_by(UserToken, user_id: user.id, context: "confirm")

      conn = submit_code(conn, code)
      assert redirected_to(conn) == @completion_path
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "not valid"

      stored = Accounts.get_user!(user.id)
      refute stored.email_confirmed_at
      assert stored.role == "waiting_list"
    end

    test "requesting more than five codes in an hour is refused without delivering mail",
         %{conn: conn} do
      user = register_incomplete_user!()
      conn = log_in_user(conn, user)

      for _ <- 1..5 do
        conn = submit_email(conn, "member@campus.example")
        assert redirected_to(conn) == @completion_path
      end

      drain_confirmation_emails()

      conn = submit_email(conn, "member@campus.example")

      assert redirected_to(conn) == @completion_path
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "too many codes"
      refute_received {:email, _email}

      stored = Accounts.get_user!(user.id)
      refute stored.email_confirmed_at
    end

    test "confirm attempts are rate limited per account", %{conn: conn} do
      user = register_incomplete_user!()
      conn = conn |> log_in_user(user) |> submit_email("member@campus.example")
      code = code_from(take_confirmation_email())

      # Ten wrong submissions exhaust the per-account confirm window
      # (10 attempts / 15 min; the token itself caps five wrong attempts,
      # attempts 6-10 just keep counting against the limiter).
      conn =
        Enum.reduce(1..10, conn, fn attempt, conn ->
          wrong = String.pad_leading(Integer.to_string(attempt), 6, "0")
          submit_code(conn, wrong)
        end)

      # The limiter is now tripped, so even the CORRECT code is refused.
      conn = submit_code(conn, code)
      assert redirected_to(conn) == @completion_path
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Too many attempts"

      stored = Accounts.get_user!(user.id)
      refute stored.email_confirmed_at
    end
  end

  # E-3 fix (2026-11-08): the per-IP arms were untested — the suite only
  # exercised the per-account buckets, so a shared-address trip and its
  # consumption ordering were invisible. Each arm below drives a real
  # request with a chosen `remote_ip`; where a 30- or 50-request preamble
  # would add no coverage, the shared window is filled through the
  # limiter's own public API rather than stubbed.
  describe "per-IP limits" do
    test "the code-request IP cap trips independently of the account cap", %{conn: conn} do
      tripped_ip = {203, 0, 113, 10}
      [stranger | members] = register_incomplete_users!(7)

      # Six members behind one address, each spending its own five-request
      # allowance, exhaust the shared 30/hour window.
      Enum.each(members, fn member ->
        conn = conn |> log_in_user(member) |> with_ip(tripped_ip)
        email = "member-#{member.id}@campus.example"

        for _ <- 1..5 do
          conn = submit_email(conn, email)
          assert redirected_to(conn) == @completion_path
          refute Phoenix.Flash.get(conn.assigns.flash, :error)
        end
      end)

      drain_confirmation_emails()

      # The next request comes from an account with an untouched budget, so
      # only the shared IP bucket can refuse it.
      conn = conn |> log_in_user(stranger) |> with_ip(tripped_ip)
      conn = submit_email(conn, "stranger@campus.example")

      assert redirected_to(conn) == @completion_path
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "too many codes"
      refute_received {:email, _email}
    end

    test "a refused code request does not consume the member's own budget", %{conn: conn} do
      tripped_ip = {203, 0, 113, 20}
      clean_ip = {203, 0, 113, 21}
      exhaust_bucket!(:completion_code_ip, "203.0.113.20", 30, 3_600)

      user = register_incomplete_user!()

      conn =
        Enum.reduce(1..3, conn |> log_in_user(user) |> with_ip(tripped_ip), fn _, conn ->
          conn = submit_email(conn, "member@campus.example")
          assert redirected_to(conn) == @completion_path
          assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "too many codes"
          conn
        end)

      refute_received {:email, _email}

      # From a clean address the member still has all five requests: had
      # the refused attempts spent the account bucket, the third delivery
      # below would already be refused.
      conn =
        Enum.reduce(1..5, with_ip(conn, clean_ip), fn _, conn ->
          conn = submit_email(conn, "member@campus.example")
          assert redirected_to(conn) == @completion_path
          assert_received {:email, _email}
          conn
        end)

      conn = submit_email(conn, "member@campus.example")
      assert redirected_to(conn) == @completion_path
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "too many codes"
      refute_received {:email, _email}
    end

    test "the confirm IP cap refuses a fresh account without spending its attempts",
         %{conn: conn} do
      clean_ip = {203, 0, 113, 30}
      tripped_ip = {203, 0, 113, 31}
      exhaust_bucket!(:completion_confirm_ip, "203.0.113.31", 50, 15 * 60)

      user = register_incomplete_user!()

      conn =
        conn
        |> log_in_user(user)
        |> with_ip(clean_ip)
        |> submit_email("member@campus.example")

      code = code_from(take_confirmation_email())

      # Ten refusals from the exhausted address: the account has spent
      # nothing of its own ten-attempt budget, so only the IP bucket can
      # explain them — and they must not spend it either.
      conn =
        Enum.reduce(1..10, with_ip(conn, tripped_ip), fn attempt, conn ->
          wrong = String.pad_leading(Integer.to_string(attempt), 6, "0")
          conn = submit_code(conn, wrong)

          assert redirected_to(conn) == @completion_path
          assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Too many attempts"
          conn
        end)

      # The refusal precedes the code check, so the delivered code is intact.
      assert Repo.get_by(UserToken, user_id: user.id, context: "confirm")

      # Back on a clean address the correct code still confirms.
      conn = conn |> with_ip(clean_ip) |> submit_code(code)

      assert redirected_to(conn) == "/"

      stored = Accounts.get_user!(user.id)
      assert stored.email_confirmed_at
      assert Accounts.sign_up_complete?(stored)
    end
  end

  defmodule FailingRelayAdapter do
    @moduledoc """
    Stands in for the SMTP adapter and returns the failure the production
    relay produced on 2026-12-05.
    """

    def deliver(_email, _config) do
      {:error, {:retries_exceeded, {:temporary_failure, ~c"198.51.100.7", :tls_failed}}}
    end

    def validate_config(_config), do: :ok
  end

  describe "confirmation mail delivery failure" do
    # The mailer's app env is global: swap the adapter, keep credentials in
    # the config so the log line can be checked against them.
    setup do
      previous = Application.get_env(:pnyx, Pnyx.Mailer)

      on_exit(fn -> Application.put_env(:pnyx, Pnyx.Mailer, previous) end)

      Application.put_env(:pnyx, Pnyx.Mailer,
        adapter: FailingRelayAdapter,
        username: "relay-user",
        password: "relay-pass"
      )

      :ok
    end

    test "the member is told the code was not sent, nothing is delivered, and the failure is logged",
         %{conn: conn} do
      user = register_incomplete_user!()
      conn = log_in_user(conn, user)
      drain_confirmation_emails()
      me = self()

      log =
        capture_log([level: :error], fn ->
          send(me, {:conn, submit_email(conn, "member@campus.example")})
        end)

      assert_received {:conn, conn}

      assert redirected_to(conn) == @completion_path
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "We could not send a code"
      refute Phoenix.Flash.get(conn.assigns.flash, :info)
      refute_received {:email, _email}

      # Error level, the mail type and the failure class; no credentials
      # and no member address.
      assert log =~ "Mail not delivered (Confirmation instructions)"
      assert log =~ ":tls_failed"
      refute log =~ "relay-user"
      refute log =~ "relay-pass"
      refute log =~ "member@campus.example"

      # The address and the code token survive the failed send, so the
      # member can request again without the request being lost.
      assert Accounts.get_user!(user.id).email == "member@campus.example"

      assert Repo.exists?(
               from t in UserToken,
                 where: t.user_id == ^user.id and t.context == "confirm"
             )
    end
  end
end
