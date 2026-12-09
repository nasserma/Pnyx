defmodule PnyxWeb.Plugs.RequireLoginForContent do
  @moduledoc """
  The content wall (Stage 4.1).

  Every member surface — questions, quotes, authors, comments, the front
  page and the CSV download — is behind a login. This plug is the single
  choke point for that posture: it is piped once per public browser scope,
  never per route.

  Gating is on SESSION LOGIN only. It deliberately does not reuse
  `redirect_to_user_registration_if_email_unconfirmed/2`: that gate
  redirects registered-but-unconfirmed users to confirmation, and running
  it here would loop the wall against the confirmation pages. It also
  plugs AFTER `UserAuth.reject_blocked_user/2` (already in `:browser`), so
  `spam`/`blocked` users are already logged out and halted by the time we
  run and never reach a content route.

  Roles:

    * anonymous — redirected to `/log_in`, with the current URL stashed in
      the session as `:user_return_to` (via `PnyxWeb.ReturnTo`).
    * `waiting_list` — may authenticate, but is NOT authorized for
      content: redirected to the waiting-list notice (`/waiting-list`),
      not to `/log_in`. They are logged in already.
    * any other present member role (`user`) — allowed
      through.
    * the operator (`admin`) — allowed through the wall like members,
      but content-authoring predicates downstream deny participation.
      The wall checks identity, not participation policy.

  The allowlist is a plain path-prefix match (no regex) covering the
  doors a logged-out visitor must be able to reach: the auth routes,
  the legal pages, and the informational pages — `/about`, `/faq` and
  `/contact` (owner decision 2026-11-15 + R-20: the anonymous nav links
  and the unconfigured-contact footer link must not be dead ends).
  Static assets and images are served by `Plug.Static` at
  the endpoint, before the router, so they never reach this plug (see
  `PnyxWeb.Endpoint` / `PnyxWeb.static_paths/0`).
  """

  use PnyxWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller, only: [current_path: 1, put_flash: 3, redirect: 2]

  alias Pnyx.Accounts
  alias Pnyx.Accounts.User
  alias PnyxWeb.ReturnTo

  @allow_prefixes [
    "/log_in",
    "/users/confirm",
    "/auth/",
    "/terms",
    "/privacy-policy",
    # Informational doors (owner decision 2026-11-15, R-20): /about and
    # /faq are the anonymous nav links, and /contact is where the footer
    # points when no LEGAL_CONTACT address is configured — none of them
    # may be a logged-out dead end.
    "/about",
    "/faq",
    "/contact",
    # The app descriptor: the Pnyx Participate app reads it from an
    # unauthenticated first open, so the wall must not bounce it.
    "/manifest.webmanifest",
    # An incomplete provider account (no confirmed email yet) is sent to the
    # completion surface by the browser pipeline; the wall must not bounce it
    # to the waiting-list notice on the way.
    "/account-completion",
    # The wall's own waiting-list destination must be reachable, or a
    # waiting_list user would bounce between the wall and the notice.
    "/waiting-list"
  ]

  def init(opts), do: opts

  def call(conn, _opts) do
    path = URI.parse(current_path(conn)).path

    cond do
      allowed?(path) ->
        conn

      admin_edit_path?(path) ->
        require_authenticated(conn)

      is_nil(conn.assigns[:current_user]) ->
        redirect_to_login(conn)

      Accounts.in_waiting_list?(conn.assigns[:current_user]) ->
        redirect_to_waiting_list(conn)

      true ->
        conn
    end
  end

  # The EDIT paths (/question/:id/edit, /question/:id/show/edit) share the public
  # content live_session — they patch from a show page — and the route
  # has no per-route gate, so the wall re-checks membership here at
  # mount time. Any authenticated member may reach edit for THEIR OWN
  # statement; the can_edit_statement? predicate inside the LiveView
  # denies everyone else (operator included). Author-edit routes are
  # retired with the author-management surface (C4).
  defp admin_edit_path?(path) do
    String.starts_with?(path, "/question/") and
      (String.ends_with?(path, "/edit") or String.contains?(path, "/show/edit"))
  end

  defp require_authenticated(conn) do
    user = conn.assigns[:current_user]

    cond do
      is_nil(user) ->
        redirect_to_login(conn)

      Accounts.in_waiting_list?(user) ->
        redirect_to_waiting_list(conn)

      true ->
        conn
    end
  end

  defp allowed?(path) do
    Enum.any?(@allow_prefixes, fn prefix -> String.starts_with?(path, prefix) end)
  end

  defp redirect_to_login(conn) do
    conn
    |> put_session(:user_return_to, ReturnTo.from_url(current_path(conn)))
    |> redirect(to: ~p"/log_in")
    |> halt()
  end

  defp redirect_to_waiting_list(conn) do
    conn
    |> put_flash(:info, "Your membership is pending approval")
    |> redirect(to: ~p"/waiting-list")
    |> halt()
  end

  @doc false
  def waiting_list?(%User{} = user), do: Accounts.in_waiting_list?(user)
  def waiting_list?(_), do: false
end
