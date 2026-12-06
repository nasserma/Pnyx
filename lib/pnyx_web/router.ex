defmodule PnyxWeb.Router do
  use PnyxWeb, :router

  import Oban.Web.Router
  import PnyxWeb.UserAuth

  pipeline :browser do
    plug(:accepts, ["html", "xml"])
    plug(:fetch_session)
    plug(:fetch_live_flash)
    plug(:put_root_layout, html: {PnyxWeb.Layouts, :root})
    plug(:protect_from_forgery)
    plug(:put_secure_browser_headers)
    plug(:fetch_current_user)
    plug(:reject_blocked_user)
    plug(:redirect_to_user_registration_if_email_unconfirmed)
  end

  # The content wall (Stage 4.1). Piped once per public browser scope; the
  # plug runs after reject_blocked_user (already in :browser) and gates on
  # session login. Allowlisted doors and static assets pass; anonymous
  # visitors are sent to /log_in and waiting_list members to the notice.
  # The ADMIN-EDIT predicate (edit paths require privileged roles) also
  # lives in that plug, because the edit LiveViews patch from the public
  # show pages and therefore must share their live_session (LiveView only
  # patches within one session).
  pipeline :require_login_for_content do
    plug(PnyxWeb.Plugs.RequireLoginForContent)
  end

  pipeline :mcp do
    plug(PnyxWeb.Plugs.MCPAuthPlug)
    plug(:accepts, ["json"])
    plug(:fetch_query_params)
    plug(PnyxWeb.Plugs.MCPSessionPlug)
  end

  # Owner ruling 2026-12-05: a question is reached by its random public
  # number, /question/<public_number>. Links already shared in the older
  # TITLE form (/p/<slug>, with any trailing segment, and /v/<slug>) still
  # resolve the question and answer a permanent redirect to the
  # public-number form; /p/new answers the same redirect to /question/new.
  # The old NUMERIC form /p/<id> is removed outright and answers 404 like
  # any unknown value, never a redirect. These routes sit outside the login
  # wall so a logged-out visitor follows the redirect. The route segment is
  # still named :id; it is the public number, never the internal row id.
  scope "/", PnyxWeb do
    pipe_through(:browser)

    get("/p/new", StatementController, :legacy_new)
    get("/p/*path", StatementController, :legacy_link)
    get("/v/:slug", StatementController, :legacy_link)
  end

  scope "/", PnyxWeb do
    pipe_through([:browser, :require_login_for_content])

    get("/home", PageController, :redirect_to_home)
    get("/question/:id/quotes.csv", StatementController, :quotes_csv)

    # The allowlisted doors (see RequireLoginForContent): the legal and
    # informational pages (/about, /faq, /contact) stay reachable while
    # logged out. SIGNUP ROUTES RETIRED 2026-10-04 (owner
    # ruling): no local account creation through the web — operator accounts
    # are provisioned out-of-band (mix pnyx.set_operator), members come in
    # through OIDC (/auth/oidc/:provider or /auth/orcid).
    get("/terms", PageController, :terms)
    get("/privacy-policy", PageController, :privacy_policy)

    get("/about", PageController, :about)
    get("/faq", PageController, :faq)

    # Help for signed-in members (owner ruling 2026-12-06). Deliberately NOT
    # in RequireLoginForContent's allowlist: a signed-out visitor is sent to
    # /log_in with /help stashed as the return address, so the page opens on
    # the other side of the sign-in.
    get("/help", PageController, :help)

    # /contact is an allowlisted informational door (owner decision
    # 2026-11-15, R-20), so it must mount for anonymous visitors too:
    # it gets its own live_session that only mounts the current user
    # (like /waiting-list) instead of the content-wall mount guard.
    live_session :contact,
      on_mount: [{PnyxWeb.UserAuth, :mount_current_user}] do
      live("/contact", ContactLive, :new)
    end

    # Mount-time guard for the public content LiveViews: the wall plug only
    # covers the dead render, so the socket must re-check login on mount.
    # The edit lives share this session (they patch from the show pages);
    # their admin gating is the plug's admin-edit predicate above.
    live_session :require_login_for_content,
      on_mount: [{PnyxWeb.UserAuth, :require_login_for_content}] do
      live("/explore", StatementLive.Index, :index)
      live("/question/new", StatementLive.Index, :new)
      live("/question/:id", StatementLive.Show, :show)
      live("/question/:id/edit", StatementLive.Show, :edit)
      live("/question/:id/show/edit", StatementLive.Show, :edit)
      live("/a/:id", AuthorLive.Show, :show)
      live("/x/:twitter_username", AuthorLive.Show, :show)
      live("/h/:hall", StatementLive.Index, :index)
      live("/c/:id", OpinionLive.Show, :show)

      # Author EDIT routes retired 2026-10-04 (role redesign C4): author
      # profiles are minted by member signup and seeded data, and the
      # operator does not manage member profiles. /a/:id, /x/:handle and
      # /@:username remain the view doors; profile text editing for
      # members lives in /settings.
      live("/@:username", AuthorLive.Show, :show)
    end
  end

  scope "/" do
    pipe_through(:mcp)

    forward "/mcp", Anubis.Server.Transport.StreamableHTTP.Plug, server: PnyxWeb.MCPServer
  end

  # Admin console surfaces reached by direct GET (never patch-navigated from
  # a public page): admin plug stays at the scope.
  scope "/", PnyxWeb do
    pipe_through([:browser, :require_admin_user])

    live("/admin", AdminLive.Index, :index)
    live("/admin/uncategorized", AdminLive.Uncategorized, :index)
    live("/admin/approvals", AdminLive.Approvals, :index)
    live("/admin/questions", AdminLive.Questions, :index)
    live("/admin/operators", AdminLive.Operators, :index)
  end

  # Author management (/authors*, AuthorLive.Index) retired 2026-10-04
  # (role redesign C4): public-figure profile machinery feeding the
  # removed AI pipeline. Author PAGES (/a/:id, /x/:handle, /@username)
  # stay — they are how authors are VIEWED, not managed.
  #
  # QuoteReviewLive (/verifications/pending) retired with the
  # verification WRITE gates (C1): no role verifies anymore. Verification
  # history display remains on opinion pages.

  scope "/", PnyxWeb do
    pipe_through([:browser, :require_authenticated_user])

    live("/welcome", WelcomeLive.Index, :index)
    live("/activity", ActivityLive.Index, :index)

    live("/settings", SettingsLive, :settings)
    get("/delegations", PageController, :delegations_to_profile)
    get("/account-completion/email", AccountCompletionController, :email)
    post("/account-completion/request-code", AccountCompletionController, :request_code)
    post("/account-completion/confirm", AccountCompletionController, :confirm)
  end

  # Other scopes may use custom stacks.
  # scope "/api", PnyxWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:pnyx, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through(:browser)

      live_dashboard("/dashboard", metrics: PnyxWeb.Telemetry)
      forward("/mailbox", Plug.Swoosh.MailboxPreview)
    end
  end

  scope "/" do
    pipe_through([:browser, :require_admin_user])

    oban_dashboard("/oban")
  end

  ## Authentication routes

  # OAuth routes
  scope "/auth", PnyxWeb do
    pipe_through([:browser])

    get("/orcid", OrcidAuthController, :request)
    get("/orcid/callback", OrcidAuthController, :callback)

    get("/oidc/:provider", OidcAuthController, :request)
    get("/oidc/:provider/callback", OidcAuthController, :callback)
  end

  scope "/", PnyxWeb do
    pipe_through([:browser, :require_login_for_content])

    live_session :require_login_for_content_home,
      on_mount: [{PnyxWeb.UserAuth, :require_login_for_content}] do
      live("/", LatestLive.Index, :index)
    end
  end

  scope "/", PnyxWeb do
    pipe_through([:browser, :redirect_if_user_is_authenticated])

    live_session :redirect_if_user_is_authenticated,
      on_mount: [{PnyxWeb.UserAuth, :redirect_if_user_is_authenticated}] do
      live("/log_in", UserLoginLive, :new)
    end

    post("/log_in", UserSessionController, :create)
  end

  # Password-reset retired 2026-10-04 with local signup: password local
  # accounts are operator-only, provisioned out-of-band; a reset surface
  # on the open web would be a door back into local identity creation.

  scope "/", PnyxWeb do
    pipe_through([:browser])

    # The wall's landing page: waiting_list members are logged in, so this
    # route is deliberately outside the content wall (and allowlisted in the
    # plug so a mis-piped request can never loop back into it).
    live_session :waiting_list,
      on_mount: [{PnyxWeb.UserAuth, :mount_current_user}] do
      live("/waiting-list", WaitingListLive.Index, :index)
    end
  end

  scope "/", PnyxWeb do
    pipe_through([:browser])

    delete("/log_out", UserSessionController, :delete)
    post("/users/live_login", UserSessionController, :live_login)
    get("/users/confirm/:token", UserConfirmationController, :confirm)

    live_session :current_user,
      on_mount: [{PnyxWeb.UserAuth, :mount_current_user}] do
    end
  end
end
