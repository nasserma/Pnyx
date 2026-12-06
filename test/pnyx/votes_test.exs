defmodule Pnyx.VotesTest do
  use Pnyx.DataCase
  use Oban.Testing, repo: Pnyx.Repo

  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.CountriesFixtures
  import Pnyx.DelegationsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.VotesFixtures

  import Pnyx.OpinionsFixtures

  alias Pnyx.Repo
  alias Pnyx.Accounts
  alias Pnyx.Votes
  alias Pnyx.Votes.Vote
  alias Pnyx.Votes.VoteFrequencies
  alias Pnyx.Workers.RefreshAuthorStatementDelegatedVotesWorker

  describe "votes" do
    @invalid_attrs %{author_id: nil}

    test "list_votes/0 returns all votes" do
      vote = vote_fixture()
      assert Votes.list_votes() == [vote]
    end

    test "get_vote!/1 returns the vote with given id" do
      vote = vote_fixture()
      assert Votes.get_vote!(vote.id) == vote
    end

    test "list_recent_votes_by_author_ids/2 returns each author's votes by opinion date" do
      author = author_fixture()
      other_author = author_fixture()

      older_statement = statement_fixture()
      newer_statement = statement_fixture()
      undated_statement = statement_fixture()

      older_opinion =
        opinion_fixture(%{author_id: author.id, date: ~D[2024-01-01], date_precision: :day})

      {:ok, _} = Pnyx.Opinions.add_opinion_to_statement(older_opinion, older_statement.id)

      older_vote =
        vote_fixture(%{
          statement_id: older_statement.id,
          author_id: author.id,
          opinion_id: older_opinion.id,
          answer: :for
        })

      newer_opinion =
        opinion_fixture(%{author_id: author.id, date: ~D[2026-01-01], date_precision: :day})

      {:ok, _} = Pnyx.Opinions.add_opinion_to_statement(newer_opinion, newer_statement.id)

      newer_vote =
        vote_fixture(%{
          statement_id: newer_statement.id,
          author_id: author.id,
          opinion_id: newer_opinion.id,
          answer: :against
        })

      undated_vote =
        vote_fixture(%{
          statement_id: undated_statement.id,
          author_id: author.id,
          answer: :abstain
        })

      other_vote = vote_fixture(%{author_id: other_author.id, answer: :for})

      votes_by_author = Votes.list_recent_votes_by_author_ids([author.id, other_author.id])

      assert Enum.map(votes_by_author[author.id], & &1.id) == [
               newer_vote.id,
               older_vote.id,
               undated_vote.id
             ]

      assert Enum.map(votes_by_author[other_author.id], & &1.id) == [other_vote.id]

      assert %Vote{statement: %{slug: _}, opinion: %{date: _}} =
               hd(votes_by_author[author.id])
    end

    test "list_recent_votes_by_author_ids/2 limits votes per author" do
      author = author_fixture()

      votes =
        Enum.map(1..3, fn _i ->
          statement = statement_fixture()
          opinion = opinion_fixture(%{author_id: author.id})

          {:ok, _} =
            Pnyx.Opinions.add_opinion_to_statement(opinion, statement.id)

          vote_fixture(%{
            statement_id: statement.id,
            author_id: author.id,
            opinion_id: opinion.id,
            answer: :for
          })
        end)

      votes_by_author = Votes.list_recent_votes_by_author_ids([author.id], limit: 2)

      vote_ids = Enum.map(votes, & &1.id)
      assert length(votes_by_author[author.id]) == 2
      assert Enum.all?(votes_by_author[author.id], &(&1.id in vote_ids))
    end

    test "list_recent_votes_by_author_ids/2 excludes twin votes and returns empty map without authors" do
      author = author_fixture()
      statement = statement_fixture()

      twin_vote = vote_fixture(%{statement_id: statement.id, author_id: author.id, twin: true})

      votes_by_author = Votes.list_recent_votes_by_author_ids([author.id])
      refute twin_vote.id in Enum.map(votes_by_author[author.id] || [], & &1.id)

      assert Votes.list_recent_votes_by_author_ids([]) == %{}
    end

    test "create_vote/1 with valid data creates a vote" do
      valid_attrs = %{
        opinion_id: opinion_fixture().id,
        author_id: author_fixture().id,
        statement_id: statement_fixture().id,
        answer: :for
      }

      assert {:ok, %Vote{}} = Votes.create_vote(valid_attrs)
    end

    test "actor-aware vote writes enforce ownership and ignore forged actor metadata" do
      owner = user_fixture()
      attacker = user_fixture()
      statement = statement_fixture()

      attrs = %{
        author_id: owner.author_id,
        statement_id: statement.id,
        answer: :for,
        user_id: attacker.id
      }

      assert {:error, :forbidden} = Votes.create_vote(attacker, attrs)
      refute Votes.get_by(%{author_id: owner.author_id, statement_id: statement.id})

      assert {:ok, %Vote{} = vote} = Votes.create_vote(owner, attrs)
      assert Votes.get_vote!(vote.id).verification_status == :endorsed

      assert {:error, :forbidden} =
               Votes.update_vote(attacker, vote, %{answer: :against, user_id: owner.id})

      unchanged_vote = Votes.get_vote!(vote.id)
      assert unchanged_vote.answer == :for

      assert {:ok, %Vote{} = updated_vote} =
               Votes.update_vote(owner, vote, %{
                 answer: :against,
                 author_id: attacker.author_id,
                 user_id: attacker.id
               })

      assert updated_vote.answer == :against
      assert updated_vote.author_id == owner.author_id
      assert Votes.get_vote!(updated_vote.id).verification_status == :endorsed
    end

    test "list_top_sourced_statement_authors/2 returns wikipedia authors ordered by followers count" do
      unique = System.unique_integer([:positive])
      statement = statement_fixture()
      other_statement = statement_fixture()

      low =
        author_fixture(%{
          name: "Low Reach",
          wikipedia_url: "https://en.wikipedia.org/wiki/Low_Reach_#{unique}",
          followers_count: 10
        })

      top =
        author_fixture(%{
          name: "Top Reach",
          wikipedia_url: "https://en.wikipedia.org/wiki/Top_Reach_#{unique}",
          followers_count: 1_000
        })

      middle =
        author_fixture(%{
          name: "Middle Reach",
          wikipedia_url: "https://en.wikipedia.org/wiki/Middle_Reach_#{unique}",
          followers_count: 500
        })

      no_wiki =
        author_fixture(%{
          name: "No Wiki",
          wikipedia_url: nil,
          followers_count: 2_000
        })

      unsourced =
        author_fixture(%{
          name: "Unsourced",
          wikipedia_url: "https://en.wikipedia.org/wiki/Unsourced_#{unique}",
          followers_count: 3_000
        })

      twin =
        author_fixture(%{
          name: "Twin Quote",
          wikipedia_url: "https://en.wikipedia.org/wiki/Twin_Quote_#{unique}",
          followers_count: 5_000
        })

      other_statement_author =
        author_fixture(%{
          name: "Other Statement",
          wikipedia_url: "https://en.wikipedia.org/wiki/Other_Statement_#{unique}",
          followers_count: 4_000
        })

      create_vote_with_opinion(statement, low)
      create_vote_with_opinion(statement, top)
      create_vote_with_opinion(statement, middle)
      create_vote_with_opinion(statement, no_wiki)
      create_vote_with_opinion(statement, unsourced, source_url: nil)
      create_vote_with_opinion(statement, twin, twin: true)
      create_vote_with_opinion(other_statement, other_statement_author)

      assert statement.id
             |> Votes.list_top_sourced_statement_authors(3)
             |> Enum.map(& &1.name) == ["Top Reach", "Middle Reach", "Low Reach"]
    end

    test "create_vote/1 by the author marks the vote answer as endorsed" do
      user = user_fixture()
      statement = statement_fixture()

      assert {:ok, %Vote{} = vote} =
               Votes.create_vote(%{
                 author_id: user.author_id,
                 user_id: user.id,
                 statement_id: statement.id,
                 answer: :for,
                 direct: true
               })

      assert Votes.get_vote!(vote.id).verification_status == :endorsed
    end

    test "update_vote/2 by the author marks an unsourced comment vote as endorsed" do
      user = user_fixture()
      statement = statement_fixture()

      opinion =
        opinion_fixture(%{
          author_id: user.author_id,
          user_id: user.id,
          source_url: nil,
          twin: false
        })

      vote =
        vote_fixture(%{
          author_id: user.author_id,
          statement_id: statement.id,
          answer: :abstain,
          direct: true
        })

      assert {:ok, %Vote{} = vote} =
               Votes.update_vote(vote, %{
                 opinion_id: opinion.id,
                 user_id: user.id,
                 answer: :for,
                 twin: false
               })

      assert Votes.get_vote!(vote.id).verification_status == :endorsed
    end

    test "create_vote/1 enqueues delegated vote refresh jobs for direct votes" do
      delegate = author_fixture()
      deleguee = author_fixture()
      statement = statement_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, %Vote{}} =
                 Votes.create_vote(%{
                   author_id: delegate.id,
                   statement_id: statement.id,
                   answer: :for,
                   direct: true
                 })

        assert_enqueued(
          worker: RefreshAuthorStatementDelegatedVotesWorker,
          args: %{"author_id" => deleguee.id, "statement_id" => statement.id}
        )
      end)
    end

    test "create_vote/1 does not enqueue delegated vote refresh jobs for delegated votes" do
      delegate = author_fixture()
      deleguee = author_fixture()
      statement = statement_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, %Vote{}} =
                 Votes.create_vote(%{
                   author_id: delegate.id,
                   statement_id: statement.id,
                   answer: :for,
                   direct: false
                 })

        refute_enqueued(worker: RefreshAuthorStatementDelegatedVotesWorker)
      end)
    end

    test "create_vote/1 with invalid data returns error changeset" do
      assert {:error, %Ecto.Changeset{}} = Votes.create_vote(@invalid_attrs)
    end

    test "update_vote/2 with valid data updates the vote" do
      vote = vote_fixture()
      opinion = opinion_fixture()
      update_attrs = %{opinion_id: opinion.id}

      assert {:ok, %Vote{} = vote} = Votes.update_vote(vote, update_attrs)
      assert vote.opinion_id == opinion.id
    end

    test "update_vote/2 enqueues delegated vote refresh jobs when a direct vote is introduced" do
      delegate = author_fixture()
      deleguee = author_fixture()
      statement = statement_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      vote =
        %Vote{}
        |> Vote.changeset(%{
          author_id: delegate.id,
          statement_id: statement.id,
          answer: :for,
          direct: false
        })
        |> Repo.insert!()

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, %Vote{} = updated_vote} =
                 Votes.update_vote(vote, %{direct: true, answer: :against})

        assert updated_vote.direct

        assert_enqueued(
          worker: RefreshAuthorStatementDelegatedVotesWorker,
          args: %{"author_id" => deleguee.id, "statement_id" => statement.id}
        )
      end)
    end

    test "update_vote/2 with invalid data returns error changeset" do
      vote = vote_fixture()
      assert {:error, %Ecto.Changeset{}} = Votes.update_vote(vote, @invalid_attrs)
      assert vote == Votes.get_vote!(vote.id)
    end

    test "delete_vote/1 deletes the vote" do
      vote = vote_fixture()
      assert {:ok, %Vote{}} = Votes.delete_vote(vote)
      assert_raise Ecto.NoResultsError, fn -> Votes.get_vote!(vote.id) end
    end

    test "delete_vote/1 restores the author's delegated fallback vote after deleting a direct vote" do
      delegate = author_fixture()
      deleguee = author_fixture()
      statement = statement_fixture()

      delegation_fixture(%{deleguee_id: deleguee.id, delegate_id: delegate.id})

      direct_vote =
        vote_fixture(%{
          author_id: deleguee.id,
          statement_id: statement.id,
          answer: :for,
          direct: true
        })

      assert {:ok, %Vote{}} =
               Votes.create_vote(%{
                 author_id: delegate.id,
                 statement_id: statement.id,
                 answer: :against,
                 direct: true
               })

      assert {:ok, %Vote{}} = Votes.delete_vote(direct_vote)

      fallback_vote = Votes.get_by(%{statement_id: statement.id, author_id: deleguee.id})
      assert fallback_vote
      assert fallback_vote.answer == :against
      assert fallback_vote.direct == false
    end

    test "change_vote/1 returns a vote changeset" do
      vote = vote_fixture()
      assert %Ecto.Changeset{} = Votes.change_vote(vote)
    end

    test "count/0 returns the number of votes" do
      vote_fixture()
      vote_fixture()
      assert Votes.count() == 2
    end

    test "count_by_author_id/1 returns the number of votes by author id" do
      author = author_fixture()
      vote_fixture(author_id: author.id)
      vote_fixture()
      vote_fixture(author_id: author.id)
      assert Votes.count_by_author_id(author.id) == 2
    end

    test "VoteFrequencies.get_by_country/1 groups statement votes by country" do
      statement = statement_fixture()
      spain = country_fixture(%{name: "Spain"})
      france = country_fixture(%{name: "France"})

      spain_for_1 = author_fixture(%{country_id: spain.id})
      spain_for_2 = author_fixture(%{country_id: spain.id})
      spain_abstain = author_fixture(%{country_id: spain.id})
      france_against = author_fixture(%{country_id: france.id})
      unknown_for = author_fixture(%{country_id: nil})

      vote_fixture(%{statement_id: statement.id, author_id: spain_for_1.id, answer: :for})
      vote_fixture(%{statement_id: statement.id, author_id: spain_for_2.id, answer: :for})
      vote_fixture(%{statement_id: statement.id, author_id: spain_abstain.id, answer: :abstain})
      vote_fixture(%{statement_id: statement.id, author_id: france_against.id, answer: :against})
      vote_fixture(%{statement_id: statement.id, author_id: unknown_for.id, answer: :for})

      assert [
               %{
                 country_id: spain_id,
                 country_name: "Spain",
                 total_votes: 3,
                 vote_frequencies: %{
                   for: {2, 67},
                   abstain: {1, 33},
                   against: {0, 0}
                 }
               },
               %{
                 country_id: france_id,
                 country_name: "France",
                 total_votes: 1,
                 vote_frequencies: %{
                   for: {0, 0},
                   abstain: {0, 0},
                   against: {1, 100}
                 }
               },
               %{
                 country_id: nil,
                 country_name: "Unknown country",
                 total_votes: 1,
                 vote_frequencies: %{
                   for: {1, 100},
                   abstain: {0, 0},
                   against: {0, 0}
                 }
               }
             ] = VoteFrequencies.get_by_country(statement.id)

      assert spain_id == spain.id
      assert france_id == france.id
    end

    test "VoteFrequencies.get_by_country/2 filters vote type and source" do
      statement = statement_fixture()
      phone_country = country_fixture(%{name: "Phone Verified Spain", phone_prefix: "+34"})
      declared_country = country_fixture(%{name: "Declared Country", phone_prefix: "+999"})
      quote_country = country_fixture(%{name: "Quote Country", phone_prefix: "+33"})

      unique = System.unique_integer([:positive])

      phone_user =
        user_fixture(%{}, %{
          name: "Phone User #{unique}",
          twitter_username: "phone_user_#{unique}",
          bio: "Bio",
          wikipedia_url: "https://en.wikipedia.org/wiki/Phone_User_#{unique}",
          twin_origin: false,
          country_id: declared_country.id
        })

      {:ok, phone_user} = Accounts.update_user_phone_number(phone_user, "+34123456789")
      {:ok, phone_user} = Accounts.confirm_user_phone(phone_user)

      vote_fixture(%{
        statement_id: statement.id,
        author_id: phone_user.author_id,
        answer: :for
      })

      direct_quote_author = author_fixture(%{country_id: quote_country.id})
      direct_quote = opinion_fixture(%{author_id: direct_quote_author.id})

      vote_fixture(%{
        statement_id: statement.id,
        author_id: direct_quote_author.id,
        opinion_id: direct_quote.id,
        answer: :against,
        direct: true
      })

      delegated_quote_author = author_fixture(%{country_id: quote_country.id})
      delegated_quote = opinion_fixture(%{author_id: delegated_quote_author.id})

      vote_fixture(%{
        statement_id: statement.id,
        author_id: delegated_quote_author.id,
        opinion_id: delegated_quote.id,
        answer: :against,
        direct: false
      })

      assert [
               %{
                 country_id: phone_country_id,
                 country_name: "Phone Verified Spain",
                 total_votes: 1,
                 vote_frequencies: %{for: {1, 100}, abstain: {0, 0}, against: {0, 0}}
               }
             ] =
               VoteFrequencies.get_by_country(statement.id, %{
                 direct: true,
                 delegated: false,
                 quotes: false,
                 email_verified: false,
                 phone_verified: true
               })

      assert phone_country_id == phone_country.id

      assert [
               %{
                 country_id: quote_country_id,
                 country_name: "Quote Country",
                 total_votes: 1,
                 vote_frequencies: %{for: {0, 0}, abstain: {0, 0}, against: {1, 100}}
               }
             ] =
               VoteFrequencies.get_by_country(statement.id, %{
                 direct: false,
                 delegated: true,
                 quotes: true,
                 email_verified: false,
                 phone_verified: false
               })

      assert quote_country_id == quote_country.id
    end

    test "VoteFrequencies.get_by_country/2 adds an aggregated European Union row" do
      statement = statement_fixture()
      france = country_fixture(%{name: "France", iso_alpha2: "FR"})
      germany = country_fixture(%{name: "Germany", iso_alpha2: "DE"})
      usa = country_fixture(%{name: "United States", iso_alpha2: "US"})

      france_for = author_fixture(%{country_id: france.id})
      germany_against = author_fixture(%{country_id: germany.id})
      usa_for = author_fixture(%{country_id: usa.id})

      vote_fixture(%{statement_id: statement.id, author_id: france_for.id, answer: :for})
      vote_fixture(%{statement_id: statement.id, author_id: germany_against.id, answer: :against})
      vote_fixture(%{statement_id: statement.id, author_id: usa_for.id, answer: :for})

      results =
        VoteFrequencies.get_by_country(statement.id, VoteFrequencies.default_country_filters())

      # The EU row is prepended and aggregates France + Germany, but not the US.
      assert %{
               country_id: :eu,
               country_name: "European Union",
               total_votes: 2,
               aggregate: true,
               vote_frequencies: %{for: {1, 50}, abstain: {0, 0}, against: {1, 50}}
             } = hd(results)

      # The individual member countries remain listed alongside the EU row.
      names = Enum.map(results, & &1.country_name)
      assert "France" in names
      assert "Germany" in names
      assert "United States" in names
    end

    test "VoteFrequencies.get_by_country/2 sorts the EU row by vote count like other countries" do
      statement = statement_fixture()
      france = country_fixture(%{name: "France", iso_alpha2: "FR"})
      usa = country_fixture(%{name: "United States", iso_alpha2: "US"})

      # One EU vote (France) vs. three United States votes.
      france_for = author_fixture(%{country_id: france.id})
      vote_fixture(%{statement_id: statement.id, author_id: france_for.id, answer: :for})

      for _ <- 1..3 do
        usa_author = author_fixture(%{country_id: usa.id})
        vote_fixture(%{statement_id: statement.id, author_id: usa_author.id, answer: :for})
      end

      results =
        VoteFrequencies.get_by_country(statement.id, VoteFrequencies.default_country_filters())

      # The United States (3 votes) outranks the EU aggregate (1 vote).
      assert Enum.map(results, & &1.country_name) == ["United States", "European Union", "France"]
    end

    test "VoteFrequencies.get_by_country/2 omits the EU row when no EU votes exist" do
      statement = statement_fixture()
      usa = country_fixture(%{name: "United States", iso_alpha2: "US"})
      usa_for = author_fixture(%{country_id: usa.id})
      vote_fixture(%{statement_id: statement.id, author_id: usa_for.id, answer: :for})

      results =
        VoteFrequencies.get_by_country(statement.id, VoteFrequencies.default_country_filters())

      refute Enum.any?(results, &(&1.country_id == :eu))
    end
  end

  defp create_vote_with_opinion(statement, author, opts \\ []) do
    source_url =
      if Keyword.has_key?(opts, :source_url) do
        Keyword.fetch!(opts, :source_url)
      else
        "https://example.com/source/#{author.id}"
      end

    twin = Keyword.get(opts, :twin, false)

    opinion =
      opinion_fixture(%{
        author_id: author.id,
        source_url: source_url,
        twin: twin
      })

    {:ok, vote} =
      Votes.create_vote(%{
        author_id: author.id,
        statement_id: statement.id,
        opinion_id: opinion.id,
        answer: :for,
        twin: twin
      })

    vote
  end

  describe "vote authorship guard (R-1 defense-in-depth, 2026-11-15)" do
    setup do
      %{owner: user_fixture(), attacker: user_fixture(), statement: statement_fixture()}
    end

    test "create_vote/1 refuses a member writing another member's author", ctx do
      attrs = %{
        author_id: ctx.owner.author_id,
        statement_id: ctx.statement.id,
        answer: :for,
        user_id: ctx.attacker.id
      }

      assert {:error, :forbidden} = Votes.create_vote(attrs)
      refute Votes.get_by(%{author_id: ctx.owner.author_id, statement_id: ctx.statement.id})
    end

    test "create_or_update/1 refuses the same forgery through the combined path", ctx do
      attrs = %{
        author_id: ctx.owner.author_id,
        statement_id: ctx.statement.id,
        answer: :for,
        user_id: ctx.attacker.id,
        direct: true
      }

      assert {:error, :forbidden} = Votes.create_or_update(attrs)
      refute Votes.get_by(%{author_id: ctx.owner.author_id, statement_id: ctx.statement.id})
    end

    test "create_vote/1 allows a member writing their own author", ctx do
      assert {:ok, %Vote{}} =
               Votes.create_vote(%{
                 author_id: ctx.owner.author_id,
                 statement_id: ctx.statement.id,
                 answer: :for,
                 user_id: ctx.owner.id,
                 direct: true
               })
    end

    test "update_vote/2 refuses a member overwriting another member's vote", ctx do
      {:ok, vote} =
        Votes.create_vote(%{
          author_id: ctx.owner.author_id,
          statement_id: ctx.statement.id,
          answer: :for,
          direct: true
        })

      assert {:error, :forbidden} =
               Votes.update_vote(vote, %{answer: :against, user_id: ctx.attacker.id})

      assert Votes.get_vote!(vote.id).answer == :for
    end

    test "update_vote/2 refuses when the forged author is passed in attrs", ctx do
      {:ok, vote} =
        Votes.create_vote(%{
          author_id: ctx.attacker.author_id,
          statement_id: ctx.statement.id,
          answer: :for,
          direct: true
        })

      assert {:error, :forbidden} =
               Votes.update_vote(vote, %{
                 answer: :against,
                 author_id: ctx.owner.author_id,
                 user_id: ctx.attacker.id
               })

      assert Votes.get_vote!(vote.id).answer == :for
    end

    test "synthesis paths (no user_id) stay unaffected", ctx do
      assert {:ok, %Vote{}} =
               Votes.create_vote(%{
                 author_id: ctx.owner.author_id,
                 statement_id: ctx.statement.id,
                 answer: :for,
                 direct: false
               })
    end

    test "authors claimed by no account pass (public figures / system authors)", ctx do
      author = author_fixture()

      assert {:ok, %Vote{}} =
               Votes.create_vote(%{
                 author_id: author.id,
                 statement_id: ctx.statement.id,
                 answer: :for,
                 user_id: ctx.attacker.id
               })
    end

    test "update_vote/2 refuses re-attributing another member's vote to an unclaimed author (A7)" do
      owner = user_fixture()
      attacker = user_fixture()
      public_figure = author_fixture()
      statement = statement_fixture()

      {:ok, vote} =
        Votes.create_vote(%{
          author_id: owner.author_id,
          statement_id: statement.id,
          answer: :for,
          direct: true
        })

      assert {:error, :forbidden} =
               Votes.update_vote(vote, %{author_id: public_figure.id, user_id: attacker.id})

      assert Votes.get_vote!(vote.id).author_id == owner.author_id
    end

    test "update_vote/2 lets a member re-attribute their own vote to an unclaimed author (ruling)" do
      member = user_fixture()
      public_figure = author_fixture()
      statement = statement_fixture()

      {:ok, vote} =
        Votes.create_vote(%{
          author_id: member.author_id,
          statement_id: statement.id,
          answer: :for,
          direct: true
        })

      assert {:ok, updated} =
               Votes.update_vote(vote, %{author_id: public_figure.id, user_id: member.id})

      assert updated.author_id == public_figure.id
    end
  end

  describe "update_author_for_opinion_votes/3 (A1: guarded opinion-author vote move)" do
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

    test "refuses moving votes to an author claimed by a different member", ctx do
      assert {:error, :forbidden} =
               Votes.update_author_for_opinion_votes(
                 ctx.member_a,
                 ctx.opinion.id,
                 ctx.member_b.author_id
               )

      assert Votes.get_vote!(ctx.vote.id).author_id == ctx.member_a.author_id
    end

    test "moves votes to an unclaimed public figure", ctx do
      assert {:ok, _moved} =
               Votes.update_author_for_opinion_votes(
                 ctx.member_a,
                 ctx.opinion.id,
                 ctx.public_figure.id
               )

      assert Votes.get_vote!(ctx.vote.id).author_id == ctx.public_figure.id
    end

    test "moves votes to an author claimed by the actor", ctx do
      # A sourced position authored by an unclaimed public figure, created
      # by member A on a fresh statement; A re-attributes it to their own
      # claimed author.
      other_statement = statement_fixture()

      opinion =
        opinion_fixture(%{author_id: ctx.public_figure.id, user_id: ctx.member_a.id, twin: false})

      {:ok, vote} =
        Votes.create_vote(%{
          author_id: ctx.public_figure.id,
          statement_id: other_statement.id,
          opinion_id: opinion.id,
          answer: :against,
          direct: true
        })

      assert {:ok, _moved} =
               Votes.update_author_for_opinion_votes(
                 ctx.member_a,
                 opinion.id,
                 ctx.member_a.author_id
               )

      assert Votes.get_vote!(vote.id).author_id == ctx.member_a.author_id
    end

    test "no crash and no writes on a (author_id, statement_id) collision", ctx do
      # The public figure already holds a canonical vote on the statement.
      vote_fixture(%{author_id: ctx.public_figure.id, statement_id: ctx.statement.id})

      assert {:error, {:author_vote_collision, statement_id}} =
               Votes.update_author_for_opinion_votes(
                 ctx.member_a,
                 ctx.opinion.id,
                 ctx.public_figure.id
               )

      assert statement_id == ctx.statement.id
      assert Votes.get_vote!(ctx.vote.id).author_id == ctx.member_a.author_id
    end

    test "a repeated call after a successful move is idempotent", ctx do
      assert {:ok, _} =
               Votes.update_author_for_opinion_votes(ctx.member_a, ctx.opinion.id, ctx.public_figure.id)

      assert {:ok, _} =
               Votes.update_author_for_opinion_votes(ctx.member_a, ctx.opinion.id, ctx.public_figure.id)

      assert Votes.get_vote!(ctx.vote.id).author_id == ctx.public_figure.id
    end

    test "operator actors are refused", ctx do
      admin = admin_fixture()

      assert {:error, :operator_role} =
               Votes.update_author_for_opinion_votes(admin, ctx.opinion.id, ctx.public_figure.id)

      assert Votes.get_vote!(ctx.vote.id).author_id == ctx.member_a.author_id
    end
  end

  describe "list_votes_with_opinion/2 comment sorts (Stage 1)" do
    test "order_by_newest_comment_first orders by opinion creation, newest first" do
      author = author_fixture()
      statement = statement_fixture()

      author2 = author_fixture()
      o1 = opinion_fixture(%{author_id: author.id, content: "first comment"})
      o2 = opinion_fixture(%{author_id: author2.id, content: "second comment"})

      _vote1 = vote_with_opinion(author, statement, o1.id)
      Process.sleep(10)
      _vote2 = vote_with_opinion(author2, statement, o2.id)

      [_v2, _v1] = result =
        Votes.list_votes_with_opinion(statement.id, [
          include: [:author, opinion: :author],
          order_by_newest_comment_first: true
        ])

      assert [%{opinion: %{content: "second comment"}}, %{opinion: %{content: "first comment"}}] =
               result
    end

    test "order_by_top_comment_first orders by likes_count, most-liked first" do
      author = author_fixture()
      statement = statement_fixture()

      author2 = author_fixture()
      top = opinion_fixture(%{author_id: author.id, content: "top comment", likes_count: 5})
      low = opinion_fixture(%{author_id: author2.id, content: "low comment", likes_count: 0})

      _v_low = vote_with_opinion(author2, statement, low.id)
      _v_top = vote_with_opinion(author, statement, top.id)

      result =
        Votes.list_votes_with_opinion(statement.id, [
          include: [:author, opinion: :author],
          order_by_top_comment_first: true
        ])

      assert [%{opinion: %{content: "top comment"}}, %{opinion: %{content: "low comment"}}] =
               result
    end

    test "newest and top sorts are distinguishable: recency vs likes_count" do
      author_older = author_fixture()
      author_newer = author_fixture()
      statement = statement_fixture()

      # B is older but most-liked; A is newer with no likes. A sort that only
      # honours one of the two dimensions (or ignores the opts entirely) cannot
      # return both [A, B] and [B, A] for the same fixture.
      b = opinion_fixture(%{author_id: author_older.id, content: "older liked", likes_count: 5})
      _vote_b = vote_with_opinion(author_older, statement, b.id)

      Process.sleep(10)

      a = opinion_fixture(%{author_id: author_newer.id, content: "newer unliked", likes_count: 0})
      _vote_a = vote_with_opinion(author_newer, statement, a.id)

      newest =
        Votes.list_votes_with_opinion(statement.id, [
          include: [:author, opinion: :author],
          order_by_newest_comment_first: true
        ])

      top =
        Votes.list_votes_with_opinion(statement.id, [
          include: [:author, opinion: :author],
          order_by_top_comment_first: true
        ])

      assert Enum.map(newest, & &1.opinion_id) == [a.id, b.id]
      assert Enum.map(top, & &1.opinion_id) == [b.id, a.id]
    end

    test "without a comment sort key the fixed verification-first ordering still applies" do
      author = author_fixture()
      statement = statement_fixture()

      # The no-sort-key path (used by synthesis and any caller that does not
      # ask for a comment sort) keeps the pre-Stage-1 ordering: verified before
      # unverified, regardless of insertion order or likes.
      unverified =
        opinion_fixture(%{
          author_id: author.id,
          content: "unverified newer",
          source_url: nil,
          likes_count: 5
        })

      _vote_unverified = vote_with_opinion(author, statement, unverified.id)

      Process.sleep(10)

      verified_author = author_fixture()

      verified =
        opinion_fixture(%{
          author_id: verified_author.id,
          content: "verified older",
          source_url: nil,
          likes_count: 0,
          verification_status: :verified
        })

      _vote_verified = vote_with_opinion(verified_author, statement, verified.id)

      result = Votes.list_votes_with_opinion(statement.id, include: [:author, opinion: :author])

      assert Enum.map(result, & &1.opinion_id) == [verified.id, unverified.id]
    end
  end

  defp vote_with_opinion(author, statement, opinion_id) do
    {:ok, vote} =
      Votes.create_vote(%{
        author_id: author.id,
        statement_id: statement.id,
        opinion_id: opinion_id,
        answer: :for,
        twin: false
      })

    vote
  end
end
