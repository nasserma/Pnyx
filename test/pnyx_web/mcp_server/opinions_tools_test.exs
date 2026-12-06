defmodule PnyxWeb.MCPServer.OpinionsToolsTest do
  use Pnyx.DataCase, async: false
  use Oban.Testing, repo: Pnyx.Repo

  import Mock
  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.VotesFixtures

  alias Pnyx.Accounts
  alias Pnyx.Opinions
  alias PnyxWeb.MCPServer.OpinionsShow

  @not_found_message "Opinion not found."

  describe "OpinionsShow.execute/2" do
    test "returns a serialized opinion payload" do
      opinion = opinion_fixture(%{content: "Universal healthcare is essential."})
      statement = statement_fixture(%{title: "Universal healthcare should be a right."})
      {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement.id)

      vote =
        vote_fixture(%{
          author_id: opinion.author_id,
          statement_id: statement.id,
          answer: :against
        })

      with_mocked_response(fn ->
        assert {:reply, {:json, %{opinion: payload}}, :frame} =
                 OpinionsShow.execute(%{opinion_id: opinion.id}, :frame)

        assert payload.opinion_id == opinion.id
        assert payload.content == "Universal healthcare is essential."
        assert payload.author_id == opinion.author_id

        assert [statement_payload] = payload.statements
        assert statement_payload.statement_id == statement.id
        assert statement_payload.statement_title == "Universal healthcare should be a right."
        assert statement_payload.vote_id == vote.id
        assert statement_payload.vote_answer == :against
      end)
    end

    test "an account-holding member's opinion serializes with a non-identifying label" do
      opinion = opinion_fixture(%{content: "A member's position.", member: true})

      # The fixture's returned struct does not preload :author; the name is only needed for a negative assertion, so load it explicitly.
      opinion = Pnyx.Repo.preload(opinion, :author)
      member_name = opinion.author.name

      # The fixture links a user account to the opinion's author.
      assert %{} = Accounts.get_user_by_author_id(opinion.author_id)

      with_mocked_response(fn ->
        assert {:reply, {:json, %{opinion: payload}}, :frame} =
                 OpinionsShow.execute(%{opinion_id: opinion.id}, :frame)

        assert payload.author == "Member #{opinion.author_id}"
        refute payload.author == member_name
        refute Map.has_key?(payload, :user_id)
        refute Map.has_key?(payload, :author_username)
        refute Map.has_key?(payload, :twitter_username)
        refute Map.has_key?(payload, :profile_image_url)
        refute Map.has_key?(payload, :wikipedia_url)
      end)
    end

    test "a public sourced quote keeps its attribution" do
      author = author_fixture(name: "Ada Lovelace", bio: "Mathematician")
      refute Accounts.get_user_by_author_id(author.id)

      {:ok, %{opinion: opinion}} =
        Pnyx.Opinions.create_opinion(%{
          "content" => "A public quote.",
          "author_id" => author.id,
          "source_url" => "https://example.com/ada",
          "twin" => true
        })

      with_mocked_response(fn ->
        assert {:reply, {:json, %{opinion: payload}}, :frame} =
                 OpinionsShow.execute(%{opinion_id: opinion.id}, :frame)

        assert payload.author == "Ada Lovelace"
      end)
    end

    test "returns a deterministic not-found error" do
      with_mocked_response(fn ->
        assert {:reply, {:error, @not_found_message}, :frame} =
                 OpinionsShow.execute(%{opinion_id: -1}, :frame)
      end)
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
