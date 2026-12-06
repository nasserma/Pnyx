defmodule PnyxWeb.Plugs.TrustedProxyRemoteIP do
  @trusted_proxy_decision_doc """
  Resolves the client IP for a request that arrived from `peer_ip`
  carrying the `X-Forwarded-For` header lines `xff_lines` (one entry per
  wire field line, in arrival order): the IP that `remote_ip` should
  carry when the trusted-proxy chain validates one, or `nil` for
  pass-through (the plug leaves `remote_ip` alone on `nil`).

  This is the plug's own decision, factored out so non-plug consumers
  reuse the exact same trust walk. A LiveView socket's peer data
  bypasses the endpoint plug pipeline entirely (LiveView connects
  through `socket "/live"`, never through the router), so a
  LiveView-side per-IP limiter key must re-run the resolution against
  the socket's connect info rather than assume some plug rewrote it.
  """

  @moduledoc """
  Rewrites `conn.remote_ip` from the `X-Forwarded-For` chain, but only when
  the DIRECT peer is a trusted proxy (R-19 root fix).

  Today every per-IP limiter arm reads `conn.remote_ip`, which behind the
  owner's reverse proxy is the proxy's address for ALL clients — the
  per-IP buckets degenerate into one instance-wide shared budget. This
  plug is the real fix the recipe previously said did not exist.

  ## Trust semantics (fail closed)

    * `TRUSTED_PROXIES` unset or empty -> pass-through: XFF is ignored
      entirely and `remote_ip` is left alone (exactly the pre-plug
      behavior).

    * Direct peer NOT in `TRUSTED_PROXIES` -> `remote_ip` is left
      untouched and XFF is ignored, so a client cannot spoof its own
      address by sending an `X-Forwarded-For` header.

    * Direct peer in `TRUSTED_PROXIES` -> the XFF chain is walked from
      its rightmost entry (the hop nearest the app, appended by that
      trusted proxy) leftward past every entry that is itself a trusted
      proxy; the rightmost entry that is NOT a trusted proxy is the
      client address the trusted hop chain validates, and `remote_ip` is
      rewritten to it. With a single trusted proxy that is simply the
      client IP the proxy reports.

    * A chain that is all trusted proxies, is absent, or is unparsable
      at the decisive position -> no rewrite (`remote_ip` keeps the
      trusted peer's address).

  A proxy may send `X-Forwarded-For` as multiple field lines; the lines
  are comma-joined in arrival order into ONE chain before the walk, so
  the decisive rightmost append is never invisible on a later line.

  On a rewrite the plug also sets
  `conn.private[:trusted_proxy_source] = true` — the validated-source
  mark downstream plugs use before honoring proxy-supplied headers
  (`X-Forwarded-Proto` for the canonical redirect scheme). Pass-through
  carries no mark.

  IPv4-mapped IPv6 addresses (`::ffff:a.b.c.d`) are normalized to plain
  4-tuples on every path - the direct peer, every XFF chain entry, and
  the `TRUSTED_PROXIES` entries themselves. The production listener binds
  `{0, 0, 0, 0, 0, 0, 0, 0}` (`config/runtime.exs`), an inet6 dual-stack
  socket, so IPv4 peers arrive as 8-tuple `::ffff:a.b.c.d`; without the
  normalization a trusted entry written as plain IPv4 could never match
  and the plug would be a silent no-op in exactly that deployment shape
  (D-lane P1-1, adversarial review 2026-11-15).

  ## `TRUSTED_PROXIES`

  A comma-separated list of exact IPs or CIDRs, e.g.
  `192.0.2.1,192.0.2.0/24,fd00::/8`. Unparseable entries are skipped (they
  never broaden trust). For a single reverse proxy, list exactly its
  address (a /32) — a wider CIDR additionally trusts every host on that
  LAN as a valid chain hop. The proxy must APPEND the client address to
  `X-Forwarded-For` (nginx `$proxy_add_x_forwarded_for`; Caddy's
  `reverse_proxy` does it by default) — a proxy that strips the header
  leaves the plug nothing to validate. The list is re-read from the
  environment on every request — `System.get_env/1` is an ETS-backed
  lookup, so the per-request cost is negligible, the list can change
  without a restart, and the plug is straightforwardly testable. List
  the LAN address(es) the proxy connects FROM, not the public client
  ranges.
  """

  import Bitwise
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    case rewritten_remote_ip(conn.remote_ip, get_req_header(conn, "x-forwarded-for")) do
      nil ->
        conn

      ip ->
        # G4 (2026-11-15): the rewrite mark. Downstream plugs (DomainRedirect)
        # need to know this request arrived through a validated trusted-proxy
        # chain before they honor proxy-supplied headers like
        # X-Forwarded-Proto — an untrusted client could otherwise spoof the
        # scheme the canonical redirect preserves. Set ONLY on a rewrite:
        # pass-through (unconfigured, untrusted peer, unvalidatable chain)
        # carries no mark, so those requests keep falling back to conn.scheme.
        conn
        |> Map.put(:remote_ip, ip)
        |> put_private(:trusted_proxy_source, true)
    end
  end

  @doc @trusted_proxy_decision_doc
  @spec rewritten_remote_ip(:inet.ip_address(), [String.t()]) :: :inet.ip_address() | nil
  def rewritten_remote_ip(peer_ip, xff_lines) do
    case trusted_proxies() do
      [] ->
        nil

      trusted ->
        if peer_trusted?(peer_ip, trusted) do
          client_from_xff_lines(xff_lines, trusted)
        else
          nil
        end
    end
  end

  # -- trust list ----------------------------------------------------------

  defp trusted_proxies do
    case System.get_env("TRUSTED_PROXIES") do
      nil -> []
      "" -> []
      spec -> spec |> String.split(",") |> Enum.flat_map(&parse_network/1)
    end
  end

  # An exact IP is a full-length prefix ("192.0.2.1" == 192.0.2.1/32).
  defp parse_network(raw) do
    case String.split(String.trim(raw), "/") do
      [addr] ->
        case parse_ip(addr) do
          nil -> []
          ip -> [{ip, bit_width(ip)}]
        end

      [addr, bits] ->
        with {:ok, ip} <- :inet.parse_address(String.to_charlist(String.trim(addr))),
             ip = normalize(ip),
             {len, ""} <- Integer.parse(bits),
             true <- len >= 0 and len <= bit_width(ip) do
          [{ip, len}]
        else
          _ -> []
        end

      _ ->
        []
    end
  end

  defp parse_ip(raw) do
    case :inet.parse_address(String.to_charlist(String.trim(raw))) do
      {:ok, ip} -> normalize(ip)
      _ -> nil
    end
  end

  # -- matching ------------------------------------------------------------

  defp peer_trusted?(ip, trusted) do
    Enum.any?(trusted, &network_contains?(&1, normalize(ip)))
  end

  defp network_contains?({network, prefix_len}, ip) do
    # Tuple size is the family check: 4-tuples are IPv4, 8-tuples IPv6.
    # Both sides are IPv4-mapped-normalized before the compare (see
    # normalize/1), so a mapped form on either side can no longer slip
    # past a plain-IPv4 entry.
    if tuple_size(ip) == tuple_size(network) do
      shift = bit_width(ip) - prefix_len
      to_int(ip) >>> shift == to_int(network) >>> shift
    else
      false
    end
  end

  # ::ffff:a.b.c.d (IPv4-mapped IPv6) -> {a, b, c, d}. The production
  # listener binds {0,0,0,0,0,0,0,0} (config/runtime.exs), an inet6
  # dual-stack socket, so IPv4 peers arrive in this 8-tuple shape
  # (probe: lanes/v6probe2.exs); normalizing both the peer and the chain
  # entries makes a plain-IPv4 TRUSTED_PROXIES entry match again, and
  # keeps one client in one limiter bucket instead of two. Idempotent:
  # a 4-tuple passes through.
  defp normalize({0, 0, 0, 0, 0, 0xFFFF, high, low}) do
    {high >>> 8, high &&& 0xFF, low >>> 8, low &&& 0xFF}
  end

  defp normalize(ip) when is_tuple(ip), do: ip

  defp bit_width({_, _, _, _}), do: 32
  defp bit_width({_, _, _, _, _, _, _, _}), do: 128

  defp to_int({a, b, c, d}), do: a <<< 24 ||| b <<< 16 ||| c <<< 8 ||| d

  defp to_int({a, b, c, d, e, f, g, h}),
    do: a <<< 112 ||| b <<< 96 ||| c <<< 80 ||| d <<< 64 ||| e <<< 48 ||| f <<< 32 ||| g <<< 16 ||| h

  # -- XFF chain -----------------------------------------------------------

  # The decisive-header walk. `xff_lines` are the request's
  # `X-Forwarded-For` field lines in arrival order (a proxy may emit the
  # header as multiple field lines). Leftmost entry is the claimed
  # original client; the rightmost was appended by the hop nearest the
  # app. Only the trusted hops' appends are believable, so walk from the
  # right.
  #
  # G4 (2026-11-15): multiple field lines are one logical chain — per the
  # X-Forwarded-For list syntax the lines are comma-joined in arrival
  # order before splitting, instead of reading only the FIRST line
  # (D-lane P2-1). A proxy that appends a second XFF line to a request
  # that already carried one (a proxy chain, or a proxy appending after
  # an internal hop) used to make every entry on that second line —
  # including the decisive rightmost append — invisible. This is the
  # shared decision helper, so both consumers (the endpoint plug and the
  # contact form's socket-side `rewritten_remote_ip/2` call) get the
  # joined-chain semantics.
  defp client_from_xff_lines([], _trusted), do: nil

  defp client_from_xff_lines(lines, trusted) do
    entries =
      lines |> Enum.join(",") |> String.split(",") |> Enum.map(&parse_ip/1)

    entries
    |> Enum.reverse()
    |> first_untrusted(trusted)
  end

  defp first_untrusted([], _trusted), do: nil

  # A gap or garbage at the decisive position: the chain cannot be
  # validated up to that point, so refuse to rewrite at all.
  defp first_untrusted([nil | _rest], _trusted), do: nil

  defp first_untrusted([ip | rest], trusted) do
    if peer_trusted?(ip, trusted) do
      first_untrusted(rest, trusted)
    else
      ip
    end
  end
end
