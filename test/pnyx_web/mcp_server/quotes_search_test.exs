defmodule PnyxWeb.MCPServer.QuotesSearchTest do
  use Pnyx.DataCase, async: false

  import Mock
  import Pnyx.AccountsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Accounts
  alias Pnyx.Opinions
  alias Pnyx.Repo
  alias Pnyx.Verifications
  alias Pnyx.Votes
  alias PnyxWeb.MCPServer.QuotesSearch

  describe "execute/2" do
    test "returns each quote's cached verification status" do
      statement = statement_fixture(%{title: "Price carbon emissions"})

      human_quote = quote_fixture(statement, "Carbon quote reviewed by a person.")
      ai_quote = quote_fixture(statement, "Carbon quote reviewed by AI.")
      ai_disputed_quote = quote_fixture(statement, "Carbon quote disputed by AI.")
      unverified_quote = quote_fixture(statement, "Carbon quote waiting for review.")

      reviewer = admin_fixture()

      # Role redesign C1 (2026-10-04): verification rows are data-layer
      # history; inserted directly (no actor writes them anymore).
      insert_quote_row = fn opinion_id, status, comment, model ->
        {:ok, _} =
          %Pnyx.Verifications.Verification{}
          |> Pnyx.Verifications.Verification.changeset(%{
            opinion_id: opinion_id,
            user_id: reviewer.id,
            status: status,
            comment: comment,
            model: model
          })
          |> Repo.insert()

        Verifications.update_opinion_verification_status(opinion_id)
      end

      insert_quote_row.(human_quote.id, :verified, "Human verified", "human")
      insert_quote_row.(ai_quote.id, :ai_verified, "AI verified", "opus-4.6")
      insert_quote_row.(ai_disputed_quote.id, :disputed, "AI disputed", "opus-4.6")

      assert Opinions.get_opinion!(ai_quote.id).verification_status == :ai_verified
      assert Opinions.get_opinion!(ai_disputed_quote.id).verification_status == :disputed

      with_mocked_response(fn ->
        assert {:reply, {:json, %{matches: matches, more_quotes: []}}, :frame} =
                 QuotesSearch.execute(%{statement_id: statement.id, query: "carbon"}, :frame)

        payload_by_id = Map.new(matches, fn payload -> {payload.opinion_id, payload} end)

        assert Map.keys(payload_by_id) |> Enum.sort() ==
                 [human_quote.id, ai_quote.id, ai_disputed_quote.id, unverified_quote.id]
                 |> Enum.sort()

        assert payload_by_id[human_quote.id].verification_status == :verified
        assert payload_by_id[ai_quote.id].verification_status == :ai_verified
        assert payload_by_id[ai_disputed_quote.id].verification_status == :disputed
        assert payload_by_id[unverified_quote.id].verification_status == :unverified
      end)
    end

    test "without statement_id and with a valid API key, runs semantic similarity search" do
      statement = statement_fixture(%{title: "Price carbon emissions"})

      quote =
        statement
        |> quote_fixture("Carbon pricing is the most effective policy.")
        |> Repo.preload(:author)

      similar_quote = %{quote | similarity: 0.91}

      api_key = api_key_fixture(user_fixture())

      frame = %Anubis.Server.Frame{
        context: %Anubis.Server.Context{headers: %{"authorization" => "Bearer #{api_key.token}"}}
      }

      with_mocks([
        {Anubis.Server.Response, [],
         [
           tool: fn -> :tool end,
           json: fn :tool, data -> {:json, data} end,
           error: fn :tool, message -> {:error, message} end
         ]},
        {Opinions, [:passthrough],
         [get_by_content_similarity: fn _query, _opts -> [similar_quote] end]}
      ]) do
        assert {:reply, {:json, %{matches: matches, more_quotes: []}}, ^frame} =
                 QuotesSearch.execute(%{query: "carbon tax"}, frame)

        assert [%{opinion_id: opinion_id, similarity: 0.91}] = matches
        assert opinion_id == quote.id
      end
    end

    test "without statement_id and without an API key, is rejected without embedding" do
      with_mocks([
        {Anubis.Server.Response, [],
         [
           tool: fn -> :tool end,
           json: fn :tool, data -> {:json, data} end,
           error: fn :tool, message -> {:error, message} end
         ]},
        {Opinions, [:passthrough],
         [
           get_by_content_similarity: fn _query, _opts ->
             flunk("semantic search must not generate an embedding without an API key")
           end
         ]}
      ]) do
        assert {:reply, {:error, message}, :frame} =
                 QuotesSearch.execute(%{query: "carbon tax"}, :frame)

        assert message =~ "API key"
      end
    end
  end

  defp api_key_fixture(user) do
    {:ok, api_key} = Accounts.create_api_key_for_user(user, %{"name" => "CLI", "scope" => :read})
    api_key
  end

  defp quote_fixture(statement, content) do
    opinion =
      opinion_fixture(%{
        content: content,
        source_url: "https://example.com/#{System.unique_integer([:positive])}"
      })

    {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement.id)

    {:ok, _} =
      Votes.create_vote(%{
        statement_id: statement.id,
        author_id: opinion.author_id,
        opinion_id: opinion.id,
        answer: :for
      })

    opinion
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
