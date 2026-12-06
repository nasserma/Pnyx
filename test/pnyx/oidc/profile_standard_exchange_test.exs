defmodule Pnyx.Oidc.ProfileStandardExchangeTest do
  use ExUnit.Case, async: false

  alias Pnyx.Oidc.Profile.Standard

  setup {Req.Test, :verify_on_exit!}

  setup do
    saved_config = [
      {:pnyx, :oidc_req_options, Application.fetch_env(:pnyx, :oidc_req_options)}
    ]

    Application.put_env(:pnyx, :oidc_req_options, plug: {Req.Test, __MODULE__})

    on_exit(fn -> Enum.each(saved_config, &restore_config/1) end)
  end

  test "posts the token request as a urlencoded form and parses the response" do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.method == "POST"
      assert conn.request_path == "/token"

      assert [content_type] = Plug.Conn.get_req_header(conn, "content-type")
      assert String.starts_with?(content_type, "application/x-www-form-urlencoded")

      {:ok, body, conn} = Plug.Conn.read_body(conn)
      params = URI.decode_query(body)

      assert params["client_id"] == "client-123"
      assert params["client_secret"] == "secret-456"
      assert params["grant_type"] == "authorization_code"
      assert params["code"] == "the-code"
      assert params["redirect_uri"] == "https://example.test/auth/idp/callback"

      Req.Test.json(conn, %{
        "sub" => "sub-1",
        "name" => "Ada",
        "access_token" => "at",
        "id_token" => "it"
      })
    end)

    assert Standard.exchange(%{name: "idp", provider_type: :oidc}, %{
             token_endpoint: "https://idp.test/token",
             code: "the-code",
             client_id: "client-123",
             client_secret: "secret-456",
             redirect_uri: "https://example.test/auth/idp/callback"
           }) ==
             {:ok, %{subject: "sub-1", name: "Ada", extras: %{access_token: "at", id_token: "it"}}}
  end

  defp restore_config({app, key, {:ok, value}}), do: Application.put_env(app, key, value)
  defp restore_config({app, key, :error}), do: Application.delete_env(app, key)
end
