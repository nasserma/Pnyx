defmodule Pnyx.DelegationVotes do
  @moduledoc """
  The DelegationVotes context.
  """

  import Ecto.Query, warn: false
  alias Pnyx.Repo

  alias Pnyx.Votes
  alias Pnyx.Votes.Vote
  alias Pnyx.Delegations
  alias Pnyx.Workers.RefreshAuthorStatementDelegatedVotesWorker

  @doc """
  Updates the delegated votes of an author.
  """
  @spec update_author_delegated_votes(integer) :: :ok
  def update_author_delegated_votes(author_id) do
    statement_ids_with_author_direct_votes = statement_ids_with_author_direct_votes(author_id)
    delegate_ids = Delegations.delegate_ids_by_deleguee_id(author_id)

    for statement_id <- statement_ids_voted_by([author_id | delegate_ids]) do
      if statement_id in statement_ids_with_author_direct_votes do
        {:ok, :direct_vote_exists}
      else
        update_votes(statement_id, author_id, delegate_ids)
      end
    end

    :ok
  end

  def update_delegated_votes(%{deleguee_id: deleguee_id, delegate_id: delegate_id}) do
    statement_ids_with_deleguee_direct_votes = statement_ids_with_author_direct_votes(deleguee_id)
    delegate_ids = Delegations.delegate_ids_by_deleguee_id(deleguee_id)

    for statement_id <- statement_ids_voted_by([delegate_id]) do
      if statement_id in statement_ids_with_deleguee_direct_votes do
        {:ok, :direct_vote_exists}
      else
        update_votes(statement_id, deleguee_id, delegate_ids)
      end
    end

    :ok
  end

  @spec update_author_statement_delegated_votes(integer, integer) :: :ok | {:ok, :split}
  def update_author_statement_delegated_votes(author_id, statement_id) do
    if Votes.get_by(author_id: author_id, statement_id: statement_id, direct: true) do
      :ok
    else
      delegate_ids = Delegations.delegate_ids_by_deleguee_id(author_id)
      update_votes(statement_id, author_id, delegate_ids)
    end
  end

  @doc """
  Enqueues delegated-vote refresh jobs for every author delegating to the given delegate
  on the given statement.
  """
  @spec enqueue_deleguees_for_delegate_statement(integer, integer) :: :ok
  def enqueue_deleguees_for_delegate_statement(delegate_id, statement_id) do
    for deleguee_id <- Delegations.deleguee_ids_by_delegate_id(delegate_id) do
      %{"author_id" => deleguee_id, "statement_id" => statement_id}
      |> RefreshAuthorStatementDelegatedVotesWorker.new()
      |> Oban.insert()
    end

    :ok
  end

  # A frozen question takes no writes at all, delegated mirror rows
  # included (owner ruling 2026-12-05): the mirror exists only while the
  # question is open, so a standing delegation changed later leaves the
  # rows of a closed question exactly as they are.
  defp update_votes(statement_id, author_id, delegate_ids) do
    case Votes.question_voting_open?(statement_id) do
      :ok -> derive_vote(statement_id, author_id, delegate_ids)
      {:error, :voting_closed} -> :ok
    end
  end

  defp derive_vote(statement_id, author_id, delegate_ids) do
    {in_favour, against, neutral} = get_counters(statement_id, delegate_ids)

    cond do
      in_favour == 0 and against == 0 and neutral == 0 ->
        delete_vote_if_exists(statement_id, author_id)

      in_favour > against && in_favour > neutral ->
        vote(statement_id, author_id, :for)

      against > in_favour && against > neutral ->
        vote(statement_id, author_id, :against)

      neutral > in_favour && neutral > against ->
        vote(statement_id, author_id, :abstain)

      true ->
        # Stage 3.5 (B6): a tie is a split, displayed as such — never
        # silently deleted. Keep whatever delegated vote already exists and
        # report the split so callers can surface it.
        {:ok, :split}
    end
  end

  @spec update_author_statement_delegated_votes(map) :: :ok | :direct_vote_exists | {:ok, :split}
  def update_author_statement_delegated_votes(%{author_id: author_id, statement_id: statement_id}) do
    if Votes.get_by(author_id: author_id, statement_id: statement_id, direct: true) do
      :direct_vote_exists
    else
      delegate_ids = Delegations.delegate_ids_by_deleguee_id(author_id)
      update_votes(statement_id, author_id, delegate_ids)
    end
  end

  defp vote(statement_id, author_id, answer) do
    case Votes.get_by(statement_id: statement_id, author_id: author_id) do
      nil ->
        Votes.create_vote(%{
          statement_id: statement_id,
          author_id: author_id,
          answer: answer,
          direct: false
        })

      vote ->
        if vote.answer != answer do
          Votes.update_vote(vote, %{answer: answer})
        else
          {:ok, vote}
        end
    end
  end

  defp delete_vote_if_exists(statement_id, author_id) do
    Votes.delete_vote(%{statement_id: statement_id, author_id: author_id})
  end

  @spec get_counters(integer, [integer]) :: {integer, integer, integer}
  defp get_counters(statement_id, delegate_ids) do
    votes = votes_from_delegates(statement_id, delegate_ids)

    in_favour = count(votes, [:for])
    against = count(votes, [:against])
    abstain = count(votes, [:abstain])
    {in_favour, against, abstain}
  end

  defp count(votes, responses) do
    Enum.count(votes, fn vote ->
      vote.answer in responses
    end)
  end

  defp statement_ids_with_author_direct_votes(author_id) do
    from(v in Vote,
      where: v.author_id == ^author_id,
      where: v.direct == true,
      select: v.statement_id,
      distinct: true
    )
    |> Repo.all()
  end

  defp statement_ids_voted_by(author_ids) do
    from(v in Vote,
      where: v.author_id in ^author_ids,
      select: v.statement_id,
      distinct: true
    )
    |> Repo.all()
  end

  defp votes_from_delegates(statement_id, delegate_ids) do
    from(v in Vote,
      where: v.statement_id == ^statement_id and v.author_id in ^delegate_ids,
      select: v
    )
    |> Repo.all()
  end
end
