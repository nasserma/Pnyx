defmodule PnyxWeb.MCPServer.SurfaceTest do
  use Pnyx.DataCase, async: false

  alias PnyxWeb.MCPServer

  @read_tools ~w(
    opinions_show
    quotes_list
    quotes_search
    statement_authors
    statement_halls
    statements_list
  )

  @removed_write_tools ~w(
    opinions_create
    opinions_delete
    opinions_edit
    opinions_statements_add
    opinions_statements_remove
    statements_create
    statements_halls_update
    votes_create
    votes_edit
  )

  describe "read-only tool surface" do
    test "the server advertises read tools only" do
      assert Enum.sort(tool_names()) == Enum.sort(@read_tools)
    end

    test "every write tool is absent from the server tool list" do
      tool_names = tool_names()

      for write_tool <- @removed_write_tools do
        refute write_tool in tool_names, "#{write_tool} is still reachable by clients"
      end
    end

    test "the write tool modules were deleted, not left dead" do
      modules = [
        PnyxWeb.MCPServer.OpinionsCreate,
        PnyxWeb.MCPServer.OpinionsDelete,
        PnyxWeb.MCPServer.OpinionsEdit,
        PnyxWeb.MCPServer.OpinionsStatementsAdd,
        PnyxWeb.MCPServer.OpinionsStatementsRemove,
        PnyxWeb.MCPServer.StatementsCreate,
        PnyxWeb.MCPServer.StatementsHallsUpdate,
        PnyxWeb.MCPServer.VotesCreate,
        PnyxWeb.MCPServer.VotesEdit
      ]

      for module <- modules do
        refute Code.ensure_loaded?(module), "#{inspect(module)} still exists"
      end
    end

    test "no client-visible description carries the brand token" do
      for tool <- MCPServer.__components__(:tool) do
        description = tool.description || ""
        refute description =~ "Pnyx", "#{tool.name} description mentions Pnyx"
        refute description =~ "Pnyx", "#{tool.name} description mentions Pnyx"
      end
    end

    test "read tool descriptions spell out their purpose" do
      descriptions = Map.new(MCPServer.__components__(:tool), &{&1.name, &1.description})

      assert descriptions["quotes_list"] =~ "List quotes"
      assert descriptions["quotes_search"] =~ "Search quotes"
      assert descriptions["statements_list"] =~ "List questions"
    end
  end

  defp tool_names do
    MCPServer.__components__(:tool) |> Enum.map(& &1.name)
  end
end
