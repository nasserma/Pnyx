defmodule PnyxWeb.Plugs.MCPAuthPlugTest do
  use PnyxWeb.ConnCase, async: false

  import Plug.Conn

  @key "test-operator-key-1234"

  setup do
    on_exit(fn -> Application.delete_env(:pnyx, :mcp_api_key) end)
    :ok
  end

  describe "with no key configured" do
    test "refuses every request (fail closed)", %{conn: conn} do
      Application.delete_env(:pnyx, :mcp_api_key)

      conn =
        conn
        |> put_req_header("authorization", "Bearer anything")
        |> PnyxWeb.Plugs.MCPAuthPlug.call([])

      assert conn.status == 401
      assert conn.halted
      assert conn.resp_body == ~s({"error":"unauthorized"})
    end

    test "empty configured key also refuses", %{conn: conn} do
      Application.put_env(:pnyx, :mcp_api_key, "")

      conn =
        conn
        |> put_req_header("authorization", "Bearer anything")
        |> PnyxWeb.Plugs.MCPAuthPlug.call([])

      assert conn.status == 401
      assert conn.halted
    end
  end

  describe "with a key configured" do
    setup do
      Application.put_env(:pnyx, :mcp_api_key, @key)
      :ok
    end

    test "missing Authorization header is 401", %{conn: conn} do
      conn = PnyxWeb.Plugs.MCPAuthPlug.call(conn, [])
      assert conn.status == 401
      assert conn.halted
    end

    test "non-Bearer scheme is 401", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Basic dXNlcjpwYXNz")
        |> PnyxWeb.Plugs.MCPAuthPlug.call([])

      assert conn.status == 401
      assert conn.halted
    end

    test "wrong token is 401", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Bearer wrong-key")
        |> PnyxWeb.Plugs.MCPAuthPlug.call([])

      assert conn.status == 401
      assert conn.halted
    end

    test "correct token passes through without halting", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Bearer " <> @key)
        |> PnyxWeb.Plugs.MCPAuthPlug.call([])

      assert conn.halted == false
      assert conn.status == nil
    end

    test "token with stray whitespace after Bearer is trimmed and accepted", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Bearer  " <> @key <> "  ")
        |> PnyxWeb.Plugs.MCPAuthPlug.call([])

      assert conn.halted == false
    end

    test "401 includes WWW-Authenticate header", %{conn: conn} do
      conn = PnyxWeb.Plugs.MCPAuthPlug.call(conn, [])
      assert get_resp_header(conn, "www-authenticate") == [~s(Bearer realm="MCP")]
    end
  end
end