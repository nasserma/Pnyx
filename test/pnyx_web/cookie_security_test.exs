defmodule PnyxWeb.CookieSecurityTest do
  @moduledoc """
  Pins the dev/test side of the prod-scoped Secure cookie flag (decision 5).

  The prod side (`secure: true`) cannot be asserted from MIX_ENV=test — it
  is resolved at compile time from `:pnyx, :env`, which config.exs
  sets per build environment. What this test pins is the constraint the dev
  deployment depends on: a NON-prod build must not mark cookies Secure,
  because the dev server serves plain HTTP on the LAN and a Secure-only
  session cookie would make login silently impossible there.
  """

  use PnyxWeb.ConnCase, async: true

  test "non-prod builds issue cookies without the Secure attribute" do
    refute PnyxWeb.CookieSecurity.secure_cookies?()
    # The runtime tag (runtime.exs re-sets the same value at boot) must
    # agree with the compile-time one the flag was baked from.
    assert Application.get_env(:pnyx, :env) == :test

    # The session options carry the flag into both the socket session and
    # Plug.Session; the remember-me options into put_resp_cookie.
    session_options = PnyxWeb.Endpoint.session_options()
    refute session_options[:secure]
  end
end
