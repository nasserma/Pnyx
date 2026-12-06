defmodule Pnyx.OpinionsStatements do
  @moduledoc """
  The OpinionsStatements context for managing the many-to-many relationship between opinions and statements.
  """

  import Ecto.Query, warn: false
  alias Pnyx.Endorsements
  alias Pnyx.Repo
  alias Pnyx.Opinions.Opinion
  alias Pnyx.OpinionsStatements.OpinionStatement

  @doc """
  Returns a map of {statement_id, opinion} pairs for the given statement_ids and current_user's author_id.

  ## Examples

      iex> get_opinions_by_statement_ids([1, 2, 3], current_user)
      %{1 => %Opinion{}, 2 => %Opinion{}}

  """
  def get_opinions_by_statement_ids(statement_ids, current_user)
      when is_list(statement_ids) and not is_nil(current_user) do
    from(ov in "opinions_statements",
      join: o in Opinion,
      on: ov.opinion_id == o.id,
      where: ov.statement_id in ^statement_ids and o.author_id == ^current_user.author_id,
      select: {ov.statement_id, o}
    )
    |> Repo.all()
    |> Map.new()
  end

  def get_opinions_by_statement_ids(_, nil), do: %{}
  def get_opinions_by_statement_ids([], _), do: %{}

  @doc """
  Fetches the join row linking an opinion to a statement, or nil.
  """
  def get_opinion_statement(opinion_id, statement_id) do
    Repo.get_by(OpinionStatement, opinion_id: opinion_id, statement_id: statement_id)
  end

  @doc """
  Returns a map of `{statement_id => %OpinionStatement{}}` for one opinion across
  the given statement_ids.
  """
  def get_opinion_statements_by_statement_ids(opinion_id, statement_ids)
      when is_list(statement_ids) do
    from(os in OpinionStatement,
      where: os.opinion_id == ^opinion_id and os.statement_id in ^statement_ids
    )
    |> Repo.all()
    |> Map.new(fn os -> {os.statement_id, os} end)
  end

  @doc """
  Creates an opinion statement.

  ## Examples

      iex> create_opinion_statement(%{opinion_id: 1, statement_id: 1, user_id: 1})
      {:ok, %OpinionStatement{}}

      iex> create_opinion_statement(%{opinion_id: 1, statement_id: 1, user_id: 1})
      {:error, %Ecto.Changeset{}}
  """
  def create_opinion_statement(params) do
    # A question that is not open takes no positions (owner ruling
    # 2026-12-05): the join row is refused before anything is written.
    with :ok <- ensure_question_open(statement_id_from(params)) do
      result =
        %OpinionStatement{}
        |> OpinionStatement.changeset(params)
        |> Repo.insert()

      with {:ok, opinion_statement} <- result do
        sync_opinions_count(opinion_statement.statement_id)
        Endorsements.endorse_opinion_statement(opinion_statement, opinion_statement.user_id)
        {:ok, opinion_statement}
      end
    end
  end

  defp statement_id_from(params) when is_map(params),
    do: Map.get(params, :statement_id) || Map.get(params, "statement_id")

  defp statement_id_from(_params), do: nil

  # The gate must not depend on the shape the id arrives in: a form posts it
  # as text, a context call passes an integer, and Ecto's cast accepts both.
  # The id is normalised first so both shapes take the same open check.
  defp ensure_question_open(statement_id) do
    case normalize_statement_id(statement_id) do
      nil -> :ok
      id -> Pnyx.Votes.question_voting_open?(id)
    end
  end

  defp normalize_statement_id(id) when is_integer(id), do: id

  defp normalize_statement_id(id) when is_binary(id) do
    case Integer.parse(String.trim(id)) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp normalize_statement_id(_id), do: nil

  defp sync_opinions_count(statement_id) do
    %{"statement_id" => statement_id}
    |> Pnyx.Workers.SyncStatementOpinionsCountWorker.new()
    |> Oban.insert()
  end
end
