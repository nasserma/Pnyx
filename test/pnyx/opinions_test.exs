defmodule Pnyx.OpinionsTest do
  use Pnyx.DataCase
  use Oban.Testing, repo: Pnyx.Repo

  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.VotesFixtures
  import Mock

  alias Pnyx.Accounts
  alias Pnyx.Embeddings
  alias Pnyx.Opinions
  alias Pnyx.Opinions.Opinion
  alias Pnyx.OpinionsStatements
  alias Pnyx.RateLimiter
  alias Pnyx.Verifications
  alias Pnyx.Votes

  @embedding_dimensions 1536

  test "create_opinion enforces the durable per-user content limit" do
    user = user_fixture()

    for _ <- 1..60 do
      assert RateLimiter.allowed?(:opinion_creation, user.id, 60, 60 * 60)
    end

    assert {:error, :rate_limited} =
             Opinions.create_opinion(%{
               content: "This should not be persisted",
               author_id: user.author_id,
               user_id: user.id,
               twin: false
             })

    refute Opinions.get_by(content: "This should not be persisted")
  end

  # R-18 (2026-11-15): consume-on-proceed — the same both-directions shape
  # as the login limiter tests (user_session_controller_test.exs), adapted to
  # the user/global keying (no remote_ip). A refusal at EITHER bucket must
  # leave the other counter untouched. The 50k/day global bucket is seeded
  # full directly (filling it through the limiter's public API would take
  # 50_000 calls); both buckets are read back through the limiter's own
  # storage to prove nothing was consumed.
  describe "create_opinion rate-limit buckets" do
    alias Pnyx.RateLimiter.RateLimit

    defp bucket_start(window_seconds) do
      DateTime.utc_now()
      |> DateTime.truncate(:second)
      |> DateTime.to_unix()
      |> div(window_seconds)
      |> Kernel.*(window_seconds)
      |> DateTime.from_unix!()
    end

    defp bucket_row(scope, key, window_seconds) do
      Repo.get_by(RateLimit,
        scope: to_string(scope),
        key_hash: :crypto.hash(:sha256, RateLimiter.normalize_identity(key)),
        bucket_start: bucket_start(window_seconds)
      )
    end

    test "a global-bucket refusal leaves the member's per-user budget untouched" do
      user = user_fixture()

      # The shared global window is seeded full through the limiter's own
      # row shape (key normalization + bucket arithmetic).
      Repo.insert!(%RateLimit{
        scope: "opinion_creation_global",
        key_hash: :crypto.hash(:sha256, RateLimiter.normalize_identity(:global)),
        bucket_start: bucket_start(24 * 60 * 60),
        count: 50_000
      })

      assert {:error, :rate_limited} =
               Opinions.create_opinion(%{
                 content: "Global refusal should not spend the user bucket",
                 author_id: user.author_id,
                 user_id: user.id,
                 twin: false
               })

      refute Opinions.get_by(content: "Global refusal should not spend the user bucket")

      # The refusal never consumed the member's per-user bucket: the row was
      # never written, so all sixty slots remain.
      refute bucket_row(:opinion_creation, user.id, 60 * 60)
    end

    test "a per-user refusal leaves the global budget untouched" do
      user = user_fixture()

      # The member's own window is filled through the limiter's public API.
      for _ <- 1..60 do
        assert RateLimiter.allowed?(:opinion_creation, user.id, 60, 60 * 60)
      end

      assert {:error, :rate_limited} =
               Opinions.create_opinion(%{
                 content: "User refusal should not spend the global bucket",
                 author_id: user.author_id,
                 user_id: user.id,
                 twin: false
               })

      refute Opinions.get_by(content: "User refusal should not spend the global bucket")

      # The shared global bucket was never consumed by the refusal.
      refute bucket_row(:opinion_creation_global, :global, 24 * 60 * 60)
    end
  end

  test "rejects oversized quote text before requesting an embedding" do
    oversized_content = String.duplicate("a", 10_001)

    with_mock Embeddings, embed: fn _text -> flunk("embedding should not be requested") end do
      assert {:error, :opinion, changeset, %{}} =
               Opinions.create_opinion(%{
                 content: oversized_content,
                 source_url: "https://example.com/source",
                 twin: false
               })

      assert %{content: [_]} = errors_on(changeset)
      refute Opinions.get_by(content: oversized_content)
    end
  end

  test "rejects an oversized quote update before requesting an embedding" do
    opinion =
      opinion_fixture(%{
        content: "original quote",
        source_url: "https://example.com/source"
      })

    with_mock Embeddings, embed: fn _text -> flunk("embedding should not be requested") end do
      assert {:error, changeset} =
               Opinions.update_opinion(opinion, %{content: String.duplicate("🙂", 6_000)})

      assert %{content: [message]} = errors_on(changeset)
      assert message =~ "bytes"
      assert Opinions.get_opinion!(opinion.id).content == "original quote"
    end
  end

  describe "author endorsements" do
    test "creating a human-authored opinion marks it as endorsed" do
      user = user_fixture()

      assert {:ok, %{opinion: opinion}} =
               Opinions.create_opinion(%{
                 content: "I endorse this comment",
                 author_id: user.author_id,
                 user_id: user.id,
                 twin: false
               })

      assert opinion.verification_status == :endorsed

      assert [%{status: :endorsed, user_id: user_id}] =
               Verifications.list_verifications(opinion_id: opinion.id)

      assert user_id == user.id
    end

    test "creating an opinion for another author does not auto-endorse it" do
      creator = user_fixture()
      author = author_fixture()

      assert {:ok, %{opinion: opinion}} =
               Opinions.create_opinion(%{
                 content: "A quote added by someone else",
                 author_id: author.id,
                 user_id: creator.id,
                 twin: false
               })

      assert opinion.verification_status == nil
      assert Verifications.list_verifications(opinion_id: opinion.id) == []
    end

    test "modifying an opinion as its author marks it as endorsed" do
      author_user = user_fixture()
      creator = user_fixture()

      {:ok, %{opinion: opinion}} =
        Opinions.create_opinion(%{
          content: "Original wording",
          author_id: author_user.author_id,
          user_id: creator.id,
          twin: true
        })

      assert {:ok, updated} =
               Opinions.update_opinion(
                 opinion,
                 %{content: "I stand by this wording"},
                 actor_user: author_user
               )

      assert updated.verification_status == :endorsed
    end

    test "adding a human-authored opinion to a statement endorses the relation" do
      user = user_fixture()
      statement = statement_fixture()

      {:ok, %{opinion: opinion}} =
        Opinions.create_opinion(%{
          content: "This is my statement-specific comment",
          author_id: user.author_id,
          user_id: user.id,
          twin: false
        })

      assert {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement, user.id)
      opinion_statement = OpinionsStatements.get_opinion_statement(opinion.id, statement.id)

      assert opinion_statement.verification_status == :endorsed
    end
  end

  describe "date metadata" do
    test "formats dates for display according to their precision" do
      assert Opinion.display_date(%{date: ~D[2026-06-17], date_precision: :day}) ==
               "Jun 17, 2026"

      assert Opinion.display_date(%{date: ~D[2026-06-01], date_precision: :month}) ==
               "Jun 2026"

      assert Opinion.display_date(%{date: ~D[2026-01-01], date_precision: :year}) == "2026"
      assert Opinion.display_date(%{date: nil, date_precision: nil}) == nil
    end

    test "stores exact dates with day precision by default" do
      {:ok, %{opinion: opinion}} =
        Opinions.create_opinion(%{
          content: "quoted content",
          source_url: "https://example.com/quote",
          date: "2026-04-13",
          twin: false
        })

      assert opinion.date == ~D[2026-04-13]
      assert opinion.date_precision == :day
    end

    test "normalizes year-only dates to January 1 with year precision" do
      {:ok, %{opinion: opinion}} =
        Opinions.create_opinion(%{
          content: "quoted content",
          source_url: "https://example.com/quote",
          date: "2026",
          twin: false
        })

      assert opinion.date == ~D[2026-01-01]
      assert opinion.date_precision == :year
    end

    test "truncates stored date to the selected precision" do
      {:ok, %{opinion: opinion}} =
        Opinions.create_opinion(%{
          content: "quoted content",
          source_url: "https://example.com/quote",
          date: "2026-04-13",
          date_precision: "month",
          twin: false
        })

      assert opinion.date == ~D[2026-04-01]
      assert opinion.date_precision == :month
    end
  end

  describe "content_embedding" do
    test "generates an embedding when a sourced quote is created" do
      embedding = embedding([1.0, 0.5, -0.25])

      with_mock Embeddings, embed: fn "quoted content" -> {:ok, embedding} end do
        {:ok, %{opinion: opinion}} =
          Opinions.create_opinion(%{
            content: "quoted content",
            source_url: "https://example.com/quote",
            twin: false
          })

        opinion = Opinions.get_opinion!(opinion.id)

        assert Pgvector.to_list(opinion.content_embedding) == embedding
      end
    end

    test "stores opinion content embeddings" do
      embedding = embedding([1.0, 0.5, -0.25])

      {:ok, %{opinion: opinion}} =
        Opinions.create_opinion(%{
          content: "quoted content",
          content_embedding: embedding,
          source_url: "https://example.com/quote",
          twin: false
        })

      opinion = Opinions.get_opinion!(opinion.id)

      assert Pgvector.to_list(opinion.content_embedding) == embedding
    end

    test "updates the embedding when sourced quote content changes" do
      old_embedding = embedding([1.0, 0.0, 0.0])
      new_embedding = embedding([0.0, 1.0, 0.0])

      opinion =
        opinion_fixture(%{
          content: "old quoted content",
          content_embedding: old_embedding,
          source_url: "https://example.com/quote"
        })

      with_mock Embeddings, embed: fn "updated quoted content" -> {:ok, new_embedding} end do
        {:ok, opinion} =
          Opinions.update_opinion(opinion, %{
            content: "updated quoted content"
          })

        assert Pgvector.to_list(opinion.content_embedding) == new_embedding
      end
    end

    test "clears a stale embedding when quote content changes and embedding generation fails" do
      old_embedding = embedding([1.0, 0.0, 0.0])

      opinion =
        opinion_fixture(%{
          content: "old quoted content",
          content_embedding: old_embedding,
          source_url: "https://example.com/quote"
        })

      with_mock Embeddings, embed: fn "updated quoted content" -> {:error, :boom} end do
        {:ok, opinion} =
          Opinions.update_opinion(opinion, %{
            content: "updated quoted content"
          })

        assert opinion.content_embedding == nil
      end
    end

    test "clears the embedding when a quote source URL is removed" do
      opinion =
        opinion_fixture(%{
          content_embedding: embedding([1.0, 0.0, 0.0]),
          source_url: "https://example.com/quote"
        })

      {:ok, opinion} = Opinions.update_opinion(opinion, %{source_url: nil})

      assert opinion.source_url == nil
      assert opinion.content_embedding == nil
    end

    test "generates an embedding for a source_text-only quote (no URL)" do
      embedding = embedding([0.5, 0.25, -0.5])

      with_mock Embeddings, embed: fn "book quoted content" -> {:ok, embedding} end do
        {:ok, %{opinion: opinion}} =
          Opinions.create_opinion(%{
            content: "book quoted content",
            source_url: nil,
            source_text: "Sapiens, Y. N. Harari, Harper, 2015, p. 241: ...",
            twin: false
          })

        opinion = Opinions.get_opinion!(opinion.id)

        assert Pgvector.to_list(opinion.content_embedding) == embedding
      end
    end
  end

  describe "user-facing updates" do
    test "ignores crafted internal fields while saving editable fields" do
      owner = user_fixture()
      other_user = user_fixture()
      quoted_author = author_fixture()

      opinion =
        opinion_fixture(%{
          content: "original content",
          user_id: owner.id,
          author_id: quoted_author.id,
          twin: false,
          verification_status: nil,
          ancestry: nil,
          descendants_count: 0,
          likes_count: 0
        })

      assert {:ok, updated} =
               Opinions.update_opinion_from_user(
                 opinion,
                 %{
                   "content" => "edited content",
                   "verification_status" => "verified",
                   "user_id" => other_user.id,
                   "twin" => true,
                   "ancestry" => "1/2",
                   "descendants_count" => 999,
                   "likes_count" => 999,
                   "content_embedding" => embedding([1.0])
                 },
                 actor_user: owner
               )

      assert updated.content == "edited content"
      assert updated.user_id == owner.id
      assert updated.twin == false
      assert updated.verification_status == nil
      assert updated.ancestry == nil
      assert updated.descendants_count == 0
      assert updated.likes_count == 0
      assert updated.content_embedding == nil
    end
  end

  describe "update_opinion_from_user/3 author re-attribution and votes (A1, R-1 closure)" do
    setup do
      statement = statement_fixture()
      member_a = user_fixture()
      member_b = user_fixture()
      public_figure = author_fixture()

      opinion =
        opinion_fixture(%{author_id: member_a.author_id, user_id: member_a.id, twin: false})

      {:ok, vote} =
        Votes.create_vote(%{
          author_id: member_a.author_id,
          statement_id: statement.id,
          opinion_id: opinion.id,
          answer: :for,
          direct: true
        })

      %{
        statement: statement,
        member_a: member_a,
        member_b: member_b,
        public_figure: public_figure,
        opinion: opinion,
        vote: vote
      }
    end

    test "re-attributing to another member's author: opinion moves, votes stay", ctx do
      assert {:ok, updated} =
               Opinions.update_opinion_from_user(
                 ctx.opinion,
                 %{"author_id" => ctx.member_b.author_id, "content" => "edited content"},
                 actor_user: ctx.member_a
               )

      assert updated.author_id == ctx.member_b.author_id
      assert Votes.get_vote!(ctx.vote.id).author_id == ctx.member_a.author_id
    end

    test "re-attributing to an unclaimed public figure: votes follow", ctx do
      assert {:ok, updated} =
               Opinions.update_opinion_from_user(
                 ctx.opinion,
                 %{"author_id" => ctx.public_figure.id},
                 actor_user: ctx.member_a
               )

      assert updated.author_id == ctx.public_figure.id
      assert Votes.get_vote!(ctx.vote.id).author_id == ctx.public_figure.id
    end

    test "an update without an acting user never moves votes", ctx do
      assert {:ok, updated} =
               Opinions.update_opinion(ctx.opinion, %{author_id: ctx.public_figure.id})

      assert updated.author_id == ctx.public_figure.id
      assert Votes.get_vote!(ctx.vote.id).author_id == ctx.member_a.author_id
    end
  end

  describe "quote?/1 and has_source_url?/1" do
    test "an opinion with only a source_url is a quote with a linkable URL" do
      opinion = %Opinion{source_url: "https://example.com/quote", source_text: nil}

      assert Opinion.quote?(opinion)
      assert Opinion.has_source_url?(opinion)
    end

    test "an opinion with only a source_text is a quote without a linkable URL" do
      opinion = %Opinion{source_url: nil, source_text: "Sapiens, p. 241: ..."}

      assert Opinion.quote?(opinion)
      refute Opinion.has_source_url?(opinion)
    end

    test "an opinion with neither source is not a quote" do
      opinion = %Opinion{source_url: nil, source_text: nil}

      refute Opinion.quote?(opinion)
      refute Opinion.has_source_url?(opinion)
    end

    test "blank source strings are not quote evidence" do
      opinion = %Opinion{source_url: " ", source_text: "\n\t"}

      refute Opinion.quote?(opinion)
      refute Opinion.has_source_url?(opinion)
    end
  end

  describe "source_text quotes" do
    test "blank source fields are normalized and do not enqueue quote verification" do
      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, %{opinion: opinion}} =
                 Opinions.create_opinion(%{
                   content: "an unsourced opinion",
                   source_url: " ",
                   source_text: "\n\t",
                   twin: false
                 })

        opinion = Opinions.get_opinion!(opinion.id)

        assert opinion.source_url == nil
        assert opinion.source_text == nil
        refute Opinion.quote?(opinion)

        # quote verification worker no longer exists (AI pipeline removed)
      end)
    end

    test "only_quotes filter includes source_text-only quotes" do
      user = user_fixture()
      statement = statement_fixture()

      {:ok, %{opinion: book_quote}} =
        Opinions.create_opinion(%{
          content: "passage only quote",
          source_url: nil,
          source_text: "Some book, p. 12: ...",
          twin: false,
          user_id: user.id
        })

      assert {:ok, _} = Opinions.add_opinion_to_statement(book_quote, statement, user.id)

      assert %{} =
               opinion =
               Opinions.get_opinion(
                 has_statements: true,
                 only_quotes: true,
                 order_by: [desc: :id]
               )

      assert opinion.id == book_quote.id
    end
  end

  describe "list_opinions/1" do
    test "needs_quote_review includes unverified quotes and verified quotes with pending downstream checks" do
      unverified_quote = quote_review_fixture(nil)
      relation_pending = quote_review_fixture(:verified)

      vote_pending =
        quote_review_fixture(:ai_verified, relation_status: :verified, vote_status: nil)

      complete =
        quote_review_fixture(:verified, relation_status: :verified, vote_status: :verified)

      disputed = quote_review_fixture(:disputed)
      unverifiable = quote_review_fixture(:ai_unverifiable)

      # A pending vote does not surface the quote when its statement's relevance
      # is not positive yet (the vote step is gated behind the relevance step).
      vote_pending_unverifiable_relation =
        quote_review_fixture(:ai_verified, relation_status: :ai_unverifiable, vote_status: nil)

      ids =
        Opinions.list_opinions(
          has_statements: true,
          only_quotes: true,
          needs_quote_review: true,
          order_by: [asc: :id]
        )
        |> Enum.map(& &1.id)

      assert unverified_quote.id in ids
      assert relation_pending.id in ids
      assert vote_pending.id in ids
      refute complete.id in ids
      refute disputed.id in ids
      refute unverifiable.id in ids
      refute vote_pending_unverifiable_relation.id in ids
    end
  end

  describe "get_opinion/1" do
    test "honors descending id order when filtering opinions with statements" do
      user = user_fixture()
      statement = statement_fixture()

      {:ok, %{opinion: older_quote}} =
        Opinions.create_opinion(%{
          content: "older quote",
          source_url: "https://example.com/older",
          twin: false,
          user_id: user.id
        })

      {:ok, %{opinion: newer_quote}} =
        Opinions.create_opinion(%{
          content: "newer quote",
          source_url: "https://example.com/newer",
          twin: false,
          user_id: user.id
        })

      {:ok, %{opinion: _unlinked_quote}} =
        Opinions.create_opinion(%{
          content: "unlinked quote",
          source_url: "https://example.com/unlinked",
          twin: false,
          user_id: user.id
        })

      assert {:ok, _} = Opinions.add_opinion_to_statement(older_quote, statement, user.id)
      assert {:ok, _} = Opinions.add_opinion_to_statement(newer_quote, statement, user.id)

      assert %{} =
               opinion =
               Opinions.get_opinion(
                 has_statements: true,
                 only_quotes: true,
                 is_verified: false,
                 order_by: [desc: :id]
               )

      assert opinion.id == newer_quote.id
    end
  end

  describe "add_opinion_to_statement/3" do
    test "returns already_associated when the link exists" do
      opinion = opinion_fixture()
      statement = statement_fixture()

      {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement, opinion.user_id)

      assert {:error, :already_associated} =
               Opinions.add_opinion_to_statement(opinion, statement, user_fixture().id)

      %{statements: statements} = Opinions.get_opinion!(opinion.id, preload: [:statements])
      assert length(statements) == 1
    end

    test "keeps one vote and updates it to a newly linked sourced quote" do
      older_quote = opinion_fixture(%{twin: false})
      newer_quote = opinion_fixture(%{author_id: older_quote.author_id, twin: false})
      statement = statement_fixture()

      assert {:ok, _} = Opinions.add_opinion_to_statement(older_quote, statement)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: older_quote.author_id,
          opinion_id: older_quote.id,
          answer: :for
        })

      assert {:ok, _} = Opinions.add_opinion_to_statement(newer_quote, statement)

      vote = Votes.get_vote(vote.id)
      assert vote.opinion_id == newer_quote.id
      assert Votes.count_by(statement_id: statement.id) == 1

      older_quote = Opinions.get_opinion!(older_quote.id, preload: [:statements])
      newer_quote = Opinions.get_opinion!(newer_quote.id, preload: [:statements])

      assert Enum.map(older_quote.statements, & &1.id) == [statement.id]
      assert Enum.map(newer_quote.statements, & &1.id) == [statement.id]
    end
  end

  describe "delete_opinion/1" do
    test "deletes current quote votes when no replacement quote exists" do
      quote = opinion_fixture(%{twin: false})
      statement_1 = statement_fixture()
      statement_2 = statement_fixture()
      other_statement = statement_fixture()
      other_author_vote = vote_fixture(%{statement_id: statement_1.id})

      assert {:ok, _} = Opinions.add_opinion_to_statement(quote, statement_1)
      assert {:ok, _} = Opinions.add_opinion_to_statement(quote, statement_2)

      inferred_vote_1 =
        vote_fixture(%{
          statement_id: statement_1.id,
          author_id: quote.author_id,
          answer: :for,
          opinion_id: quote.id
        })

      inferred_vote_2 =
        vote_fixture(%{
          statement_id: statement_2.id,
          author_id: quote.author_id,
          answer: :against,
          opinion_id: quote.id
        })

      unrelated_vote =
        vote_fixture(%{
          statement_id: other_statement.id,
          author_id: quote.author_id,
          answer: :abstain
        })

      assert {:ok, _deleted_quote} = Opinions.delete_opinion(quote)

      assert Votes.get_vote(inferred_vote_1.id) == nil
      assert Votes.get_vote(inferred_vote_2.id) == nil
      assert Votes.get_vote(unrelated_vote.id) != nil
      assert Votes.get_vote(other_author_vote.id) != nil
    end

    test "keeps vote unchanged when deleting an older linked quote" do
      older_quote = opinion_fixture(%{twin: false})
      current_quote = opinion_fixture(%{author_id: older_quote.author_id, twin: false})
      statement = statement_fixture()

      assert {:ok, _} = Opinions.add_opinion_to_statement(older_quote, statement)
      assert {:ok, _} = Opinions.add_opinion_to_statement(current_quote, statement)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: older_quote.author_id,
          opinion_id: current_quote.id,
          answer: :for
        })

      assert {:ok, _deleted_quote} = Opinions.delete_opinion(older_quote)

      assert Votes.get_vote(vote.id).opinion_id == current_quote.id
    end

    test "reassigns vote by most recent quote date when deleting the current quote" do
      high_date_quote =
        opinion_fixture(%{twin: false, date: ~D[2025-01-01], date_precision: :year})

      higher_id_quote =
        opinion_fixture(%{
          author_id: high_date_quote.author_id,
          twin: false,
          date: ~D[2020-01-01],
          date_precision: :year
        })

      current_quote =
        opinion_fixture(%{
          author_id: high_date_quote.author_id,
          twin: false,
          date: ~D[2030-01-01],
          date_precision: :year
        })

      statement = statement_fixture()

      assert {:ok, _} = Opinions.add_opinion_to_statement(high_date_quote, statement)
      assert {:ok, _} = Opinions.add_opinion_to_statement(higher_id_quote, statement)
      assert {:ok, _} = Opinions.add_opinion_to_statement(current_quote, statement)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: high_date_quote.author_id,
          opinion_id: current_quote.id,
          answer: :for
        })

      assert {:ok, _deleted_quote} = Opinions.delete_opinion(current_quote)

      assert Votes.get_vote(vote.id).opinion_id == high_date_quote.id
    end

    test "keeps author votes for non-quote opinions on delete" do
      opinion = opinion_fixture(%{source_url: nil, twin: false})
      statement = statement_fixture()

      assert {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: opinion.author_id,
          answer: :for
        })

      assert {:ok, _deleted_opinion} = Opinions.delete_opinion(opinion)

      assert Votes.get_vote(vote.id) != nil
    end
  end

  describe "remove_opinion_from_statement/3 (A4: own-opinion gate)" do
    test "deletes the vote when removing its current quote and no replacement exists" do
      quote_opinion = opinion_fixture(%{twin: false})
      statement = statement_fixture()

      {:ok, _} = Opinions.add_opinion_to_statement(quote_opinion, statement)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: quote_opinion.author_id,
          answer: :for,
          opinion_id: quote_opinion.id
        })

      owner = Accounts.get_user!(quote_opinion.user_id)

      assert {:ok, _} = Opinions.remove_opinion_from_statement(owner, quote_opinion, statement)

      assert Votes.get_vote(vote.id) == nil

      %{statements: statements} = Opinions.get_opinion!(quote_opinion.id, preload: [:statements])
      assert statements == []
    end

    test "keeps the vote when removing an older linked quote" do
      older_quote = opinion_fixture(%{twin: false})
      current_quote = opinion_fixture(%{author_id: older_quote.author_id, twin: false})
      statement = statement_fixture()

      {:ok, _} = Opinions.add_opinion_to_statement(older_quote, statement)
      {:ok, _} = Opinions.add_opinion_to_statement(current_quote, statement)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: older_quote.author_id,
          answer: :for,
          opinion_id: current_quote.id
        })

      owner = Accounts.get_user!(older_quote.user_id)

      assert {:ok, _} = Opinions.remove_opinion_from_statement(owner, older_quote, statement)

      assert Votes.get_vote(vote.id).opinion_id == current_quote.id
    end

    test "reassigns the vote by highest id when removing the current quote and dates tie" do
      lower_id_quote =
        opinion_fixture(%{twin: false, date: ~D[2025-01-01], date_precision: :year})

      higher_id_quote =
        opinion_fixture(%{
          author_id: lower_id_quote.author_id,
          twin: false,
          date: ~D[2025-01-01],
          date_precision: :year
        })

      current_quote =
        opinion_fixture(%{
          author_id: lower_id_quote.author_id,
          twin: false,
          date: ~D[2030-01-01],
          date_precision: :year
        })

      statement = statement_fixture()

      {:ok, _} = Opinions.add_opinion_to_statement(lower_id_quote, statement)
      {:ok, _} = Opinions.add_opinion_to_statement(higher_id_quote, statement)
      {:ok, _} = Opinions.add_opinion_to_statement(current_quote, statement)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: lower_id_quote.author_id,
          answer: :for,
          opinion_id: current_quote.id
        })

      owner = Accounts.get_user!(current_quote.user_id)

      assert {:ok, _} = Opinions.remove_opinion_from_statement(owner, current_quote, statement)

      assert Votes.get_vote(vote.id).opinion_id == higher_id_quote.id
    end

    test "keeps the vote when opinion has no source_url" do
      opinion = opinion_fixture(%{source_url: nil, twin: false})
      statement = statement_fixture()

      {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: opinion.author_id,
          answer: :for
        })

      owner = Accounts.get_user!(opinion.user_id)

      assert {:ok, _} = Opinions.remove_opinion_from_statement(owner, opinion, statement)

      assert Votes.get_vote(vote.id) != nil
    end

    test "returns not_associated when no link exists" do
      opinion = opinion_fixture()
      statement = statement_fixture()
      owner = Accounts.get_user!(opinion.user_id)

      assert {:error, :not_associated} =
               Opinions.remove_opinion_from_statement(owner, opinion, statement)
    end

    test "refuses a member removing another author's sourced opinion (A4) and leaves the vote untouched" do
      member_a = user_fixture()
      member_b = user_fixture()
      statement = statement_fixture()

      # A sourced position by member A, linked to the statement, with A's
      # canonical quote vote on it.
      opinion =
        opinion_fixture(%{
          author_id: member_a.author_id,
          user_id: member_a.id,
          twin: false,
          source_url: "https://example.com/a-source"
        })

      {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: member_a.author_id,
          answer: :for,
          opinion_id: opinion.id
        })

      assert {:error, :forbidden} =
               Opinions.remove_opinion_from_statement(member_b, opinion, statement)

      assert Votes.get_vote(vote.id) != nil
      assert Votes.get_vote(vote.id).opinion_id == opinion.id

      %{statements: statements} = Opinions.get_opinion!(opinion.id, preload: [:statements])
      assert Enum.any?(statements, &(&1.id == statement.id))
    end

    test "the owner's own removal keeps working (vote repointed to a replacement quote)" do
      member_a = user_fixture()
      statement = statement_fixture()

      current_quote =
        opinion_fixture(%{
          author_id: member_a.author_id,
          user_id: member_a.id,
          twin: false,
          source_url: "https://example.com/current"
        })

      replacement =
        opinion_fixture(%{
          author_id: member_a.author_id,
          user_id: member_a.id,
          twin: false,
          source_url: "https://example.com/replacement"
        })

      {:ok, _} = Opinions.add_opinion_to_statement(current_quote, statement)
      {:ok, _} = Opinions.add_opinion_to_statement(replacement, statement)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: member_a.author_id,
          answer: :for,
          opinion_id: current_quote.id
        })

      assert {:ok, _} = Opinions.remove_opinion_from_statement(member_a, current_quote, statement)

      assert Votes.get_vote(vote.id).opinion_id == replacement.id
    end

    test "a non-user actor shape is refused" do
      opinion = opinion_fixture()
      statement = statement_fixture()

      assert {:error, :forbidden} =
               Opinions.remove_opinion_from_statement(nil, opinion, statement)
    end
  end

  defp embedding(values) do
    values ++ List.duplicate(0.0, @embedding_dimensions - length(values))
  end

  defp quote_review_fixture(quote_status, opts \\ []) do
    user = user_fixture()
    statement = statement_fixture()

    opinion =
      opinion_fixture(%{
        user_id: user.id,
        author_id: user.author_id,
        twin: true,
        verification_status: quote_status
      })

    {:ok, _} =
      Opinions.add_opinion_to_statement(opinion, statement, user.id,
        trigger_relevance_verification: false
      )

    if Keyword.has_key?(opts, :relation_status) do
      opinion.id
      |> OpinionsStatements.get_opinion_statement(statement.id)
      |> change(verification_status: opts[:relation_status])
      |> Repo.update!()
    end

    case Keyword.get(opts, :vote_status, :none) do
      :none ->
        :ok

      status ->
        {:ok, _vote} =
          Votes.create_vote(%{
            author_id: user.author_id,
            statement_id: statement.id,
            opinion_id: opinion.id,
            answer: :for,
            verification_status: status
          })
    end

    Opinions.get_opinion!(opinion.id)
  end
end
