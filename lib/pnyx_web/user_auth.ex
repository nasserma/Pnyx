defmodule PnyxWeb.UserAuth do
  @moduledoc """
  Provides functions for authenticating users.
  """
  use PnyxWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Pnyx.Accounts
  alias PnyxWeb.ReturnTo

  # Make the remember me cookie valid for 60 days.
  # If you want bump or reduce this value, also change
  # the token expiry itself in UserToken.
  @max_age 60 * 60 * 24 * 60
  @remember_me_cookie "_pnyx_web_user_remember_me"
  # `secure` is prod-only (PnyxWeb.CookieSecurity): dev serves plain
  # HTTP on the LAN and must keep issuing cookies without it.
  @remember_me_options [
    sign: true,
    max_age: @max_age,
    same_site: "Lax",
    secure: PnyxWeb.CookieSecurity.secure_cookies?()
  ]

  @doc """
  Logs the user in.

  It renews the session ID and clears the whole session
  to avoid fixation attacks. See the renew_session
  function to customize this behaviour.

  It also sets a `:live_socket_id` key in the session,
  so LiveView sessions are identified and automatically
  disconnected on log out. The line can be safely removed
  if you are not using LiveView.
  """
  def log_in_user(conn, user, params \\ %{}) do
    user_return_to = safe_return_to(conn, user)

    conn
    |> log_in_user_without_redirect(user, params)
    |> redirect(to: user_return_to || signed_in_path(conn))
  end

  # The stored return-to is honored only when it belongs to THIS user's own
  # login flow. A session that was authenticated as ANOTHER user (account
  # switch without logout) carries that user's stored destination — honoring
  # it lands the new identity on the previous identity's page (observed in
  # the 2026-10-05 walkthrough: operator login landed on Ada's last page).
  # Same-user return-to (e.g. re-login after token expiry) still works.
  defp safe_return_to(conn, user) do
    return_to = get_session(conn, :user_return_to)
    previous_token = get_session(conn, :user_token)

    cond do
      is_nil(return_to) ->
        nil

      is_nil(previous_token) ->
        # No prior identity: fresh unauthenticated flow, honor it.
        return_to

      previous_identity = Accounts.get_user_by_session_token(previous_token) ->
        if previous_identity.id == user.id, do: return_to, else: nil

      true ->
        nil
    end
  end

  def log_in_user_without_redirect(conn, user, params \\ %{}) do
    token = Accounts.generate_user_session_token(user)

    conn
    |> renew_session()
    |> put_token_in_session(token)
    |> maybe_write_remember_me_cookie(token, params)
  end

  defp maybe_write_remember_me_cookie(conn, token, %{"remember_me" => "true"}) do
    put_resp_cookie(conn, @remember_me_cookie, token, @remember_me_options)
  end

  defp maybe_write_remember_me_cookie(conn, _token, _params) do
    conn
  end

  # This function renews the session ID and erases the whole
  # session to avoid fixation attacks. If there is any data
  # in the session you may want to preserve after log in/log out,
  # you must explicitly fetch the session data before clearing
  # and then immediately set it after clearing, for example:
  #
  #     defp renew_session(conn) do
  #       preferred_locale = get_session(conn, :preferred_locale)
  #
  #       conn
  #       |> configure_session(renew: true)
  #       |> clear_session()
  #       |> put_session(:preferred_locale, preferred_locale)
  #     end
  #
  defp renew_session(conn) do
    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  @doc """
  Logs the user out.

  It clears all session data for safety. See renew_session.
  """
  def log_out_user(conn) do
    user_token = get_session(conn, :user_token)
    user_token && Accounts.delete_user_session_token(user_token)

    if live_socket_id = get_session(conn, :live_socket_id) do
      PnyxWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    conn
    |> renew_session()
    |> delete_resp_cookie(@remember_me_cookie)
    |> redirect(to: ~p"/")
  end

  @doc """
  Authenticates the user by looking into the session
  and remember me token.
  """
  def fetch_current_user(conn, _opts) do
    {user_token, conn} = ensure_user_token(conn)
    user = user_token && Accounts.get_user_by_session_token(user_token)
    assign(conn, :current_user, user)
  end

  # Blocked-role logout flash — the configured-contact pattern (no
  # pnyx.local placeholder; contact lines render from LEGAL_CONTACT).
  defp blocked_account_flash do
    if Pnyx.Legal.contact_configured?() do
      "Your account has been blocked by the instance operators. If you believe this is a mistake, contact #{Pnyx.Legal.contact()}."
    else
      "Your account has been blocked by the instance operators. If you believe this is a mistake, contact the instance administrator."
    end
  end

  def reject_blocked_user(conn, _opts) do
    user = conn.assigns[:current_user]

    if Pnyx.Accounts.Permissions.blocked?(user) do
      user_token = get_session(conn, :user_token)
      user_token && Accounts.delete_user_session_token(user_token)

      if live_socket_id = get_session(conn, :live_socket_id) do
        PnyxWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
      end

      conn
      |> renew_session()
      |> delete_resp_cookie(@remember_me_cookie)
      |> put_flash(:error, blocked_account_flash())
      |> redirect(to: ~p"/")
      |> halt()
    else
      conn
    end
  end

  def redirect_to_user_registration_if_email_unconfirmed(conn, _opts) do
    # Signup-completion plug. An account that is not sign_up_complete?/1 is
    # an OIDC self-registration with no email (or one whose email is set but
    # unconfirmed), and the only place it can act is the completion surface:
    # it collects the email, sends the six-digit code, and confirms it.
    # Before that surface existed this redirected to /log_in, which bounced
    # the authenticated member straight back to the landing page.
    # Password-holding out-of-band accounts (the provisioned operator) that
    # lack a confirmed email land on the same surface, since /sign_up is
    # retired (owner ruling 2026-10-04).
    user = conn.assigns[:current_user]

    allowed_paths = [
      ~p"/account-completion/email",
      ~p"/log_in",
      ~p"/log_out",
      ~p"/terms",
      ~p"/privacy-policy"
    ]

    # The completion surface posts its two forms (request-code, confirm), so
    # the whole prefix has to pass, not only the GET page.
    allow_prefix = ["/dev/mailbox", "/account-completion"]

    current = current_path(conn)
    current_path_only = URI.parse(current).path

    path_allowed? =
      current_path_only in allowed_paths or
        Enum.any?(allow_prefix, fn prefix -> String.starts_with?(current_path_only, prefix) end)

    if user && !Accounts.sign_up_complete?(user) && !path_allowed? do
      conn
      |> redirect(to: ~p"/account-completion/email")
      |> halt()
    else
      conn
    end
  end

  defp ensure_user_token(conn) do
    if token = get_session(conn, :user_token) do
      {token, conn}
    else
      conn = fetch_cookies(conn, signed: [@remember_me_cookie])

      if token = conn.cookies[@remember_me_cookie] do
        {token, put_token_in_session(conn, token)}
      else
        {nil, conn}
      end
    end
  end

  @doc """
  Handles mounting and authenticating the current_user in LiveViews.

  ## `on_mount` arguments

    * `:mount_current_user` - Assigns current_user
      to socket assigns based on user_token, or nil if
      there's no user_token or no matching user.

    * `:ensure_authenticated` - Authenticates the user from the session,
      and assigns the current_user to socket assigns based
      on user_token.
      Redirects to login page if there's no logged user.

    * `:redirect_if_user_is_authenticated` - Authenticates the user from the session.
      Redirects to signed_in_path if there's a logged user.

  ## Examples

  Use the `on_mount` lifecycle macro in LiveViews to mount or authenticate
  the current_user:

      defmodule PnyxWeb.PageLive do
        use PnyxWeb, :live_view

        on_mount {PnyxWeb.UserAuth, :mount_current_user}
        ...
      end

  Or use the `live_session` of your router to invoke the on_mount callback:

      live_session :authenticated, on_mount: [{PnyxWeb.UserAuth, :ensure_authenticated}] do
        live "/profile", ProfileLive, :index
      end
  """
  def on_mount(:mount_current_user, _params, session, socket) do
    {:cont, mount_current_user(socket, session)}
  end

  def on_mount(:refresh_current_user, _params, session, socket) do
    user_token = session["user_token"]
    socket = mount_current_user(socket, session)

    case authorize_refreshed_live_user(socket, socket.assigns.current_user) do
      {:cont, socket} ->
        socket =
          maybe_attach_event_hook(
            socket,
            :refresh_current_user,
            &refresh_current_user_on_event(user_token, &1, &2, &3)
          )

        {:cont, socket}

      {:halt, socket} ->
        {:halt, socket}
    end
  end

  def on_mount(:ensure_authenticated, _params, session, socket) do

    authorize_live_socket(
      socket,
      session["user_token"],
      :authenticated,
      &present?/1,
      "You must log in to access this page.",
      ~p"/log_in"
    )
  end

  # Mount-time guard for the public content LiveViews (Stage 4.1).
  #
  # Mirrors `PnyxWeb.Plugs.RequireLoginForContent`: anonymous is sent
  # to /log_in, a `waiting_list` member (logged in, not yet approved) is sent
  # to the waiting-list notice, and everyone else proceeds. Blocked users are
  # rejected outright. The plug covers the dead render; this hook covers the
  # socket mount.
  def on_mount(:require_login_for_content, _params, session, socket) do
    user = session["user_token"] && Accounts.get_user_by_session_token(session["user_token"])
    socket = Phoenix.Component.assign(socket, :current_user, user)

    cond do
      Accounts.Permissions.blocked?(user) ->
        {:halt, live_access_denied(socket, "Your account is blocked.", ~p"/")}

      Accounts.in_waiting_list?(user) ->
        {:halt,
         socket
         |> Phoenix.LiveView.put_flash(:info, "Your membership is pending approval")
         |> Phoenix.LiveView.redirect(to: ~p"/waiting-list")}

      is_nil(user) ->
        {:halt, live_access_denied(socket, "You must log in to access this page.", ~p"/log_in")}

      true ->
        {:cont, socket}
    end
  end

  def on_mount(:redirect_if_user_is_authenticated, _params, session, socket) do
    socket = mount_current_user(socket, session)

    if socket.assigns.current_user do
      {:halt, Phoenix.LiveView.redirect(socket, to: signed_in_path(socket))}
    else
      {:cont, socket}
    end
  end

  defp mount_current_user(socket, session) do
    Phoenix.Component.assign_new(socket, :current_user, fn ->
      if user_token = session["user_token"] do
        Accounts.get_user_by_session_token(user_token)
      end
    end)
  end

  defp refresh_current_user_on_event(nil, _event, _params, socket) do
    authorize_refreshed_live_user(socket, nil)
  end

  defp refresh_current_user_on_event(user_token, _event, _params, socket) do
    authorize_refreshed_live_user(socket, Accounts.get_user_by_session_token(user_token))
  end

  defp authorize_refreshed_live_user(socket, user) do
    access = required_live_access(socket)

    cond do
      Accounts.Permissions.blocked?(user) ->
        {:halt, live_access_denied(socket, "Your account is blocked.", ~p"/")}

      access_allowed?(access, user) ->
        {:cont, Phoenix.Component.assign(socket, :current_user, user)}

      access == :authenticated ->
        {:halt,
         live_access_denied(
           socket,
           "Your session has expired. Please log in again.",
           ~p"/log_in"
         )}

      true ->
        {:halt, live_access_denied(socket, access_denied_message(access), ~p"/")}
    end
  end

  defp authorize_live_socket(socket, user_token, hook_name, policy, message, path) do
    user = user_token && Accounts.get_user_by_session_token(user_token)

    if policy.(user) and !Accounts.Permissions.blocked?(user) do
      socket =
        socket
        |> Phoenix.Component.assign(:current_user, user)
        |> maybe_attach_event_hook(hook_name, fn _event, _params, socket ->
          refreshed_user = user_token && Accounts.get_user_by_session_token(user_token)

          if policy.(refreshed_user) and !Accounts.Permissions.blocked?(refreshed_user) do
            {:cont, Phoenix.Component.assign(socket, :current_user, refreshed_user)}
          else
            {:halt, live_access_denied(socket, message, path)}
          end
        end)

      {:cont, socket}
    else
      {:halt,
       socket
       |> Phoenix.Component.assign(:current_user, user)
       |> live_access_denied(message, path)}
    end
  end

  defp maybe_attach_event_hook(%{private: %{lifecycle: _}} = socket, name, callback) do
    Phoenix.LiveView.attach_hook(socket, name, :handle_event, callback)
  end

  defp maybe_attach_event_hook(socket, _name, _callback), do: socket

  defp required_live_access(%{view: PnyxWeb.AdminLive.Index}), do: :admin
  defp required_live_access(%{view: PnyxWeb.AdminLive.Uncategorized}), do: :admin
  defp required_live_access(%{view: PnyxWeb.AdminLive.Approvals}), do: :admin
  defp required_live_access(%{view: PnyxWeb.AdminLive.Operators}), do: :admin

  defp required_live_access(%{
         view: PnyxWeb.AuthorLive.Show,
         assigns: %{live_action: :edit}
       }),
       do: :admin

  defp required_live_access(%{
         view: PnyxWeb.StatementLive.Index,
         assigns: %{live_action: :new}
       }),
       do: :authenticated

  # Edit authorization moved INTO the LiveView (can_edit_statement?,
  # author-only) with the 2026-10-04 role redesign; the mount guard only
  # requires a session.
  defp required_live_access(%{
         view: PnyxWeb.StatementLive.Show,
         assigns: %{live_action: :edit}
       }),
       do: :authenticated

  defp required_live_access(%{view: PnyxWeb.WelcomeLive.Index}), do: :authenticated
  defp required_live_access(%{view: PnyxWeb.SettingsLive}), do: :authenticated

  defp required_live_access(_socket), do: :public

  defp access_allowed?(:public, _user), do: true
  defp access_allowed?(:authenticated, user), do: present?(user)
  defp access_allowed?(:admin, user), do: Accounts.admin?(user)

  defp access_denied_message(:admin), do: "Operator account required."


  defp live_access_denied(socket, message, path) do
    socket
    |> Phoenix.LiveView.put_flash(:error, message)
    |> Phoenix.LiveView.redirect(to: path)
  end

  defp present?(nil), do: false
  defp present?(_user), do: true



  @doc """
  Used for routes that require the user to not be authenticated.
  """
  def redirect_if_user_is_authenticated(conn, _opts) do
    if conn.assigns[:current_user] do
      conn
      |> redirect(to: signed_in_path(conn))
      |> halt()
    else
      maybe_store_login_return_to(conn)
    end
  end

  @doc """
  Used for routes that require the user to be authenticated.

  If you want to enforce the user email is confirmed before
  they use the application at all, here would be a good place.
  """
  def require_authenticated_user(conn, _opts) do
    if conn.assigns[:current_user] do
      conn
    else
      conn
      |> put_flash(:error, "You must log in to access this page.")
      |> maybe_store_return_to()
      |> redirect(to: ~p"/log_in")
      |> halt()
    end
  end

  def require_admin_user(conn, _opts) do
    if Pnyx.Accounts.admin?(conn.assigns[:current_user]) do
      conn
    else
      cond do
        # An authenticated member hitting an operator surface: say what the
        # surface needs, but do not send them to log in again (they are
        # logged in; logging in again cannot help).
        present?(conn.assigns[:current_user]) ->
          conn
          |> put_flash(:error, "This surface requires an operator account.")
          |> redirect(to: ~p"/")
          |> halt()

        true ->
          conn
          |> put_flash(:error, "Operator account required.")
          |> maybe_store_return_to()
          |> redirect(to: ~p"/log_in")
          |> halt()
      end
    end
  end

  @doc """
  Redirects to / if user is authenticated.
  """
  def redirect_home_if_user_is_authenticated(conn, _opts) do
    if conn.assigns[:current_user] do
      conn
      |> redirect(to: ~p"/")
      |> halt()
    else
      conn
    end
  end

  defp put_token_in_session(conn, token) do
    conn
    |> put_session(:user_token, token)
    |> put_session(:live_socket_id, "users_sessions:#{Base.url_encode64(token)}")
  end

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    put_session(conn, :user_return_to, current_path(conn))
  end

  defp maybe_store_return_to(conn), do: conn

  defp maybe_store_login_return_to(%{method: "GET", request_path: "/log_in"} = conn) do
    return_to =
      [
        query_param(conn, "return_to"),
        referrer_return_to(conn)
      ]
      |> first_valid_return_to()

    case return_to do
      nil -> conn
      path -> put_session(conn, :user_return_to, path)
    end
  end

  defp maybe_store_login_return_to(conn), do: conn

  defp first_valid_return_to(candidates) do
    Enum.find_value(candidates, &ReturnTo.sanitize/1)
  end

  defp query_param(%{query_string: query_string}, key) when is_binary(query_string) do
    query_string
    |> Plug.Conn.Query.decode()
    |> Map.get(key)
  end

  defp query_param(_, _), do: nil

  defp referrer_return_to(conn) do
    conn
    |> get_req_header("referer")
    |> List.first()
    |> ReturnTo.from_same_origin_url(conn.host)
  end

  defp signed_in_path(_conn), do: ~p"/"
end
