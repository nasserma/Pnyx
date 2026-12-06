
defmodule Pnyx.Delegations.OperatorDelegationTest do
  use Pnyx.DataCase, async: true

  import Pnyx.AccountsFixtures

  alias Pnyx.Delegations

  test "an operator account cannot delegate (write-layer refusal)" do
    operator = user_fixture()
    {:ok, _} = Pnyx.Accounts.update_role(operator, "admin")
    operator = Repo.reload!(operator)

    delegate = user_fixture()

    assert {:error, changeset} =
             Delegations.create_delegation(%{
               deleguee_id: operator.author_id,
               delegate_id: delegate.author_id
             })

    assert "operator accounts cannot delegate" in errors_on(changeset).deleguee_id

    import Ecto.Query
    assert Repo.all(
             from d in "delegations",
               where: d.deleguee_id == ^operator.author_id,
               select: d.id
           ) == []
  end

  test "a member CAN still delegate (guard does not over-refuse)" do
    member = user_fixture()
    {:ok, _} = Pnyx.Accounts.update_role(member, "user")
    member = Repo.reload!(member)

    delegate = user_fixture()

    assert {:ok, _} =
             Delegations.create_delegation(%{
               deleguee_id: member.author_id,
               delegate_id: delegate.author_id
             })
  end
end
