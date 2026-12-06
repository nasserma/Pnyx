defmodule PnyxWeb.PageController do
  use PnyxWeb, :controller

  alias Pnyx.Legal

  def terms(conn, _params) do
    render(conn, :terms,
      legal_host: Legal.host(),
      legal_contact: Legal.contact(),
      legal_jurisdiction: Legal.jurisdiction()
    )
  end

  def privacy_policy(conn, _params) do
    render(conn, :privacy_policy,
      legal_host: Legal.host(),
      legal_contact: Legal.contact(),
      legal_log_retention: Legal.log_retention_phrase(),
      legal_backup_retention: Legal.backup_retention_phrase()
    )
  end

  def about(conn, _params) do
    render(conn, :about,
      search: nil,
      search_tab: :quotes,
      halls: [],
      authors: [],
      statements: [],
      quotes: []
    )
  end

  def faq(conn, _params) do
    render(conn, :faq)
  end

  # The how-to page for signed-in members (owner ruling 2026-12-06). It is
  # mounted inside the content wall and is not an allowlisted door; see the
  # route comment in the router.
  def help(conn, _params) do
    render(conn, :help, page_title: "Help")
  end

  def redirect_to_questions(conn, _params) do
    conn
    |> redirect(to: ~p"/")
    |> halt()
  end

  def redirect_to_home(conn, _params) do
    conn
    |> redirect(to: ~p"/")
    |> halt()
  end

  # /delegations folded into the Profile page (owner decision 2026-10-02):
  # old links land on the member's own profile, which now carries the
  # delegation management section.
  def delegations_to_profile(conn, _params) do
    case conn.assigns[:current_user] do
      %{author: %{id: author_id}} when not is_nil(author_id) ->
        conn
        |> redirect(to: "/a/#{author_id}#my-delegation")
        |> halt()

      _ ->
        conn
        |> redirect(to: ~p"/log_in")
        |> halt()
    end
  end
end
