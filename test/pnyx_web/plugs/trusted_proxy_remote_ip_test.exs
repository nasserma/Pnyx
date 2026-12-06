defmodule PnyxWeb.Plugs.TrustedProxyRemoteIPTest do
  # Not async: the plug reads TRUSTED_PROXIES from the (global) system
  # environment, so the tests serialize behind it and restore on exit.
  use PnyxWeb.ConnCase, async: false

  alias PnyxWeb.Plugs.TrustedProxyRemoteIP

  setup do
    previous = System.get_env("TRUSTED_PROXIES")

    on_exit(fn ->
      if previous do
        System.put_env("TRUSTED_PROXIES", previous)
      else
        System.delete_env("TRUSTED_PROXIES")
      end
    end)

    :ok
  end

  defp conn_with(%Plug.Conn{} = conn, peer, xff \\ nil) do
    conn = %{conn | remote_ip: peer}

    if xff do
      Plug.Conn.put_req_header(conn, "x-forwarded-for", xff)
    else
      conn
    end
  end

  defp run(conn), do: TrustedProxyRemoteIP.call(conn, [])

  # ::ffff:a.b.c.d as the 8-tuple the prod dual-stack listener reports.
  defp mapped({a, b, c, d}), do: {0, 0, 0, 0, 0, 0xFFFF, a * 256 + b, c * 256 + d}

  describe "unconfigured (pass-through, exactly the pre-plug behavior)" do
    test "no rewrite even when XFF is present", %{conn: conn} do
      System.delete_env("TRUSTED_PROXIES")

      conn = conn |> conn_with({192, 0, 2, 1}, "203.0.113.7") |> run()

      assert conn.remote_ip == {192, 0, 2, 1}
    end

    test "empty TRUSTED_PROXIES is also a pass-through", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "")

      conn = conn |> conn_with({192, 0, 2, 1}, "203.0.113.7") |> run()

      assert conn.remote_ip == {192, 0, 2, 1}
    end
  end

  describe "configured, direct peer trusted" do
    test "exact-IP trust: rewrite to the client IP the proxy reports", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1")

      conn = conn |> conn_with({192, 0, 2, 1}, "203.0.113.7") |> run()

      assert conn.remote_ip == {203, 0, 113, 7}
    end

    test "CIDR trust: peer inside the network rewrites", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.0/24")

      conn = conn |> conn_with({192, 0, 2, 25}, "203.0.113.7") |> run()

      assert conn.remote_ip == {203, 0, 113, 7}
    end

    test "chained trusted proxies: walk right-to-left past trusted hops", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1,192.0.2.2")

      # Proxy A (192.0.2.2, trusted) fronted proxy B (192.0.2.1, trusted,
      # the direct peer); the client the chain validates is 203.0.113.7.
      conn = conn |> conn_with({192, 0, 2, 1}, "203.0.113.7, 192.0.2.2") |> run()

      assert conn.remote_ip == {203, 0, 113, 7}
    end

    test "trusted peer with no XFF header: remote_ip unchanged", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1")

      conn = conn |> conn_with({192, 0, 2, 1}) |> run()

      assert conn.remote_ip == {192, 0, 2, 1}
    end

    test "chain that is all trusted proxies: no rewrite", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1,192.0.2.2")

      conn = conn |> conn_with({192, 0, 2, 1}, "192.0.2.2") |> run()

      assert conn.remote_ip == {192, 0, 2, 1}
    end

    test "IPv6 exact-IP trust: rewrite", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "fd00::1")

      conn = conn |> conn_with({0xFD00, 0, 0, 0, 0, 0, 0, 1}, "203.0.113.7") |> run()

      assert conn.remote_ip == {203, 0, 113, 7}
    end
  end

  describe "configured, direct peer NOT trusted" do
    test "spoofed XFF from an untrusted client does not change remote_ip", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1")

      # A public client claiming to be behind the proxy.
      conn = conn |> conn_with({198, 51, 100, 23}, "192.0.2.1, 203.0.113.99") |> run()

      assert conn.remote_ip == {198, 51, 100, 23}
    end

    test "peer outside the CIDR is not rewritten", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.0/24")

      conn = conn |> conn_with({198, 51, 100, 1}, "203.0.113.7") |> run()

      assert conn.remote_ip == {198, 51, 100, 1}
    end
  end

  # The production listener binds {0,0,0,0,0,0,0,0} (config/runtime.exs),
  # an inet6 dual-stack socket, so IPv4 peers arrive as 8-tuple
  # ::ffff:a.b.c.d (probe: lanes/v6probe2.exs). These arms pin that the
  # mapped shape is normalized on every inspected path (D P1-1).
  describe "IPv4-mapped IPv6 peers and entries (prod dual-stack shape)" do
    test "mapped peer against a plain-IPv4 trusted entry: trusted, rewrite happens", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1")

      conn = conn |> conn_with(mapped({192, 0, 2, 1}), "203.0.113.7") |> run()

      assert conn.remote_ip == {203, 0, 113, 7}
    end

    test "mapped peer inside a plain-IPv4 CIDR entry: trusted, rewrite happens", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.0/24")

      conn = conn |> conn_with(mapped({192, 0, 2, 25}), "203.0.113.7") |> run()

      assert conn.remote_ip == {203, 0, 113, 7}
    end

    test "a mapped trusted-hop entry in the chain is walked past", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1,192.0.2.2")

      # Proxy B (192.0.2.2, trusted) reports itself in mapped form; the walk
      # must recognize it as the trusted hop and reach the real client.
      conn = conn |> conn_with({192, 0, 2, 1}, "203.0.113.7, ::ffff:192.0.2.2") |> run()

      assert conn.remote_ip == {203, 0, 113, 7}
    end

    test "a mapped decisive entry parses and is rewritten normalized", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1")

      conn = conn |> conn_with({192, 0, 2, 1}, "::ffff:203.0.113.7") |> run()

      # The client identity is the plain 4-tuple, not an ::ffff: 8-tuple,
      # so a limiter keys one bucket for this client.
      assert conn.remote_ip == {203, 0, 113, 7}
    end

    test "a TRUSTED_PROXIES entry written in mapped form matches a plain peer", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "::ffff:192.0.2.1")

      conn = conn |> conn_with({192, 0, 2, 1}, "203.0.113.7") |> run()

      assert conn.remote_ip == {203, 0, 113, 7}
    end

    test "a mapped peer that is NOT trusted stays untouched (fail closed)", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1")

      peer = mapped({198, 51, 100, 23})

      conn = conn |> conn_with(peer, "203.0.113.7") |> run()

      assert conn.remote_ip == peer
    end
  end

  # G4 (2026-11-15, D-lane P2-1): a proxy may emit X-Forwarded-For as
  # multiple field lines. The lines are comma-joined in arrival order
  # into ONE chain before the walk, instead of reading only the first
  # line — the decisive rightmost append is never invisible, and a
  # garbage decisive entry on a later line fails closed. The join lives
  # in the shared decision helper, so the contact form's socket-side
  # rewritten_remote_ip/2 call gets the same semantics.
  describe "duplicate XFF field lines (joined into one chain)" do
    defp conn_with_xff_lines(%Plug.Conn{} = conn, peer, lines) do
      conn = %{conn | remote_ip: peer}

      # Prepend in reverse so the final req_headers order (and therefore
      # get_req_header's arrival order) matches `lines`.
      lines
      |> Enum.reverse()
      |> Enum.reduce(conn, fn line, acc ->
        %{acc | req_headers: [{"x-forwarded-for", line} | acc.req_headers]}
      end)
    end

    test "entries on a second field line are walked: the rightmost append decides", %{
      conn: conn
    } do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1")

      # Two field lines. Under the old first-line-only read, the
      # 198.51.100.9 append on line 2 was invisible and the rewrite
      # landed on line 1's entry; joined, the chain is
      # [203.0.113.7, 198.51.100.9] and the decisive rightmost is
      # 198.51.100.9.
      conn = conn |> conn_with_xff_lines({192, 0, 2, 1}, ["203.0.113.7", "198.51.100.9"]) |> run()

      assert conn.remote_ip == {198, 51, 100, 9}
    end

    test "a garbage decisive entry on a later line: no rewrite (fail closed)", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1")

      # Joined chain [203.0.113.7, nil]: the decisive entry does not
      # parse, so the chain cannot be validated and remote_ip keeps the
      # trusted peer. Under the old first-line-only read this rewrote to
      # line 1's entry — accepting a chain whose decisive hop was
      # invisible.
      conn = conn |> conn_with_xff_lines({192, 0, 2, 1}, ["203.0.113.7", "not-an-ip"]) |> run()

      assert conn.remote_ip == {192, 0, 2, 1}
    end
  end

  # G4 (2026-11-15): the rewrite mark consumed by DomainRedirect for the
  # X-Forwarded-Proto scheme decision. Set only on a validated rewrite.
  describe "the trusted-proxy mark" do
    test "a rewrite marks conn.private[:trusted_proxy_source]", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1")

      conn = conn |> conn_with({192, 0, 2, 1}, "203.0.113.7") |> run()

      assert conn.remote_ip == {203, 0, 113, 7}
      assert conn.private[:trusted_proxy_source] == true
    end

    test "pass-through (unvalidatable chain) carries no mark", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1")

      conn = conn |> conn_with({192, 0, 2, 1}, "not-an-ip") |> run()

      assert conn.remote_ip == {192, 0, 2, 1}
      assert conn.private[:trusted_proxy_source] == nil
    end

    test "an untrusted peer carries no mark", %{conn: conn} do
      System.put_env("TRUSTED_PROXIES", "192.0.2.1")

      conn = conn |> conn_with({198, 51, 100, 23}, "203.0.113.7") |> run()

      assert conn.remote_ip == {198, 51, 100, 23}
      assert conn.private[:trusted_proxy_source] == nil
    end
  end
end
