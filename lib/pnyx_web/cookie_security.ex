defmodule PnyxWeb.CookieSecurity do
  @moduledoc """
  Prod-scoped `Secure` cookie flag (decision 5).

  The session cookie (`PnyxWeb.Endpoint`'s session options) and the
  remember-me cookie (`PnyxWeb.UserAuth`) are marked `secure: true`
  only in prod builds. The flag resolves at COMPILE time from the
  `:pnyx, :env` compile config (set per environment in
  `config/config.exs`), so:

    * a prod release (built with `MIX_ENV=prod`) issues both cookies with
      the `Secure` attribute — they only travel over HTTPS;
    * dev and test builds keep issuing plain cookies, which is what the
      dev server on plain HTTP over the LAN (`http://192.0.2.10:4000`)
      requires. Dev behavior is unchanged.

  `runtime.exs` re-sets `config :pnyx, :env, config_env()` at boot
  with the same value, so the runtime tag stays consistent with this
  compile-time copy.
  """

  @secure Application.compile_env(:pnyx, :env) == :prod

  @doc """
  Whether cookies must carry the `Secure` attribute (prod builds only).
  """
  def secure_cookies?, do: @secure
end
