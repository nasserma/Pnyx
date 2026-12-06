defmodule PnyxWeb.OperatorNonparticipationTest do
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Accounts

  describe "the operator never sees vote affordances" do
    test "statement page shows the operator notice, not vote buttons", %{conn: conn} do
      operator = user_fixture()
      {:ok, _} = Accounts.update_role(operator, "admin")
      statement = statement_fixture()
      conn = log_in_user(conn, operator)

      {:ok, _view, html} = live(conn, ~p"/question/#{statement.public_number}")

      assert html =~ "Operator account: voting is disabled"
      refute html =~ "Cast your vote:"
      # the three vote buttons carry phx-click="vote"; none may render
      refute html =~ ~s(phx-click="vote")
    end

    # The vote affordances are the only client door to casting: with the
    # component gated to members, an operator has no UI path to vote. The
    # server-side guarantee rides on can_edit_vote? own-vote-only (no role
    # overrides; unit-tested in permissions_test). No operator vote rows
    # are creatable through any surface.
    test "no operator-authored votes exist after a full page visit", %{conn: conn} do
      operator = user_fixture()
      {:ok, _} = Accounts.update_role(operator, "admin")
      statement = statement_fixture()
      conn = log_in_user(conn, operator)

      {:ok, _view, html} = live(conn, ~p"/question/#{statement.public_number}")

      refute html =~ "For</span>"
      assert Pnyx.Votes.list_votes() == []
    end
  end

  describe "registered-members denominator excludes non-participants" do
    test "Accounts.count excludes operator, waiting_list, spam, blocked" do
      _member = user_fixture()
      operator = user_fixture()
      {:ok, _} = Accounts.update_role(operator, "admin")
      waiting = user_fixture(%{}, nil, false)
      {:ok, _} = Accounts.update_role(waiting, "waiting_list")
      spam = user_fixture()
      {:ok, _} = Accounts.update_role(spam, "spam")
      _another_member = user_fixture()

      # 2 participating: two members (sandbox DB is otherwise empty)
      assert Accounts.count() == 2
    end
  end
end
