defmodule Pnyx.HallsStatementsChangeMainHallTest do
  @moduledoc """
  Owner ruling 2026-12-05: an operator moves any question into another
  existing category through `HallsStatements.change_main_hall/3`. The
  context refuses any other actor, the uncategorized queue as a
  destination and a name no hall carries.
  """
  use Pnyx.DataCase, async: true

  import Pnyx.AccountsFixtures
  import Pnyx.HallsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Halls
  alias Pnyx.HallsStatements

  setup do
    statement = statement_fixture()
    {:ok, _} = HallsStatements.sync!(statement.id, %{main_tag: "ai", other_tags: []})
    hall_fixture(name: "governance")
    %{statement: statement}
  end

  test "an admin moves a question into another existing category", %{statement: statement} do
    admin = admin_fixture()

    assert {:ok, moved} = HallsStatements.change_main_hall(admin, statement, "governance")
    assert Enum.map(moved.halls, & &1.name) == ["governance"]
    assert %Halls.Hall{name: "governance"} = HallsStatements.get_main_hall(statement.id)
  end

  test "the question id stands in for the question", %{statement: statement} do
    assert {:ok, _moved} =
             HallsStatements.change_main_hall(admin_fixture(), statement.id, "governance")

    assert HallsStatements.get_main_hall(statement.id).name == "governance"
  end

  test "a member is refused and the category is unchanged", %{statement: statement} do
    member = user_fixture()

    assert HallsStatements.change_main_hall(member, statement, "governance") ==
             {:error, :forbidden}

    assert HallsStatements.get_main_hall(statement.id).name == "ai"
  end

  test "a signed-out visitor is refused", %{statement: statement} do
    assert HallsStatements.change_main_hall(nil, statement, "governance") == {:error, :forbidden}
    assert HallsStatements.get_main_hall(statement.id).name == "ai"
  end

  test "the uncategorized queue is refused as a destination", %{statement: statement} do
    assert HallsStatements.change_main_hall(
             admin_fixture(),
             statement,
             Halls.uncategorized_hall()
           ) ==
             {:error, :uncategorized_destination}

    assert HallsStatements.get_main_hall(statement.id).name == "ai"
  end

  test "an unknown category is refused and no hall is minted", %{statement: statement} do
    assert HallsStatements.change_main_hall(admin_fixture(), statement, "no-such-hall") ==
             {:error, :unknown_hall}

    assert Halls.get_by_name("no-such-hall") == nil
    assert HallsStatements.get_main_hall(statement.id).name == "ai"
  end
end
