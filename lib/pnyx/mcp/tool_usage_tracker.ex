defmodule Pnyx.MCP.ToolUsageTracker do
  @moduledoc """
  Resolves the MCP caller from their API key. Pnyx keeps no analytics, so
  nothing about the invocation is recorded; this module only authenticates.

  Operator-gate era (owner ruling 2026-10-04): /mcp is operator-only, gated
  at the HTTP layer by a configured instance key (MCPAuthPlug). A request
  bearing that instance key is an authenticated operator; per-user API keys
  (Settings page) remain a secondary path that also resolves a user.
  """

  alias Anubis.Server.Frame
  alias Pnyx.Accounts

  @doc """
  Authenticates the tool invocation and returns the
  `Accounts.get_user_by_api_key/1` result. When the presented credential is
  the configured instance-wide MCP key (the operator's), it authenticates
  without a per-user key row.
  """
  def track(tool_module, frame, opts \\ []) do
    key = get_api_key(frame)

    result =
      opts[:user_result] ||
        (key && operator_key?(key) && {:ok, :operator}) ||
        key
        |> Accounts.get_user_by_api_key(required_scope: opts[:required_scope])
        |> normalize_user_result()

    _ = tool_module

    result
  end

  defp operator_key?(key) when is_binary(key) do
    case Application.get_env(:pnyx, :mcp_api_key) do
      configured when is_binary(configured) and configured != "" ->
        Plug.Crypto.secure_compare(key, configured)

      _ ->
        false
    end
  end

  defp operator_key?(_), do: false

  defp normalize_user_result({:error, :insufficient_scope}), do: {:error, :invalid_api_key}
  defp normalize_user_result(result), do: result

  defp get_api_key(frame) do
    get_bearer_token(frame) || get_query_param(frame, "key")
  end

  defp get_bearer_token(%Frame{context: %{headers: headers}}) when is_map(headers) do
    headers
    |> Map.get("authorization")
    |> parse_bearer_token()
  end

  defp get_bearer_token(_frame), do: nil

  defp parse_bearer_token(value) when is_binary(value) do
    case String.split(value, ~r/\s+/, parts: 2, trim: true) do
      [scheme, token] ->
        if String.downcase(scheme) == "bearer" and String.trim(token) != "",
          do: String.trim(token)

      _ ->
        nil
    end
  end

  defp parse_bearer_token(_value), do: nil

  defp get_query_param(%Frame{assigns: assigns}, key) do
    case assigns[:query_params] do
      %{} = params -> Map.get(params, key)
      _ -> nil
    end
  end

  defp get_query_param(_frame, _key), do: nil
end
