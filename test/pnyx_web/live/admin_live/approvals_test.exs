defmodule PnyxWeb.AdminLive.ApprovalsTest do
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures

  alias Pnyx.Accounts
  alias Pnyx.Oidc
  alias PnyxWeb.AdminLive.Approvals

  defp waiting_list_user!(attrs \\ %{}) do
    user = user_fixture(attrs)
    {:ok, user} = Accounts.update_role(user, "waiting_list")
    user
  end

  # Invented identities: the author's name is what the page sorts and shows.
  defp waiting_member!(name) do
    user = user_fixture(%{}, %{name: name})
    {:ok, user} = Accounts.update_role(user, "waiting_list")
    user
  end

  defp approved_member!(name) do
    user = user_fixture(%{}, %{name: name})
    {:ok, user} = Accounts.update_role(user, "user")
    user
  end

  defp position_of(html, id) do
    {position, _length} = :binary.match(html, id)
    position
  end

  describe "access control" do
    test "redirects a member (authenticated) home with an operator-needed flash", %{conn: conn} do
      conn = log_in_as_user(conn)

      assert {:error,
              {:redirect,
               %{to: "/", flash: %{"error" => "This surface requires an operator account."}}}} =
               live(conn, ~p"/admin/approvals")
    end

    test "redirects an anonymous visitor to log in", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/log_in"}}} = live(conn, ~p"/admin/approvals")
    end

    test "an admin renders the worklist", %{conn: conn} do
      conn = log_in_as_admin(conn)
      {:ok, view, html} = live(conn, ~p"/admin/approvals")

      assert has_element?(view, "h1", "Membership")
      # The operator is the only account here, and an operator is a member:
      # nothing waits, and the member list carries the operator.
      assert html =~ "No accounts are waiting for approval."
      assert has_element?(view, "#membership-members")
      # The queue's display name (owner ruling 2026-12-08); the link keeps
      # its own page address.
      assert has_element?(view, "a[href='/admin/uncategorized']", "Uncategorized Questions →")
    end

    test "the uncategorized surface links to the approval worklist", %{conn: conn} do
      conn = log_in_as_admin(conn)
      {:ok, _view, html} = live(conn, ~p"/admin/uncategorized")

      assert html =~ "/admin/approvals"
    end
  end

  describe "the worklist" do
    setup %{conn: conn} do
      %{conn: log_in_as_admin(conn)}
    end

    test "lists waiting_list accounts with the matched-domain signal", %{conn: conn} do
      {:ok, _} =
        Oidc.create_provider(%{
          name: "worklist-idp",
          issuer: "https://sso.example.com",
          client_id: "abc",
          email_domains: ["example.com"]
        })

      {:ok, %{user: user}} =
        Accounts.oidc_register_user(
          %{"provider_subject" => "sub-worklist"},
          %{"name" => "Waiting Member"},
          Oidc.get_provider_by_name("worklist-idp"),
          nil
        )

      {:ok, user} =
        user
        |> Ecto.Changeset.change(email: "waiting@example.com")
        |> Pnyx.Repo.update()

      {:ok, view, html} = live(conn, ~p"/admin/approvals")

      assert html =~ "waiting@example.com"
      assert html =~ "Matched domain: example.com"
      assert has_element?(view, "#approval-#{user.id}")
      assert has_element?(view, "#approve-#{user.id}", "Approve")
    end

    test "shows the member's name and most recent employer beside the email", %{conn: conn} do
      {:ok, _} =
        Oidc.create_provider(%{
          name: "orcid",
          issuer: "https://orcid.org",
          client_id: "abc",
          provider_type: :orcid,
          email_domains: ["example.com"]
        })

      {:ok, %{user: user}} =
        Accounts.oidc_register_user(
          %{"provider_subject" => "0000-0002-1825-0097"},
          %{"name" => "Josiah Carberry"},
          Oidc.get_provider_by_name("orcid"),
          %{
            orcid_id: "0000-0002-1825-0097",
            employments: [
              %{
                "role-title" => "Professor",
                "start-date" => %{"year" => "2010"},
                "end-date" => %{"year" => "2014"},
                "organization" => %{"name" => "Earlier University"}
              },
              %{
                "role-title" => "Professor",
                "start-date" => %{"year" => "2015"},
                "end-date" => nil,
                "organization" => %{"name" => "Example University"}
              }
            ]
          }
        )

      {:ok, user} =
        user
        |> Ecto.Changeset.change(email: "sofia@example.com")
        |> Pnyx.Repo.update()

      {:ok, view, html} = live(conn, ~p"/admin/approvals")

      assert html =~ "sofia@example.com"
      assert has_element?(view, "#approval-name-#{user.id}", "Josiah Carberry")
      assert has_element?(view, "#approval-employer-#{user.id}", "Example University")
      refute html =~ "Earlier University"
    end

    test "a row with no known name or employer is unchanged", %{conn: conn} do
      {:ok, _} =
        Oidc.create_provider(%{
          name: "worklist-idp",
          issuer: "https://sso.example.com",
          client_id: "abc"
        })

      {:ok, %{user: user}} =
        Accounts.oidc_register_user(
          %{"provider_subject" => "sub-anon"},
          %{"name" => "Member"},
          Oidc.get_provider_by_name("worklist-idp"),
          nil
        )

      {:ok, user} =
        user
        |> Ecto.Changeset.change(email: "anon@example.com")
        |> Pnyx.Repo.update()

      {:ok, view, html} = live(conn, ~p"/admin/approvals")

      assert html =~ "anon@example.com"
      assert has_element?(view, "#approval-#{user.id}")
      refute has_element?(view, "#approval-identity-#{user.id}")
    end

    test "approve promotes waiting_list -> user and the member can then reach content",
         %{conn: conn} do
      user = waiting_list_user!()

      # Before approval the content wall sends the waiting_list member to the notice.
      pre_conn = log_in_user(build_conn(), user)
      assert redirected_to(get(pre_conn, ~p"/explore")) =~ "/waiting-list"

      {:ok, view, _html} = live(conn, ~p"/admin/approvals")

      html = view |> element("#approve-#{user.id}") |> render_click()
      assert html =~ "Approved"
      # The account stays on the page as a member, without the buttons.
      refute has_element?(view, "#approve-#{user.id}")
      assert has_element?(view, "#approval-status-#{user.id}", "Member")

      approved = Accounts.get_user!(user.id)
      assert approved.role == "user"
      refute Accounts.in_waiting_list?(approved)

      # The approved member now clears the content wall.
      post_conn = log_in_user(build_conn(), approved)
      assert html_response(get(post_conn, ~p"/explore"), 200)
    end

    # §7.1 (owner ruling 2026-10-13): deny = blocked, irreversible, no re-queue.
    test "deny marks the account blocked with no re-entry", %{conn: conn} do
      user = waiting_list_user!()

      {:ok, view, _html} = live(conn, ~p"/admin/approvals")

      html = view |> element("#deny-#{user.id}") |> render_click()
      assert html =~ "account blocked"
      refute has_element?(view, "#approval-#{user.id}")

      denied = Accounts.get_user!(user.id)
      assert denied.role == "blocked"

      # The blocked member is logged out by the wall (redirect to / + flash):
      post_conn = log_in_user(build_conn(), denied)
      assert redirected_to(get(post_conn, ~p"/explore")) =~ "/"

      # The denied account stays out of the registered-members denominator.
      refute Enum.any?(Accounts.list_waiting_list_users(), &(&1.id == denied.id))
    end

    test "a direct handle_event deny call from a non-operator is refused", %{conn: _conn} do
      target = waiting_list_user!()
      member = user_fixture()

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          current_user: member,
          flash: %{},
          waiting_list: [],
          count: 0,
          __changed__: %{}
        }
      }

      assert {:noreply, _socket} =
               Approvals.handle_event("deny", %{"id" => to_string(target.id)}, socket)

      denyed = Accounts.get_user!(target.id)
      # The handler enforces the role at the handler layer: no blocked write.
      assert denyed.role == "waiting_list"
    end

    # Standing rule for irreversible membership transitions: the handler
    # re-checks the account's state at the write, so approve or deny aimed at
    # an account that is not on the waiting list is a no-op — no role write
    # and, above all, no back door into the terminal `blocked` state.
    test "approve and deny against a non-waiting_list account are no-ops", %{conn: _conn} do
      admin = admin_fixture()
      member = user_fixture()
      original_role = member.role

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          current_user: admin,
          flash: %{},
          waiting_list: [],
          count: 0,
          __changed__: %{}
        }
      }

      assert {:noreply, after_approve} =
               Approvals.handle_event("approve", %{"id" => to_string(member.id)}, socket)

      assert after_approve.assigns.flash["error"] == "That account is not on the waiting list."
      assert Accounts.get_user!(member.id).role == original_role

      assert {:noreply, after_deny} =
               Approvals.handle_event("deny", %{"id" => to_string(member.id)}, socket)

      assert after_deny.assigns.flash["error"] == "That account is not on the waiting list."
      assert Accounts.get_user!(member.id).role == original_role
    end

    test "a direct handle_event call from a non-operator is refused", %{conn: _conn} do
      target = waiting_list_user!()
      member = user_fixture()

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          current_user: member,
          flash: %{},
          waiting_list: [],
          count: 0,
          __changed__: %{}
        }
      }

      assert {:noreply, _socket} =
               Approvals.handle_event("approve", %{"id" => to_string(target.id)}, socket)

      # The handler guard refused: the target is untouched.
      assert Accounts.get_user!(target.id).role == "waiting_list"
    end
  end
  # Owner instruction 2026-12-08: the page lists every account except a
  # blocked one, waiting accounts first, then the members in alphabetical
  # order. Alphabetic order is case-insensitive and follows the display
  # name where the account has one.
  describe "the membership list" do
    setup %{conn: conn} do
      %{conn: log_in_as_admin(conn)}
    end

    test "a waiting account is listed above an approved account whose name sorts earlier",
         %{conn: conn} do
      approved = approved_member!("Aaron Ashworth")
      waiting = waiting_member!("Zoe Zeller")

      {:ok, _view, html} = live(conn, ~p"/admin/approvals")

      assert position_of(html, "approval-#{waiting.id}") <
               position_of(html, "approval-#{approved.id}")

      assert position_of(html, "membership-waiting") < position_of(html, "membership-members")
    end

    test "the waiting group is alphabetical without regard to letter case", %{conn: conn} do
      lower = waiting_member!("alice Ashby")
      upper = waiting_member!("Zebra Zeller")

      {:ok, _view, html} = live(conn, ~p"/admin/approvals")

      # A byte comparison would put Zebra first; the page does not.
      assert position_of(html, "approval-#{lower.id}") < position_of(html, "approval-#{upper.id}")
    end

    test "an approved account is listed as a member with no approve or deny button", %{
      conn: conn
    } do
      member = approved_member!("Bella Bright")

      {:ok, view, _html} = live(conn, ~p"/admin/approvals")

      assert has_element?(view, "#approval-#{member.id}")
      assert has_element?(view, "#approval-status-#{member.id}", "Member")
      refute has_element?(view, "#approve-#{member.id}")
      refute has_element?(view, "#deny-#{member.id}")
    end

    test "a blocked account does not appear", %{conn: conn} do
      {:ok, blocked} = Accounts.update_role(user_fixture(), "blocked")

      {:ok, view, html} = live(conn, ~p"/admin/approvals")

      refute has_element?(view, "#approval-#{blocked.id}")
      refute html =~ blocked.email
    end

    test "the waiting count is the one the Admin page shows", %{conn: conn} do
      waiting_member!("Cara Croft")
      waiting_member!("Dana Doyle")
      approved_member!("Eli Eastman")

      {:ok, view, _html} = live(conn, ~p"/admin/approvals")
      assert Accounts.count_waiting_list_users() == 2
      assert view |> element("#membership-waiting-count") |> render() =~ "2"

      {:ok, admin_view, _html} = live(conn, ~p"/admin")

      [_, admin_number] =
        Regex.run(
          ~r/<span id="membership-approvals-count"[^>]*>\s*(\d+)\s*<\/span>/,
          admin_view |> render()
        )

      [_, page_number] =
        Regex.run(
          ~r/<span id="membership-waiting-count">\s*(\d+)\s*<\/span>/,
          view |> render()
        )

      assert admin_number == page_number
      assert page_number == "2"
    end

    test "an approve click moves the account into the alphabetical member list", %{conn: conn} do
      early = approved_member!("Bella Bright")
      waiting = waiting_member!("Abigail Ashby")

      {:ok, view, _html} = live(conn, ~p"/admin/approvals")

      assert has_element?(view, "#approve-#{waiting.id}")
      render_click(view, "approve", %{"id" => to_string(waiting.id)})

      html = render(view)
      assert html =~ "Approved"

      refute has_element?(view, "#approve-#{waiting.id}")
      refute has_element?(view, "#membership-waiting")
      assert has_element?(view, "#approval-status-#{waiting.id}", "Member")

      # Abigail sorts before Bella, and both sit in the member list.
      assert position_of(html, "membership-members") <
               position_of(html, "approval-#{waiting.id}")

      assert position_of(html, "approval-#{waiting.id}") <
               position_of(html, "approval-#{early.id}")

      assert Accounts.get_user!(waiting.id).role == "user"
    end
  end
end
