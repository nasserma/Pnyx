defmodule Pnyx.PendingActionsTest do
  use Pnyx.DataCase

  import Ecto.Query
  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Accounts
  alias Pnyx.Delegations
  alias Pnyx.PendingActions
  alias Pnyx.PendingActions.PendingRegistrationAction
  alias Pnyx.Repo
  alias Pnyx.Votes
  alias Pnyx.Workers.PendingRegistrationActionPrunerWorker

  test "defers actions until the user's email is confirmed" do
    user = user_fixture(%{}, nil, false)
    statement = statement_fixture()
    payload = vote_payload(statement.id, "for")

    assert :ok = PendingActions.process(user, payload)
    refute Votes.get_by(%{author_id: user.author_id, statement_id: statement.id})
    assert Repo.get_by(PendingRegistrationAction, user_id: user.id)

    assert {:ok, confirmed_user} = Accounts.confirm_user_email(user)
    assert confirmed_user.email_confirmed_at
    assert Votes.get_by(%{author_id: user.author_id, statement_id: statement.id}).answer == :for
    refute Repo.get_by(PendingRegistrationAction, user_id: user.id)
  end

  test "processing a confirmed user's staged action is idempotent" do
    user = user_fixture(%{}, nil, false)
    statement = statement_fixture()
    payload = vote_payload(statement.id, "against")

    assert :ok = PendingActions.process(user, payload)
    assert {:ok, confirmed_user} = Accounts.confirm_user_email(user)

    vote = Votes.get_by(%{author_id: user.author_id, statement_id: statement.id})
    assert vote.answer == :against
    assert :ok = PendingActions.process_staged(confirmed_user)
    assert Votes.get_by(%{author_id: user.author_id, statement_id: statement.id}).id == vote.id
  end

  test "rolls back all action mutations and retains intent when processing fails" do
    user = user_fixture(%{}, nil, false)
    delegate = author_fixture()
    statement = statement_fixture()

    payload = %{
      "delegate_ids" => [delegate.id],
      "votes" => %{
        to_string(statement.id) => %{
          "statement_id" => statement.id,
          "answer" => "invalid"
        }
      }
    }

    assert :ok = PendingActions.process(user, payload)
    assert {:ok, confirmed_user} = Accounts.confirm_user_email(user)
    assert confirmed_user.email_confirmed_at

    refute Delegations.delegating?(user.author_id, delegate.id)
    refute Votes.get_by(%{author_id: user.author_id, statement_id: statement.id})
    assert Repo.get_by(PendingRegistrationAction, user_id: user.id)
  end

  test "prunes abandoned expired intent" do
    user = user_fixture(%{}, nil, false)
    statement = statement_fixture()

    assert :ok = PendingActions.process(user, vote_payload(statement.id, "for"))

    expired_at = DateTime.add(DateTime.utc_now(), -1, :hour) |> DateTime.truncate(:second)

    from(action in PendingRegistrationAction, where: action.user_id == ^user.id)
    |> Repo.update_all(set: [expires_at: expired_at])

    assert :ok = PendingRegistrationActionPrunerWorker.perform(%Oban.Job{})
    refute Repo.get_by(PendingRegistrationAction, user_id: user.id)
  end

  # R-17 (2026-11-15): a LAPSED row no longer reads as "delegating", so a
  # staged delegation intent for that delegate is retried as a
  # create-replace (which supersedes the lapsed row) instead of being
  # treated as satisfied and silently dropped without reviving the
  # delegation.
  test "a staged delegation to a delegate whose row lapsed revives it" do
    user = user_fixture()
    delegate = author_fixture()

    assert {:ok, _} =
             Delegations.create_delegation(%{
               deleguee_id: user.author_id,
               delegate_id: delegate.id,
               expires_at: DateTime.add(DateTime.utc_now(), -5, :day)
             })

    refute Delegations.delegating?(user.author_id, delegate.id)

    assert :ok =
             PendingActions.process(user, %{"delegate_ids" => [delegate.id], "votes" => %{}})

    assert Delegations.delegating?(user.author_id, delegate.id)
    assert Delegations.delegate_ids_by_deleguee_id(user.author_id) == [delegate.id]

    assert Repo.aggregate(
             from(d in Pnyx.Delegations.Delegation, where: d.deleguee_id == ^user.author_id),
             :count,
             :id
           ) == 1

    refute Repo.get_by(PendingRegistrationAction, user_id: user.id)
  end

  defp vote_payload(statement_id, answer) do
    %{
      "delegate_ids" => [],
      "votes" => %{
        to_string(statement_id) => %{"statement_id" => statement_id, "answer" => answer}
      }
    }
  end
end
