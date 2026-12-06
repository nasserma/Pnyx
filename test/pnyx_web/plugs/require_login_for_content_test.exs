defmodule PnyxWeb.Plugs.RequireLoginForContentTest do
  @moduledoc """
  Stage 4.1 — the auth wall. Anonymous is redirected to /log_in from every
  public member surface; the allowlisted doors (auth + legal + the
  informational pages /about, /faq, /contact) stay open;
  a logged-in `user` reaches content; a `waiting_list` member is logged in
  but sent to the notice page, not to /log_in.
  """
  use PnyxWeb.ConnCase, async: false

  import Mock
  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Accounts
  alias Pnyx.Oidc

  describe "anonymous is redirected to /log_in" do
    test "GET /question/:id", %{conn: conn} do
      statement = statement_fixture()

      assert conn |> get(~p"/question/#{statement.public_number}") |> redirected_to() == ~p"/log_in"
    end

    test "GET /", %{conn: conn} do
      assert conn |> get(~p"/") |> redirected_to() == ~p"/log_in"
    end

    test "GET /explore", %{conn: conn} do
      assert conn |> get(~p"/explore") |> redirected_to() == ~p"/log_in"
    end

    test "GET /help is not an allowlisted door", %{conn: conn} do
      # Help is a member page (owner ruling 2026-12-06): /about, /faq and
      # /contact stay open, /help does not.
      conn = get(conn, ~p"/help")

      assert redirected_to(conn) == ~p"/log_in"
      assert get_session(conn, :user_return_to) == "/help"
    end

    test "GET /a/:id", %{conn: conn} do
      author = author_fixture()

      assert conn |> get(~p"/a/#{author.id}") |> redirected_to() == ~p"/log_in"
    end

    test "GET /c/:id", %{conn: conn} do
      opinion = opinion_fixture()

      assert conn |> get(~p"/c/#{opinion.id}") |> redirected_to() == ~p"/log_in"
    end

    test "GET /h/:hall", %{conn: conn} do
      assert conn |> get(~p"/h/governance") |> redirected_to() == ~p"/log_in"
    end

    test "the wall stashes the attempted URL as :user_return_to", %{conn: conn} do
      statement = statement_fixture()

      conn = get(conn, ~p"/question/#{statement.public_number}")

      assert redirected_to(conn) == ~p"/log_in"
      assert get_session(conn, :user_return_to) == "/question/#{statement.public_number}"
    end

    test "the LiveView socket mount is guarded too", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/log_in"}}} = live(conn, ~p"/explore")
    end

    test "quotes.csv is gated", %{conn: conn} do
      statement = statement_fixture()

      assert conn
             |> get(~p"/question/#{statement.public_number}/quotes.csv")
             |> redirected_to() == ~p"/log_in"
    end
  end

  describe "allowlisted routes stay reachable while logged out" do
    # Closed-signup ruling 2026-10-04: /sign_up is retired; the door 404s.
    test "GET /sign_up is not a route", %{conn: conn} do
      assert conn |> get(~p"/sign_up") |> html_response(404)
    end

    test "GET /terms", %{conn: conn} do
      assert conn |> get(~p"/terms") |> html_response(200)
    end

    test "GET /privacy-policy", %{conn: conn} do
      assert conn |> get(~p"/privacy-policy") |> html_response(200)
    end

    test "GET /about and GET /faq (informational doors, owner decision 2026-11-15)", %{conn: conn} do
      assert conn |> get(~p"/about") |> html_response(200) =~ "About Pnyx"
      assert conn |> get(~p"/faq") |> html_response(200) =~ "Frequently asked questions"
    end

    test "GET /contact — the unconfigured-contact footer fallback (R-20)", %{conn: conn} do
      assert conn |> get(~p"/contact") |> html_response(200) =~ "Contact us"
      assert {:ok, _view, _html} = live(conn, ~p"/contact")
    end

    test "GET /auth/orcid is a 302 to the provider", %{conn: conn} do
      seed_orcid_provider!()

      with_mock(Oidc, [:passthrough], endpoints: fn _provider -> endpoints_ok() end) do
        conn = get(conn, ~p"/auth/orcid")

        assert redirected_to(conn) =~ "https://orcid.org/oauth/authorize"
      end
    end
  end

  describe "logged-in members" do
    test "a 'user' reaches content with a 200", %{conn: conn} do
      conn = log_in_as_user(conn)
      statement = statement_fixture()

      assert conn |> get(~p"/question/#{statement.public_number}") |> html_response(200)
    end

    test "a 'user' can mount the content LiveViews", %{conn: conn} do
      conn = log_in_as_user(conn)

      assert {:ok, _view, _html} = live(conn, ~p"/explore")
    end
  end

  describe "waiting_list members" do
    setup %{conn: conn} do
      user =
        user_fixture()
        |> then(fn user -> {:ok, updated} = Accounts.update_role(user, "waiting_list"); updated end)

      %{conn: log_in_user(conn, user), user: user}
    end

    test "are redirected to the notice page, not to /log_in", %{conn: conn} do
      statement = statement_fixture()

      conn = get(conn, ~p"/question/#{statement.public_number}")

      assert redirected_to(conn) == ~p"/waiting-list"
      refute redirected_to(conn) == ~p"/log_in"
    end

    test "the socket mount sends them to the notice too", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/waiting-list"}}} = live(conn, ~p"/explore")
    end

    test "the notice page renders the pending-approval copy", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/waiting-list")

      assert html =~ "Your membership is pending approval"
    end
  end

  defp seed_orcid_provider! do
    Pnyx.Repo.delete_all(Oidc.Provider)

    {:ok, _} =
      Oidc.create_provider(%{
        name: "orcid",
        issuer: "https://orcid.org",
        client_id: "test_client_id",
        client_secret_env: "ORCID_CLIENT_SECRET",
        scopes: ["/read-limited"],
        provider_type: :orcid,
        email_domains: ["campus.example"]
      })

    System.put_env("ORCID_CLIENT_SECRET", "test_secret")
    on_exit(fn -> System.delete_env("ORCID_CLIENT_SECRET") end)
  end

  defp endpoints_ok do
    {:ok,
     %{
       authorize: "https://orcid.org/oauth/authorize",
       token: "https://orcid.org/oauth/token",
       userinfo: nil
     }}
  end
end
