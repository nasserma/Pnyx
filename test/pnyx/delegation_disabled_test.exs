defmodule Pnyx.DelegationDisabledTest do
  @moduledoc """
  The `:delegation_enabled` feature flag (Wave 1 alpha).

  Off by default for the trial. With the flag off every delegation-named
  `handle_event/3` clause early-returns (no rows created or deleted), the
  context data layer refuses EVERY delegation write with
  `{:error, :delegation_disabled}` (R-14, 2026-11-15), the
  votes-layer delegated-vote synthesis/refresh paths no-op, and the
  presentation layer hides the delegation affordances. Voting and
  commenting keep working.

  `async: false`: these tests toggle a global application-env flag. The
  suite opts delegation ON in `test_helper.exs`, so the flag-off cases here
  flip it OFF explicitly and restore it after each test.
  """

  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Delegations
  alias Pnyx.PendingActions
  alias Pnyx.PendingActions.PendingRegistrationAction
  alias Pnyx.Votes
  alias Pnyx.Workers.RefreshAuthorStatementDelegatedVotesWorker
  alias PnyxWeb.AuthorLive.Show, as: AuthorShow
  alias PnyxWeb.OpinionLive.OpinionComponent
  alias PnyxWeb.OpinionLive.Show, as: OpinionShow
  alias PnyxWeb.StatementLive.VoteComponent

  defp set_flag(value) do
    Application.put_env(
      :pnyx,
      :feature_flags,
      Map.put(Application.get_env(:pnyx, :feature_flags, %{}), :delegation_enabled, value)
    )
  end

  # A bare socket carries only what a flag-off handler touch would need; the
  # guards short-circuit before any socket function runs.
  defp plain_socket(assigns), do: %{assigns: Map.put(assigns, :__changed__, %{})}

  setup do
    previous = Application.get_env(:pnyx, :feature_flags, %{})
    set_flag(false)
    on_exit(fn -> Application.put_env(:pnyx, :feature_flags, previous) end)
    :ok
  end

  describe "the flag default" do
    test "delegation_enabled is off in the package default" do
      refute Pnyx.FeatureFlags.default_flags()[:delegation_enabled]
    end
  end

  # The full guarded clause list, called directly with a socket that WOULD
  # write if the flag were on.
  describe "every delegation-named handler no-ops with the flag off" do
    test "AuthorLive.Show (remove-delegation x2, toggle-delegate x3)" do
      user = user_fixture()
      author = Pnyx.Authors.get_author!(user.author_id)
      delegate = author_fixture()

      # The context create refuses with the flag off (2026-11-08 fix), so the
      # setup row is written while the flag is briefly on, then the flag is
      # dropped back off for the handler assertions.
      set_flag(true)

      {:ok, _} =
        Delegations.create_delegation(%{deleguee_id: user.author_id, delegate_id: delegate.id})

      set_flag(false)

      # remove-delegation — own-profile write clause
      own = plain_socket(%{current_user: user, author: author})

      assert {:noreply, _} =
               AuthorShow.handle_event(
                 "remove-delegation",
                 %{"author_id" => to_string(delegate.id)},
                 own
               )

      assert Delegations.delegating?(user.author_id, delegate.id)

      # remove-delegation — deny fallback
      assert {:noreply, _} =
               AuthorShow.handle_event(
                 "remove-delegation",
                 %{},
                 plain_socket(%{current_user: user})
               )

      # toggle-delegate — delegating?: true (remove write)
      delegating = plain_socket(%{current_user: user, delegating?: true})

      assert {:noreply, _} =
               AuthorShow.handle_event(
                 "toggle-delegate",
                 %{"author_id" => to_string(delegate.id)},
                 delegating
               )

      assert Delegations.delegating?(user.author_id, delegate.id)

      # toggle-delegate — nil-user clause
      assert {:noreply, _} =
               AuthorShow.handle_event("toggle-delegate", %{}, plain_socket(%{current_user: nil}))

      # toggle-delegate — main create clause
      other = author_fixture()

      assert {:noreply, _} =
               AuthorShow.handle_event(
                 "toggle-delegate",
                 %{"author_id" => to_string(other.id)},
                 plain_socket(%{current_user: user, delegating?: false})
               )

      refute Delegations.delegating?(user.author_id, other.id)
    end

    test "OpinionComponent (add-delegation x2, remove-delegation)" do
      user = user_fixture()
      delegate = author_fixture()
      socket = plain_socket(%{current_user: user})

      assert {:noreply, _} =
               OpinionComponent.handle_event(
                 "add-delegation",
                 %{"author_id" => to_string(delegate.id)},
                 socket
               )

      refute Delegations.delegating?(user.author_id, delegate.id)

      # nil-user clause
      assert {:noreply, _} =
               OpinionComponent.handle_event(
                 "add-delegation",
                 %{},
                 plain_socket(%{current_user: nil})
               )

      # remove-delegation — the context create refuses with the flag off
      # (2026-11-08 fix), so the row is seeded with the flag briefly on.
      set_flag(true)

      {:ok, _} =
        Delegations.create_delegation(%{deleguee_id: user.author_id, delegate_id: delegate.id})

      set_flag(false)

      assert {:noreply, _} =
               OpinionComponent.handle_event(
                 "remove-delegation",
                 %{"author_id" => to_string(delegate.id)},
                 socket
               )

      assert Delegations.delegating?(user.author_id, delegate.id)
    end

    test "VoteComponent (add-delegation x2, remove-delegation x2)" do
      user = user_fixture()
      delegate = author_fixture()
      socket = plain_socket(%{current_user: user})

      assert {:noreply, _} =
               VoteComponent.handle_event(
                 "add-delegation",
                 %{"author_id" => to_string(delegate.id)},
                 socket
               )

      refute Delegations.delegating?(user.author_id, delegate.id)

      assert {:noreply, _} =
               VoteComponent.handle_event(
                 "add-delegation",
                 %{},
                 plain_socket(%{current_user: nil})
               )

      # The context create refuses with the flag off (2026-11-08 fix), so the
      # row is seeded with the flag briefly on.
      set_flag(true)

      {:ok, _} =
        Delegations.create_delegation(%{deleguee_id: user.author_id, delegate_id: delegate.id})

      set_flag(false)

      assert {:noreply, _} =
               VoteComponent.handle_event(
                 "remove-delegation",
                 %{"author_id" => to_string(delegate.id)},
                 socket
               )

      assert Delegations.delegating?(user.author_id, delegate.id)

      assert {:noreply, _} =
               VoteComponent.handle_event(
                 "remove-delegation",
                 %{},
                 plain_socket(%{current_user: nil})
               )
    end

    test "OpinionLive.Show (remove-delegation, add-delegation)" do
      user = user_fixture()
      delegate = author_fixture()
      opinion = opinion_fixture()
      socket = plain_socket(%{current_user: user, opinion: opinion})

      assert {:noreply, _} =
               OpinionShow.handle_event(
                 "add-delegation",
                 %{"author_id" => to_string(delegate.id)},
                 socket
               )

      refute Delegations.delegating?(user.author_id, delegate.id)

      # The context create refuses with the flag off (2026-11-08 fix), so the
      # row is seeded with the flag briefly on.
      set_flag(true)

      {:ok, _} =
        Delegations.create_delegation(%{deleguee_id: user.author_id, delegate_id: delegate.id})

      set_flag(false)

      assert {:noreply, _} =
               OpinionShow.handle_event(
                 "remove-delegation",
                 %{"author_id" => to_string(delegate.id)},
                 socket
               )

      assert Delegations.delegating?(user.author_id, delegate.id)
    end
  end

  # 2026-11-08 review fix (handler-AND-data-layer rule): the context writes
  # themselves refuse with the flag off, so no caller can mint or renew a
  # delegation while the feature is disabled.
  describe "the context writes refuse with the flag off" do
    test "create_delegation/1 and create_delegation/2 refuse" do
      user = user_fixture()
      delegate = author_fixture()

      assert {:error, :delegation_disabled} =
               Delegations.create_delegation(%{
                 deleguee_id: user.author_id,
                 delegate_id: delegate.id
               })

      assert {:error, :delegation_disabled} =
               Delegations.create_delegation(user, delegate.id)

      refute Delegations.delegating?(user.author_id, delegate.id)
      assert Delegations.delegate_ids_by_deleguee_id(user.author_id) == []
    end

    test "renew_delegation/2 refuses and does not re-stamp the row" do
      user = user_fixture()
      delegate = author_fixture()

      set_flag(true)

      {:ok, delegation} =
        Delegations.create_delegation(%{deleguee_id: user.author_id, delegate_id: delegate.id})

      set_flag(false)

      assert {:error, :delegation_disabled} =
               Delegations.renew_delegation(user, delegate.id)

      reloaded = Delegations.get_delegation!(delegation.id)
      assert reloaded.expires_at == delegation.expires_at
      assert DateTime.compare(reloaded.expires_at, DateTime.utc_now()) == :gt

      # The row stays active (it never lapsed), it just was not renewed.
      assert Delegations.delegate_ids_by_deleguee_id(user.author_id) == [delegate.id]
    end

    test "PendingActions.process_staged refuses the delegation branch and keeps the row staged" do
      user = user_fixture()
      delegate = author_fixture()

      assert {:error, :delegation_disabled} =
               PendingActions.process(user, %{
                 "delegate_ids" => [delegate.id],
                 "votes" => %{}
               })

      refute Delegations.delegating?(user.author_id, delegate.id)

      # The staged action is kept (rolled back, not deleted), so it can be
      # processed once delegation is enabled again.
      assert Pnyx.Repo.get_by(PendingRegistrationAction, user_id: user.id)
    end

    # E-7 (2026-11-08 adversarial review of c8ec8f2d): the delegation branch
    # used to run FIRST inside one `with`, so a delegation refusal
    # short-circuited the votes branch and then rolled the whole transaction
    # back — the member's staged DIRECT votes were discarded silently along
    # with the refused delegation. The votes now land independently; only the
    # delegation intent (and the row that carries it) stays staged.
    test "staged direct votes land while the refused delegation action stays staged" do
      user = user_fixture()
      delegate = author_fixture()
      statement = statement_fixture()

      payload = %{
        "delegate_ids" => [delegate.id],
        "votes" => %{
          to_string(statement.id) => %{"statement_id" => statement.id, "answer" => "for"}
        }
      }

      assert {:error, :delegation_disabled} = PendingActions.process(user, payload)

      # The direct vote is not held hostage by the delegation refusal.
      assert %{answer: :for, direct: true} =
               Votes.get_by(%{author_id: user.author_id, statement_id: statement.id})

      refute Delegations.delegating?(user.author_id, delegate.id)
      assert Pnyx.Repo.get_by(PendingRegistrationAction, user_id: user.id)

      # The retained row is a real retry path: with the flag back on, the
      # staged delegation lands (the applied votes were already stripped,
      # so nothing re-writes them) and the row is cleared.
      vote = Votes.get_by(%{author_id: user.author_id, statement_id: statement.id})
      set_flag(true)

      assert :ok = PendingActions.process_staged(user)

      assert Votes.get_by(%{author_id: user.author_id, statement_id: statement.id}).id == vote.id
      assert Delegations.delegating?(user.author_id, delegate.id)
      refute Pnyx.Repo.get_by(PendingRegistrationAction, user_id: user.id)
    end

    # R-5 (2026-11-15): a delegation refusal used to retain the ENTIRE
    # payload for the 24h TTL; every later login replayed its votes through
    # create_or_update, silently overwriting votes the member had since
    # changed directly. The retained row now strips the applied votes, so a
    # retry re-runs the delegation branch alone and the member's direct
    # change survives.
    test "a refused delegation strips the applied votes; a later retry never re-writes them" do
      user = user_fixture()
      delegate = author_fixture()
      statement = statement_fixture()

      payload = %{
        "delegate_ids" => [delegate.id],
        "votes" => %{
          to_string(statement.id) => %{"statement_id" => statement.id, "answer" => "for"}
        }
      }

      assert {:error, :delegation_disabled} = PendingActions.process(user, payload)

      # The staged vote landed...
      assert %{answer: :for, direct: true} =
               Votes.get_by(%{author_id: user.author_id, statement_id: statement.id})

      # ...and the retained row carries ONLY the unapplied delegation intent.
      staged = Pnyx.Repo.get_by(PendingRegistrationAction, user_id: user.id)
      assert staged.payload["delegate_ids"] == [delegate.id]
      assert staged.payload["votes"] == %{}

      # The member changes their vote directly.
      assert {:ok, _} =
               Votes.create_or_update(%{
                 statement_id: statement.id,
                 author_id: user.author_id,
                 user_id: user.id,
                 answer: :against,
                 direct: true
               })

      # A later retry (the next login, still with the flag off) refuses the
      # delegation again — and must NOT touch the member's direct vote.
      assert {:error, :delegation_disabled} = PendingActions.process_staged(user)

      assert %{answer: :against, direct: true} =
               Votes.get_by(%{author_id: user.author_id, statement_id: statement.id})

      assert Pnyx.Repo.get_by(PendingRegistrationAction, user_id: user.id)

      # Once the refusal is cleared, the delegation retry still works, the
      # row is cleared, and the member's direct vote is untouched.
      set_flag(true)

      assert :ok = PendingActions.process_staged(user)

      assert Delegations.delegating?(user.author_id, delegate.id)

      assert %{answer: :against, direct: true} =
               Votes.get_by(%{author_id: user.author_id, statement_id: statement.id})

      refute Pnyx.Repo.get_by(PendingRegistrationAction, user_id: user.id)
    end

    # R-14 (2026-11-15 review fix): the kill-switch is universal at the data
    # layer — the previously-ungated writes (scoped create, update, deletes)
    # refuse with the flag off too, so the flag-off posture "every delegation
    # write is refused" holds for direct context callers as well as handlers.
    test "create_statement_delegation/1 refuses with the flag off" do
      user = user_fixture()
      delegate = author_fixture()
      statement = statement_fixture()

      assert {:error, :delegation_disabled} =
               Delegations.create_statement_delegation(user, delegate.id, statement.id)

      assert {:error, :delegation_disabled} =
               Delegations.create_statement_delegation(%{
                 deleguee_id: user.author_id,
                 delegate_id: delegate.id,
                 statement_id: statement.id
               })

      refute Pnyx.Repo.get_by(Pnyx.Delegations.Delegation,
               deleguee_id: user.author_id,
               delegate_id: delegate.id,
               statement_id: statement.id
             )
    end

    test "update_delegation/2 refuses and does not re-stamp the row" do
      user = user_fixture()
      delegate = author_fixture()

      set_flag(true)

      {:ok, delegation} =
        Delegations.create_delegation(%{deleguee_id: user.author_id, delegate_id: delegate.id})

      set_flag(false)

      future = DateTime.add(DateTime.utc_now(), 30, :day) |> DateTime.truncate(:second)

      assert {:error, :delegation_disabled} =
               Delegations.update_delegation(delegation, %{expires_at: future})

      assert Delegations.get_delegation!(delegation.id).expires_at == delegation.expires_at
    end

    test "delete_delegation/1 refuses and the row survives" do
      user = user_fixture()
      delegate = author_fixture()

      set_flag(true)

      {:ok, delegation} =
        Delegations.create_delegation(%{deleguee_id: user.author_id, delegate_id: delegate.id})

      set_flag(false)

      assert {:error, :delegation_disabled} =
               Delegations.delete_delegation(%{
                 deleguee_id: user.author_id,
                 delegate_id: delegate.id
               })

      assert {:error, :delegation_disabled} = Delegations.delete_delegation(user, delegate.id)

      assert Delegations.get_delegation!(delegation.id)
      assert Delegations.delegating?(user.author_id, delegate.id)
    end

    test "delete_statement_delegation/1 refuses and the scoped row survives" do
      user = user_fixture()
      delegate = author_fixture()
      statement = statement_fixture()

      set_flag(true)

      {:ok, scoped} =
        Delegations.create_statement_delegation(%{
          deleguee_id: user.author_id,
          delegate_id: delegate.id,
          statement_id: statement.id
        })

      set_flag(false)

      assert {:error, :delegation_disabled} =
               Delegations.delete_statement_delegation(%{
                 deleguee_id: user.author_id,
                 delegate_id: delegate.id,
                 statement_id: statement.id
               })

      assert Delegations.get_delegation!(scoped.id).statement_id == statement.id
    end
  end

  describe "end-to-end and presentation with the flag off" do
    test "the real author-page event path is a no-op and the affordance is hidden",
         %{conn: conn} do
      user = user_fixture()
      conn = log_in_user(conn, user)
      delegate = author_fixture(%{name: "Hidden Delegate"})

      {:ok, view, _html} = live(conn, ~p"/a/#{delegate.id}")

      refute has_element?(view, "a[phx-click='toggle-delegate']")

      render_click(view, "toggle-delegate", %{"author_id" => to_string(delegate.id)})

      assert Delegations.delegate_ids_by_deleguee_id(user.author_id) == []
    end

    test "the owner's delegation section is hidden", %{conn: conn} do
      user = user_fixture()
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/a/#{user.author_id}")

      refute has_element?(view, "#my-delegation")
      refute has_element?(view, "#profile-delegates")
    end

    test "the delegates search tab is hidden on /explore", %{conn: conn} do
      conn = log_in_as_user(conn)

      {:ok, view, _html} = live(conn, ~p"/explore")

      refute has_element?(view, "a[phx-value-tab='delegates']")
    end
  end

  describe "the votes layer with the flag off" do
    test "the refresh worker no-ops instead of synthesizing a delegated vote" do
      deleguee = user_fixture()
      delegate = author_fixture()
      statement = statement_fixture()

      # The context create refuses with the flag off (2026-11-08 fix), so the
      # row is seeded with the flag briefly on.
      set_flag(true)

      {:ok, _} =
        Delegations.create_delegation(%{
          deleguee_id: deleguee.author_id,
          delegate_id: delegate.id
        })

      set_flag(false)

      {:ok, _} =
        Votes.create_vote(%{
          statement_id: statement.id,
          author_id: delegate.id,
          answer: :for,
          direct: true
        })

      assert :ok =
               RefreshAuthorStatementDelegatedVotesWorker.perform(%Oban.Job{
                 args: %{"author_id" => deleguee.author_id, "statement_id" => statement.id}
               })

      refute Votes.get_by(statement_id: statement.id, author_id: deleguee.author_id)
    end

    test "a direct vote still works with the flag off" do
      author = author_fixture()
      statement = statement_fixture()

      assert {:ok, vote} =
               Votes.create_or_update(%{
                 statement_id: statement.id,
                 author_id: author.id,
                 answer: :for,
                 direct: true
               })

      assert vote.answer == :for
      assert Votes.get_by(statement_id: statement.id, author_id: author.id).direct
    end

    test "a comment still works with the flag off" do
      opinion = opinion_fixture(%{content: "a comment while delegation is off"})
      assert opinion.content == "a comment while delegation is off"
    end
  end

  describe "with the flag on (representative paths)" do
    test "author toggle-delegate creates a delegation and the affordance renders",
         %{conn: conn} do
      set_flag(true)

      user = user_fixture()
      conn = log_in_user(conn, user)
      delegate = author_fixture(%{name: "Visible Delegate"})

      {:ok, view, _html} = live(conn, ~p"/a/#{delegate.id}")

      assert has_element?(view, "a[phx-click='toggle-delegate']")

      render_click(view, "toggle-delegate", %{"author_id" => to_string(delegate.id)})

      assert Delegations.delegating?(user.author_id, delegate.id)
    end

    test "the refresh worker synthesizes a delegated vote" do
      set_flag(true)

      deleguee = user_fixture()
      delegate = author_fixture()
      statement = statement_fixture()

      {:ok, _} =
        Delegations.create_delegation(%{
          deleguee_id: deleguee.author_id,
          delegate_id: delegate.id
        })

      {:ok, _} =
        Votes.create_vote(%{
          statement_id: statement.id,
          author_id: delegate.id,
          answer: :for,
          direct: true
        })

      assert :ok =
               RefreshAuthorStatementDelegatedVotesWorker.perform(%Oban.Job{
                 args: %{"author_id" => deleguee.author_id, "statement_id" => statement.id}
               })

      assert %{answer: :for, direct: false} =
               Votes.get_by(statement_id: statement.id, author_id: deleguee.author_id)
    end
  end
end
