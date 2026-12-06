defmodule PnyxWeb.MCPServer.StatementAuthors do
  @moduledoc """
  List every author that already has at least one sourced quote (opinion with a
  non-nil source URL) attached to a question.
  """

  use Anubis.Server.Component, type: :tool

  alias Anubis.Server.Response
  alias Ecto.Association.NotLoaded
  alias Pnyx.Opinions
  alias Pnyx.Opinions.Opinion
  alias Pnyx.Statements
  alias Pnyx.MCP.ToolUsageTracker
  alias PnyxWeb.MCPServer.AuthorAnonymizer

  @statement_not_found_message "Question not found."

  schema do
    field :statement_id, :integer, required: true
  end

  @impl true
  def execute(%{statement_id: statement_id}, frame) do
    ToolUsageTracker.track(__MODULE__, frame)

    case Statements.get_statement(statement_id) do
      nil ->
        {:reply, Response.error(Response.tool(), @statement_not_found_message), frame}

      statement ->
        authors =
          statement.id
          |> fetch_statement_quotes()
          |> serialize_authors()

        data = %{
          statement_id: statement.id,
          statement_title: statement.title,
          authors: authors
        }

        {:reply, Response.json(Response.tool(), data), frame}
    end
  end

  defp fetch_statement_quotes(statement_id) do
    Opinions.list_opinions(
      statement_ids: [statement_id],
      only_quotes: true,
      preload: :author,
      order_by: [asc: :author_id, desc: :inserted_at]
    )
  end

  defp serialize_authors(opinions) do
    member_author_ids = AuthorAnonymizer.member_author_ids(Enum.map(opinions, & &1.author_id))

    opinions
    |> Enum.reject(&missing_author?/1)
    |> Enum.reduce(%{}, fn opinion, acc ->
      author = opinion.author

      Map.put_new(acc, author.id, %{
        author_id: author.id,
        name: AuthorAnonymizer.attribution(author, member_author_ids).author,
        opinion_date: Opinion.date_iso(opinion),
        opinion_date_precision: Opinion.date_precision_string(opinion)
      })
    end)
    |> Map.values()
    |> Enum.sort_by(&String.downcase(&1.name || ""))
  end

  defp missing_author?(%Opinion{author_id: nil}), do: true
  defp missing_author?(%Opinion{author: nil}), do: true
  defp missing_author?(%Opinion{author: %NotLoaded{}}), do: true
  defp missing_author?(%Opinion{}), do: false
  defp missing_author?(_), do: true
end
