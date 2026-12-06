defmodule Pnyx.Orcid.OrcidAPIEmploymentsTest do
  # Wire-level tests for the public-record employments read. The
  # expectations pin the address and headers the ORCID 3.0 Public API
  # documents (ORCID-model record_3.0 README, "Calls": an activities
  # section is GET https://[HOST]/v3.0/[ORCID]/[SECTION]s, with
  # pub.orcid.org as the Public API host on the production registry).
  use ExUnit.Case, async: false

  alias Pnyx.Orcid.OrcidAPI

  @orcid_id "0000-0002-1825-0097"

  # Structure captured from pub.orcid.org/v3.0 (see orcid_api_test.exs).
  @employments_response %{
    "last-modified-date" => %{"value" => 1_405_895_111_316},
    "affiliation-group" => [
      %{
        "summaries" => [
          %{
            "employment-summary" => %{
              "department-name" => "Psychoceramics",
              "role-title" => "Professor",
              "start-date" => %{"year" => %{"value" => "1930"}},
              "end-date" => nil,
              "organization" => %{
                "name" => "Wesleyan University",
                "address" => %{"city" => "Middletown", "region" => "CT", "country" => "US"}
              }
            }
          }
        ]
      }
    ]
  }

  setup {Req.Test, :verify_on_exit!}

  setup do
    saved_config = [
      {:pnyx, :orcid_api_base_url, Application.fetch_env(:pnyx, :orcid_api_base_url)},
      {:pnyx, :oidc_req_options, Application.fetch_env(:pnyx, :oidc_req_options)}
    ]

    Application.put_env(:pnyx, :orcid_api_base_url, "https://pub.orcid.test")
    Application.put_env(:pnyx, :oidc_req_options, plug: {Req.Test, __MODULE__})

    on_exit(fn -> Enum.each(saved_config, &restore_config/1) end)
  end

  test "requests the /v3.0 employments section on the public host with the sign-in token" do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.method == "GET"
      assert conn.host == "pub.orcid.test"
      assert conn.request_path == "/v3.0/#{@orcid_id}/employments"
      assert Plug.Conn.get_req_header(conn, "accept") == ["application/json"]
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer tok-abc"]

      Req.Test.json(conn, @employments_response)
    end)

    assert {:ok, [employment]} = OrcidAPI.fetch_employments("tok-abc", @orcid_id)
    assert employment["role-title"] == "Professor"
    assert employment["organization"]["name"] == "Wesleyan University"
    assert employment["start-date"]["year"] == "1930"
  end

  test "builds the public-record address from the configured API base" do
    assert OrcidAPI.employments_url(@orcid_id) ==
             "https://pub.orcid.test/v3.0/#{@orcid_id}/employments"
  end

  test "an empty public record yields an empty list" do
    Req.Test.expect(__MODULE__, fn conn ->
      Req.Test.json(conn, %{"affiliation-group" => []})
    end)

    assert OrcidAPI.fetch_employments("tok-abc", @orcid_id) == {:ok, []}
  end

  test "a rejected read is an error tuple, never a crash" do
    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_status(401)
      |> Req.Test.json(%{"error" => "invalid_token"})
    end)

    assert OrcidAPI.fetch_employments("tok-abc", @orcid_id) ==
             {:error, "record fetch failed"}
  end

  defp restore_config({app, key, {:ok, value}}), do: Application.put_env(app, key, value)
  defp restore_config({app, key, :error}), do: Application.delete_env(app, key)
end
