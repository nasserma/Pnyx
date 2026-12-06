defmodule Pnyx.Orcid.AffiliationTest do
  @moduledoc """
  The affiliation heuristics against a CONFIGURED fixture institution
  ("Meridian University"). The package itself ships no institution names
  — :orcid_institution_markers / :orcid_institution_wikidata_id default
  EMPTY (owner decision 2026-11-15, R-9) — so this suite names its own
  fixture institution in the Application env instead of relying on any
  shipped default.
  """
  use ExUnit.Case, async: false

  alias Pnyx.Orcid.Affiliation

  @markers ["meridian university", "mu", "u of meridian"]
  @wikidata_id "Q9999999"

  @institution_employment %{
    "role-title" => "Professor",
    "department-name" => "Chemical Engineering",
    "start-date" => %{"year" => "2015", "month" => "07", "day" => "01"},
    "end-date" => nil,
    "organization" => %{
      "name" => "Meridian University",
      "city" => "Meridian",
      "region" => "ON",
      "country" => "CA",
      "disambiguated-id" => "1234",
      "disambiguated-source" => "RINGGOLD"
    }
  }

  @past_institution_employment %{
    "role-title" => "Postdoc",
    "start-date" => %{"year" => "2008", "month" => "01", "day" => "01"},
    "end-date" => %{"year" => "2010"},
    "organization" => %{"name" => "Meridian University", "city" => "Meridian"}
  }

  @other_employment %{
    "role-title" => "Professor",
    "start-date" => %{"year" => "1990"},
    "end-date" => nil,
    "organization" => %{"name" => "Wesleyan University", "city" => "Middletown"}
  }

  setup do
    original_markers = Application.get_env(:pnyx, :orcid_institution_markers)
    original_wikidata = Application.get_env(:pnyx, :orcid_institution_wikidata_id)

    Application.put_env(:pnyx, :orcid_institution_markers, @markers)
    Application.put_env(:pnyx, :orcid_institution_wikidata_id, @wikidata_id)

    on_exit(fn ->
      restore_env(:orcid_institution_markers, original_markers)
      restore_env(:orcid_institution_wikidata_id, original_wikidata)
    end)

    :ok
  end

  describe "affiliated?/1 against the configured institution" do
    test "true for a current employment at the institution" do
      assert Affiliation.affiliated?([@institution_employment])
    end

    test "true for every configured marker, in any casing or spacing" do
      for name <- ["Meridian University", "MU", " U of  Meridian "] do
        employment = put_in(@institution_employment, ["organization", "name"], name)
        assert Affiliation.affiliated?([employment]), "expected match for #{name}"
      end
    end

    test "true via the institution's ORCID/Wikidata disambiguated-id assertion" do
      employment =
        put_in(@institution_employment, ["organization"], %{
          "name" => "Something Else Entirely",
          "disambiguated-id" => @wikidata_id,
          "disambiguated-source" => "WIKIDATA"
        })

      assert Affiliation.affiliated?([employment])
    end

    test "false when the disambiguated id is not the configured one" do
      employment =
        put_in(@institution_employment, ["organization"], %{
          "name" => "Something Else Entirely",
          "disambiguated-id" => "Q0000001",
          "disambiguated-source" => "WIKIDATA"
        })

      refute Affiliation.affiliated?([employment])
    end

    test "false for an employment that ended too long ago" do
      refute Affiliation.affiliated?([@past_institution_employment])
    end

    test "false for other institutions" do
      refute Affiliation.affiliated?([@other_employment])
    end

    test "false for empty or invalid input" do
      refute Affiliation.affiliated?([])
      refute Affiliation.affiliated?(nil)
      refute Affiliation.affiliated?([%{}])
    end

    test "false for everything when the instance configures no institution" do
      # The package default is EMPTY (R-9): no marker and no
      # disambiguated id ships in the tree, so an unconfigured instance
      # matches nothing.
      Application.delete_env(:pnyx, :orcid_institution_markers)
      Application.delete_env(:pnyx, :orcid_institution_wikidata_id)

      refute Affiliation.affiliated?([@institution_employment])
      refute Affiliation.affiliated?([@other_employment])
    end
  end

  describe "faculty_signal?/1" do
    test "true for professor roles" do
      for title <- ["Professor", "Associate Professor", "assistant professor"] do
        assert Affiliation.faculty_signal?([%{@institution_employment | "role-title" => title}])
      end
    end

    test "true for other teaching roles" do
      assert Affiliation.faculty_signal?([%{@institution_employment | "role-title" => "Lecturer"}])
      assert Affiliation.faculty_signal?([%{@institution_employment | "role-title" => "Faculty Member"}])
      assert Affiliation.faculty_signal?([%{@institution_employment | "role-title" => "Instructor"}])
    end

    test "false for non-faculty roles" do
      refute Affiliation.faculty_signal?([%{@institution_employment | "role-title" => "PhD Student"}])
      refute Affiliation.faculty_signal?([%{@institution_employment | "role-title" => nil}])
      refute Affiliation.faculty_signal?([%{@institution_employment | "role-title" => "Chief Scientist"}])
    end
  end

  describe "institution_employments/1" do
    test "returns only the institution's entries, most recent first" do
      employments = [@past_institution_employment, @other_employment, @institution_employment]

      assert [recent | _rest] = Affiliation.institution_employments(employments)
      assert recent["start-date"]["year"] == "2015"
    end
  end

  defp restore_env(_key, nil), do: :ok
  defp restore_env(key, value), do: Application.put_env(:pnyx, key, value)
end
