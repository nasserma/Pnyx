defmodule Pnyx.Stage3Test do
  @moduledoc """
  Stage 3 tests: uncategorized hall, non-admin hall-minting restriction,
  admin uncategorized worklist, per-instance seeds.

  Split across the conventional locations as well:
  - test/pnyx/accounts/permissions_test.exs (can_create_hall?)
  - test/pnyx/halls_test.exs (filter_creatable)
  - test/pnyx/halls_statements_test.exs (worklist queries)
  - test/pnyx_web/live/admin_live/uncategorized_live_test.exs (UI)
  """
  use Pnyx.DataCase, async: true
  use Oban.Testing, repo: Pnyx.Repo

  alias Pnyx.Accounts.Permissions
  alias Pnyx.Halls
  alias Pnyx.HallsStatements

  import Pnyx.HallsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.AccountsFixtures

  describe "uncategorized hall" do
    test "uncategorized_hall/0 returns the configured name" do
      assert Halls.uncategorized_hall() == "uncategorized"
    end

    test "uncategorized?/1 matches only the catch-all" do
      assert Halls.uncategorized?("uncategorized")
      refute Halls.uncategorized?("governance")
      refute Halls.uncategorized?(nil)
    end
  end

  describe "can_create_hall?/1" do
    test "allows only admins" do
      assert Permissions.can_create_hall?(%Pnyx.Accounts.User{role: "admin"})
      refute Permissions.can_create_hall?(%Pnyx.Accounts.User{role: "user"})
      refute Permissions.can_create_hall?(%Pnyx.Accounts.User{role: "creator"})
      refute Permissions.can_create_hall?(nil)
    end
  end

  describe "filter_creatable/2" do
    test "admin passes every name through" do
      names = ["brand-new-hall", "uncategorized", "governance"]
      admin = %Pnyx.Accounts.User{role: "admin"}

      assert Halls.filter_creatable(names, admin) == names
    end

    test "member keeps existing halls and uncategorized, drops new names" do
      hall_fixture(name: "governance")
      member = %Pnyx.Accounts.User{role: "user"}

      assert Halls.filter_creatable(
               ["governance", "brand-new-hall", "uncategorized"],
               member
             ) == ["governance", "uncategorized"]
    end

    test "member with no halls configured keeps only uncategorized" do
      member = %Pnyx.Accounts.User{role: "user"}

      assert Halls.filter_creatable(["brand-new-hall", "uncategorized"], member) == [
               "uncategorized"
             ]
    end

    test "nil user keeps only existing halls and uncategorized" do
      hall_fixture(name: "governance")

      assert Halls.filter_creatable(["governance", "brand-new-hall", "uncategorized"], nil) ==
               ["governance", "uncategorized"]
    end

    test "non-list input returns an empty list" do
      assert Halls.filter_creatable("governance", %Pnyx.Accounts.User{role: "admin"}) ==
               []
    end
  end

  describe "worklist queries" do
    test "list_statements_by_main_hall returns statements with that main hall, newest first" do
      hall = hall_fixture(name: "governance")
      statement = statement_fixture()
      other = statement_fixture()

      assert {:ok, _} =
               HallsStatements.sync!(statement.id, %{main_tag: hall.name, other_tags: []})

      assert {:ok, _} =
               HallsStatements.sync!(other.id, %{main_tag: hall.name, other_tags: []})

      results = HallsStatements.list_statements_by_main_hall(hall.name)

      assert length(results) == 2
      assert Enum.map(results, & &1.id) == Enum.sort([statement.id, other.id], &>=/2)
      assert %Pnyx.Halls.Hall{} = hd(results).halls |> hd()
    end

    test "list_statements_by_main_hall skips statements where the hall is not main" do
      hall = hall_fixture(name: "governance")
      statement = statement_fixture()

      assert {:ok, _} =
               HallsStatements.sync!(statement.id, %{
                 main_tag: "other-hall",
                 other_tags: [hall.name]
               })

      assert HallsStatements.list_statements_by_main_hall(hall.name) == []
    end

    test "count_statements_by_main_hall counts only main-hall statements" do
      hall = hall_fixture(name: "governance")
      s1 = statement_fixture()
      s2 = statement_fixture()

      assert {:ok, _} = HallsStatements.sync!(s1.id, %{main_tag: hall.name, other_tags: []})
      assert {:ok, _} = HallsStatements.sync!(s2.id, %{main_tag: hall.name, other_tags: []})

      assert HallsStatements.count_statements_by_main_hall(hall.name) == 2
    end
  end

  describe "create_statement with explicit halls" do
    test "links explicit halls with the main flag" do
      hall_fixture(name: "governance")
      admin = %Pnyx.Accounts.User{role: "admin"}

      {:ok, statement} =
        Pnyx.Statements.create_statement(
          %{
            "title" => "Stage 3 uncategorized question",
            "halls" => ["uncategorized"],
            "main_hall" => "uncategorized"
          },
          admin
        )

      assert %Pnyx.Halls.Hall{name: "uncategorized"} =
               HallsStatements.get_main_hall(statement.id)

      assert HallsStatements.count_statements_by_main_hall("uncategorized") == 1
    end

    test "member create drops new hall names, keeps uncategorized and existing halls" do
      hall_fixture(name: "governance")
      member = %Pnyx.Accounts.User{role: "user"}

      {:ok, statement} =
        Pnyx.Statements.create_statement(
          %{
            "title" => "Member explicit halls",
            "halls" => ["brand-new-hall", "governance", "uncategorized"],
            "main_hall" => "governance"
          },
          member
        )

      hall_names =
        statement
        |> Pnyx.Repo.preload(:halls)
        |> Map.get(:halls)
        |> Enum.map(& &1.name)
        |> Enum.sort()

      assert hall_names == ["governance", "uncategorized"]
      assert Halls.get_by_name("brand-new-hall") == nil
    end

    test "member update drops new hall names" do
      hall_fixture(name: "governance")
      member = user_fixture()
      statement = Pnyx.Repo.preload(statement_fixture(%{user_id: member.id}), [:halls])

      {:ok, _} =
        Pnyx.Statements.update_statement(
          statement,
          %{"halls" => ["brand-new-hall", "governance"], "main_hall" => "governance"},
          member
        )

      assert Halls.get_by_name("brand-new-hall") == nil
    end

    test "create without halls links uncategorized as the main hall" do
      {:ok, statement} =
        Pnyx.Statements.create_statement(
          %{"title" => "No explicit halls, default me"},
          nil
        )

      assert %Pnyx.Halls.Hall{name: "uncategorized"} =
               HallsStatements.get_main_hall(statement.id)

      statement = Pnyx.Repo.preload(statement, :halls)
      assert Enum.map(statement.halls, & &1.name) == ["uncategorized"]
      assert HallsStatements.count_statements_by_main_hall("uncategorized") == 1
    end

    test "a title edit keeps the existing halls" do
      hall_fixture(name: "governance")
      {:ok, statement} =
        Pnyx.Statements.create_statement(%{
          "title" => "A question about governance",
          "halls" => ["governance"]
        })

      assert {:ok, updated} =
               Pnyx.Statements.update_statement(statement, %{
                 "title" => "A renamed question"
               })

      assert updated.title == "A renamed question"
      assert %Pnyx.Halls.Hall{name: "governance"} =
               HallsStatements.get_main_hall(statement.id)

      assert HallsStatements.count_statements_by_main_hall("uncategorized") == 0
    end
  end

  describe "per-instance seeds" do
    # The seeds script (priv/repo/instance/seeds.exs) defines its module at
    # eval time, so it is not compilable test code; its behavior is verified
    # end-to-end against the dev instance. Here we pin the data-layer
    # behavior the script depends on: get_or_create_by_name idempotency and
    # the uncategorized hall being a first-class row.
    test "get_or_create_by_name is idempotent for the uncategorized hall" do
      assert {:ok, %Pnyx.Halls.Hall{} = first} =
               Halls.get_or_create_by_name(Halls.uncategorized_hall())

      assert {:ok, %Pnyx.Halls.Hall{} = second} =
               Halls.get_or_create_by_name(Halls.uncategorized_hall())

      assert first.id == second.id
    end
  end
end