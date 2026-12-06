defmodule PnyxWeb.MCPServer do
  @moduledoc false
  use Anubis.Server,
    name: "MCP server",
    version: "1.0.0",
    capabilities: [:tools]

  # The MCP surface is READ-ONLY: no tool may write, verify, or delete data.
  # Write tools (statements_create, statements_halls_update, opinions_create,
  # opinions_edit, opinions_delete, opinions_statements_add,
  # opinions_statements_remove, votes_create, votes_edit) were removed with
  # their modules and tests so clients cannot reach them.
  # Attribution is anonymized for account-holding authors in the serializers.
  # Operator-side connector notes: review/mcpConnectorNotes-2026-10-04.md
  component(PnyxWeb.MCPServer.StatementsList)
  component(PnyxWeb.MCPServer.StatementHalls)
  component(PnyxWeb.MCPServer.StatementAuthors)
  component(PnyxWeb.MCPServer.QuotesSearch)
  component(PnyxWeb.MCPServer.QuotesList)
  component(PnyxWeb.MCPServer.OpinionsShow)
end
