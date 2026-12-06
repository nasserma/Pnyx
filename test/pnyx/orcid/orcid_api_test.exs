defmodule Pnyx.Orcid.OrcidAPITest do
  use ExUnit.Case, async: true

  alias Pnyx.Orcid.OrcidAPI

  # Structure captured live from pub.orcid.org/v3.0 2026-10-01.
  @employments_response %{
    "last-modified-date" => %{"value" => 1_405_895_111_316},
    "affiliation-group" => [
      %{
        "last-modified-date" => %{"value" => 1_405_895_111_316},
        "external-ids" => %{"external-id" => []},
        "summaries" => [
          %{
            "employment-summary" => %{
              "created-date" => %{"value" => 1_386_356_791_400},
              "department-name" => "Psychoceramics",
              "role-title" => "Professor",
              "start-date" => %{
                "year" => %{"value" => "1930"},
                "month" => %{"value" => "02"},
                "day" => %{"value" => "29"}
              },
              "end-date" => nil,
              "organization" => %{
                "name" => "Wesleyan University",
                "address" => %{"city" => "Middletown", "region" => "CT", "country" => "US"},
                "disambiguated-organization" => %{
                  "disambiguated-organization-identifier" => "5468",
                  "disambiguation-source" => "RINGGOLD"
                }
              }
            }
          }
        ]
      }
    ],
    "path" => "/0000-0002-1825-0097/employments"
  }

  describe "generate_authorize_url/3" do
    test "returns a valid authorize URL with required parameters" do
      {url, state} =
        OrcidAPI.generate_authorize_url(
          "client_123",
          "https://example.com/auth/orcid/callback",
          "st4te"
        )

      assert String.starts_with?(url, "https://orcid.org/oauth/authorize?")
      assert String.contains?(url, "client_id=client_123")
      assert String.contains?(url, "response_type=code")
      assert String.contains?(url, "scope=%2Fread-limited")
      assert String.contains?(url, URI.encode_www_form("https://example.com/auth/orcid/callback"))
      assert String.contains?(url, "state=st4te")
      assert state == "st4te"
    end
  end

  describe "parse_employments/1" do
    test "parses employment summaries from the ORCID record structure" do
      assert [employment] = OrcidAPI.parse_employments(@employments_response)

      assert employment["role-title"] == "Professor"
      assert employment["department-name"] == "Psychoceramics"
      assert employment["start-date"]["year"] == "1930"
      assert employment["start-date"]["month"] == "02"
      assert employment["end-date"] == nil
      assert employment["organization"]["name"] == "Wesleyan University"
      assert employment["organization"]["city"] == "Middletown"
      assert employment["organization"]["country"] == "US"
      assert employment["organization"]["disambiguated-id"] == "5468"
      assert employment["organization"]["disambiguated-source"] == "RINGGOLD"
    end

    test "handles multiple affiliation groups" do
      response = %{
        "affiliation-group" => [
          %{"summaries" => [%{"employment-summary" => %{"role-title" => "Professor"}}]},
          %{"summaries" => [%{"employment-summary" => %{"role-title" => "Chief Scientist"}}]}
        ]
      }

      assert length(OrcidAPI.parse_employments(response)) == 2
    end

    test "returns [] for malformed input" do
      assert OrcidAPI.parse_employments(%{}) == []
      assert OrcidAPI.parse_employments(%{"affiliation-group" => "not-a-list"}) == []
      assert OrcidAPI.parse_employments(nil) == []
    end

    test "skips summaries without an employment-summary key" do
      response = %{"affiliation-group" => [%{"summaries" => [%{"other" => true}]}]}
      assert OrcidAPI.parse_employments(response) == []
    end
  end
end