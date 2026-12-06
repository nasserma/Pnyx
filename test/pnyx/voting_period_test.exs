defmodule Pnyx.VotingPeriodTest do
  @moduledoc """
  Owner ruling 2026-12-05: every question has a voting and positions
  period of at least two weeks, stored on the question, changeable by an
  admin only, and enforced at the context for votes and positions.
  """
  use Pnyx.DataCase, async: true
  use Oban.Testing, repo: Pnyx.Repo

  import Pnyx.AccountsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.OpinionsFixtures
  import Ecto.Query, only: [from: 2]

  alias Pnyx.Accounts.Permissions
  alias Pnyx.Likes
  alias Pnyx.Opinions
  alias Pnyx.Repo
  alias Pnyx.Statements
  alias Pnyx.Statements.Statement
  alias Pnyx.Votes

  defp vote_attrs(user, statement, answer \\ :for) do
    %{
      statement_id: statement.id,
      author_id: user.author_id,
      user_id: user.id,
      answer: answer,
      direct: true
    }
  end

  defp comment_attrs(user, statement) do
    %{
      content: "my position",
      author_id: user.author_id,
      user_id: user.id,
      statement_id: statement.id,
      verification_status: :endorsed,
      twin: false
    }
  end

  defp days_from_now(days) do
    DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(days, :day)
  end

  describe "the end time at creation" do
    test "a question posed with no choice ends fourteen days after it is posed" do
      before = DateTime.utc_now() |> DateTime.truncate(:second)

      {:ok, statement} = Statements.create_statement(%{title: "Default period"})

      assert DateTime.compare(statement.voting_closes_at, DateTime.add(before, 14, :day)) != :lt

      assert DateTime.compare(
               statement.voting_closes_at,
               DateTime.add(DateTime.add(before, 14, :day), 1, :second)
             ) != :gt

      refute Statement.voting_closed?(statement)
    end

    test "a longer period chosen in whole weeks is stored" do
      {:ok, statement} =
        Statements.create_statement(%{title: "Long period", voting_period_weeks: 6})

      expected = days_from_now(42)
      assert DateTime.compare(statement.voting_closes_at, expected) == :eq
    end

    test "a longer period given as an exact end time is stored" do
      # The expected value is captured first: a second boundary between the
      # two calls would otherwise make the comparison read :lt.
      expected = days_from_now(30)

      {:ok, statement} =
        Statements.create_statement(%{title: "Exact period", voting_closes_at: expected})

      assert DateTime.compare(statement.voting_closes_at, expected) == :eq
    end

    test "a period shorter than two weeks is refused and nothing is written" do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Statements.create_statement(%{title: "Too short", voting_period_weeks: 1})

      assert {:voting_closes_at, {"must be at least two weeks after the question is posed", []}} in changeset.errors
      refute Statements.get_by(title: "Too short")

      assert {:error, %Ecto.Changeset{}} =
               Statements.create_statement(%{
                 title: "Too short too",
                 voting_closes_at: days_from_now(7)
               })

      refute Statements.get_by(title: "Too short too")
    end

    test "a free text period is refused" do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Statements.create_statement(%{title: "Free text", voting_period_weeks: "soon"})

      assert Keyword.has_key?(changeset.errors, :voting_closes_at)
      refute Statements.get_by(title: "Free text")
    end

    test "the end time column is populated on every stored question" do
      statement_fixture()
      statement_fixture(%{title: "Another question", voting_period_weeks: 4})

      rows = Repo.all(from(s in Statement, select: {s.inserted_at, s.voting_closes_at}))

      assert length(rows) == 2

      for {inserted_at, closes_at} <- rows do
        assert %DateTime{} = closes_at

        floor =
          inserted_at
          |> NaiveDateTime.truncate(:second)
          |> DateTime.from_naive!("Etc/UTC")
          |> DateTime.add(14, :day)

        assert DateTime.compare(closes_at, floor) != :lt
      end
    end
  end

  describe "the backfill of existing questions" do
    test "gives an existing question the later of creation plus fourteen days and now" do
      # A row as the migration found it: created long ago, its end date
      # cleared by hand. The backfill statement the migration ran is then
      # run against it and the stored end time read back.
      statement = statement_fixture(title: "An old question")
      old_inserted_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -90, :day)

      Repo.update_all(
        from(s in Statement, where: s.id == ^statement.id),
        set: [inserted_at: old_inserted_at]
      )

      migration =
        Path.join([
          :code.priv_dir(:pnyx),
          "repo",
          "migrations",
          "20261205120000_add_voting_closes_at_to_statements.exs"
        ])

      Code.require_file(migration)
      sql = apply(Pnyx.Repo.Migrations.AddVotingClosesAtToStatements, :backfill_sql, [])
      Repo.query!(sql)
      statement = Statements.get_statement!(statement.id)

      # Created ninety days ago: two weeks are counted from the moment
      # the backfill ran, so the question stays open for about two weeks.
      assert DateTime.compare(statement.voting_closes_at, days_from_now(13)) == :gt
      assert DateTime.compare(statement.voting_closes_at, days_from_now(15)) == :lt
      refute Statement.voting_closed?(statement)
    end
  end

  describe "changing the period" do
    test "an admin extends the period" do
      admin = admin_fixture()
      statement = statement_fixture()

      new_end = days_from_now(60)

      assert {:ok, updated} = Statements.change_voting_period(admin, statement, new_end)
      assert DateTime.compare(updated.voting_closes_at, new_end) == :eq

      assert DateTime.compare(Statements.get_statement!(statement.id).voting_closes_at, new_end) ==
               :eq
    end

    test "an admin cannot move the end below the floor" do
      admin = admin_fixture()
      statement = statement_fixture(voting_period_weeks: 8)

      assert {:error, :voting_period_too_short} =
               Statements.change_voting_period(admin, statement, days_from_now(10))

      assert {:error, :voting_period_too_short} =
               Statements.change_voting_period(
                 admin,
                 statement,
                 DateTime.add(Statement.minimum_voting_closes_at(statement), -1, :second)
               )

      # Shortened back to the floor is allowed.
      assert {:ok, updated} =
               Statements.change_voting_period(
                 admin,
                 statement,
                 Statement.minimum_voting_closes_at(statement)
               )

      assert DateTime.compare(
               updated.voting_closes_at,
               Statement.minimum_voting_closes_at(statement)
             ) == :eq
    end

    test "a member cannot change the period, not even the member who posed the question" do
      member = user_fixture()
      statement = statement_fixture(%{user_id: member.id})

      assert {:error, :forbidden} =
               Statements.change_voting_period(member, statement, days_from_now(60))

      assert {:error, :forbidden} =
               Statements.change_voting_period(nil, statement, days_from_now(60))

      assert Permissions.can_change_voting_period?(member) == false
      assert Permissions.can_change_voting_period?(admin_fixture()) == true
      reloaded = Statements.get_statement!(statement.id)
      assert DateTime.compare(reloaded.voting_closes_at, statement.voting_closes_at) == :eq
    end

    test "an ordinary edit cannot change the end time" do
      statement = statement_fixture()

      assert {:ok, _} =
               Statements.update_statement(statement, %{
                 title: "Edited",
                 voting_closes_at: days_from_now(1)
               })

      assert {:ok, _} =
               Statements.update_statement(statement, %{"voting_closes_at" => days_from_now(1)})

      reloaded = Statements.get_statement!(statement.id)
      assert reloaded.title == "Edited"
      assert DateTime.compare(reloaded.voting_closes_at, statement.voting_closes_at) == :eq
    end
  end

  describe "after the end time" do
    setup do
      member = user_fixture()

      %{member: member}
    end

    # A position as the statement page writes it: the member's direct vote
    # carries the opinion, which is one of the links the freeze reads.
    defp position_with_vote(member, statement) do
      {:ok, vote} = Votes.create_vote(member, vote_attrs(member, statement))
      {:ok, %{opinion: opinion}} = Opinions.create_comment(comment_attrs(member, statement))
      {:ok, vote} = Votes.update_vote(member, vote, %{opinion_id: opinion.id, twin: false})
      {vote, opinion}
    end

    test "creating a vote is refused through the raw context path", %{member: member} do
      statement = close_statement_fixture(statement_fixture())

      assert {:error, :voting_closed} = Votes.create_vote(vote_attrs(member, statement))
      assert {:error, :voting_closed} = Votes.create_or_update(vote_attrs(member, statement))
      assert Votes.list_votes(statement.id) == []
    end

    test "creating a vote is refused through the actor-authorized path", %{member: member} do
      statement = close_statement_fixture(statement_fixture())

      assert {:error, :voting_closed} = Votes.create_vote(member, vote_attrs(member, statement))
      assert Votes.list_votes(statement.id) == []
    end

    test "changing an existing vote is refused through both paths", %{member: member} do
      # The vote was cast while the question was open, then the period ended.
      statement = statement_fixture()
      {:ok, vote} = Votes.create_vote(member, vote_attrs(member, statement))
      close_statement_fixture(statement)

      assert {:error, :voting_closed} = Votes.update_vote(vote, %{answer: :against})
      assert {:error, :voting_closed} = Votes.update_vote(member, vote, %{answer: :against})

      assert {:error, :voting_closed} =
               Votes.create_or_update(%{vote_attrs(member, statement) | answer: :abstain})

      stored = Votes.get_vote!(vote.id)
      assert stored.answer == :for
      assert stored.updated_at == vote.updated_at
    end

    test "removing an existing vote is refused and the row stays", %{member: member} do
      statement = statement_fixture()
      {:ok, vote} = Votes.create_vote(member, vote_attrs(member, statement))
      close_statement_fixture(statement)

      assert {:error, :voting_closed} = Votes.delete_vote(vote)

      assert {:error, :voting_closed} =
               Votes.delete_vote(%{statement_id: statement.id, author_id: member.author_id})

      stored = Votes.get_vote!(vote.id)
      assert stored.answer == :for
      assert Votes.count_by_statement(statement.id) == 1
    end

    test "a position is refused even when the member voted while the question was open", %{
      member: member
    } do
      statement = statement_fixture()
      {:ok, vote} = Votes.create_vote(member, vote_attrs(member, statement))
      close_statement_fixture(statement)

      assert {:error, :voting_closed} = Opinions.create_comment(comment_attrs(member, statement))
      refute Opinions.get_by(content: "my position")
      assert is_nil(Votes.get_vote!(vote.id).opinion_id)
    end

    test "editing a position leaves the stored text unchanged", %{member: member} do
      statement = statement_fixture()
      {_vote, opinion} = position_with_vote(member, statement)
      close_statement_fixture(statement)

      assert {:error, :voting_closed} =
               Opinions.update_opinion(opinion, %{content: "a late edit"}, actor_user: member)

      assert {:error, :voting_closed} =
               Opinions.update_opinion_from_user(
                 opinion,
                 %{content: "a late edit"},
                 actor_user: member
               )

      assert Opinions.get_opinion!(opinion.id).content == "my position"
    end

    test "deleting a position leaves the row in place", %{member: member} do
      statement = statement_fixture()
      {_vote, opinion} = position_with_vote(member, statement)
      close_statement_fixture(statement)

      assert {:error, :voting_closed} = Opinions.delete_opinion(opinion)
      assert {:error, :voting_closed} = Opinions.delete_opinion_and_descendants(opinion)

      assert Opinions.get_opinion!(opinion.id).content == "my position"
    end

    test "liking a position on a closed question writes no like", %{member: member} do
      statement = statement_fixture()
      {_vote, opinion} = position_with_vote(member, statement)
      reader = user_fixture()
      close_statement_fixture(statement)

      assert {:error, :voting_closed} = Likes.like(opinion.id, reader)
      assert Likes.count(opinion_id: opinion.id) == 0
    end

    test "removing an existing like leaves the like row in place", %{member: member} do
      statement = statement_fixture()
      {_vote, opinion} = position_with_vote(member, statement)
      reader = user_fixture()
      assert {:ok, :liked} = Likes.like(opinion.id, reader)
      close_statement_fixture(statement)

      assert {:error, :voting_closed} = Likes.unlike(opinion.id, reader)
      assert Likes.count(opinion_id: opinion.id) == 1
    end

    test "a vote attached to a position cannot be added, changed or removed", %{member: member} do
      statement = statement_fixture()
      {_vote, opinion} = position_with_vote(member, statement)
      other = user_fixture()

      {:ok, attached} =
        Votes.create_vote(%{
          statement_id: statement.id,
          author_id: other.author_id,
          user_id: other.id,
          answer: :for,
          opinion_id: opinion.id,
          direct: true
        })

      close_statement_fixture(statement)
      newcomer = user_fixture()

      assert {:error, :voting_closed} =
               Votes.create_vote(%{
                 statement_id: statement.id,
                 author_id: newcomer.author_id,
                 user_id: newcomer.id,
                 answer: :for,
                 opinion_id: opinion.id,
                 direct: true
               })

      assert {:error, :voting_closed} = Votes.update_vote(attached, %{answer: :against})
      assert {:error, :voting_closed} = Votes.delete_vote(attached)

      stored = Votes.get_vote!(attached.id)
      assert stored.answer == :for
      assert Votes.count_by_statement(statement.id) == 2
    end

    test "editing the question text is refused and the stored title is unchanged", %{
      member: member
    } do
      statement = statement_fixture(%{user_id: member.id})
      closed = close_statement_fixture(statement)

      assert {:error, :voting_closed} =
               Statements.update_statement(closed, %{title: "A late title"}, member)

      assert Statements.get_statement!(statement.id).title == statement.title

      # The counter refresh a system worker performs is not a member edit.
      assert {:ok, _} = Statements.update_statement(closed, %{opinions_count: 3})
    end

    test "deleting the question is refused and the row stays", %{member: member} do
      statement = statement_fixture(%{user_id: member.id})
      closed = close_statement_fixture(statement)

      assert {:error, :voting_closed} = Statements.delete_statement(closed)
      assert Statements.get_statement!(statement.id).title == statement.title
    end

    test "removing a position from a closed question is refused and the link stays", %{
      member: member
    } do
      statement = statement_fixture()

      opinion =
        opinion_fixture(%{
          author_id: member.author_id,
          user_id: member.id,
          twin: false,
          verification_status: :endorsed
        })

      {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement)
      close_statement_fixture(statement)

      assert {:error, :voting_closed} =
               Opinions.remove_opinion_from_statement(member, opinion, statement.id)

      assert Repo.exists?(
               from(os in "opinions_statements",
                 where: os.opinion_id == ^opinion.id and os.statement_id == ^statement.id
               )
             )
    end

    test "the same writes succeed while the question is open", %{member: member} do
      statement = statement_fixture()
      {:ok, vote} = Votes.create_vote(member, vote_attrs(member, statement))
      {:ok, %{opinion: opinion}} = Opinions.create_comment(comment_attrs(member, statement))
      reader = user_fixture()

      assert {:ok, :liked} = Likes.like(opinion.id, reader)
      assert {:ok, :unliked} = Likes.unlike(opinion.id, reader)

      assert {:ok, updated_vote} =
               Votes.update_vote(vote, %{answer: :against, user_id: member.id})

      assert updated_vote.answer == :against

      assert {:ok, edited} =
               Opinions.update_opinion(opinion, %{content: "edited while open"},
                 actor_user: member
               )

      assert edited.content == "edited while open"

      assert {:ok, _} = Opinions.delete_opinion(opinion)
      assert {:ok, _} = Votes.delete_vote(Votes.get_vote!(vote.id))

      assert {:ok, _} = Statements.delete_statement(statement)
    end

    test "an admin moving the end into the future lets the member change the vote again", %{
      member: member
    } do
      admin = admin_fixture()
      statement = statement_fixture()
      {:ok, vote} = Votes.create_vote(member, vote_attrs(member, statement))
      closed = close_statement_fixture(statement)

      assert {:error, :voting_closed} = Votes.update_vote(member, vote, %{answer: :against})

      assert {:ok, reopened} =
               Statements.change_voting_period(admin, closed, days_from_now(20))

      refute Statement.voting_closed?(reopened)

      assert {:ok, _} =
               Votes.update_vote(member, Votes.get_vote!(vote.id), %{answer: :against})

      assert Votes.get_vote!(vote.id).answer == :against
    end

    test "a delegated mirror row is outside the rule", %{member: member} do
      statement = close_statement_fixture(statement_fixture())

      assert {:ok, mirror} =
               Votes.create_vote(vote_attrs(member, statement) |> Map.put(:direct, false))

      assert mirror.direct == false
    end
  end

  describe "while the period is open" do
    test "votes and positions are accepted" do
      member = user_fixture()
      statement = statement_fixture()

      {:ok, vote} = Votes.create_vote(member, vote_attrs(member, statement))
      assert vote.direct == true

      assert {:ok, _} = Opinions.create_comment(comment_attrs(member, statement))
      assert Opinions.get_by(content: "my position")
    end
  end

  # Owner ruling 2026-12-05: the text of a question cannot be changed once
  # any vote or position exists on it, even while its period is open.
  describe "the text lock once participation exists" do
    setup do
      %{author: user_fixture(), member: user_fixture()}
    end

    test "a question with a vote refuses an edit and the stored title stays", %{
      author: author,
      member: member
    } do
      statement = statement_fixture(%{user_id: author.id})
      {:ok, _} = Votes.create_vote(member, vote_attrs(member, statement))

      assert Statements.participation?(statement)

      assert {:error, :question_locked} =
               Statements.update_statement(statement, %{title: "A late title"}, author)

      assert Statements.get_statement!(statement.id).title == statement.title
    end

    test "the other member-editable fields are refused too", %{author: author, member: member} do
      statement = statement_fixture(%{user_id: author.id})
      {:ok, _} = Votes.create_vote(member, vote_attrs(member, statement))

      assert {:error, :question_locked} =
               Statements.update_statement(statement, %{url: "https://example.com/late"}, author)

      assert is_nil(Statements.get_statement!(statement.id).url)
    end

    test "a vote written by the system for a delegation counts", %{
      author: author,
      member: member
    } do
      statement = statement_fixture(%{user_id: author.id})

      assert {:ok, mirror} =
               Votes.create_vote(vote_attrs(member, statement) |> Map.put(:direct, false))

      assert mirror.direct == false
      assert Statements.participation?(statement)

      assert {:error, :question_locked} =
               Statements.update_statement(statement, %{title: "A late title"}, author)

      assert Statements.get_statement!(statement.id).title == statement.title
    end

    test "a position with no vote refuses the edit", %{author: author, member: member} do
      statement = statement_fixture(%{user_id: author.id})

      opinion =
        opinion_fixture(%{
          author_id: member.author_id,
          user_id: member.id,
          twin: false,
          verification_status: :endorsed
        })

      {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement)
      assert Statements.participation?(statement)

      assert {:error, :question_locked} =
               Statements.update_statement(statement, %{title: "A late title"}, author)

      assert Statements.get_statement!(statement.id).title == statement.title
    end

    test "a question with a vote refuses the delete and the stored row and vote stay", %{
      author: author,
      member: member
    } do
      statement = statement_fixture(%{user_id: author.id})
      {:ok, _} = Votes.create_vote(member, vote_attrs(member, statement))

      assert {:error, :question_locked} = Statements.delete_statement(statement, author)

      stored = Statements.get_statement!(statement.id)
      assert stored.title == statement.title
      assert length(Votes.list_votes(statement.id)) == 1
    end

    test "a position with no vote refuses the delete too", %{author: author, member: member} do
      statement = statement_fixture(%{user_id: author.id})

      opinion =
        opinion_fixture(%{
          author_id: member.author_id,
          user_id: member.id,
          twin: false,
          verification_status: :endorsed
        })

      {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement)

      assert {:error, :question_locked} = Statements.delete_statement(statement, author)

      stored = Statements.get_statement!(statement.id)
      assert stored.title == statement.title

      assert Pnyx.OpinionsStatements.get_opinion_statement(opinion.id, statement.id) != nil
    end

    test "a question with neither a vote nor a position is still editable", %{author: author} do
      statement = statement_fixture(%{user_id: author.id})
      refute Statements.participation?(statement)

      assert {:ok, edited} = Statements.update_statement(statement, %{title: "Early title"}, author)

      assert edited.title == "Early title"
      assert Statements.get_statement!(statement.id).title == "Early title"
    end
  end
end
