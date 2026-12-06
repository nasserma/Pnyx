defmodule Pnyx.Orcid.OrcidProfile do
  @moduledoc """
  Cached snapshot of a user's ORCID employments record.

  Fetched once at signup from the person's public ORCID record (the
  /v3.0 employments section, read with the access token the sign-in
  already holds) so the affiliation never needs to be re-fetched, and
  the admin review UI can show it. The entries are self-asserted free
  text: a display signal, never a gate.
  """

  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias Pnyx.Repo

  schema "orcid_profiles" do
    field :orcid_id, :string
    field :employments, {:array, :map}, default: []
    field :affiliation_verified_at, :utc_datetime

    belongs_to :user, Pnyx.Accounts.User

    timestamps()
  end

  def changeset(profile, attrs) do
    profile
    |> cast(attrs, [:orcid_id, :employments, :affiliation_verified_at, :user_id])
    |> validate_required([:orcid_id, :user_id])
    |> validate_format(:orcid_id, ~r/^\d{4}-\d{4}-\d{4}-\d{3}[\dX]$/,
      message: "must be a valid ORCID iD"
    )
    |> foreign_key_constraint(:user_id)
    |> unique_constraint(:orcid_id)
  end

  @doc """
  Returns the cached profiles for `user_ids`, keyed by user id.

  A display lookup for operator surfaces: a user with no cached profile
  simply has no entry in the map.
  """
  @spec by_user_ids([integer()]) :: %{integer() => map()}
  def by_user_ids([]), do: %{}

  def by_user_ids(user_ids) when is_list(user_ids) do
    Repo.all(from p in __MODULE__, where: p.user_id in ^user_ids)
    |> Map.new(&{&1.user_id, &1})
  end

  @doc """
  The organisation name of the most recent cached employment, or `nil`.

  "Most recent" prefers a post with no end date (a current one), then the
  latest start year. The value is self-asserted free text on the person's
  ORCID record — display only, never an admission signal.
  """
  @spec latest_organization_name([map()] | nil) :: String.t() | nil
  def latest_organization_name(employments) when is_list(employments) do
    employments
    |> Enum.filter(&is_map/1)
    |> Enum.filter(&(organization_name(&1) != nil))
    |> Enum.sort_by(&recency_key/1, :desc)
    |> List.first()
    |> case do
      nil -> nil
      employment -> organization_name(employment)
    end
  end

  def latest_organization_name(_), do: nil

  defp organization_name(%{"organization" => %{"name" => name}}) when is_binary(name) do
    case String.trim(name) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp organization_name(_), do: nil

  # Current posts sort above finished ones; within each, the later start
  # year wins. A missing or malformed year counts as the earliest.
  defp recency_key(employment) do
    {if(is_nil(employment["end-date"]), do: 1, else: 0), start_year(employment)}
  end

  defp start_year(%{"start-date" => %{"year" => year}}) when is_binary(year) do
    case Integer.parse(year) do
      {value, _} -> value
      :error -> 0
    end
  end

  defp start_year(%{"start-date" => %{"year" => year}}) when is_integer(year), do: year
  defp start_year(_), do: 0
end