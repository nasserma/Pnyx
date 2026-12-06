defmodule Pnyx.Delegations.SingleDelegationTest do
  use Pnyx.DataCase, async: true

  import Pnyx.AccountsFixtures

  alias Pnyx.Delegations

  setup do
    delegator = user_fixture()
    {:ok, _} = Pnyx.Accounts.update_role(delegator, "user")
    delegator = Repo.reload!(delegator)

    first = user_fixture()
    second = user_fixture()

    %{delegator: delegator, first: first, second: second}
  end

  test "delegating again replaces the single outgoing delegation", %{
    delegator: delegator,
    first: first,
    second: second
  } do
    {:ok, _} = Delegations.create_delegation(delegator, first.author_id)
    assert Delegations.delegate_ids_by_deleguee_id(delegator.author_id) == [first.author_id]

    {:ok, _} = Delegations.create_delegation(delegator, second.author_id)

    assert Delegations.delegate_ids_by_deleguee_id(delegator.author_id) == [second.author_id]
  end

  test "each member still holds exactly one delegation after N re-delegations", %{
    delegator: delegator,
    first: first,
    second: second
  } do
    for delegate <- [first.author_id, second.author_id, first.author_id] do
      {:ok, _} = Delegations.create_delegation(delegator, delegate)
    end

    import Ecto.Query
    rows =
      Repo.all(
        from d in "delegations",
          where: d.deleguee_id == ^delegator.author_id,
          select: d.delegate_id
      )

    assert rows == [first.author_id]
  end
end