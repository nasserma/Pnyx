defmodule Pnyx.Likes do
  @moduledoc """
  Likes context.
  """

  import Ecto.Query, warn: false

  alias Pnyx.Repo
  alias Pnyx.Likes.Like
  alias Pnyx.Opinions
  alias Pnyx.Opinions.Opinion
  alias Pnyx.Accounts.User
  alias Pnyx.Statements.Statement
  alias Pnyx.Votes.Vote
  alias Pnyx.Workers.UpdateOpinionLikesCountWorker

  def count(opinion_id: opinion_id) do
    from(l in Like,
      where: l.opinion_id == ^opinion_id,
      select: count(l.id)
    )
    |> Repo.one()
  end

  def like(opinion_id, %User{} = current_user) do
    with :ok <- opinion_likes_open(opinion_id) do
      like_changeset =
        Like.changeset(%Like{}, %{opinion_id: opinion_id, user_id: current_user.id})

      Ecto.Multi.new()
      |> Ecto.Multi.insert(:like, like_changeset)
      |> Oban.insert(:job, UpdateOpinionLikesCountWorker.new(%{opinion_id: opinion_id}))
      |> Repo.transaction()
      |> case do
        {:ok, %{like: _like, job: _job}} ->
          {:ok, :liked}

        {:error, :like, changeset, _changes_so_far} ->
          case Ecto.Changeset.traverse_errors(changeset, fn {msg, _opts} -> msg end) do
            %{opinion_id: ["has already been taken"]} ->
              {:ok, :already_liked}

            _ ->
              {:error, :like_failed}
          end

        {:error, :job, _reason, _changes_so_far} ->
          {:error, :job_enqueue_failed}
      end
    end
  end

  def unlike(opinion_id, %User{} = current_user) do
    with :ok <- opinion_likes_open(opinion_id) do
      Ecto.Multi.new()
      |> Ecto.Multi.delete_all(:unlike, like_query(opinion_id, current_user.id))
      |> Oban.insert(:job, UpdateOpinionLikesCountWorker.new(%{opinion_id: opinion_id}))
      |> Repo.transaction()
      |> case do
        {:ok, %{unlike: {1, _}, job: _job}} ->
          {:ok, :unliked}

        {:ok, %{unlike: {0, _}, job: _job}} ->
          {:ok, :already_unliked}

        {:error, :unlike, _reason, _changes_so_far} ->
          {:error, :unlike_failed}

        {:error, :job, _reason, _changes_so_far} ->
          {:error, :job_enqueue_failed}
      end
    end
  end

  # Voting period (owner ruling 2026-12-05): a like changes a position's
  # rows, so it is refused once a question carrying the position has
  # closed. An opinion attached to no question has no period and stays
  # likeable.
  defp opinion_likes_open(opinion_id) do
    case Repo.get(Opinion, opinion_id) do
      nil -> :ok
      opinion -> Opinions.position_voting_open(opinion)
    end
  end

  defp like_query(opinion_id, user_id) do
    from l in Like,
      where: l.opinion_id == ^opinion_id and l.user_id == ^user_id
  end

  def get_liked_opinion_ids(nil), do: []

  def get_liked_opinion_ids(user) do
    from(l in Like,
      where: l.user_id == ^user.id,
      select: l.opinion_id
    )
    |> Repo.all()
  end

  def get_liked_opinion_ids(nil, _), do: []

  def get_liked_opinion_ids(%User{id: user_id}, %Statement{} = statement) do
    from(l in Like,
      left_join: os in "opinions_statements",
      on: os.opinion_id == l.opinion_id and os.statement_id == ^statement.id,
      left_join: v in Vote,
      on: v.opinion_id == l.opinion_id and v.statement_id == ^statement.id,
      where: l.user_id == ^user_id and (not is_nil(os.opinion_id) or not is_nil(v.id)),
      distinct: true,
      select: l.opinion_id
    )
    |> Repo.all()
  end

  def delete_likes(%Opinion{} = opinion) do
    result =
      from(l in Like,
        where: l.opinion_id == ^opinion.id
      )
      |> Repo.delete_all()

    Opinions.update_opinion_likes_count(opinion)
    result
  end
end
