defmodule Pnyx.VoteVerifications.VoteVerification do
  @moduledoc """
  Schema for vote-answer verifications.

  Records whether a vote's answer (for/against/abstain) is correct for the
  statement it is cast on, given its sourced opinion.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Pnyx.ContentLimits

  schema "vote_verifications" do
    field :status, Ecto.Enum,
      values: [
        :verified,
        :ai_verified,
        :ai_unverifiable,
        :endorsed,
        :disputed,
        :unverifiable,
        :unverified
      ]

    field :comment, :string
    field :model, :string, default: "human"

    belongs_to :vote, Pnyx.Votes.Vote
    # The opinion the vote referenced at verification time. A verification only
    # applies while the vote still points to this opinion.
    belongs_to :opinion, Pnyx.Opinions.Opinion
    belongs_to :user, Pnyx.Accounts.User

    timestamps()
  end

  def changeset(verification, attrs) do
    verification
    |> cast(attrs, [:vote_id, :opinion_id, :user_id, :status, :comment, :model])
    |> validate_required([:vote_id, :user_id, :status])
    |> ContentLimits.validate_text(:comment, 4_000, 8_000)
    |> ContentLimits.validate_text(:model, 100, 400)
    |> foreign_key_constraint(:vote_id)
    |> foreign_key_constraint(:opinion_id)
    |> foreign_key_constraint(:user_id)
  end
end
