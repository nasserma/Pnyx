defmodule PnyxWeb.MCPServer.AuthenticationTransportTest do
  use PnyxWeb.ConnCase, async: false

  import Plug.Conn
  import Pnyx.AccountsFixtures

  alias Pnyx.Accounts

  @instance_key "operator-instance-key-test"

  setup do
    Application.put_env(:pnyx, :mcp_api_key, @instance_key)
    on_exit(fn -> Application.delete_env(:pnyx, :mcp_api_key) end)

    start_supervised!(
      {PnyxWeb.MCPServer,
       transport: {:streamable_http, start: true}, session_idle_timeout: :timer.minutes(1)}
    )

    :ok
  end

  test "authenticates tool calls with the operator Bearer key" do
    initialize = %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "initialize",
      "params" => %{
        "protocolVersion" => "2025-03-26",
        "clientInfo" => %{"name" => "Authentication transport test", "version" => "1.0"},
        "capabilities" => %{}
      }
    }

    conn = mcp_post(build_conn(), "/mcp", initialize)

    assert conn.status == 200
    assert [session_id] = get_resp_header(conn, "mcp-session-id")

    initialized = %{
      "jsonrpc" => "2.0",
      "method" => "notifications/initialized"
    }

    assert build_conn()
           |> put_req_header("mcp-session-id", session_id)
           |> mcp_post("/mcp", initialized)
           |> Map.fetch!(:status) == 202

    call = %{
      "jsonrpc" => "2.0",
      "id" => 2,
      "method" => "tools/call",
      "params" => %{
        "name" => "opinions_show",
        "arguments" => %{"opinion_id" => -1}
      }
    }

    response =
      build_conn()
      |> put_req_header("mcp-session-id", session_id)
      |> mcp_post("/mcp", call)

    assert response.status == 200

    body = Jason.decode!(response.resp_body)
    assert get_in(body, ["result", "isError"])
    assert [%{"text" => "Opinion not found."}] = get_in(body, ["result", "content"])
  end

  test "a per-user API key alone no longer passes the endpoint gate" do
    admin = admin_fixture()

    {:ok, api_key} =
      Accounts.create_api_key_for_user(admin, %{"name" => "MCP transport", "scope" => :write})

    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> post("/mcp?key=#{api_key.token}", Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "initialize",
        "params" => %{
          "protocolVersion" => "2025-03-26",
          "clientInfo" => %{"name" => "t", "version" => "1.0"},
          "capabilities" => %{}
        }
      }))

    # Operator-gate posture: the endpoint requires the instance Bearer key;
    # a bare query-param per-user key does not admit a caller.
    assert conn.status == 401
  end

  defp mcp_post(conn, endpoint, message) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer " <> @instance_key)
    |> post(endpoint, Jason.encode!(message))
  end
end
