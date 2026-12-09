defmodule PnyxWeb.AdminLive.OperatorsTest do
  @moduledoc """
  The Operators page (owner ruling 2026-12-05): an operator declares the
  first operators in the deployment environment, and this page promotes and
  removes the role afterwards.
  """
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import ExUnit.CaptureLog

  alias Pnyx.Accounts
  alias Pnyx.Repo

  defp unconfirmed_operator!(orcid_id) do
    user = user_fixture(%{}, nil, false)
    user = Repo.update!(Ecto.Changeset.change(user, orcid_id: orcid_id))
    {:ok, operator} = Accounts.update_role(user, "admin")
    operator
  end

  describe "access control" do
    test "redirects a member home with an operator-needed flash", %{conn: conn} do
      conn = log_in_as_user(conn)

      assert {:error,
              {:redirect,
               %{to: "/", flash: %{"error" => "This surface requires an operator account."}}}} =
               live(conn, ~p"/admin/operators")
    end

    test "redirects an anonymous visitor to log in", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/log_in"}}} = live(conn, ~p"/admin/operators")
    end

    test "an operator renders the page", %{conn: conn} do
      operator = admin_fixture()
      conn = log_in_user(conn, operator)

      {:ok, _view, html} = live(conn, ~p"/admin/operators")

      assert html =~ "Operators"
      assert html =~ "Find a member"
      assert html =~ "Current operators"
      assert html =~ operator.email
      # The queue's display name (owner ruling 2026-12-08).
      assert html =~ "Uncategorized Questions →"
      refute html =~ "Uncategorized →"
    end
  end

  describe "the operator list" do
    setup %{conn: conn} do
      %{conn: log_in_as_admin(conn)}
    end

    test "shows name, email, sign-in provider and identifier, and confirmation state", %{
      conn: conn
    } do
      unconfirmed = unconfirmed_operator!("0000-0002-0000-0009")
      {:ok, view, _html} = live(conn, ~p"/admin/operators")

      assert has_element?(view, "#operator-#{unconfirmed.id}")
      assert has_element?(view, "#operator-#{unconfirmed.id}", "0000-0002-0000-0009")
      assert has_element?(view, "#operator-#{unconfirmed.id}", "Email not confirmed")
      refute has_element?(view, "#operator-#{unconfirmed.id}", "Email confirmed")

      # The legacy ORCID identity is shown as provider "orcid" plus the iD.
      assert has_element?(
               view,
               "#operator-identity-#{unconfirmed.id}",
               "orcid, 0000-0002-0000-0009"
             )

      confirmed = admin_fixture()
      {:ok, view, _html} = live(conn, ~p"/admin/operators")

      assert has_element?(view, "#operator-#{confirmed.id}", confirmed.email)
      assert has_element?(view, "#operator-#{confirmed.id}", "Email confirmed")
    end

    test "shows a non-orcid operator's provider and subject identifier", %{conn: conn} do
      operator = admin_fixture()

      operator =
        Repo.update!(Ecto.Changeset.change(operator, provider: "sso", provider_subject: "abc123"))

      {:ok, view, _html} = live(conn, ~p"/admin/operators")

      assert has_element?(view, "#operator-identity-#{operator.id}", "sso, abc123")
    end

    test "an operator with no sign-in identity says so", %{conn: conn} do
      operator = admin_fixture()
      {:ok, view, _html} = live(conn, ~p"/admin/operators")

      assert has_element?(
               view,
               "#operator-identity-#{operator.id}",
               "no sign-in identity on file"
             )
    end
  end

  describe "promoting and removing" do
    setup %{conn: conn} do
      operator = admin_fixture()
      %{conn: log_in_user(conn, operator), operator: operator}
    end

    test "an operator finds a member by name, email or ORCID iD and promotes them", %{
      conn: conn
    } do
      member = user_fixture(%{})
      name = Repo.preload(member, :author).author.name

      {:ok, view, _html} = live(conn, ~p"/admin/operators")

      for query <- [member.email, name] do
        view |> element("#operator-search-form") |> render_change(%{"query" => query})

        assert has_element?(view, "#operator-candidate-#{member.id}")
      end

      view |> element("#operator-search-form") |> render_change(%{"query" => member.email})
      view |> element("#promote-#{member.id}") |> render_click()

      assert Accounts.get_user!(member.id).role == "admin"
      assert render(view) =~ "Made #{member.email} an operator."

      {:ok, _view, html} = live(conn, ~p"/admin/operators")
      assert html =~ member.email
    end

    test "an operator searches by ORCID iD", %{conn: conn} do
      member = user_fixture(%{})
      orcid_id = "0000-0002-0000-0007"
      Repo.update!(Ecto.Changeset.change(member, orcid_id: orcid_id))

      {:ok, view, _html} = live(conn, ~p"/admin/operators")
      view |> element("#operator-search-form") |> render_change(%{"query" => orcid_id})

      assert has_element?(view, "#operator-candidate-#{member.id}")
    end

    test "a search that matches nobody says so", %{conn: conn} do
      _member = user_fixture(%{})

      {:ok, view, _html} = live(conn, ~p"/admin/operators")
      view |> element("#operator-search-form") |> render_change(%{"query" => "no-such-member"})

      assert render(view) =~ "No member matches that search."
    end

    test "the member search offers approved members only", %{conn: conn} do
      member = user_fixture(%{})
      waiting = user_fixture(%{})
      {:ok, _} = Accounts.update_role(waiting, "waiting_list")

      assert Enum.map(Accounts.search_members("example.com"), & &1.id) == [member.id]

      {:ok, view, _html} = live(conn, ~p"/admin/operators")
      view |> element("#operator-search-form") |> render_change(%{"query" => waiting.email})

      refute has_element?(view, "#operator-candidate-#{waiting.id}")
      assert render(view) =~ "No member matches that search."
    end

    test "a stale promote request for a waiting-list account shows the reason", %{conn: conn} do
      waiting = user_fixture(%{})
      {:ok, waiting} = Accounts.update_role(waiting, "waiting_list")

      {:ok, view, _html} = live(conn, ~p"/admin/operators")

      # The account is not offered, so a request for it can only be stale.
      refute has_element?(view, "#operator-candidate-#{waiting.id}")

      render_click(view, "promote", %{"id" => waiting.id})

      assert Accounts.get_user!(waiting.id).role == "waiting_list"
      assert render(view) =~ "That account is on the waiting list"
    end

    test "an operator removes another operator's role (added after the founding set)", %{
      conn: conn
    } do
      # A founding operator exists, but the target is not one.
      assert {:ok, :recorded} =
               Accounts.record_founding_operators([{"orcid", "0000-0002-0000-0050"}], :prod)

      removed = admin_fixture()
      removed = Repo.update!(Ecto.Changeset.change(removed, orcid_id: "0000-0002-0000-0051"))

      {:ok, view, _html} = live(conn, ~p"/admin/operators")
      assert has_element?(view, "#operator-#{removed.id}")
      assert has_element?(view, "#demote-#{removed.id}")

      view |> element("#demote-#{removed.id}") |> render_click()

      assert Accounts.get_user!(removed.id).role == "user"
      refute has_element?(view, "#operator-#{removed.id}")
      assert render(view) =~ "Removed the operator role from #{removed.email}."
    end

    test "a founding operator shows the reason and has no Remove control", %{conn: conn} do
      founding = unconfirmed_operator!("0000-0002-0000-0009")

      assert {:ok, :recorded} =
               Accounts.record_founding_operators([{"orcid", "0000-0002-0000-0009"}], :prod)

      {:ok, view, _html} = live(conn, ~p"/admin/operators")

      assert has_element?(view, "#operator-#{founding.id}")
      assert has_element?(view, "#founding-#{founding.id}", "cannot be removed")
      refute has_element?(view, "#demote-#{founding.id}")

      # The handler refuses the event even when it is sent directly.
      render_click(view, "demote", %{"id" => founding.id})

      assert Accounts.get_user!(founding.id).role == "admin"
      assert render(view) =~ "A founding operator cannot be removed."
    end

    test "a declared operator shows the reason and has no Remove control", %{conn: conn} do
      previous = System.get_env("OPERATOR_OIDC_IDS")
      System.put_env("OPERATOR_OIDC_IDS", "orcid, 0000-0002-0000-0060")

      on_exit(fn ->
        if previous,
          do: System.put_env("OPERATOR_OIDC_IDS", previous),
          else: System.delete_env("OPERATOR_OIDC_IDS")
      end)

      declared = unconfirmed_operator!("0000-0002-0000-0060")

      {:ok, view, _html} = live(conn, ~p"/admin/operators")

      assert has_element?(view, "#operator-#{declared.id}")
      assert has_element?(view, "#declared-#{declared.id}", "Declared in OPERATOR_OIDC_IDS")
      refute has_element?(view, "#demote-#{declared.id}")

      # The handler refuses the event even when it is sent directly.
      render_click(view, "demote", %{"id" => declared.id})

      assert Accounts.get_user!(declared.id).role == "admin"
      assert render(view) =~ "still declared in the deployment setting"
    end

    test "an operator cannot remove their own role", %{conn: conn, operator: operator} do
      {:ok, view, _html} = live(conn, ~p"/admin/operators")

      # The button is not offered for yourself, and the handler refuses the
      # event anyway.
      refute has_element?(view, "#demote-#{operator.id}")

      render_click(view, "demote", %{"id" => operator.id})

      assert Accounts.get_user!(operator.id).role == "admin"
      assert render(view) =~ "You cannot remove your own operator role."
    end
  end

  describe "context enforcement" do
    test "a member's direct call is refused and writes nothing" do
      member = user_fixture()
      target = user_fixture()
      operator = admin_fixture()

      assert {:error, :forbidden} = Accounts.promote_operator(member, target)
      assert Accounts.get_user!(target.id).role == "user"

      assert {:error, :forbidden} = Accounts.demote_operator(member, operator)
      assert Accounts.get_user!(operator.id).role == "admin"
    end

    test "an actor record that still says operator writes nothing once the stored row is a member" do
      actor = admin_fixture()
      member = user_fixture()

      # The caller keeps its old struct; the stored row is demoted first.
      assert actor.role == "admin"
      assert {:ok, _} = Accounts.update_role(actor, "user")

      assert {:error, :forbidden} = Accounts.promote_operator(actor, member)
      assert Accounts.get_user!(member.id).role == "user"

      target = admin_fixture()

      assert {:error, :forbidden} = Accounts.demote_operator(actor, target)
      assert Accounts.get_user!(target.id).role == "admin"
    end

    test "an operator cannot remove their own role through the context" do
      operator = admin_fixture()

      assert {:error, :self_demotion} = Accounts.demote_operator(operator, operator)
      assert Accounts.get_user!(operator.id).role == "admin"
    end

    test "an unknown target is refused" do
      operator = admin_fixture()

      assert {:error, :not_found} = Accounts.promote_operator(operator, nil)
      assert {:error, :not_found} = Accounts.demote_operator(operator, nil)
    end

    test "a blocked account cannot be promoted" do
      operator = admin_fixture()
      blocked = user_fixture()
      {:ok, blocked} = Accounts.update_role(blocked, "blocked")

      assert {:error, :role_not_eligible} = Accounts.promote_operator(operator, blocked)
      assert Accounts.get_user!(blocked.id).role == "blocked"
    end

    test "a waiting-list account cannot be promoted and keeps its stored role" do
      operator = admin_fixture()
      waiting = user_fixture()
      {:ok, waiting} = Accounts.update_role(waiting, "waiting_list")

      assert {:error, :waiting_list} = Accounts.promote_operator(operator, waiting)
      assert Accounts.get_user!(waiting.id).role == "waiting_list"

      # A stale caller struct cannot talk the context past the stored row:
      # the target is re-read, and the stored role is what decides.
      assert {:error, :waiting_list} =
               Accounts.promote_operator(operator, %{waiting | role: "user"})

      assert Accounts.get_user!(waiting.id).role == "waiting_list"
    end

    test "a removed operator's session no longer passes the operator plug" do
      operator = admin_fixture()
      removed = admin_fixture()
      token = Accounts.generate_user_session_token(removed)

      assert {:ok, _} = Accounts.demote_operator(operator, removed)

      conn =
        build_conn()
        |> init_test_session(%{user_token: token})
        |> get(~p"/admin/approvals")

      assert redirected_to(conn) == ~p"/log_in"
    end

    test "each change is logged with the acting operator" do
      operator = admin_fixture()
      member = user_fixture()

      # config/test.exs holds the Logger at :error; raise it for this one
      # assertion and restore it afterwards. The file is not async, so the
      # global level cannot disturb another test.
      previous_level = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: previous_level) end)

      log =
        capture_log(fn ->
          assert {:ok, promoted} = Accounts.promote_operator(operator, member)
          assert {:ok, _} = Accounts.demote_operator(operator, promoted)
        end)

      assert log =~ "Operator role granted for account #{member.id} by operator #{operator.id}"
      assert log =~ "Operator role revoked for account #{member.id} by operator #{operator.id}"
    end
  end
end
