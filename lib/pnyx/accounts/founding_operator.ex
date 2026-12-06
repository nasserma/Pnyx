defmodule Pnyx.Accounts.FoundingOperator do
  @moduledoc """
  One provider-plus-identifier entry that was declared in
  `OPERATOR_OIDC_IDS` at the instance's first production start (owner
  ruling 2026-12-05).

  The table is written once, by `Pnyx.Accounts.record_founding_operators/2`,
  and never rewritten: the founding set is history, not a mirror of the
  current deployment list. It is keyed by the provider name and the
  person's identifier at that provider, so an account need not exist when
  the row is written, and the same identifier at a different provider is a
  different person.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "founding_operators" do
    field :provider, :string
    field :identifier, :string

    timestamps()
  end

  @doc """
  Changeset for a founding-operator row.
  """
  def changeset(founding_operator, attrs) do
    founding_operator
    |> cast(attrs, [:provider, :identifier])
    |> validate_required([:provider, :identifier])
    |> unique_constraint([:provider, :identifier])
  end
end
