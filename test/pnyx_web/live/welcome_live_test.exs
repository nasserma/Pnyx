defmodule PnyxWeb.WelcomeLiveTest do
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures

  alias Pnyx.Accounts

  defp create_user(_) do
    current_user = user_fixture(%{}, %{name: "Someone"})
    %{current_user: current_user}
  end

  describe "Welcome" do
    setup [:create_user]

    test "Non-logged visitors can't load the page", %{conn: conn} do
      {:error,
       {:redirect, %{flash: %{"error" => "You must log in to access this page."}, to: "/log_in"}}} =
        live(conn, ~p"/welcome")
    end

    test "Logged users can load the page", %{conn: conn, current_user: current_user} do
      conn = log_in_user(conn, current_user)
      {:ok, _welcome_live, html} = live(conn, ~p"/welcome")
      assert html =~ "Welcome to Pnyx"
    end

    test "starting from the welcome page redirects home", %{conn: conn, current_user: _} do
      conn = log_in_as_user(conn)
      {:ok, welcome_live, _html} = live(conn, ~p"/welcome")

      {:error, {:redirect, %{to: "/"}}} =
        welcome_live
        |> form("#user-form")
        |> render_submit()
    end

    test "starting from the welcome page redirects to return_to when provided", %{conn: conn} do
      conn = log_in_as_user(conn)
      return_to = "/p/ai-alignment-public-deliberation"

      {:ok, welcome_live, _html} = live(conn, ~p"/welcome?#{%{return_to: return_to}}")

      {:error, {:redirect, %{to: ^return_to}}} =
        welcome_live
        |> form("#user-form")
        |> render_submit()
    end
  end
end
