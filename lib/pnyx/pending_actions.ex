defmodule Pnyx.PendingActions do
  @moduledoc """
  Stores actions collected before authentication and applies them only after
  the user has proved control of their email address.

  A staged payload carries two independent branches — the member's direct
  `votes` and the `delegate_ids` they chose. Votes are applied BEFORE
  delegations and are never rolled back by a delegation refusal (the
  `:delegation_enabled` flag off, a cycle guard, ...): the votes commit, and
  the staged row survives so the delegation intent can be retried. R-5
  (2026-11-15): the retained row keeps ONLY the unapplied delegation part —
  the applied votes are stripped from its payload in the same committing
  transaction — so a later retry re-runs the delegation branch alone and can
  never re-write a vote the member has since changed directly. A vote
  failure rolls the whole action back and keeps the row intact — the payload
  is retried whole, and the vote write is idempotent. The row's TTL is
  unchanged.
  """

  import Ecto.Query

  alias Pnyx.Accounts.User
  alias Pnyx.PendingActions.PendingRegistrationAction
  alias Pnyx.Repo

  @valid_for_seconds 24 * 60 * 60

  def process(%User{} = user, nil), do: maybe_process_staged(user)

  def process(%User{} = user, pending_json) when is_binary(pending_json) do
    case Jason.decode(pending_json) do
      {:ok, payload} -> process(user, payload)
      _ -> {:error, :invalid_pending_actions}
    end
  end

  def process(%User{} = user, payload) when is_map(payload) do
    with :ok <- validate_payload(payload),
         {:ok, _pending_action} <- stage(user, payload) do
      maybe_process_staged(user)
    end
  end

  def process(%User{}, _payload), do: {:error, :invalid_pending_actions}

  @doc "Applies and deletes a user's unexpired staged action after email confirmation."
  def process_staged(%User{id: user_id}) do
    Repo.transaction(fn ->
      user = Repo.get!(User, user_id)

      pending_action =
        PendingRegistrationAction
        |> where([action], action.user_id == ^user_id)
        |> lock("FOR UPDATE")
        |> Repo.one()

      process_locked(user, pending_action)
    end)
    |> case do
      {:ok, :ok} -> :ok
      # A delegation refusal commits the votes that already landed and leaves
      # the row staged; the transaction function reports it as a value (see
      # `process_locked/2`), so it arrives wrapped rather than as a rollback.
      {:ok, {:error, reason}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp stage(%User{} = user, payload) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    timestamp = DateTime.to_naive(now)
    expires_at = DateTime.add(now, @valid_for_seconds, :second)

    %PendingRegistrationAction{}
    |> PendingRegistrationAction.changeset(%{
      user_id: user.id,
      payload: payload,
      expires_at: expires_at
    })
    |> Repo.insert(
      on_conflict: [set: [payload: payload, expires_at: expires_at, updated_at: timestamp]],
      conflict_target: [:user_id],
      returning: true
    )
  end

  defp maybe_process_staged(%User{email_confirmed_at: nil}), do: :ok
  defp maybe_process_staged(%User{} = user), do: process_staged(user)

  defp process_locked(_user, nil), do: :ok

  defp process_locked(%User{email_confirmed_at: nil}, _pending_action), do: :ok

  defp process_locked(user, %PendingRegistrationAction{} = pending_action) do
    if DateTime.compare(pending_action.expires_at, DateTime.utc_now()) == :gt do
      case process_payload(user, pending_action.payload) do
        :ok ->
          Repo.delete!(pending_action)
          :ok

        # The vote branch failed: roll the whole transaction back so no partial
        # vote write survives and the staged row is retained intact.
        {:error, {:votes, reason}} ->
          Repo.rollback(reason)

        # The delegation branch failed (flag off, cycle guard, duplicate, ...):
        # the votes already committed in this transaction must NOT be rolled
        # back with it. Return the error as a value so the transaction commits
        # the votes, and leave the row staged so the delegation intent can be
        # retried. R-5 (2026-11-15): the votes in the retained payload have
        # ALREADY been applied — leaving them in the row meant every later
        # login replayed them through create_or_update, silently overwriting
        # votes the member had since changed directly. Strip the applied
        # votes from the row (same committing transaction; the row, its TTL
        # and the delegation retry path are unchanged) so a retry re-runs the
        # delegation branch alone. Callers still see `{:error, reason}`.
        {:error, {:delegations, reason}} ->
          strip_applied_votes(pending_action)
          {:error, reason}

        {:error, reason} ->
          Repo.rollback(reason)
      end
    else
      Repo.delete!(pending_action)
      :ok
    end
  end

  # R-5 (2026-11-15): retain only the unapplied delegation part of the
  # payload. The payload is always string-keyed (validate_payload/1 only
  # admits %{"delegate_ids" => _, "votes" => _}), so resetting "votes" to an
  # empty map keeps the row shape-valid for the next retry while marking
  # every applied vote complete. Runs inside the staged transaction, so the
  # stripped row commits atomically with the votes it refers to.
  defp strip_applied_votes(%PendingRegistrationAction{} = pending_action) do
    pending_action
    |> PendingRegistrationAction.changeset(%{
      payload: Map.put(pending_action.payload, "votes", %{})
    })
    |> Repo.update!()
  end

  defp validate_payload(%{"delegate_ids" => delegate_ids, "votes" => votes})
       when is_list(delegate_ids) and is_map(votes),
       do: :ok

  defp validate_payload(_payload), do: {:error, :invalid_pending_actions}

  # E-7 (2026-11-08 adversarial review of c8ec8f2d): the two branches used to be
  # chained in the other order behind one `with`, so a delegation refusal (e.g.
  # `:delegation_disabled`) short-circuited the votes branch and then rolled the
  # whole transaction back — the member's staged DIRECT votes were silently
  # discarded along with the delegation intent. Votes now run FIRST and
  # independently; the tags let `process_locked/2` decide between "roll
  # everything back" (a vote failure) and "commit the votes, keep the
  # delegation intent staged" (a delegation failure).
  defp process_payload(user, %{"delegate_ids" => delegate_ids, "votes" => votes})
       when is_list(delegate_ids) and is_map(votes) do
    case create_votes(user, votes) do
      :ok ->
        case create_delegations(user, delegate_ids) do
          :ok -> :ok
          {:error, reason} -> {:error, {:delegations, reason}}
        end

      {:error, reason} ->
        {:error, {:votes, reason}}
    end
  end

  defp process_payload(_user, _payload), do: {:error, :invalid_pending_actions}

  defp create_delegations(user, delegate_ids) do
    Enum.reduce_while(delegate_ids, :ok, fn delegate_id, :ok ->
      result =
        if Pnyx.Delegations.delegating?(user.author_id, delegate_id) do
          :ok
        else
          case Pnyx.Delegations.create_delegation(user, delegate_id) do
            {:ok, _delegation} -> :ok
            {:error, reason} -> {:error, reason}
          end
        end

      case result do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp create_votes(user, votes) do
    Enum.reduce_while(votes, :ok, fn {_statement_id, vote_data}, :ok ->
      case create_pending_vote(user, vote_data) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp create_pending_vote(user, %{"answer" => answer} = vote_data)
       when answer in ["for", "against", "abstain"] do
    case Pnyx.Votes.create_or_update(%{
           statement_id: vote_data["statement_id"],
           answer: String.to_existing_atom(answer),
           author_id: user.author_id,
           user_id: user.id,
           direct: true
         }) do
      {:ok, _vote} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp create_pending_vote(_user, %{"answer" => answer}) when answer in [nil, ""], do: :ok
  defp create_pending_vote(_user, _vote_data), do: {:error, :invalid_pending_vote}
end
