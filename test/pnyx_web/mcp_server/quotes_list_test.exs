defmodule PnyxWeb.MCPServer.QuotesListTest do
  use Pnyx.DataCase, async: false

  import Mock
  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.VotesFixtures

  alias Pnyx.Accounts
  alias PnyxWeb.MCPServer.QuotesList

  describe "execute/2" do
    test "keeps attribution for a public figure's sourced quote" do
      # No user account for this author: the attribution is the product.
      author = author_fixture(name: "Ada Lovelace", bio: "Mathematician")

      q1 = public_opinion_fixture(author, "Quote one", "https://example.com/1")

      with_mocked_response(fn ->
        assert {:reply, {:json, %{quotes: payload, last_id: last_id}}, :frame} =
                 QuotesList.execute(%{order: "asc"}, :frame)

        assert last_id == q1.id
        q1_payload = Enum.find(payload, &(&1.opinion_id == q1.id))
        assert q1_payload.quote == "Quote one"
        assert q1_payload.author == "Ada Lovelace"
        assert q1_payload.author_biography == "Mathematician"
        assert q1_payload.source_url == "https://example.com/1"
        assert q1_payload.verification_status == :unverified
      end)
    end

    test "an account-holding member's quote serializes without identifying fields" do
      member = user_fixture(%{}, %{name: "Grace Hopper", bio: "Rear Admiral"})

      quote =
        opinion_fixture(
          author_id: member.author_id,
          content: "We must govern AI",
          source_url: "https://example.com/grace"
        )

      assert %{} = Accounts.get_user_by_author_id(member.author_id)

      with_mocked_response(fn ->
        assert {:reply, {:json, %{quotes: payload}}, :frame} =
                 QuotesList.execute(%{}, :frame)

        asserted = Enum.find(payload, &(&1.opinion_id == quote.id))
        assert asserted.author == "Member #{member.author_id}"
        refute asserted.author == "Grace Hopper"
        assert asserted.author_biography == nil
        refute Map.has_key?(asserted, :author_username)
        refute Map.has_key?(asserted, :twitter_username)
        refute Map.has_key?(asserted, :user_id)
      end)
    end

    test "lists quotes newest first with vote data" do
      member = user_fixture()

      q1 =
        opinion_fixture(
          author_id: member.author_id,
          content: "Quote one",
          source_url: "https://example.com/1",
          date: ~D[2020-01-01],
          date_precision: :year
        )

      q2 = opinion_fixture(content: "Quote two", source_url: "https://example.com/2")

      # Opinions without a source_url are not quotes
      _not_a_quote = opinion_fixture(source_url: nil)

      statement = statement_fixture()

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: member.author_id,
          opinion_id: q1.id,
          answer: :for
        })

      with_mocked_response(fn ->
        assert {:reply, {:json, %{quotes: payload, last_id: last_id}}, :frame} =
                 QuotesList.execute(%{}, :frame)

        assert Enum.map(payload, & &1.opinion_id) == [q2.id, q1.id]
        assert last_id == q1.id

        q1_payload = Enum.find(payload, &(&1.opinion_id == q1.id))
        assert q1_payload.quote == "Quote one"
        assert q1_payload.source_url == "https://example.com/1"
        assert q1_payload.date == "2020-01-01"
        assert q1_payload.date_precision == "year"
        assert q1_payload.verification_status == :unverified
        assert q1_payload.vote_id == vote.id
        assert q1_payload.vote_answer == :for

        q2_payload = Enum.find(payload, &(&1.opinion_id == q2.id))
        assert q2_payload.vote_id == nil
        assert q2_payload.vote_answer == nil
      end)
    end

    test "lists quotes in ascending order and paginates with last_id" do
      q1 = opinion_fixture(content: "One")
      q2 = opinion_fixture(content: "Two")
      q3 = opinion_fixture(content: "Three")

      with_mocked_response(fn ->
        assert {:reply, {:json, %{quotes: payload, last_id: last_id}}, :frame} =
                 QuotesList.execute(%{order: "asc"}, :frame)

        assert Enum.map(payload, & &1.opinion_id) == [q1.id, q2.id, q3.id]
        assert last_id == q3.id

        assert {:reply, {:json, %{quotes: next_page}}, :frame} =
                 QuotesList.execute(%{order: "asc", last_id: q1.id}, :frame)

        assert Enum.map(next_page, & &1.opinion_id) == [q2.id, q3.id]
      end)
    end

    test "paginates with last_id in descending order" do
      q1 = opinion_fixture(content: "One")
      q2 = opinion_fixture(content: "Two")
      q3 = opinion_fixture(content: "Three")

      with_mocked_response(fn ->
        assert {:reply, {:json, %{quotes: payload}}, :frame} =
                 QuotesList.execute(%{last_id: q3.id}, :frame)

        assert Enum.map(payload, & &1.opinion_id) == [q2.id, q1.id]
      end)
    end

    test "orders by quote date descending and paginates in that order" do
      oldest = opinion_fixture(content: "Oldest", date: ~D[2020-01-01])
      newest = opinion_fixture(content: "Newest", date: ~D[2025-01-01])
      middle = opinion_fixture(content: "Middle", date: ~D[2023-01-01])
      undated = opinion_fixture(content: "Undated")

      with_mocked_response(fn ->
        assert {:reply, {:json, %{quotes: payload}}, :frame} =
                 QuotesList.execute(%{order_by: "date"}, :frame)

        assert Enum.map(payload, & &1.opinion_id) == [newest.id, middle.id, oldest.id, undated.id]

        assert {:reply, {:json, %{quotes: next_page}}, :frame} =
                 QuotesList.execute(%{order_by: "date", last_id: middle.id}, :frame)

        assert Enum.map(next_page, & &1.opinion_id) == [oldest.id, undated.id]
      end)
    end

    test "orders by quote date ascending and paginates in that order" do
      oldest = opinion_fixture(content: "Oldest", date: ~D[2020-01-01])
      newest = opinion_fixture(content: "Newest", date: ~D[2025-01-01])
      middle = opinion_fixture(content: "Middle", date: ~D[2023-01-01])
      undated = opinion_fixture(content: "Undated")

      with_mocked_response(fn ->
        params = %{order_by: "date", order: "asc"}

        assert {:reply, {:json, %{quotes: payload}}, :frame} =
                 QuotesList.execute(params, :frame)

        assert Enum.map(payload, & &1.opinion_id) == [oldest.id, middle.id, newest.id, undated.id]

        assert {:reply, {:json, %{quotes: next_page}}, :frame} =
                 QuotesList.execute(Map.put(params, :last_id, middle.id), :frame)

        assert Enum.map(next_page, & &1.opinion_id) == [newest.id, undated.id]
      end)
    end

    test "returns nil last_id when there are no quotes" do
      with_mocked_response(fn ->
        assert {:reply, {:json, %{quotes: [], last_id: nil}}, :frame} =
                 QuotesList.execute(%{}, :frame)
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

  # A public figure quoted from a source: the author has no user account, so the
  # attribution survives. (opinion_fixture/1 always mints a user account.)
  defp public_opinion_fixture(author, content, source_url) do
    {:ok, %{opinion: opinion}} =
      Pnyx.Opinions.create_opinion(%{
        "content" => content,
        "source_url" => source_url,
        "author_id" => author.id,
        "twin" => true
      })

    opinion
  end
end
