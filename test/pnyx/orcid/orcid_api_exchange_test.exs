defmodule Pnyx.Orcid.OrcidAPIExchangeTest do
  use ExUnit.Case, async: false

  alias Pnyx.Orcid.OrcidAPI

  setup {Req.Test, :verify_on_exit!}

  setup do
    saved_config = [
      {:pnyx, :orcid_base_url, Application.fetch_env(:pnyx, :orcid_base_url)},
      {:pnyx, :oidc_req_options, Application.fetch_env(:pnyx, :oidc_req_options)}
    ]

    Application.put_env(:pnyx, :orcid_base_url, "https://orcid.test")
    Application.put_env(:pnyx, :oidc_req_options, plug: {Req.Test, __MODULE__})

    on_exit(fn -> Enum.each(saved_config, &restore_config/1) end)
  end

  test "posts the token request as a urlencoded form and parses the response" do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.method == "POST"
      assert conn.request_path == "/oauth/token"

      assert [content_type] = Plug.Conn.get_req_header(conn, "content-type")
      assert String.starts_with?(content_type, "application/x-www-form-urlencoded")

      {:ok, body, conn} = Plug.Conn.read_body(conn)
      params = URI.decode_query(body)

      assert params["client_id"] == "client-123"
      assert params["client_secret"] == "secret-456"
      assert params["grant_type"] == "authorization_code"
      assert params["code"] == "the-code"
      assert params["redirect_uri"] == "https://example.test/auth/orcid/callback"

      Req.Test.json(conn, %{
        "orcid" => "0000-0002-1825-0097",
        "name" => %{
          "given-names" => %{"value" => "Josiah"},
          "family-name" => %{"value" => "Carberry"}
        },
        "access_token" => "tok-abc"
      })
    end)

    assert OrcidAPI.exchange_code(
             "the-code",
             "client-123",
             "secret-456",
             "https://example.test/auth/orcid/callback"
           ) ==
             {:ok,
              %{
                orcid_id: "0000-0002-1825-0097",
                name: "Josiah Carberry",
                access_token: "tok-abc"
              }}
  end

  test "reads the plain string name the token response carries" do
    # ORCID's token response carries the name as a string, not a nested
    # given-names/family-name object (ORCID_AUTH_WITH_OPENID_CONNECT.md).
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.request_path == "/oauth/token"

      Req.Test.json(conn, %{
        "orcid" => "0000-0002-1825-0097",
        "name" => "Josiah Carberry",
        "access_token" => "tok-abc"
      })
    end)

    assert OrcidAPI.exchange_code(
             "the-code",
             "client-123",
             "secret-456",
             "https://example.test/auth/orcid/callback"
           ) ==
             {:ok,
              %{
                orcid_id: "0000-0002-1825-0097",
                name: "Josiah Carberry",
                access_token: "tok-abc"
              }}
  end

  test "returns an error tuple for a non-200 token response" do
    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{"error" => "invalid_grant"})
    end)

    assert OrcidAPI.exchange_code(
             "the-code",
             "client-123",
             "secret-456",
             "https://example.test/auth/orcid/callback"
           ) == {:error, "token exchange failed"}
  end

  defp restore_config({app, key, {:ok, value}}), do: Application.put_env(app, key, value)
  defp restore_config({app, key, :error}), do: Application.delete_env(app, key)
end
