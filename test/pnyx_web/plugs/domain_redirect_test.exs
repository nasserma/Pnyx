defmodule PnyxWeb.Plugs.DomainRedirectTest do
  # Not async: the tests reconfigure the :pnyx,
  # PnyxWeb.Endpoint application env (the plug's runtime source for
  # the canonical host) and restore it in on_exit.
  use PnyxWeb.ConnCase, async: false
  alias PnyxWeb.Plugs.DomainRedirect

  setup do
    original = Application.get_env(:pnyx, PnyxWeb.Endpoint, [])

    on_exit(fn ->
      Application.put_env(:pnyx, PnyxWeb.Endpoint, original)
    end)

    # Preserve the pre-change test copy: the canonical host the tests
    # exercise is pnyx.local (the old hardcoded value), now set through
    # the endpoint URL config instead of hardcoded in the plug.
    set_canonical_host("pnyx.local")
    :ok
  end

  defp set_canonical_host(host) do
    env = Application.get_env(:pnyx, PnyxWeb.Endpoint, [])

    url = env |> Keyword.get(:url, []) |> Keyword.put(:host, host)

    Application.put_env(:pnyx, PnyxWeb.Endpoint, Keyword.put(env, :url, url))
  end

  defp conn_with_host_and_path(conn, host, path, query_string \\ "") do
    conn = %{
      conn
      | req_headers: [{"host", host} | conn.req_headers],
        request_path: path,
        query_string: query_string
    }

    # Set scheme to https for tests
    %{conn | scheme: :https}
  end

  describe "domain redirect" do
    test "redirects www.pnyx.local to pnyx.local (canonical host from endpoint config)", %{
      conn: conn
    } do
      conn =
        conn
        |> conn_with_host_and_path("www.pnyx.local", "/")

      conn = DomainRedirect.call(conn, [])

      assert conn.status == 307
      assert conn.halted == true
      assert get_resp_header(conn, "location") == ["https://pnyx.local/"]
    end

    test "redirects www.pnyx.local and preserves path and query", %{conn: conn} do
      conn =
        conn
        |> conn_with_host_and_path("www.pnyx.local", "/some/path", "param=value")

      conn = DomainRedirect.call(conn, [])

      assert conn.status == 307
      assert conn.halted == true

      assert get_resp_header(conn, "location") == [
               "https://pnyx.local/some/path?param=value"
             ]
    end

    test "redirects www.pnyx.local on a bare path", %{conn: conn} do
      conn =
        conn
        |> conn_with_host_and_path("www.pnyx.local", "/polls")

      conn = DomainRedirect.call(conn, [])

      assert conn.status == 307
      assert conn.halted == true
      assert get_resp_header(conn, "location") == ["https://pnyx.local/polls"]
    end

    test "does not redirect pnyx.local", %{conn: conn} do
      conn =
        conn
        |> conn_with_host_and_path("pnyx.local", "/")

      conn = DomainRedirect.call(conn, [])

      # Connection should be unchanged (not halted)
      assert conn.halted == false
      assert conn.status == nil
    end

    test "does not redirect other domains", %{conn: conn} do
      conn =
        conn
        |> conn_with_host_and_path("example.com", "/")

      conn = DomainRedirect.call(conn, [])

      # Connection should be unchanged (not halted)
      assert conn.halted == false
      assert conn.status == nil
    end

    test "preserves query parameters in redirect", %{conn: conn} do
      conn =
        conn
        |> conn_with_host_and_path("www.pnyx.local", "/search", "q=test&page=2")

      conn = DomainRedirect.call(conn, [])

      assert conn.status == 307
      assert conn.halted == true
      assert get_resp_header(conn, "location") == ["https://pnyx.local/search?q=test&page=2"]
    end

    test "follows a reconfigured canonical host (prod derives it from PHX_HOST)", %{conn: conn} do
      # runtime.exs maps PHX_HOST -> endpoint url host; simulate that here.
      set_canonical_host("deliberation.example")

      conn =
        conn
        |> conn_with_host_and_path("www.deliberation.example", "/")

      conn = DomainRedirect.call(conn, [])

      assert conn.status == 307
      assert conn.halted == true
      assert get_resp_header(conn, "location") == ["https://deliberation.example/"]
    end

    test "is a no-op when no canonical host is configured", %{conn: conn} do
      set_canonical_host(nil)

      conn =
        conn
        |> conn_with_host_and_path("www.pnyx.local", "/")

      conn = DomainRedirect.call(conn, [])

      assert conn.halted == false
      assert conn.status == nil
    end
  end

  # G4 (2026-11-15): X-Forwarded-Proto decides the redirect scheme
  # ONLY under the trusted-proxy mark (conn.private[:trusted_proxy_source],
  # set by TrustedProxyRemoteIP on a validated rewrite). Without the
  # mark the header is client-spoofable and conn.scheme decides.
  describe "redirect scheme under the trusted-proxy mark (G4)" do
    defp conn_with_proto(conn, proto, marked?) do
      conn = %{
        conn
        | req_headers: [
            {"host", "www.pnyx.local"},
            {"x-forwarded-proto", proto} | conn.req_headers
          ],
          request_path: "/",
          query_string: ""
      }

      conn = %{conn | scheme: :http}

      if marked? do
        Plug.Conn.put_private(conn, :trusted_proxy_source, true)
      else
        conn
      end
    end

    test "uses X-Forwarded-Proto https when the trusted-proxy mark is set", %{conn: conn} do
      conn = conn |> conn_with_proto("https", true)

      conn = DomainRedirect.call(conn, [])

      assert conn.status == 307
      assert get_resp_header(conn, "location") == ["https://pnyx.local/"]
    end

    test "ignores X-Forwarded-Proto without the trusted-proxy mark", %{conn: conn} do
      # The socket spoke plain HTTP and the header is untrusted here:
      # conn.scheme decides, so the redirect must NOT claim https.
      conn = conn |> conn_with_proto("https", false)

      conn = DomainRedirect.call(conn, [])

      assert conn.status == 307
      assert get_resp_header(conn, "location") == ["http://pnyx.local/"]
    end

    test "falls back to conn.scheme when the marked proto is garbage", %{conn: conn} do
      conn = conn |> conn_with_proto("gopher", true)

      conn = DomainRedirect.call(conn, [])

      assert conn.status == 307
      assert get_resp_header(conn, "location") == ["http://pnyx.local/"]
    end
  end
end
