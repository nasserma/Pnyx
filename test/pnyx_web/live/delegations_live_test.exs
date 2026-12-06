defmodule PnyxWeb.DelegationsLiveTest do
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.DelegationsFixtures

  alias Pnyx.Delegations

  # The Delegation page folded into the Profile page (owner decision
  # 2026-10-02): the standalone /delegations LiveView is retired and
  # /delegations redirects to the member's own profile section.

  describe "/delegations redirect" do
    test "non-logged visitors are redirected to the login page", %{conn: conn} do
      conn = get(conn, ~p"/delegations")

      assert redirected_to(conn) =~ "/log_in"
    end

    test "a logged-in member lands on their own profile delegation section", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      conn = get(conn, ~p"/delegations")

      assert redirected_to(conn) =~ "/a/#{current_user.author_id}#my-delegation"
    end
  end

  describe "Profile delegation section (my own profile only)" do
    test "lists the members the user delegates to, with remove buttons", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      delegate = author_fixture(%{name: "Delegate Leader"})

      other_author = author_fixture(%{name: "Someone Else"})

      delegation_fixture(%{deleguee_id: current_user.author_id, delegate_id: delegate.id})

      # A delegation that belongs to a different deleguee must not leak in.
      delegation_fixture(%{deleguee_id: other_author.id, delegate_id: delegate.id})

      {:ok, view, html} = live(conn, ~p"/a/#{current_user.author_id}")

      assert html =~ "Delegation"
      assert html =~ "Delegate Leader"

      assert has_element?(
               view,
               "#profile-delegate-#{delegate.id} button[phx-click='remove-delegation'][phx-value-author_id='#{delegate.id}']",
               "Remove"
             )
    end

    test "my-delegates section hidden from someone else's profile view", %{conn: conn} do
      owner = author_fixture(%{name: "Profile Owner", twitter_username: "profile_owner"})

      delegate = author_fixture(%{name: "Owner Delegate", twitter_username: "owner_delegate"})
      delegation_fixture(%{deleguee_id: owner.id, delegate_id: delegate.id})

      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      {:ok, _view, html} = live(conn, ~p"/a/#{owner.id}")

      refute html =~ "My delegates"
      refute html =~ "Who delegates to you"
    end

    test "renders both delegation directions with seeded delegations", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      # The delegation graph is one-level with R4 asceticism, so a two-cycle
      # (A -> B and B -> A) is rejected by the context. "Both directions" is
      # therefore seeded with a third member: the user votes through
      # `delegate`, and `delegator` votes through the user.
      delegate =
        author_fixture(%{
          name: "Leader I Vote Through",
          twitter_username: "leader_i_vote_through"
        })

      delegator =
        author_fixture(%{
          name: "Member Who Votes Through Me",
          twitter_username: "member_who_votes_through_me"
        })

      delegation_fixture(%{deleguee_id: current_user.author_id, delegate_id: delegate.id})
      delegation_fixture(%{deleguee_id: delegator.id, delegate_id: current_user.author_id})

      {:ok, view, html} = live(conn, ~p"/a/#{current_user.author_id}")

      assert html =~ "My delegates"
      assert has_element?(view, "#profile-delegate-#{delegate.id}", "Leader I Vote Through")

      # Who delegates to you, linking to the delegator's page.
      assert html =~ "Who delegates to you"

      assert has_element?(
               view,
               "#delegators a[href='/x/member_who_votes_through_me']",
               "Member Who Votes Through Me"
             )
    end

    test "hides the delegators subsection when nobody delegates to the user", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      delegate = author_fixture(%{name: "Sole Delegate"})
      delegation_fixture(%{deleguee_id: current_user.author_id, delegate_id: delegate.id})

      {:ok, view, _html} = live(conn, ~p"/a/#{current_user.author_id}")

      refute has_element?(view, "#delegators")

      # The outgoing direction still renders.
      assert has_element?(view, "#profile-delegate-#{delegate.id}", "Sole Delegate")
    end

    # P2-9: standing rows carry expiry; the section shows the renewal term
    # and a Renew control, and renewing resets the 4-month term.
    test "my-delegates shows the expiry and Renew resets the term", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      delegate = author_fixture(%{name: "Renewable Delegate"})

      delegation =
        delegation_fixture(%{deleguee_id: current_user.author_id, delegate_id: delegate.id})

      # the fixture's fresh row has an expiry ~4 months out
      assert delegation.expires_at != nil

      {:ok, view, _html} = live(conn, ~p"/a/#{current_user.author_id}")

      # expiry rendered
      assert has_element?(view, "[data-testid='my-delegate-expiry']")
      # Renew button present and works
      html =
        view
        |> element("button[phx-click='renew-delegation'][phx-value-author_id='#{delegate.id}']")
        |> render_click()

      assert html =~ "Delegation renewed for another 4 months."

      renewed =
        Delegations.list_delegations_with_expiry(current_user.author_id)
        |> Enum.find(&(&1.delegate_id == delegate.id))

      assert DateTime.compare(renewed.expires_at, delegation.expires_at) in [:gt, :eq]
      assert renewed.active
    end

    # Lane D P2-8: the profile "My delegates" section is the STANDING list. A
    # question-scoped row surfaces in its own question page control, not here.
    test "my-delegates list is standing-only: a question-scoped row is not listed", %{
      conn: conn
    } do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      standing_delegate = author_fixture(%{name: "Standing Delegate"})

      delegation_fixture(%{
        deleguee_id: current_user.author_id,
        delegate_id: standing_delegate.id
      })

      scoped_delegate = author_fixture(%{name: "Scoped Delegate"})

      statement_delegation_fixture(%{
        deleguee_id: current_user.author_id,
        delegate_id: scoped_delegate.id
      })

      {:ok, view, _html} = live(conn, ~p"/a/#{current_user.author_id}")

      assert has_element?(view, "#profile-delegate-#{standing_delegate.id}", "Standing Delegate")
      refute has_element?(view, "#profile-delegate-#{scoped_delegate.id}")
    end

    # 2026-11-08 review fix: a LAPSED standing row lists on the profile (the
    # member-guide promise: the row stays so the member can renew it), with a
    # lapsed marker — and the Renew control next to it revives the delegation.
    test "my-delegates lists a lapsed row with the lapsed marker, and Renew revives it", %{
      conn: conn
    } do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      delegate = author_fixture(%{name: "Lapsed Delegate"})

      delegation =
        delegation_fixture(%{deleguee_id: current_user.author_id, delegate_id: delegate.id})

      assert delegation.expires_at != nil

      # Time passes: the row lapses in place (weight stops pulling).
      {:ok, _} =
        Pnyx.Repo.update(
          Ecto.Changeset.change(delegation,
            expires_at: DateTime.add(DateTime.utc_now(), -5, :day) |> DateTime.truncate(:second)
          )
        )

      assert Delegations.delegate_ids_by_deleguee_id(current_user.author_id) == []

      {:ok, view, _html} = live(conn, ~p"/a/#{current_user.author_id}")

      # The lapsed row is LISTED, with the lapsed marker instead of a
      # future-dated "until" line.
      assert has_element?(view, "#profile-delegate-#{delegate.id}", "Lapsed Delegate")

      assert has_element?(
               view,
               "#profile-delegate-#{delegate.id} [data-testid='my-delegate-expiry']",
               ~r/lapsed/
             )

      # Renew works on the lapsed row: the delegation is active again.
      html =
        view
        |> element("button[phx-click='renew-delegation'][phx-value-author_id='#{delegate.id}']")
        |> render_click()

      assert html =~ "Delegation renewed for another 4 months."
      assert Delegations.delegate_ids_by_deleguee_id(current_user.author_id) == [delegate.id]
    end

    # E-6 (2026-11-08 adversarial review of c8ec8f2d): the profile renders Renew
    # for EVERY expiry-bearing row, a LAPSED one included. Pressing it after the
    # member re-delegated to someone else used to revive the lapsed row and
    # leave two active standing delegations. The context now refuses; the page
    # reports an error instead of the success flash and the member keeps their
    # single current delegate. R-3 (2026-11-15): a fresh create supersedes the
    # whole trail, so the lapsed+active pair is seeded as LEGACY data — the
    # active row via the fixture, the lapsed row directly.
    test "Renew on a lapsed row is refused while another active row exists", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      old_delegate = author_fixture(%{name: "Old Delegate"})
      new_delegate = author_fixture(%{name: "New Delegate"})

      delegation_fixture(%{deleguee_id: current_user.author_id, delegate_id: new_delegate.id})

      # A lapsed row to the older delegate — the pre-R-3 renewal-trail shape.
      Pnyx.Repo.insert!(
        Pnyx.Delegations.Delegation.changeset(
          %Pnyx.Delegations.Delegation{},
          %{
            deleguee_id: current_user.author_id,
            delegate_id: old_delegate.id,
            expires_at: DateTime.add(DateTime.utc_now(), -5, :day) |> DateTime.truncate(:second)
          }
        )
      )

      {:ok, view, _html} = live(conn, ~p"/a/#{current_user.author_id}")

      html =
        view
        |> element(
          "button[phx-click='renew-delegation'][phx-value-author_id='#{old_delegate.id}']"
        )
        |> render_click()

      refute html =~ "Delegation renewed for another 4 months."

      active_delegate_ids =
        Delegations.list_standing_delegations_with_expiry(current_user.author_id)
        |> Enum.filter(& &1.active)
        |> Enum.map(& &1.delegate_id)

      assert active_delegate_ids == [new_delegate.id]
    end

    test "empty state when the user has neither direction", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      {:ok, view, html} = live(conn, ~p"/a/#{current_user.author_id}")

      assert html =~ "You have not delegated to anyone yet."
      refute has_element?(view, "#profile-delegates")
      refute has_element?(view, "#delegators")
    end

    test "warns with the incoming headcount when others delegate to the user (R4)", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      delegator = author_fixture(%{name: "Cancelled Delegator"})
      delegation_fixture(%{deleguee_id: delegator.id, delegate_id: current_user.author_id})

      {:ok, view, html} = live(conn, ~p"/a/#{current_user.author_id}")

      assert has_element?(
               view,
               "#incoming-cancel-warning",
               "Delegating will cancel the 1 person who delegated to you."
             )

      assert html =~ "Delegating will cancel the 1 person who delegated to you."
    end

    test "shows no cancel warning when nobody delegates to the user", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      delegate = author_fixture(%{name: "Sole Delegate"})
      delegation_fixture(%{deleguee_id: current_user.author_id, delegate_id: delegate.id})

      {:ok, view, _html} = live(conn, ~p"/a/#{current_user.author_id}")

      refute has_element?(view, "#incoming-cancel-warning")
    end

    test "the cancel warning counts every incoming delegation", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      first_delegator = author_fixture(%{name: "First Delegator"})
      second_delegator = author_fixture(%{name: "Second Delegator"})

      delegation_fixture(%{deleguee_id: first_delegator.id, delegate_id: current_user.author_id})
      delegation_fixture(%{deleguee_id: second_delegator.id, delegate_id: current_user.author_id})

      {:ok, view, _html} = live(conn, ~p"/a/#{current_user.author_id}")

      assert has_element?(
               view,
               "#incoming-cancel-warning",
               "Delegating will cancel the 2 people who delegated to you."
             )
    end

    test "removing a delegate deletes the delegation through the real path", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      delegate = author_fixture(%{name: "Removable Delegate"})

      delegation_fixture(%{deleguee_id: current_user.author_id, delegate_id: delegate.id})

      {:ok, view, _html} = live(conn, ~p"/a/#{current_user.author_id}")

      html =
        view
        |> element("button[phx-click='remove-delegation'][phx-value-author_id='#{delegate.id}']")
        |> render_click()

      assert html =~ "Delegate removed."
      refute has_element?(view, "#profile-delegate-#{delegate.id}")

      assert Delegations.delegate_ids_by_deleguee_id(current_user.author_id) == []
      assert Delegations.delegating?(current_user.author_id, delegate.id) == false
    end

    test "a second remove click is idempotent and does not crash", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      delegate = author_fixture(%{name: "Double Clicked Delegate"})

      delegation_fixture(%{deleguee_id: current_user.author_id, delegate_id: delegate.id})

      {:ok, view, _html} = live(conn, ~p"/a/#{current_user.author_id}")

      # First click deletes the delegation.
      view
      |> element("button[phx-click='remove-delegation'][phx-value-author_id='#{delegate.id}']")
      |> render_click()

      assert Delegations.delegate_ids_by_deleguee_id(current_user.author_id) == []

      # A racing double-click replays the event; the context returns
      # {:ok, :not_found} and the handler must handle it without erroring.
      html = render_click(view, "remove-delegation", %{"author_id" => to_string(delegate.id)})

      assert html =~ "Delegate removed."
      refute html =~ "Error deleting delegation."
      refute has_element?(view, "#profile-delegate-#{delegate.id}")
      assert Delegations.delegate_ids_by_deleguee_id(current_user.author_id) == []
    end
  end

  describe "Author page delegators section (public, opt-in transparency)" do
    test "author page renders the members who delegate to the author", %{conn: conn} do
      conn = log_in_as_user(conn)
      delegate = author_fixture(%{name: "Delegate Target", twitter_username: "delegate_target"})

      delegator =
        author_fixture(%{
          name: "Transparent Delegator",
          twitter_username: "transparent_delegator"
        })

      delegation_fixture(%{deleguee_id: delegator.id, delegate_id: delegate.id})

      {:ok, view, html} = live(conn, ~p"/x/delegate_target")

      assert html =~ "Who delegates to Delegate Target"

      assert has_element?(
               view,
               "#delegators a[href='/x/transparent_delegator']",
               "Transparent Delegator"
             )
    end

    test "author page omits the section when nobody delegates to the author", %{conn: conn} do
      conn = log_in_as_user(conn)
      author = author_fixture(%{name: "Lonely Author", twitter_username: "lonely_author"})

      {:ok, view, _html} = live(conn, ~p"/x/#{author.twitter_username}")

      refute has_element?(view, "#delegators")
    end
  end
end
