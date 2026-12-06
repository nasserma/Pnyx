defmodule Pnyx.StatementsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Pnyx.Statements` context.
  """

  alias Pnyx.Repo
  import Ecto.Query, only: [from: 2]

  @doc """
  Generate a voting.
  """
  def statement_fixture(attrs \\ %{}) do
    {:ok, statement} =
      attrs
      |> Enum.into(%{
        title: Faker.Lorem.sentence()
      })
      |> Pnyx.Statements.create_statement()

    statement
  end

  @doc """
  Marks a question as closed for voting and positions.

  The context never moves an end time below the two-week floor, so a
  test that needs a closed question sets the stored end time by hand,
  the one write the test suite makes outside the context.
  """
  def close_statement_fixture(%Pnyx.Statements.Statement{} = statement) do
    closed_at = DateTime.add(DateTime.utc_now(), -1, :second)

    Repo.update_all(
      from(s in Pnyx.Statements.Statement, where: s.id == ^statement.id),
      set: [voting_closes_at: closed_at]
    )

    Pnyx.Statements.get_statement!(statement.id)
  end

  @doc """
  Stores an old readable link slug on a question.

  Slugs are no longer generated or edited (owner ruling 2026-12-05):
  a new question has none. This writes the column directly, the way
  the rows of an instance that still carry a slug hold it, so a test
  can exercise the permanent redirect of an already shared link.
  """
  def store_slug(%Pnyx.Statements.Statement{} = statement, slug) do
    statement
    |> Ecto.Changeset.change(slug: slug)
    |> Repo.update!()
  end
end
