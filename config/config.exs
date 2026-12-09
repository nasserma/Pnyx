# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :pnyx,
  ecto_repos: [Pnyx.Repo]

# Compile-time environment tag (:dev / :test / :prod). runtime.exs re-sets the
# same value at boot; this copy exists so compiled code (the prod-scoped
# Secure cookie flag, PnyxWeb.CookieSecurity) can resolve the
# environment at build time, per MIX_ENV.
config :pnyx, :env, config_env()

config :pnyx, Pnyx.Repo, types: Pnyx.PostgrexTypes

# Per-instance category (hall) taxonomy, read by priv/repo/instance/seeds.exs.
# Leave unset for the generic default, or list this instance's starting
# categories here (and nothing organization-specific belongs in the code).
# The `uncategorized` review queue is always seeded.
#
#     config :pnyx,
#       initial_halls: ["governance", "finance", "policy", "membership"]

# ORCID affiliation matching (Pnyx.Orcid.Affiliation) is fully
# instance-configured: the package ships NO institution names. Name this
# instance's institution with its exact ORCID organization name(s) —
# spell out common abbreviations and variants as additional entries;
# every entry is matched after normalization (lowercase, trimmed,
# single-spaced). The optional Wikidata id recognizes the institution's
# own ORCID disambiguated-id assertion. With nothing configured, no
# employment ever matches.
#
#     config :pnyx,
#       orcid_institution_markers: ["example university", "example u"],
#       orcid_institution_wikidata_id: "Q123456"
config :pnyx,
  orcid_institution_markers: [],
  orcid_institution_wikidata_id: nil

# Configures the endpoint
config :pnyx, PnyxWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  url: [host: "localhost"],
  render_errors: [
    formats: [html: PnyxWeb.ErrorHTML, json: PnyxWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Pnyx.PubSub,
  live_view: [signing_salt: "cWg2+46f"]

# Configures the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
#
# The production adapter is selected at runtime by the MAILER env var:
# "smtp" (default) relays through SMTP_HOST with SMTP_PORT (default 587),
# SMTP_USERNAME, SMTP_PASSWORD, SMTP_SSL ("true" for implicit TLS, e.g.
# port 465) and SMTP_TLS ("always" | "if_available" | "never", default
# "always"); "sendgrid" keeps the hosted fallback and reads
# SENDGRID_API_KEY. Test always resolves Swoosh.Adapters.Test.
config :pnyx, Pnyx.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.17.11",
  default: [
    args:
      ~w(js/app.js --bundle --target=es2017 --outdir=../priv/static/assets --external:/fonts/* --external:/images/*),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "3.3.2",
  default: [
    args: ~w(
      --config=tailwind.config.js
      --input=css/app.css
      --output=../priv/static/assets/app.css
    ),
    cd: Path.expand("../assets", __DIR__)
  ]

# Configures Elixir's Logger
config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

oban_plugins =
  [
    # 7 days = 604,800 seconds
    {Oban.Plugins.Pruner, max_age: 604_800},
    Oban.Plugins.Lifeline
  ]

oban_plugins =
  if config_env() == :prod do
    [
      {Oban.Plugins.Cron,
       crontab: [
         # {"0 5,17 * * *", Pnyx.Workers.FreshQuoteDiscoveryWorker},
         {"17 3 * * *", Pnyx.Workers.RateLimitPrunerWorker},
         {"27 3 * * *", Pnyx.Workers.PendingRegistrationActionPrunerWorker},
         # The email about questions goes out at 07:00 in the instance's
         # time zone (INSTANCE_TIME_ZONE, read in
         # runtime.exs). The queue's own clock is UTC, so the worker is
         # woken every hour and sends only in the hour that is 07:00 in
         # the instance's time zone: one sending run a day.
         {"0 * * * *", Pnyx.Workers.QuestionEmailWorker},
         # The email to operators lists the actions waiting on the three
         # Admin worklists. It follows the same hour in the instance's time
         # zone and sends daily or weekly (OPERATOR_EMAIL_FREQUENCY).
         {"0 * * * *", Pnyx.Workers.OperatorEmailWorker}
       ]}
      | oban_plugins
    ]
  else
    oban_plugins
  end

config :pnyx, Oban,
  repo: Pnyx.Repo,
  plugins: oban_plugins,
  queues: [
    default: 10
  ]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
