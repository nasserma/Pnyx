defmodule Pnyx.HallsStatements do
  @moduledoc """
  Relationships between Halls and Statements.
  """

  import Ecto.Query, warn: false
  alias Pnyx.Repo

  alias Pnyx.Statements
  alias Pnyx.Statements.Statement
  alias Pnyx.Halls
  alias Pnyx.Halls.Hall
  alias Pnyx.HallsStatements.HallStatement
  alias Pnyx.Accounts.User

  @doc """
  Links the given classification (halls) to a statement.

  `classification` is a map with `main_tag` and `other_tags`; the main
  tag is flagged `is_main` on its join row. The caller supplies it:
  categories are the questioner's manual choice, and a question with no
  category is linked to the uncategorized hall by `Statements.create_statement/2`.

  ## Raises
    - Raises an error if the statement does not exist or if there's an issue updating the statement's halls.
  """
  def sync!(statement_id, classification) do
    statement = Statements.get_statement!(statement_id, preload: [:halls])
    %{main_tag: main_tag, other_tags: other_tags} = classification
    all_tags = [main_tag | other_tags]
    {:ok, halls} = Halls.list_or_create_by_names(all_tags)

    link(statement, halls, main_tag)
  end

  @doc """
  Moves a question into another existing category (owner ruling
  2026-12-05).

  A category is instance configuration, so only an admin (role
  `"admin"`) moves a question into one: from the question page or from
  the uncategorized worklist. The destination must be a configured hall.
  The `uncategorized` queue is a review queue and not a category, and
  an unknown name is refused rather than minted: operators create
  categories through `Halls.create_hall/1`. The move keeps the
  semantics of the statement form: one main hall, no other tags.

  Returns `{:ok, statement}` or:

    * `{:error, :forbidden}` for any actor who is not an admin;
    * `{:error, :uncategorized_destination}` for the queue itself;
    * `{:error, :unknown_hall}` for a name no hall carries.
  """
  @spec change_main_hall(User.t() | term(), Statement.t() | pos_integer(), binary()) ::
          {:ok, Statement.t()}
          | {:error, :forbidden | :uncategorized_destination | :unknown_hall}
  def change_main_hall(%User{role: "admin"} = _actor, statement, hall) do
    cond do
      Halls.uncategorized?(hall) -> {:error, :uncategorized_destination}
      is_nil(Halls.get_by_name(hall)) -> {:error, :unknown_hall}
      true -> sync!(statement_id(statement), %{main_tag: hall, other_tags: []})
    end
  end

  def change_main_hall(_actor, _statement, _hall), do: {:error, :forbidden}

  defp statement_id(%Statement{id: id}), do: id
  defp statement_id(id) when is_integer(id), do: id

  @spec link(Statement.t(), [Hall.t()], binary) ::
          {:ok, Statement.t()} | {:error, Ecto.Changeset.t()}
  defp link(statement, halls, main_tag) do
    # Delete existing associations first
    delete_halls_statements(statement)

    # Insert new associations with is_main flag
    Enum.each(halls, fn hall ->
      %HallStatement{}
      |> HallStatement.changeset(%{
        statement_id: statement.id,
        hall_id: hall.id,
        is_main: hall.name == main_tag
      })
      |> Repo.insert!()
    end)

    {:ok, Statements.get_statement!(statement.id, preload: [:halls])}
  end

  def delete_halls_statements(%Statement{id: statement_id}) do
    from(hv in HallStatement, where: hv.statement_id == ^statement_id)
    |> Repo.delete_all()
  end

  def get_random_statement(hall_name) do
    from(v in Statement,
      join: h in assoc(v, :halls),
      where: h.name == ^hall_name and v.approval_state == :open,
      order_by: fragment("RANDOM()"),
      limit: 1
    )
    |> Repo.one()
  end

  def get_random_statements(hall_name, limit, exclude_ids \\ []) do
    from(v in Statement,
      join: h in assoc(v, :halls),
      where: h.name == ^hall_name and v.id not in ^exclude_ids and v.approval_state == :open,
      order_by: fragment("RANDOM()"),
      limit: ^limit
    )
    |> Repo.all()
  end

  def get_random_statements_from_hall(hall_name, limit, exclude_ids \\ []) do
    from(v in Statement,
      join: hs in HallStatement,
      on: hs.statement_id == v.id,
      join: h in Hall,
      on: hs.hall_id == h.id,
      where:
        h.name == ^hall_name and hs.is_main == true and v.id not in ^exclude_ids and
          v.approval_state == :open,
      order_by: fragment("RANDOM()"),
      limit: ^limit
    )
    |> Repo.all()
  end

  @doc """
  Statements whose main hall is the given hall, newest first, with their
  halls preloaded. Used by the admin uncategorized worklist, where the hall
  name is `Halls.uncategorized_hall/0`.
  """
  @spec list_statements_by_main_hall(binary(), keyword()) :: [Statement.t()]
  def list_statements_by_main_hall(hall_name, opts \\ []) do
    limit = Keyword.get(opts, :limit)

    query =
      from(s in Statement,
        join: hs in HallStatement,
        on: hs.statement_id == s.id and hs.is_main == true,
        join: h in Hall,
        on: hs.hall_id == h.id,
        where: h.name == ^hall_name and s.approval_state == :open,
        order_by: [desc: s.inserted_at, desc: s.id],
        preload: [:halls]
      )

    query =
      if limit do
        from(s in query, limit: ^limit)
      else
        query
      end

    Repo.all(query)
  end

  @doc """
  Number of statements waiting in the given hall's review queue.
  """
  @spec count_statements_by_main_hall(binary()) :: non_neg_integer()
  def count_statements_by_main_hall(hall_name) do
    from(s in Statement,
      join: hs in HallStatement,
      on: hs.statement_id == s.id and hs.is_main == true,
      join: h in Hall,
      on: hs.hall_id == h.id,
      where: h.name == ^hall_name and s.approval_state == :open,
      select: count(s.id)
    )
    |> Repo.one()
  end

  def get_main_hall(statement_id) do
    hall_id =
      from(hs in HallStatement, where: hs.statement_id == ^statement_id and hs.is_main == true)
      |> select([hs], hs.hall_id)
      |> Repo.one()

    if hall_id do
      Halls.get_hall!(hall_id)
    end
  end
end
