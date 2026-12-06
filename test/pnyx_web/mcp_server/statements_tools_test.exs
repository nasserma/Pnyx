defmodule PnyxWeb.MCPServer.StatementsToolsTest do
  use Pnyx.DataCase, async: false

  import Mock
  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.HallsStatements
  alias Pnyx.OpinionsStatements
  alias PnyxWeb.MCPServer.StatementAuthors
  alias PnyxWeb.MCPServer.StatementsList
  alias PnyxWeb.MCPServer.StatementHalls

  describe "StatementsList.execute/2" do
    test "returns statements without halls by default" do
      statement = statement_fixture(title: "AI Charter")

      with_mocked_response(fn ->
        assert {:reply, {:json, %{statements: payload}}, :frame} =
                 StatementsList.execute(%{}, :frame)

        assert result = Enum.find(payload, &(&1.id == statement.id))
        assert result.title == "AI Charter"
        assert result.opinions_count == statement.opinions_count
        refute Map.has_key?(result, :halls)
      end)
    end

    test "orders by id desc by default and paginates with last_id" do
      s1 = statement_fixture(title: "First")
      s2 = statement_fixture(title: "Second")
      s3 = statement_fixture(title: "Third")

      with_mocked_response(fn ->
        assert {:reply, {:json, %{statements: payload, last_id: last_id}}, :frame} =
                 StatementsList.execute(%{}, :frame)

        assert Enum.map(payload, & &1.id) == [s3.id, s2.id, s1.id]
        assert last_id == s1.id

        assert {:reply, {:json, %{statements: next_page}}, :frame} =
                 StatementsList.execute(%{last_id: s3.id}, :frame)

        assert Enum.map(next_page, & &1.id) == [s2.id, s1.id]
      end)
    end

    test "orders by id asc and paginates with last_id" do
      s1 = statement_fixture(title: "First")
      s2 = statement_fixture(title: "Second")
      s3 = statement_fixture(title: "Third")

      with_mocked_response(fn ->
        assert {:reply, {:json, %{statements: payload, last_id: last_id}}, :frame} =
                 StatementsList.execute(%{order: "asc"}, :frame)

        assert Enum.map(payload, & &1.id) == [s1.id, s2.id, s3.id]
        assert last_id == s3.id

        assert {:reply, {:json, %{statements: next_page}}, :frame} =
                 StatementsList.execute(%{order: "asc", last_id: s1.id}, :frame)

        assert Enum.map(next_page, & &1.id) == [s2.id, s3.id]
      end)
    end

    test "includes hall data when requested" do
      statement = statement_fixture(title: "Climate plan")

      {:ok, _statement} =
        HallsStatements.sync!(statement.id, %{main_tag: "ai", other_tags: ["climate"]})

      with_mocked_response(fn ->
        assert {:reply, {:json, %{statements: payload}}, :frame} =
                 StatementsList.execute(%{include_halls: true}, :frame)

        assert %{halls: halls, opinions_count: opinions_count} =
                 Enum.find(payload, &(&1.id == statement.id))

        assert opinions_count == statement.opinions_count
        assert Enum.map(halls, & &1.name) == ["ai", "climate"]
        assert Enum.all?(halls, fn hall -> is_integer(hall.id) end)
      end)
    end
  end

  describe "StatementHalls.execute/2" do
    test "returns statement id, title, and halls" do
      statement = statement_fixture(title: "AI Charter")
      {:ok, _} = HallsStatements.sync!(statement.id, %{main_tag: "ai", other_tags: ["climate"]})

      author = author_fixture(name: "Ada Lovelace")
      opinion = opinion_fixture(author_id: author.id)

      {:ok, _opinion_statement} =
        OpinionsStatements.create_opinion_statement(%{
          opinion_id: opinion.id,
          statement_id: statement.id,
          user_id: opinion.user_id
        })

      with_mocked_response(fn ->
        assert {:reply, {:json, payload}, :frame} =
                 StatementHalls.execute(%{statement_id: statement.id}, :frame)

        assert payload.statement_id == statement.id
        assert payload.statement_title == "AI Charter"
        assert Enum.map(payload.halls, & &1.name) == ["ai", "climate"]
        refute Map.has_key?(payload, :authors)
      end)
    end

    test "returns error when statement does not exist" do
      with_mocked_response(fn ->
        assert {:reply, {:error, "Question not found."}, :frame} =
                 StatementHalls.execute(%{statement_id: -1}, :frame)
      end)
    end
  end

  describe "StatementAuthors.execute/2" do
    test "anonymizes member authors and keeps public-figure attribution" do
      statement = statement_fixture(title: "AI Charter")

      # Public figure quoted from a source: no user account, so the name stays.
      public_author = author_fixture(name: "Ada Lovelace")

      # Account-holding member: no attribution.
      member = user_fixture(%{}, %{name: "Grace Hopper"})
      member_author_id = member.author_id

      public_opinion =
        opinion_fixture(
          author_id: public_author.id,
          content: "AI is a tool for humans",
          source_url: "https://example.com/ada",
          user_id: nil
        )

      member_opinion =
        opinion_fixture(
          author_id: member_author_id,
          content: "We must govern AI",
          source_url: "https://example.com/grace",
          member: true
        )

      # Unsourced opinion should be ignored
      unsourced_opinion = opinion_fixture(author_id: public_author.id, source_url: nil)

      # The opinions_statements link row's user_id is the ATTACHER (the member who attached the quote to the statement), not the quote's author — a public figure has no user, so a member attaches on their behalf.
      attacher_id = member.id
      for opinion <- [public_opinion, member_opinion, unsourced_opinion] do
        {:ok, _} =
          OpinionsStatements.create_opinion_statement(%{
            opinion_id: opinion.id,
            statement_id: statement.id,
            user_id: attacher_id
          })
      end

      with_mocked_response(fn ->
        assert {:reply, {:json, payload}, :frame} =
                 StatementAuthors.execute(%{statement_id: statement.id}, :frame)

        assert payload.statement_id == statement.id
        assert payload.statement_title == "AI Charter"

        assert payload.authors == [
                 %{
                   author_id: public_author.id,
                   name: "Ada Lovelace",
                   opinion_date: nil,
                   opinion_date_precision: nil
                 },
                 %{
                   author_id: member_author_id,
                   name: "Member #{member_author_id}",
                   opinion_date: nil,
                   opinion_date_precision: nil
                 }
               ]
      end)
    end

    test "returns error when statement is missing" do
      with_mocked_response(fn ->
        assert {:reply, {:error, "Question not found."}, :frame} =
                 StatementAuthors.execute(%{statement_id: -1}, :frame)
      end)
    end
  end

  describe "StatementsHallsUpdate was removed (read-only surface)" do
    test "the write tool module is not part of the MCP server" do
      refute Code.ensure_loaded?(PnyxWeb.MCPServer.StatementsHallsUpdate)
      tool_names = Enum.map(PnyxWeb.MCPServer.__components__(:tool), & &1.name)
      refute "statements_halls_update" in tool_names
    end
  end

  defp with_mocked_response(fun) do
    with_mocks([
      {Anubis.Server.Response, [],
       [
         tool: fn -> :tool end,
         json: fn :tool, data -> {:json, data} end,
         error: fn :tool, message -> {:error, message} end
       ]}
    ]) do
      fun.()
    end
  end
end
