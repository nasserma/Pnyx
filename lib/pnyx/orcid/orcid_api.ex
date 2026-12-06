defmodule Pnyx.Orcid.OrcidAPI do
  @moduledoc """
  ORCID OAuth2 API client.

  Mirrors the GoogleAPI pattern. The authorize URL is built locally and
  the token exchange is a server-to-server POST. The base URL defaults to
  https://orcid.org and can be pointed at https://sandbox.orcid.org in dev
  via :orcid_base_url.

  The public record is read from a different host: the Public API answers
  on https://pub.orcid.org (https://pub.sandbox.orcid.org on the sandbox)
  under the /v3.0 path, and is configured separately as
  :orcid_api_base_url.
  """

  require Logger

  @default_base_url "https://orcid.org"
  @default_api_base_url "https://pub.orcid.org"
  @record_version "v3.0"

  @doc """
  Generates the ORCID authorization URL.

  Uses the /read-limited scope: the user's ORCID iD, name, and full
  record (including employments) after they approve access.
  """
  @spec generate_authorize_url(String.t(), String.t(), String.t()) :: {String.t(), String.t()}
  def generate_authorize_url(client_id, redirect_uri, state) do
    query =
      URI.encode_query(%{
        "client_id" => client_id,
        "response_type" => "code",
        "scope" => "/read-limited",
        "redirect_uri" => redirect_uri,
        "state" => state
      })

    {"#{base_url()}/oauth/authorize?#{query}", state}
  end

  @doc """
  Exchanges an OAuth2 authorization code for the ORCID iD, name, and
  access token.

  Returns `{:ok, %{orcid_id: ..., name: ..., access_token: ...}}` or
  `{:error, reason}`.
  """
  @spec exchange_code(String.t(), String.t(), String.t(), String.t()) ::
          {:ok, %{orcid_id: String.t(), name: String.t(), access_token: String.t()}}
          | {:error, String.t()}
  def exchange_code(code, client_id, client_secret, redirect_uri) do
    options =
      [
        url: "#{base_url()}/oauth/token",
        form: %{
          "client_id" => client_id,
          "client_secret" => client_secret,
          "grant_type" => "authorization_code",
          "code" => code,
          "redirect_uri" => redirect_uri
        },
        headers: [{"accept", "application/json"}]
      ] ++ Application.get_env(:pnyx, :oidc_req_options, [])

    case Req.post(options) do
      {:ok, %Req.Response{status: 200, body: %{"orcid" => orcid} = token}} ->
        name = build_name(token)
        {:ok, %{orcid_id: orcid, name: name, access_token: token["access_token"]}}

      {:ok, %Req.Response{status: status, body: body}} ->
        Logger.warning("ORCID token exchange failed: status=#{status} body=#{inspect(body)}")
        {:error, "token exchange failed"}

      {:error, reason} ->
        Logger.error("ORCID token exchange request failed: #{inspect(reason)}")
        {:error, "api request failed"}
    end
  end

  @doc """
  The public-record address of a person's employments.

  `GET <api base>/v3.0/<orcid-id>/employments` — the activities-section
  call of the ORCID 3.0 API (ORCID-model record_3.0 README, "Calls").
  """
  @spec employments_url(String.t()) :: String.t()
  def employments_url(orcid_id), do: "#{api_base_url()}/#{@record_version}/#{orcid_id}/employments"

  @doc """
  Fetches the person's public employments from the public record and
  returns the parsed entries.

  `/authenticate` tokens carry `/read-public`, so the token the sign-in
  already holds is enough for the public section. Every failure is an
  error tuple; the caller treats the cache as advisory.
  """
  @spec fetch_employments(String.t(), String.t()) :: {:ok, [map()]} | {:error, String.t()}
  def fetch_employments(access_token, orcid_id) do
    options =
      [
        headers: [
          {"accept", "application/json"},
          {"authorization", "Bearer #{access_token}"}
        ]
      ] ++ Application.get_env(:pnyx, :oidc_req_options, [])

    case Req.get(employments_url(orcid_id), options) do
      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) ->
        {:ok, parse_employments(body)}

      {:ok, %Req.Response{status: status, body: body}} ->
        Logger.warning("ORCID record fetch failed: status=#{status} body=#{inspect(body)}")
        {:error, "record fetch failed"}

      {:error, reason} ->
        Logger.error("ORCID record fetch request failed: #{inspect(reason)}")
        {:error, "api request failed"}
    end
  end

  @doc """
  Parses the raw employments response (the `affiliation-group` body from
  GET /{orcid}/employments) into simplified employment summaries.
  """
  @spec parse_employments(map() | list()) :: [map()]
  def parse_employments(%{"affiliation-group" => groups}) when is_list(groups) do
    groups
    |> Enum.flat_map(fn group -> group |> get_summaries() |> Enum.map(&parse_summary/1) end)
    |> Enum.reject(&is_nil/1)
  end

  def parse_employments(_), do: []

  defp get_summaries(%{"summaries" => summaries}) when is_list(summaries), do: summaries
  defp get_summaries(_), do: []

  defp parse_summary(%{"employment-summary" => summary}) do
    %{
      "role-title" => summary["role-title"],
      "department-name" => summary["department-name"],
      "start-date" => parse_date(summary["start-date"]),
      "end-date" => parse_date(summary["end-date"]),
      "organization" => parse_organization(summary["organization"])
    }
  end

  defp parse_summary(_), do: nil

  defp parse_date(%{"year" => %{"value" => y}} = date) do
    %{
      "year" => y,
      "month" => get_in(date, ["month", "value"]),
      "day" => get_in(date, ["day", "value"])
    }
  end

  defp parse_date(_), do: nil

  defp parse_organization(%{"name" => name} = org) do
    %{
      "name" => name,
      "city" => get_in(org, ["address", "city"]),
      "region" => get_in(org, ["address", "region"]),
      "country" => get_in(org, ["address", "country"]),
      "disambiguated-id" => get_in(org, ["disambiguated-organization", "disambiguated-organization-identifier"]),
      "disambiguated-source" => get_in(org, ["disambiguated-organization", "disambiguation-source"])
    }
  end

  defp parse_organization(_), do: %{}

  # ORCID returns the person's name as a plain string in the token
  # response (`"name": "Josiah Carberry"`); the nested personal-details map
  # (`%{"given-names" => %{"value" => ...}}`) is accepted too, so a
  # response shaped either way yields a name rather than nil.
  defp build_name(%{"name" => name}) when is_binary(name), do: blank_to_nil(name)

  defp build_name(%{"name" => %{} = person}) do
    [get_text(person["given-names"]), get_text(person["family-name"])]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
    |> blank_to_nil()
  end

  defp build_name(_), do: nil

  defp get_text(%{"value" => v}) when is_binary(v), do: v
  defp get_text(_), do: nil

  defp blank_to_nil(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp base_url do
    Application.get_env(:pnyx, :orcid_base_url, @default_base_url)
  end

  defp api_base_url do
    Application.get_env(:pnyx, :orcid_api_base_url, @default_api_base_url)
  end
end