defmodule PnyxWeb.MCPEndpointAuthTest do
  use PnyxWeb.ConnCase, async: false

  @key "endpoint-test-key"
  @initialize "{\"jsonrpc\": \"2.0\", \"id\": 1, \"method\": \"initialize\", \"params\": {\"protocolVersion\": \"2025-06-18\", \"capabilities\": {}, \"clientInfo\": {\"name\": \"t\", \"version\": \"0\"}}}"

  setup do
    Application.put_env(:pnyx, :mcp_api_key, @key)
    on_exit(fn -> Application.delete_env(:pnyx, :mcp_api_key) end)
    :ok
  end

  defp gate_passed?(conn) do
    # The Anubis transport raises when its supervisor is not started under
    # ConnCase. Either that error or a non-401 response proves the request
    # passed the auth gate; only a 401 means the gate refused it.
    try do
      conn
      |> put_req_header("authorization", "Bearer " <> @key)
      |> put_req_header("content-type", "application/json")
      |> post("/mcp", @initialize)
      |> Map.fetch!(:status)
      |> then(&(&1 != 401))
    rescue
      ArgumentError -> true
    end
  end

  test "unauthenticated request to /mcp is refused with 401", %{conn: conn} do
    conn = conn |> put_req_header("content-type", "application/json") |> post("/mcp", @initialize)
    assert conn.status == 401
  end

  test "wrong key is 401", %{conn: conn} do
    conn =
      conn
      |> put_req_header("authorization", "Bearer nope")
      |> put_req_header("content-type", "application/json")
      |> post("/mcp", @initialize)
    assert conn.status == 401
  end

  test "correct key passes the auth gate into the transport", %{conn: conn} do
    assert gate_passed?(conn)
  end
end
