defmodule Pnyx.CategoryRequestsTest do
  use Pnyx.DataCase

  import Pnyx.AccountsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Halls
  alias Pnyx.Halls.CategoryRequest
  alias Pnyx.HallsStatements
  alias Pnyx.Statements.Statement

  defp member_statement!(member, title) do
    statement = statement_fixture(%{title: title, user_id: member.id})

    {:ok, _} =
      HallsStatements.sync!(statement.id, %{main_tag: "uncategorized", other_tags: []})

    statement
  end

  defp count_statements do
    Pnyx.Repo.aggregate(Statement, :count, :id)
  end

  describe "request_category/3" do
    test "records the name as typed, trimmed with inner whitespace collapsed" do
      member = user_fixture()
      statement = member_statement!(member, "A question with a requested category")

      assert {:ok, %CategoryRequest{} = request} =
               Halls.request_category(statement, member, "  Research\t policy  ")

      assert request.name == "Research policy"
      assert request.name_key == "research policy"
      assert request.statement_id == statement.id
    end

    test "refuses an empty name" do
      member = user_fixture()
      statement = member_statement!(member, "A question with no requested category")

      assert {:error, :empty} = Halls.request_category(statement, member, "   ")
      assert {:error, :empty} = Halls.request_category(statement, member, "")
      assert Halls.count_category_requests() == 0
    end

    test "refuses a request from a member who does not own the question" do
      owner = user_fixture()
      other = user_fixture()
      statement = member_statement!(owner, "A question that belongs to one member")

      assert {:error, :forbidden} = Halls.request_category(statement, other, "Operations")
      assert {:error, :forbidden} = Halls.request_category(statement, nil, "Operations")
      assert Halls.count_category_requests() == 0
    end

    test "keeps one row per question and grouping key" do
      member = user_fixture()
      statement = member_statement!(member, "A question asked twice")

      assert {:ok, _} = Halls.request_category(statement, member, "Operations")

      assert {:error, %Ecto.Changeset{} = changeset} =
               Halls.request_category(statement, member, "OPERATIONS")

      assert changeset.errors[:statement_id] || changeset.errors[:name_key]
      assert Halls.count_category_requests() == 1
    end
  end

  describe "create_statement_with_category_request/3" do
    test "poses the question in Uncategorized and records the request" do
      member = user_fixture()

      assert {:ok, statement} =
               Halls.create_statement_with_category_request(
                 %{"title" => "A question asking for an invented category"},
                 member,
                 "  Research    policy "
               )

      assert statement.user_id == member.id
      assert %{name: "uncategorized"} = HallsStatements.get_main_hall(statement.id)

      assert [%{name: "Research policy", name_key: "research policy", count: 1}] =
               Halls.list_category_request_groups()
    end

    test "a refused question leaves no request behind" do
      member = user_fixture()
      before_count = count_statements()

      assert {:error, %Ecto.Changeset{}} =
               Halls.create_statement_with_category_request(
                 %{"title" => ""},
                 member,
                 "Operations"
               )

      assert count_statements() == before_count
      assert Halls.count_category_requests() == 0
    end
  end

  describe "list_category_request_groups/0" do
    test "groups names that differ only in letter case, showing the first as typed" do
      first_member = user_fixture()
      second_member = user_fixture()

      first_statement = member_statement!(first_member, "The first question about operations")
      second_statement = member_statement!(second_member, "The second question about operations")

      assert {:ok, _} = Halls.request_category(first_statement, first_member, "Operations")
      assert {:ok, _} = Halls.request_category(second_statement, second_member, "operations")

      assert [
               %{
                 name: "Operations",
                 name_key: "operations",
                 count: 2,
                 questions: questions
               }
             ] = Halls.list_category_request_groups()

      assert Enum.map(questions, & &1.title) == [
               "The first question about operations",
               "The second question about operations"
             ]

      assert Enum.map(questions, & &1.public_number) ==
               [first_statement.public_number, second_statement.public_number]
    end

    test "sorts the largest count first, then alphabetically" do
      member = user_fixture()

      for {title, name} <- [
            {"A question about hiring one", "Hiring"},
            {"A question about hiring two", "hiring"},
            {"A question about budget", "Budget review"},
            {"A question about policy", "Policy review"}
          ] do
        statement = member_statement!(member, title)
        assert {:ok, _} = Halls.request_category(statement, member, name)
      end

      groups = Halls.list_category_request_groups()

      assert Enum.map(groups, &{&1.name, &1.count}) == [
               {"Hiring", 2},
               {"Budget review", 1},
               {"Policy review", 1}
             ]
    end
  end
end
