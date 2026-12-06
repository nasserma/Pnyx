defmodule Pnyx.OpinionsCommentPolicyTest do
  @moduledoc """
  Stage 1 comment policy, enforced at the context: vote-to-comment gate,
  one-comment-per-member-per-question, replies disabled, operator
  non-participation.
  """
  use Pnyx.DataCase, async: true
  use Oban.Testing, repo: Pnyx.Repo

  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Opinions
  alias Pnyx.Votes

  defp vote_on(user, statement, answer \\ :for) do
    {:ok, vote} =
      Votes.create_vote(%{
        statement_id: statement.id,
        author_id: user.author_id,
        user_id: user.id,
        answer: answer,
        direct: true
      })

    vote
  end

  defp comment_attrs(user, statement, content \\ "my comment") do
    %{
      content: content,
      author_id: user.author_id,
      user_id: user.id,
      statement_id: statement.id,
      verification_status: :endorsed,
      twin: false
    }
  end

  # Mirrors the statement-page flow: the created opinion is attached to the
  # member's vote on the question. The one-comment precheck also reads this
  # attachment, alongside the opinions_statements link the write itself leaves.
  defp link_comment(vote, opinion) do
    {:ok, _} = Votes.update_vote(vote, %{opinion_id: opinion.id, twin: false})
    opinion
  end

  describe "vote-to-comment gate" do
    test "refuses a comment when the member has not voted on the question" do
      user = user_fixture()
      statement = statement_fixture()

      assert {:error, :vote_required} = Opinions.create_comment(comment_attrs(user, statement))
      refute Opinions.get_by(content: "my comment")
    end

    # 2026-11-08 review fix: the gate keys on a DIRECT vote. A member whose
    # only "vote" is the synthesized delegated mirror (direct: false) has not
    # taken a position themselves and is refused until they vote.
    test "refuses a comment when the member holds only a synthesized delegated vote" do
      user = user_fixture()
      statement = statement_fixture()
      delegate = author_fixture()

      {:ok, _} =
        Pnyx.Delegations.create_delegation(%{
          deleguee_id: user.author_id,
          delegate_id: delegate.id
        })

      {:ok, _} =
        Votes.create_vote(%{
          statement_id: statement.id,
          author_id: delegate.id,
          answer: :for,
          direct: true
        })

      Pnyx.DelegationVotes.update_author_statement_delegated_votes(
        user.author_id,
        statement.id
      )

      # The member holds a vote row — but it is the delegate's position
      # echoed onto them, not their own vote.
      mirror = Votes.get_current_user_vote(statement.id, user.author_id)
      assert mirror && mirror.direct == false

      assert {:error, :vote_required} = Opinions.create_comment(comment_attrs(user, statement))
      refute Opinions.get_by(content: "my comment")
    end

    test "an abstain vote counts as having voted" do
      user = user_fixture()
      statement = statement_fixture()
      vote_on(user, statement, :abstain)

      assert {:ok, %{opinion: opinion}} = Opinions.create_comment(comment_attrs(user, statement))
      assert opinion.content == "my comment"
    end

    test "allows a comment after voting against" do
      user = user_fixture()
      statement = statement_fixture()
      vote_on(user, statement, :against)

      assert {:ok, %{opinion: opinion}} = Opinions.create_comment(comment_attrs(user, statement))
      # the gate never creates an auto abstain vote of its own
      assert opinion.ancestry == nil
    end
  end

  describe "one comment per member per question" do
    test "refuses a second comment from the same member on the same question" do
      user = user_fixture()
      statement = statement_fixture()
      vote = vote_on(user, statement)

      assert {:ok, %{opinion: opinion}} =
               Opinions.create_comment(comment_attrs(user, statement, "first"))

      # The write links the position to its question itself, so the precheck
      # holds before the statement page has attached the vote.
      assert Opinions.comment_exists?(user.id, statement.id)
      link_comment(vote, opinion)
      assert Opinions.comment_exists?(user.id, statement.id)

      assert {:error, :comment_exists} =
               Opinions.create_comment(comment_attrs(user, statement, "second"))

      assert Opinions.list_opinions(author_ids: [user.author_id]) |> Enum.map(& &1.content) ==
               ["first"]
    end

    test "the refusal is idempotent: a double submit yields a clean envelope, not a 500" do
      user = user_fixture()
      statement = statement_fixture()
      vote = vote_on(user, statement)

      attrs = comment_attrs(user, statement, "double submit")

      assert {:ok, %{opinion: opinion}} = Opinions.create_comment(attrs)
      link_comment(vote, opinion)

      assert {:error, :comment_exists} = Opinions.create_comment(attrs)
      assert {:error, :comment_exists} = Opinions.create_comment(attrs)
    end

    test "another member may comment on the same question" do
      statement = statement_fixture()

      member_a = user_fixture()
      member_b = user_fixture()
      vote_on(member_a, statement)
      vote_on(member_b, statement)

      assert {:ok, _} = Opinions.create_comment(comment_attrs(member_a, statement, "a"))
      assert {:ok, _} = Opinions.create_comment(comment_attrs(member_b, statement, "b"))
    end

    test "a member may comment on a different question" do
      member = user_fixture()
      statement_a = statement_fixture()
      statement_b = statement_fixture()
      vote_a = vote_on(member, statement_a)
      vote_on(member, statement_b)

      assert {:ok, %{opinion: opinion_a}} =
               Opinions.create_comment(comment_attrs(member, statement_a, "on a"))

      link_comment(vote_a, opinion_a)

      assert {:ok, _} = Opinions.create_comment(comment_attrs(member, statement_b, "on b"))
    end

    # E-8 (2026-11-08 third-pass review): a member who already commented under
    # the OLD gate — when a synthesized mirror vote still satisfied it — must
    # be told they already commented, not "vote first". The one-comment precheck
    # runs BEFORE the vote gate.
    test "a legacy mirror-vote commenter is refused with comment_exists, not vote_required" do
      user = user_fixture()
      statement = statement_fixture()
      delegate = author_fixture()

      {:ok, _} =
        Pnyx.Delegations.create_delegation(%{
          deleguee_id: user.author_id,
          delegate_id: delegate.id
        })

      {:ok, _} =
        Votes.create_vote(%{
          statement_id: statement.id,
          author_id: delegate.id,
          answer: :for,
          direct: true
        })

      Pnyx.DelegationVotes.update_author_statement_delegated_votes(
        user.author_id,
        statement.id
      )

      mirror = Votes.get_current_user_vote(statement.id, user.author_id)
      assert mirror && mirror.direct == false

      # Old-gate shape: the member's existing comment is attached to their
      # (mirror) vote row, which is how the pre-direct-vote gate left it.
      {:ok, %{opinion: opinion}} =
               Opinions.create_opinion(%{
                 content: "legacy comment",
                 author_id: user.author_id,
                 user_id: user.id,
                 twin: false,
                 verification_status: :endorsed
               })

      {:ok, _} = Votes.update_vote(mirror, %{opinion_id: opinion.id, twin: false})
      assert Opinions.comment_exists?(user.id, statement.id)

      # No DIRECT vote is held, yet the refusal names the real condition.
      assert {:error, :comment_exists} =
               Opinions.create_comment(comment_attrs(user, statement))

      refute Opinions.get_by(content: "my comment")
    end
  end

  describe "replies are disabled" do
    test "refuses a reply (non-nil ancestry) at the context" do
      user = user_fixture()
      statement = statement_fixture()
      vote_on(user, statement)

      parent = statement_a_root_opinion()

      attrs =
        user
        |> comment_attrs(statement, "a reply")
        |> Map.put(:ancestry, "#{parent.id}")

      assert {:error, :replies_disabled} = Opinions.create_comment(attrs)
      refute Opinions.get_by(content: "a reply")
    end

    test "refuses a reply even when the member has voted" do
      user = user_fixture()
      statement = statement_fixture()
      vote_on(user, statement)

      attrs =
        user
        |> comment_attrs(statement, "reply with vote")
        |> Map.put("ancestry", "1")

      assert {:error, :replies_disabled} = Opinions.create_comment(attrs)
    end
  end

  describe "operator non-participation" do
    test "an operator (admin) cannot comment at the context" do
      operator = admin_fixture()
      statement = statement_fixture()

      assert {:error, :operator_role} =
               Opinions.create_comment(%{
                 content: "operator comment",
                 author_id: operator.author_id,
                 user_id: operator.id,
                 statement_id: statement.id,
                 twin: false
               })

      refute Opinions.get_by(content: "operator comment")
    end
  end

  describe "the position's link to its question" do
    # The home page feed (StatementQueries.get_newest_opinion_cards/1) reads
    # a position through its opinions_statements link to the question. The
    # member write path leaves that link in the position's own transaction,
    # as an unverified member row: no verification status.
    test "a comment is linked to its question when it is written" do
      user = user_fixture()
      statement = statement_fixture()
      vote_on(user, statement)

      assert {:ok, %{opinion: opinion}} =
               Opinions.create_comment(comment_attrs(user, statement))

      assert %Pnyx.OpinionsStatements.OpinionStatement{
               opinion_id: opinion_id,
               statement_id: statement_id,
               user_id: user_id,
               verification_status: nil
             } = Pnyx.OpinionsStatements.get_opinion_statement(opinion.id, statement.id)

      assert {opinion_id, statement_id, user_id} == {opinion.id, statement.id, user.id}
    end

    test "a bare opinion write naming a question leaves no link" do
      user = user_fixture()
      statement = statement_fixture()

      assert {:ok, %{opinion: opinion}} =
               Opinions.create_opinion(comment_attrs(user, statement))

      assert nil == Pnyx.OpinionsStatements.get_opinion_statement(opinion.id, statement.id)
    end
  end

  defp statement_a_root_opinion do
    author = Pnyx.AuthorsFixtures.author_fixture()

    {:ok, %{opinion: opinion}} =
      Opinions.create_opinion(%{
        content: "parent opinion",
        author_id: author.id,
        twin: false
      })

    opinion
  end
end
