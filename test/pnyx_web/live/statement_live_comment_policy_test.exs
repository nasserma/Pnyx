defmodule PnyxWeb.StatementLiveCommentPolicyTest do
  @moduledoc """
  Stage 1 comment policy, exercised through the statement page (the primary
  comment surface): the vote-first gate, the one-comment rule, and operator
  non-participation. The refusals are enforced at the handler/context, not by
  hiding the composer.

  `async: false`: one case toggles the global `:delegation_enabled` flag (the
  suite opts delegation ON in `test_helper.exs`) to show the comment path does
  not depend on it.
  """
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.VotesFixtures

  alias Pnyx.FeatureFlags
  alias Pnyx.Opinions

  defp set_delegation_flag(value) do
    previous = Application.get_env(:pnyx, :feature_flags, %{})

    Application.put_env(
      :pnyx,
      :feature_flags,
      Map.put(previous, :delegation_enabled, value)
    )

    on_exit(fn ->
      Application.put_env(:pnyx, :feature_flags, previous)
    end)
  end

  test "refuses a comment before the member has voted on the question", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)
    statement = statement_fixture()

    {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

    # The composer is rendered (the gate is in the handler, not the template)...
    assert has_element?(show_live, "#comment-form")
    assert html =~ "Cast your vote:"

    show_live
    |> form("#comment-form", comment: "comment before voting")
    |> render_submit()

    html = render(show_live)
    assert html =~ "Vote first, then take a position on this question."
    refute html =~ "Position created successfully"
    refute Opinions.get_by(content: "comment before voting")
  end

  test "an abstain vote still lets the member comment afterwards", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)
    statement = statement_fixture()

    vote_fixture(%{
      statement_id: statement.id,
      author_id: user.author_id,
      user_id: user.id,
      answer: :abstain
    })

    {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

    show_live
    |> form("#comment-form", comment: "my abstain reason")
    |> render_submit()

    html = render(show_live)
    assert html =~ "Position created successfully"
    assert html =~ "my abstain reason"
  end

  test "one comment per member: the composer is replaced by the comment", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)
    statement = statement_fixture()

    vote_fixture(%{
      statement_id: statement.id,
      author_id: user.author_id,
      user_id: user.id,
      answer: :for
    })

    {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

    show_live
    |> form("#comment-form", comment: "my one comment")
    |> render_submit()

    html = render(show_live)
    assert html =~ "my one comment"
    # No second-create affordance: the composer is gone; editing is the only path.
    refute has_element?(show_live, "#comment-form")

    # Exactly one comment row was written for the member.
    assert Opinions.list_opinions(author_ids: [user.author_id]) |> Enum.map(& &1.content) ==
             ["my one comment"]
  end

  test "an operator sees participation disabled and no comment composer", %{conn: conn} do
    conn = log_in_as_admin(conn)
    statement = statement_fixture()

    {:ok, show_live, html} = live(conn, ~p"/question/#{statement.public_number}")

    assert html =~ "participation is disabled"
    refute has_element?(show_live, "#comment-form")
  end

  test "vote-then-comment works with the delegation flag off (interplay untouched)", %{conn: conn} do
    set_delegation_flag(false)
    refute FeatureFlags.enabled?(:delegation_enabled)

    user = user_fixture()
    conn = log_in_user(conn, user)
    statement = statement_fixture()

    vote_fixture(%{
      statement_id: statement.id,
      author_id: user.author_id,
      user_id: user.id,
      answer: :for
    })

    {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

    show_live
    |> form("#comment-form", comment: "comment with delegation off")
    |> render_submit()

    html = render(show_live)
    assert html =~ "Position created successfully"
    assert html =~ "comment with delegation off"
  end

  # 2026-11-08 review fix: the composer/editor condition keys on a DIRECT
  # vote. A member whose only vote row is the synthesized delegated mirror
  # (direct: false) has not voted on the question: the composer stays up and
  # their comment is refused at the context until they vote directly.
  test "a member holding only a synthesized delegated vote keeps the composer and is refused", %{
    conn: conn
  } do
    user = user_fixture()
    conn = log_in_user(conn, user)
    statement = statement_fixture()

    delegate = author_fixture()

    {:ok, _} =
      Pnyx.Delegations.create_delegation(%{
        deleguee_id: user.author_id,
        delegate_id: delegate.id
      })

    {:ok, _} =
      Pnyx.Votes.create_vote(%{
        statement_id: statement.id,
        author_id: delegate.id,
        answer: :for,
        direct: true
      })

    Pnyx.DelegationVotes.update_author_statement_delegated_votes(
      user.author_id,
      statement.id
    )

    # The member holds a vote row — but it is the delegate's position echoed
    # onto them (direct: false), not their own vote.
    mirror = Pnyx.Votes.get_current_user_vote(statement.id, user.author_id)
    assert mirror && mirror.direct == false

    {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

    # The composer renders: a synthesized vote does not close it.
    assert has_element?(show_live, "#comment-form")

    # And the handler refuses: only a DIRECT vote opens the comment gate.
    show_live
    |> form("#comment-form", comment: "comment on a synthesized vote")
    |> render_submit()

    html = render(show_live)
    assert html =~ "Vote first, then take a position on this question."
    refute html =~ "Position created successfully"
    refute Pnyx.Opinions.get_by(content: "comment on a synthesized vote")
  end

  # The composer condition itself: a legacy-shaped mirror vote WITH an
  # opinion attached used to hide the composer (editing: false on any vote
  # row). Only a direct vote may close it — the synthesized row keeps the
  # member's edit surface open.
  test "a synthesized vote with an attached opinion does not hide the composer", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)
    statement = statement_fixture()

    delegate = author_fixture()

    {:ok, _} =
      Pnyx.Delegations.create_delegation(%{
        deleguee_id: user.author_id,
        delegate_id: delegate.id
      })

    {:ok, _} =
      Pnyx.Votes.create_vote(%{
        statement_id: statement.id,
        author_id: delegate.id,
        answer: :for,
        direct: true
      })

    Pnyx.DelegationVotes.update_author_statement_delegated_votes(
      user.author_id,
      statement.id
    )

    mirror = Pnyx.Votes.get_current_user_vote(statement.id, user.author_id)
    assert mirror && mirror.direct == false

    opinion =
      Pnyx.OpinionsFixtures.opinion_fixture(%{
        author_id: user.author_id,
        member: true,
        content: "legacy mirror comment",
        source_url: nil
      })

    {:ok, _} = Pnyx.Votes.update_vote(mirror, %{opinion_id: opinion.id, twin: false})

    {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

    # A direct vote with a comment hides the composer (one-comment rule);
    # a synthesized mirror row must not — the member has not actually voted.
    assert has_element?(show_live, "#comment-form")
  end

  # E-8 (2026-11-08 third-pass review): the member's one comment can outlive
  # their vote row (a comment linked through opinions_statements after the
  # delegation that satisfied the old gate is gone). Such a member — no vote
  # row, composer open — must be told they already commented, not "vote first".
  test "a member whose comment outlived their vote is told they already commented", %{
    conn: conn
  } do
    user = user_fixture()
    conn = log_in_user(conn, user)
    statement = statement_fixture()

    # Legacy old-gate shape: a member comment linked to the question through
    # the opinions_statements join, with no vote row of the member's own.
    opinion =
      Pnyx.OpinionsFixtures.opinion_fixture(%{
        author_id: user.author_id,
        member: true,
        content: "comment that outlived the vote",
        source_url: nil,
        twin: false
      })

    {:ok, _} =
      Pnyx.OpinionsStatements.create_opinion_statement(%{
        opinion_id: opinion.id,
        statement_id: statement.id,
        user_id: user.id
      })

    assert Pnyx.Opinions.comment_exists?(user.id, statement.id)

    {:ok, show_live, _html} = live(conn, ~p"/question/#{statement.public_number}")

    # No vote row: the composer is up...
    assert has_element?(show_live, "#comment-form")

    show_live
    |> form("#comment-form", comment: "comment after the vote is gone")
    |> render_submit()

    # ...but the member already holds their one comment: the refusal says so.
    html = render(show_live)
    assert html =~ "You already have a position on this question."
    refute html =~ "Vote first, then take a position on this question."
    refute Pnyx.Opinions.get_by(content: "comment after the vote is gone")
  end

  describe "comment sorting (Stage 1: newest / most upvoted)" do
    test "the sort control renders, persists the choice, and reorders comment rows", %{conn: conn} do
      # The viewer only reads: the current user's own vote is excluded from the
      # feed, so the two compared comments come from other members.
      viewer = user_fixture()
      conn = log_in_user(conn, viewer)
      statement = statement_fixture()

      # Older but most-liked comment, then a newer comment with no likes: the
      # two dimensions disagree, so a control that only changes the assign (or
      # only re-sorts on one dimension) cannot satisfy both orders.
      liked_user = user_fixture()
      liked_author = Pnyx.Authors.get_author!(liked_user.author_id)

      older_liked =
        Pnyx.OpinionsFixtures.opinion_fixture(%{
          author_id: liked_author.id,
          member: true,
          content: "olderlikedmarker",
          source_url: nil,
          likes_count: 5
        })

      {:ok, _} =
        Pnyx.Votes.create_vote(liked_user, %{
          statement_id: statement.id,
          author_id: liked_author.id,
          answer: :for,
          opinion_id: older_liked.id
        })

      Process.sleep(10)

      newest_user = user_fixture()
      newest_author = Pnyx.Authors.get_author!(newest_user.author_id)

      newer_unliked =
        Pnyx.OpinionsFixtures.opinion_fixture(%{
          author_id: newest_author.id,
          member: true,
          content: "newerunlikedmarker",
          source_url: nil,
          likes_count: 0
        })

      {:ok, _} =
        Pnyx.Votes.create_vote(newest_user, %{
          statement_id: statement.id,
          author_id: newest_author.id,
          answer: :for,
          opinion_id: newer_unliked.id
        })

      {:ok, view, html} = live(conn, ~p"/question/#{statement.public_number}")

      assert has_element?(view, "select[name='sort']")
      assert html =~ ~s(value="newest" selected)

      rows = for_column_text(html)

      assert marker_position(rows, "newerunlikedmarker") <
               marker_position(rows, "olderlikedmarker")

      html =
        view
        |> form("form[phx-change='set-comments-sort']", %{"sort" => "top"})
        |> render_change()

      assert html =~ ~s(value="top" selected)

      rows = for_column_text(html)

      assert marker_position(rows, "olderlikedmarker") <
               marker_position(rows, "newerunlikedmarker")

      # ...and switching back restores the recency order, so the row order is
      # driven by the selected sort rather than by insertion/likes alone.
      html =
        view
        |> form("form[phx-change='set-comments-sort']", %{"sort" => "newest"})
        |> render_change()

      rows = for_column_text(html)

      assert marker_position(rows, "newerunlikedmarker") <
               marker_position(rows, "olderlikedmarker")
    end

    # Rows are grouped by answer column; both fixtures answer :for, so the first
    # `ul` inside #statement-opinions is the list whose order the sort controls.
    # Sliced out of the html instead of parsing it so the head's JSON-LD blob
    # cannot contribute an earlier copy of either marker.
    defp for_column_text(html) do
      [_head, feed] = String.split(html, ~s(id="statement-opinions"), parts: 2)
      [_, first_list] = Regex.run(~r/<ul>(.*?)<\/ul>/s, feed)
      first_list
    end

    defp marker_position(text, marker) do
      case :binary.match(text, marker) do
        {position, _length} ->
          position

        :nomatch ->
          flunk("expected #{inspect(marker)} among rendered comments, got: #{inspect(text)}")
      end
    end
  end
end
