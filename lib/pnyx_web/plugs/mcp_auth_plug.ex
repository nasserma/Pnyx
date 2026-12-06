defmodule PnyxWeb.Plugs.MCPAuthPlug do
  @moduledoc """
  Bearer-token gate for the /mcp endpoint (owner ruling 2026-10-04: the
  MCP endpoint is operator-only, used for anonymous analysis for advice
  and decision making).

  The key is configuration, not code:

      config :pnyx, :mcp_api_key, System.get_env("MCP_API_KEY")

  Behaviour is fail-closed: when no key is configured the endpoint
  refuses every request. Requests must present
  `Authorization: Bearer <key>` with a constant-time comparison. On
  failure the plug responds 401 with a generic body and never reveals
  whether a key is configured.

  The plug runs first in the :mcp pipeline, ahead of MCPSessionPlug and
  MCPClusterGuard: unauthenticated requests never reach session
  handling or the Anubis transport.
  """

  import Plug.Conn

  @behaviour Plug

  @realm "MCP"

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    expected = Application.get_env(:pnyx, :mcp_api_key)

    case expected do
      key when is_binary(key) and key != "" ->
        verify(conn, key)

      _ ->
        # Fail closed: endpoint disabled without a configured key.
        unauthorized(conn)
    end
  end

  defp verify(conn, expected) do
    case bearer_token(conn) do
      {:ok, token} ->
        if Plug.Crypto.secure_compare(token, expected) do
          conn
        else
          unauthorized(conn)
        end

      :error ->
        unauthorized(conn)
    end
  end

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      [value | _] ->
        # "Bearer <token>" splits to ["", "<token>"]; a bare "Bearer" or a
        # different scheme keeps the full string as the only element.
        case String.split(value, " ", parts: 2, trim: true) do
          ["Bearer", token] when token != "" -> {:ok, String.trim(token)}
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp unauthorized(conn) do
    conn
    |> put_resp_header("www-authenticate", ~s(Bearer realm="#{@realm}"))
    |> put_resp_content_type("application/json")
    |> send_resp(401, ~s({"error":"unauthorized"}))
    |> halt()
  end
end