defmodule Pnyx.Accounts.PermissionsTest do
  use ExUnit.Case, async: true

  alias Pnyx.Accounts.Permissions
  alias Pnyx.Accounts.User

  defp user(attrs) do
    struct!(
      %User{
        role: "user",
        email: "member@example.com",
        email_confirmed_at: ~N[2026-01-01 00:00:00],
        hashed_password: "hashed"
      },
      attrs
    )
  end

  defp vote(attrs) do
    Map.merge(%{author_id: 1}, Map.new(attrs))
  end

  describe "can_create_statement?/1" do
    test "allows an ordinary confirmed member to open a question" do
      assert Permissions.can_create_statement?(user([]))
    end

    test "denies a member whose signup is not complete" do
      refute Permissions.can_create_statement?(user(email_confirmed_at: nil))
      refute Permissions.can_create_statement?(user(email: nil))
    end

    test "denies the waiting_list approval gate" do
      refute Permissions.can_create_statement?(user(role: "waiting_list"))
    end

    test "denies spam and blocked roles even with a confirmed email" do
      refute Permissions.can_create_statement?(user(role: "spam"))
      refute Permissions.can_create_statement?(user(role: "blocked"))
    end

    test "denies a nil user" do
      refute Permissions.can_create_statement?(nil)
    end
  end

  describe "the operator (admin) never participates in content" do
    test "cannot open a question" do
      refute Permissions.can_create_statement?(user(role: "admin"))
    end

    test "cannot add an opinion to a statement" do
      refute Permissions.can_add_opinion_to_statement?(user(role: "admin"))
    end

    test "cannot edit a member's statement" do
      refute Permissions.can_edit_statement?(%{user_id: 42}, user(role: "admin"))
    end

    test "cannot edit a member's opinion" do
      refute Permissions.can_edit_opinion?(%{user_id: 42}, user(role: "admin"))
    end

    test "cannot edit a member's vote" do
      refute Permissions.can_edit_vote?(vote(author_id: 42), user(role: "admin"))
    end

    test "configures halls: operator yes, everyone else no" do
      assert Permissions.can_create_hall?(user(role: "admin"))
      refute Permissions.can_create_hall?(user(role: "user"))
    end
  end

  describe "own-content-only rules for every role" do
    test "a member edits their own statement, never another member's" do
      assert Permissions.can_edit_statement?(%{user_id: 7}, user(id: 7))
      refute Permissions.can_edit_statement?(%{user_id: 7}, user(id: 8))
      refute Permissions.can_edit_statement?(%{user_id: 7}, user(id: 8, role: "admin"))
    end

    test "a member edits their own opinion, never another member's" do
      assert Permissions.can_edit_opinion?(%{user_id: 7}, user(id: 7))
      refute Permissions.can_edit_opinion?(%{user_id: 7}, user(id: 8))
      refute Permissions.can_edit_opinion?(%{user_id: 7}, user(id: 8, role: "admin"))
    end

    test "a member edits their own vote, never another member's" do
      assert Permissions.can_edit_vote?(vote(author_id: 7), user(author_id: 7, id: 7))
      refute Permissions.can_edit_vote?(vote(author_id: 7), user(author_id: 8, id: 8))
      refute Permissions.can_edit_vote?(vote(author_id: 7), user(author_id: 8, id: 8, role: "admin"))
    end
  end

  describe "can_add_opinion_to_statement?/1 (member position quotes)" do
    test "allows an ordinary confirmed member" do
      assert Permissions.can_add_opinion_to_statement?(user([]))
    end

    test "denies incomplete signup, waiting_list, gated roles, operator, and nil" do
      refute Permissions.can_add_opinion_to_statement?(user(email_confirmed_at: nil))
      refute Permissions.can_add_opinion_to_statement?(user(role: "waiting_list"))
      refute Permissions.can_add_opinion_to_statement?(user(role: "spam"))
      refute Permissions.can_add_opinion_to_statement?(user(role: "blocked"))
      refute Permissions.can_add_opinion_to_statement?(user(role: "admin"))
      refute Permissions.can_add_opinion_to_statement?(nil)
    end
  end

  describe "blocked?/1" do
    test "spam and blocked are blocked" do
      assert Permissions.blocked?(user(role: "spam"))
      assert Permissions.blocked?(user(role: "blocked"))
    end

    test "member, operator, and waiting_list are not blocked" do
      refute Permissions.blocked?(user([]))
      refute Permissions.blocked?(user(role: "admin"))
      refute Permissions.blocked?(user(role: "waiting_list"))
    end
  end
end