defmodule Pnyx.Repo.Migrations.PopulateOpinions do
  use Ecto.Migration

  def up do
    # for vote <- Pnyx.Votes.list_votes_with_opinion() do
    #   {:ok, opinion} =
    #     Pnyx.Opinions.create_opinion(%{
    #       content: vote.opinion,
    #       source_url: vote.source_url,
    #       author_id: vote.author_id,
    #       user_id: nil
    #     })

    #   Pnyx.Votes.update_vote(vote, %{opinion_id: opinion.id})
    # end
  end

  def down, do: nil
end
