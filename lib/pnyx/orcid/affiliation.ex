defmodule Pnyx.Orcid.Affiliation do
  @moduledoc """
  Heuristics over parsed ORCID employments — instance-configured, with an
  empty package default.

  The package ships NO institution names: every organization marker and
  institutional identifier comes from this instance's configuration
  (`:orcid_institution_markers`, `:orcid_institution_wikidata_id` — see
  config/config.exs). An instance that wants affiliation heuristics names
  its own institution there; with nothing configured, no employment ever
  matches. Matching semantics for a configured instance are unchanged
  from the legacy behavior: exact match on the normalized ORCID
  organization name against one of the configured markers, or the
  institution's ORCID/Wikidata disambiguated-id assertion.

  `affiliated?/1` answers whether any employment record points at the
  configured institution and is current (no end date, or ended within
  the last 12 months to tolerate records that lag reality).

  `faculty_signal?/1` is advisory only: role-title is free text in ORCID
  and often self-asserted, so it is recorded and shown but never gates
  anything on its own.
  """

  # Deliberately loose; this is a signal, not a gate.
  @faculty_role_patterns ~r/professor|faculty|lecturer|instructor/i

  @spec affiliated?([map()]) :: boolean()
  def affiliated?(employments) when is_list(employments) do
    Enum.any?(employments, &affiliation_employment?/1)
  end

  def affiliated?(_), do: false

  @spec faculty_signal?([map()]) :: boolean()
  def faculty_signal?(employments) when is_list(employments) do
    Enum.any?(employments, fn
      %{"role-title" => title} when is_binary(title) ->
        Regex.match?(@faculty_role_patterns, title)

      _ ->
        false
    end)
  end

  def faculty_signal?(_), do: false

  @doc """
  Returns the parsed employment summaries that match the configured
  institution, most recent first, for display or admin review.
  """
  @spec institution_employments([map()]) :: [map()]
  def institution_employments(employments) when is_list(employments) do
    employments
    |> Enum.filter(&affiliation_employment?/1)
    |> Enum.sort_by(fn e -> e["start-date"]["year"] end, :desc)
  end

  def institution_employments(_), do: []

  defp affiliation_employment?(%{"organization" => org} = employment)
       when is_map(org) do
    org_matches?(org) and current?(employment)
  end

  defp affiliation_employment?(_), do: false

  defp org_matches?(%{"name" => name} = org) do
    normalized = normalize(name)

    # Exact normalized-name match against the instance's configured
    # markers (name variants are simply additional markers — spell them
    # out in the config list, e.g. both the official name and common
    # abbreviations).
    name_match? = Enum.any?(institution_markers(), &(normalized == &1))

    # The institution's own ORCID member assertion (disambiguated id)
    # is stronger evidence than a self-typed organization name.
    disambiguated_match? =
      case org do
        %{"disambiguated-id" => id, "disambiguated-source" => "WIKIDATA"} ->
          id != nil and id == institution_wikidata_id()

        _ ->
          false
      end

    name_match? or disambiguated_match?
  end

  defp org_matches?(_), do: false

  defp current?(%{"end-date" => nil}), do: true

  defp current?(%{"end-date" => %{"year" => year}}) when is_binary(year) do
    case Integer.parse(year) do
      {ended, _} -> ended >= current_year() - 1
      :error -> true
    end
  end

  defp current?(%{"end-date" => _}), do: true

  defp current?(_), do: false

  defp normalize(name) do
    name |> String.downcase() |> String.trim() |> String.replace(~r/\s+/, " ")
  end

  # Instance-configured marker(s): the exact, normalized ORCID organization
  # name(s) that assert this instance's institution (abbreviations and
  # spelling variants included as additional list entries). The package
  # default is EMPTY — no institution ships in the tree; each instance
  # names its own markers in its config (see config/config.exs).
  defp institution_markers do
    case Application.get_env(:pnyx, :orcid_institution_markers) do
      markers when is_list(markers) -> markers
      _ -> []
    end
  end

  # Optional institutional ORCID/Wikidata disambiguated id for this
  # instance's institution. Unset (nil) disables the assertion match.
  defp institution_wikidata_id do
    Application.get_env(:pnyx, :orcid_institution_wikidata_id)
  end

  defp current_year do
    DateTime.utc_now() |> Map.get(:year)
  end
end
