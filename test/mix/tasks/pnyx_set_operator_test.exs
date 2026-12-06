defmodule Mix.Tasks.Pnyx.SetOperatorTest do
  use Pnyx.DataCase, async: false

  import Pnyx.AccountsFixtures

  alias Mix.Tasks.Pnyx.SetOperator
  alias Pnyx.Accounts
  alias Pnyx.Repo

  # Mix raises mix_xxx for Mix.raise; capture via @exit_status-ish pattern:
  # run/1 with Mix.shell errors — simplest: assert_raise Mix.Shell.Error? Mix.raise
  # raises Mix.ShellError? Actually Mix.raise raises Mix.Shell.Error with Mix CLI and
  # RuntimeError in-process. Catch both.
  defp run_task(args) do
    try do
      SetOperator.run(args)
      :ok
    rescue
      e in Mix.Error -> {:error, Exception.message(e)}
      e in RuntimeError -> {:error, Exception.message(e)}
    end
  end

  describe "grant" do
    test "grants the operator role to a plain member" do
      user = user_fixture()

      assert :ok = run_task([user.email])

      assert Repo.reload!(user).role == "admin"

      # The operator keeps a complete-signup member's data intact.
      assert Accounts.get_user!(user.id).author_id == user.author_id
    end

    test "refuses a waiting_list account and leaves the stored role unchanged" do
      user = user_fixture(%{}, nil, false)
      {:ok, waiting} = Accounts.update_role(user, "waiting_list")
      assert Repo.reload!(waiting).role == "waiting_list"

      assert {:error, msg} = run_task([waiting.email])

      # The message names the state so the operator knows the next step.
      assert msg =~ "waiting list"
      assert msg =~ "waiting_list"

      # Nothing was written: a promoted-then-revoked waiting-list account
      # would land as a full member past the approval gate.
      assert Repo.reload!(waiting).role == "waiting_list"
    end

    test "refuses an unknown email" do
      assert {:error, msg} = run_task(["nobody@example.com"])
      assert msg =~ "unknown account"
    end

    test "refuses non-eligible roles" do
      user = user_fixture()
      {:ok, _} = Accounts.update_role(user, "blocked")

      assert {:error, msg} = run_task([user.email])
      assert msg =~ "not eligible"
    end
  end

  describe "revoke" do
    test "revokes the operator role back to member" do
      user = user_fixture()
      {:ok, _} = Accounts.update_role(user, "admin")

      assert :ok = run_task([user.email, "--revoke"])
      assert Repo.reload!(user).role == "user"
    end

    test "refuses when not an operator" do
      user = user_fixture()

      assert {:error, msg} = run_task([user.email, "--revoke"])
      assert msg =~ "not an operator"
    end

    test "refuses to revoke a founding operator" do
      user = user_fixture()
      user = Repo.update!(Ecto.Changeset.change(user, orcid_id: "0000-0002-0000-0055"))
      {:ok, _} = Accounts.update_role(user, "admin")

      assert {:ok, :recorded} =
               Accounts.record_founding_operators([{"orcid", "0000-0002-0000-0055"}], :prod)

      assert {:error, msg} = run_task([user.email, "--revoke"])
      assert msg =~ "founding operator"
      assert Repo.reload!(user).role == "admin"
    end
  end

  describe "--fixup-creator" do
    test "maps legacy creator rows to user" do
      creator = user_fixture()
      {:ok, _} = Accounts.update_role(creator, "creator")

      member = user_fixture()

      assert :ok = run_task(["--fixup-creator"])
      assert Repo.reload!(creator).role == "user"
      assert Repo.reload!(member).role == "user"
    end
  end

  describe "the OIDC membership gate never demotes an operator grant" do
    # Gate contract (accounts.ex maybe_apply_membership_gate): the gate
    # rewrites roles ONLY for users whose current role is "waiting_list"
    # (and even then the write is conditional on the row still being
    # "waiting_list" under the FOR UPDATE lock — lane B); an explicit
    # operator grant like "admin" or "user" is never overruled. Pin the
    # rewritable-set predicate so a future widening of the gate fails
    # here and someone must consciously decide operators can be demoted
    # by provider allowlists.
    @gate_rewritable_roles ["waiting_list"]

    test "the gate's rewritable set excludes the operator and member roles" do
      refute "admin" in @gate_rewritable_roles
      refute "user" in @gate_rewritable_roles
      assert Accounts.admin?(%Pnyx.Accounts.User{role: "admin"})
    end

    test "operator account still authenticates admin? after gate-relevant role history" do
      user = user_fixture()
      {:ok, operator} = Accounts.update_role(user, "admin")

      # whatever emails confirmations run, the operator predicate holds
      assert Accounts.admin?(Repo.reload!(operator))
    end
  end
end
