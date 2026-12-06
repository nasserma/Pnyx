defmodule Pnyx.DelegationsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Pnyx.Delegations` context.
  """

  alias Pnyx.AuthorsFixtures

  @doc """
  Generate a delegation.
  """
  def delegation_fixture(attrs \\ %{}) do
    {:ok, delegation} =
      attrs
      |> Enum.into(%{
        delegate_id: AuthorsFixtures.author_fixture().id,
        deleguee_id: AuthorsFixtures.author_fixture().id
      })
      |> Pnyx.Delegations.create_delegation()

    delegation
  end

  @doc """
  Generate a question-scoped delegation (Lane D D1).

  Uses the context create path so the row carries the same invariants as a
  real scoped create. For graphs the public path refuses (R2 cancels a
  delegate's incoming rows), seed directly with
  `Delegation.statement_changeset/2` + `Repo.insert!/1` as the weights tests do.
  """
  def statement_delegation_fixture(attrs \\ %{}) do
    attrs =
      Enum.into(attrs, %{
        delegate_id: AuthorsFixtures.author_fixture().id,
        deleguee_id: AuthorsFixtures.author_fixture().id,
        statement_id: Pnyx.StatementsFixtures.statement_fixture().id
      })

    {:ok, delegation} = Pnyx.Delegations.create_statement_delegation(attrs)
    delegation
  end
end
