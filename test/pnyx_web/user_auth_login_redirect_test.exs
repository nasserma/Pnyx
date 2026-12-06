defmodule PnyxWeb.UserAuth.LoginRedirectTest do
  use PnyxWeb.ConnCase, async: true

  alias Pnyx.Accounts
  alias Pnyx.AccountsFixtures
  alias Pnyx.Repo

  setup %{conn: conn} do
    %{conn: Phoenix.ConnTest.init_test_session(conn, %{})}
  end

  test "login honors user_return_to set during an unauthenticated flow" do
    user = AccountsFixtures.user_fixture() |> Repo.preload(:author)

    conn =
      setup_conn()
      |> Plug.Conn.put_session(:user_return_to, "/p/some-question")

    redirected = PnyxWeb.UserAuth.log_in_user(conn, user)
    assert Phoenix.ConnTest.redirected_to(redirected) == "/p/some-question"
  end

  test "login DROPS user_return_to stored by a previous identity's session" do
    ada = AccountsFixtures.user_fixture() |> Repo.preload(:author)
    operator = AccountsFixtures.user_fixture() |> Repo.preload(:author)

    # ada's session state: authenticated user_token + return_to from her flow
    conn =
      setup_conn()
      |> Plug.Conn.put_session(:user_token, Accounts.generate_user_session_token(ada))
      |> Plug.Conn.put_session(:user_return_to, "/p/ada-last-page")

    # operator logs in WITHOUT logout (account switch in the same session):
    # cross-identity return-to is dropped; operator goes home, not to ada's page.
    redirected = PnyxWeb.UserAuth.log_in_user(conn, operator)
    refute Phoenix.ConnTest.redirected_to(redirected) == "/p/ada-last-page"
    assert Phoenix.ConnTest.redirected_to(redirected) == "/"
  end

  test "login honors user_return_to for the SAME user re-authenticating" do
    ada = AccountsFixtures.user_fixture() |> Repo.preload(:author)

    conn =
      setup_conn()
      |> Plug.Conn.put_session(:user_token, Accounts.generate_user_session_token(ada))
      |> Plug.Conn.put_session(:user_return_to, "/p/ada-page-again")

    redirected = PnyxWeb.UserAuth.log_in_user(conn, Repo.reload!(ada))
    assert Phoenix.ConnTest.redirected_to(redirected) == "/p/ada-page-again"
  end

  defp setup_conn do
    Phoenix.ConnTest.build_conn()
    |> Phoenix.ConnTest.init_test_session(%{})
  end
end
