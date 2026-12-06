defmodule Pnyx.Workers.RefreshAuthorStatementDelegatedVotesWorker do
  @moduledoc """
  Updates the delegated votes of an author for a statement.
  """

  use Oban.Worker, unique: [states: [:scheduled, :available]]

  @impl Oban.Worker
  @spec perform(Oban.Job.t()) :: :ok
  def perform(%Oban.Job{args: %{"statement_id" => statement_id, "author_id" => author_id}}) do
    # Delegation-off gate (Wave 1 alpha): with :delegation_enabled off,
    # residual delegated-vote refresh jobs no-op instead of synthesizing
    # delegated votes from any delegation rows still in the DB.
    if Pnyx.FeatureFlags.enabled?(:delegation_enabled) do
      Pnyx.DelegationVotes.update_author_statement_delegated_votes(%{
        author_id: author_id,
        statement_id: statement_id
      })
    end

    :ok
  end
end
