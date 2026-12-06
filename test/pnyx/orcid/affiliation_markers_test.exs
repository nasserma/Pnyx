defmodule Pnyx.Orcid.AffiliationMarkersTest do
  @moduledoc """
  The affiliation institution is pure instance config (R-9, 2026-11-15):
  `:orcid_institution_markers` (exact normalized ORCID organization
  names, variants spelled out as additional entries) and the optional
  `:orcid_institution_wikidata_id`. The package default is EMPTY — the
  tree ships no institution names — so an unconfigured instance matches
  nothing, including the values this module previously hardcoded.
  """
  use ExUnit.Case, async: false

  alias Pnyx.Orcid.Affiliation

  @key :orcid_institution_markers
  @wikidata_key :orcid_institution_wikidata_id

  @employment %{
    "role-title" => "Professor",
    "start-date" => %{"year" => "2015"},
    "end-date" => nil,
    "organization" => %{"name" => "Cornell University", "city" => "Ithaca"}
  }

  setup do
    original_markers = Application.get_env(:pnyx, @key)
    original_wikidata = Application.get_env(:pnyx, @wikidata_key)

    on_exit(fn ->
      restore_env(@key, original_markers)
      restore_env(@wikidata_key, original_wikidata)
    end)

    :ok
  end

  test "unconfigured (the package default), nothing matches — including the formerly hardcoded values" do
    Application.delete_env(:pnyx, @key)
    Application.delete_env(:pnyx, @wikidata_key)

    # The marker, name variants and Wikidata id this tree used to hardcode
    # must no longer match out of the box.
    for name <- ["example", "Example University", "EU", "U of Example"] do
      employment = put_in(@employment, ["organization", "name"], name)
      refute Affiliation.affiliated?([employment]), "expected no match for #{name}"
    end

    legacy_assertion =
      put_in(@employment, ["organization"], %{
        "name" => "Example University",
        "disambiguated-id" => "Q1234567",
        "disambiguated-source" => "WIKIDATA"
      })

    refute Affiliation.affiliated?([legacy_assertion])

    # And no other institution matches either.
    refute Affiliation.affiliated?([@employment])
  end

  test "a configured instance matches exactly its own markers" do
    Application.put_env(:pnyx, @key, ["cornell university", "cu"])
    Application.delete_env(:pnyx, @wikidata_key)

    assert Affiliation.affiliated?([@employment])
    assert Affiliation.affiliated?([put_in(@employment, ["organization", "name"], "CU")])

    # Another institution matches nothing, configured or not.
    refute Affiliation.affiliated?([put_in(@employment, ["organization", "name"], "Wesleyan University")])
  end

  test "a configured Wikidata id matches the institution's own ORCID assertion" do
    Application.put_env(:pnyx, @key, [])
    Application.put_env(:pnyx, @wikidata_key, "Q42")

    assertion =
      put_in(@employment, ["organization"], %{
        "name" => "Anything At All",
        "disambiguated-id" => "Q42",
        "disambiguated-source" => "WIKIDATA"
      })

    assert Affiliation.affiliated?([assertion])

    # A different id, or a non-WIKIDATA identifier system, does not match.
    refute Affiliation.affiliated?([put_in(@employment, ["organization", "disambiguated-id"], "Q43")])

    refute Affiliation.affiliated?([
             put_in(@employment, ["organization"], %{
               "name" => "Anything At All",
               "disambiguated-id" => "Q42",
               "disambiguated-source" => "RINGGOLD"
             })
           ])
  end

  defp restore_env(_key, nil), do: :ok
  defp restore_env(key, value), do: Application.put_env(:pnyx, key, value)
end
