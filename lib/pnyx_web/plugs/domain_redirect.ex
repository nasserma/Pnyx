defmodule PnyxWeb.Plugs.DomainRedirect do
  @moduledoc """
  Redirects requests from the www subdomain to the canonical host.

  The canonical host is no longer hardcoded: it is derived at request time
  from the endpoint URL config, which prod sets from `PHX_HOST`
  (`config/runtime.exs`) — so a request for `www.<configured-host>` is
  redirected (307) to `<configured-host>`, preserving scheme, path and
  query. When no canonical host is configured the plug is a no-op.

  G4 (2026-11-15):

    * The redirect is a **307 Temporary Redirect**, not a 301. A 301 is
      cached permanently by browsers with no revalidation, so a scheme
      downgrade or a host mistake made during provisioning would get
      baked into client caches with no practical way to recall it. The
      www-flattening itself is a temporary convenience redirect — the
      canonical host is the durable fact — and 307 also preserves the
      request method on POSTs (logins, contact sends) where 301's
      historical rewrite-to-GET could silently drop them.

    * The redirect scheme is read from `X-Forwarded-Proto` **only when
      the request carries the trusted-proxy mark**
      (`conn.private[:trusted_proxy_source]`, set by
      `TrustedProxyRemoteIP` when — and only when — it rewrote
      `remote_ip` from a validated trusted chain). Behind the TLS
      proxy the app sees plain HTTP on the socket, so `conn.scheme`
      would flatten the redirect to `http://` — the mark-gated header
      is what preserves the HTTPS scheme the client actually used.
      Without the mark the header is untrusted (a client can set it
      freely) and `conn.scheme` decides, exactly as before.

  Dev/test keep their current behavior: their endpoint URL host comes from
  `config/config.exs` (`localhost`; neither dev.exs nor test.exs overrides
  it), which no request reaches through the `www.` comparison, so the
  plain-HTTP LAN dev server is untouched.
  """

  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    host = get_req_header(conn, "host") |> List.first()
    canonical_host = canonical_host()

    if is_binary(canonical_host) and canonical_host != "" and host == "www." <> canonical_host do
      redirect_to_canonical(conn, canonical_host)
    else
      conn
    end
  end

  # The endpoint's :url host at runtime: config.exs compiles it in for
  # dev/test, and the prod block of runtime.exs sets it from PHX_HOST.
  defp canonical_host do
    :pnyx
    |> Application.get_env(PnyxWeb.Endpoint, [])
    |> Keyword.get(:url, [])
    |> Keyword.get(:host)
  end

  defp redirect_to_canonical(conn, canonical_host) do
    url = build_canonical_url(conn, canonical_host)

    conn
    |> put_resp_header("location", url)
    |> resp(307, "")
    |> halt()
  end

  defp build_canonical_url(conn, canonical_host) do
    scheme = redirect_scheme(conn)
    path_and_query = full_path(conn)

    "#{scheme}://#{canonical_host}#{path_and_query}"
  end

  # G4 (2026-11-15): X-Forwarded-Proto is honored ONLY under the
  # trusted-proxy mark — the plug pipeline ran the TrustedProxyRemoteIP
  # rewrite before this plug (endpoint order), so the mark proves the
  # direct peer is a listed proxy and the chain validated; an arbitrary
  # client cannot set the scheme. Values other than the two real schemes
  # fall back to conn.scheme (fail closed, no echo of header garbage).
  defp redirect_scheme(conn) do
    if conn.private[:trusted_proxy_source] do
      case get_req_header(conn, "x-forwarded-proto") |> List.first() do
        "https" -> "https"
        "http" -> "http"
        _ -> conn_scheme(conn)
      end
    else
      conn_scheme(conn)
    end
  end

  defp conn_scheme(conn) do
    if conn.scheme == :https, do: "https", else: "http"
  end

  defp full_path(conn) do
    case conn.query_string do
      "" -> conn.request_path
      query_string -> "#{conn.request_path}?#{query_string}"
    end
  end
end
