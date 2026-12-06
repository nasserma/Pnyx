defmodule PnyxWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :pnyx

  # The session will be stored in the cookie and signed,
  # this means its contents can be read but not tampered with.
  # Set :encryption_salt if you would also like to encrypt it.
  # `secure` is prod-only (PnyxWeb.CookieSecurity): dev serves
  # plain HTTP on the LAN and must keep issuing cookies without it.
  @session_options [
    store: :cookie,
    key: "_pnyx_key",
    signing_salt: "n6JdYhSk",
    same_site: "Lax",
    secure: PnyxWeb.CookieSecurity.secure_cookies?()
  ]

  # :peer_data and :x_headers are the anonymous contact form's per-IP
  # limiter inputs: a LiveView socket bypasses the endpoint plug pipeline,
  # so ContactLive re-runs the trusted-proxy XFF resolution on them itself
  # (TrustedProxyRemoteIP.rewritten_remote_ip/2).
  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [:peer_data, :x_headers, session: @session_options]]

  # Read access for tests (the prod-scoped `secure` flag) — the options are
  # a compile-time module attribute, so there is no other way to observe
  # the resolved value from outside the module.
  def session_options, do: @session_options

  # Serve at "/" the static files from "priv/static" directory.
  #
  # You should set gzip to true if you are running phx.digest
  # when deploying your static files in production.
  plug Plug.Static,
    at: "/",
    from: :pnyx,
    gzip: false,
    only: PnyxWeb.static_paths()

  if Code.ensure_loaded?(Tidewave) do
    plug Tidewave
  end

  # Code reloading can be explicitly enabled under the
  # :code_reloader configuration of your endpoint.
  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :pnyx
  end

  plug Phoenix.LiveDashboard.RequestLogger,
    param_key: "request_logger",
    cookie_key: "request_logger"

  # Rewrite conn.remote_ip from X-Forwarded-For, but only when the direct
  # peer is listed in TRUSTED_PROXIES (R-19). Must run before the router:
  # every per-IP limiter arm reads conn.remote_ip. Unconfigured, it is a
  # pass-through (exactly the pre-plug behavior).
  plug PnyxWeb.Plugs.TrustedProxyRemoteIP

  plug PnyxWeb.Plugs.DomainRedirect
  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    length: 2_000_000,
    json_decoder: Phoenix.json_library()

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug PnyxWeb.Router
end
