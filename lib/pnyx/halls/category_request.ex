defmodule Pnyx.Halls.CategoryRequest do
  @moduledoc """
  A category name a member typed on the question form when no configured
  category fit.

  The name is stored as the member typed it, trimmed with inner runs of
  whitespace collapsed to one space. `name_key` is the name lowercased and
  trimmed, so requests that differ only in letter case are one group on the
  operator worklist. There is one row per question and key.

  Rows are kept when the question is later moved into a real category or
  declined: they are the record of the demand, not a queue item to clear.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Pnyx.Statements.Statement

  @max_length 80

  schema "category_requests" do
    field :name, :string
    field :name_key, :string

    belongs_to :statement, Statement

    timestamps()
  end

  @doc """
  Changeset for a requested category name.

  The name is trimmed and inner whitespace runs are collapsed before the
  grouping key is derived from it. An empty name is refused, as is a second
  request for the same question and grouping key.
  """
  def changeset(request, attrs) do
    request
    |> cast(attrs, [:name, :statement_id])
    |> update_change(:name, &normalize_name/1)
    |> put_name_key()
    |> validate_required([:name, :name_key, :statement_id])
    |> validate_length(:name, max: @max_length)
    |> unique_constraint([:statement_id, :name_key])
  end

  @doc """
  The stored form of a requested name: trimmed, with inner runs of
  whitespace collapsed to one space.
  """
  @spec normalize_name(binary() | nil) :: binary() | nil
  def normalize_name(name) when is_binary(name) do
    name
    |> String.trim()
    |> String.replace(~r/\s+/u, " ")
  end

  def normalize_name(_name), do: nil

  @doc """
  The grouping key of a requested name: the normalised name lowercased.
  """
  @spec name_key(binary() | nil) :: binary() | nil
  def name_key(name) do
    case normalize_name(name) do
      nil -> nil
      "" -> ""
      name -> String.downcase(name)
    end
  end

  defp put_name_key(changeset) do
    case get_field(changeset, :name) do
      name when is_binary(name) -> put_change(changeset, :name_key, name_key(name))
      _name -> changeset
    end
  end
end
