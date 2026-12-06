defmodule PnyxWeb.HelpPageTest do
  @moduledoc """
  The Help page (owner ruling 2026-12-06): the how-to text for a signed-in
  member. It sits behind the content wall; a signed-out visitor is sent to
  /log_in with /help kept as the return address.
  """
  use PnyxWeb.ConnCase, async: true

  @sections [
    "Signing in and joining",
    "Asking a question",
    "Voting and writing a position",
    "The voting period",
    "Delegation",
    "Your profile page",
    "Where to find held questions",
    "How to ask for help"
  ]

  test "a signed-in member sees the Help page and its sections", %{conn: conn} do
    conn = log_in_as_user(conn)
    conn = get(conn, ~p"/help")

    html = html_response(conn, 200)

    assert html =~ ~s(id="help-heading")
    assert html =~ "Help"

    for heading <- @sections do
      assert html =~ heading
    end

    assert html =~ "Email and account"
    assert html =~ "Held questions"
  end

  test "a signed-out visitor is sent to sign in and keeps /help as the return address", %{
    conn: conn
  } do
    conn = get(conn, ~p"/help")

    assert redirected_to(conn) == ~p"/log_in"
    assert get_session(conn, :user_return_to) == "/help"
  end
end
