import Config

env_files =
  case config_env() do
    :dev -> [".env"]
    :test -> [".env.test"]
    _ -> []
  end

if env_files != [] do
  {:ok, env} = Dotenvy.source(env_files ++ [System.get_env()])
  System.put_env(env)
end


# Operator bearer key for the /mcp endpoint (owner ruling 2026-10-04: MCP is
# operator-only, for anonymous analysis for advice and decision making).
# Fail closed: when unset or empty, /mcp refuses every request with 401.
config :pnyx, :mcp_api_key, System.get_env("MCP_API_KEY")

# Instance legal-page values (owner ruling 2026-10-04: configuration-driven,
# not hardcoded). See Pnyx.Legal; all optional, neutral placeholder
# text renders when unset.
config :pnyx,
  legal_host: System.get_env("LEGAL_HOST"),
  legal_contact: System.get_env("LEGAL_CONTACT"),
  legal_jurisdiction: System.get_env("LEGAL_JURISDICTION"),
  legal_log_retention_days: (case System.get_env("LEGAL_LOG_RETENTION_DAYS") do
    v when is_binary(v) and v != "" -> String.to_integer(v)
    _ -> nil
  end),
  legal_backup_retention_days: (case System.get_env("LEGAL_BACKUP_RETENTION_DAYS") do
    v when is_binary(v) and v != "" -> String.to_integer(v)
    _ -> nil
  end)

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/pnyx start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :pnyx, PnyxWeb.Endpoint, server: true
end

config :pnyx, :env, config_env()

# Similarity check on a new question (owner ruling 2026-12-05): a member's
# question whose text reaches this trigram score against an earlier
# question waits for an operator's approval instead of opening. 0.45 is the
# starting value; QUESTION_SIMILARITY_THRESHOLD overrides it here, and an
# absent or malformed value keeps the default.
config :pnyx,
  question_similarity_threshold:
    Pnyx.QuestionSimilarity.threshold_from_env(System.get_env("QUESTION_SIMILARITY_THRESHOLD"))

# The instance's time zone as a zone name (owner ruling 2026-12-06): the
# email about questions is sent at 07:00 in this zone
# (Pnyx.Workers.QuestionEmailWorker), daylight saving included. Etc/UTC is
# the neutral default; a value that is not a known zone name stops the boot.
config :pnyx,
  :instance_time_zone,
  Pnyx.Workers.QuestionEmailWorker.time_zone_from_env(
    System.get_env("INSTANCE_TIME_ZONE")
  )

if feature_flags_env = System.get_env("FEATURE_FLAGS") do
  config :pnyx,
         :feature_flags,
         Pnyx.FeatureFlags.overrides_from_env(feature_flags_env)
end

config :pnyx, :openai,
  api_key: System.get_env("OPENAI_API_KEY"),
  organization_key: System.get_env("OPENAI_ORGANIZATION_KEY"),
  http_options: [recv_timeout: 60_000]

# Pnyx keeps member content on the instance. Semantic-search embeddings are a
# data-layer affordance upstream shipped to OpenAI by default; a private
# organizational deployment must not send member text to a third party, so
# the implementation stays Fake unless an operator explicitly opts in by
# setting PIN_EMBEDDINGS=openai.
config :pnyx, :embeddings_implementation,
  (if System.get_env("PIN_EMBEDDINGS") == "openai",
     do: Pnyx.Embeddings.OpenAI,
     else: Pnyx.Embeddings.Fake)

config :pnyx, :base_url, System.get_env("BASE_URL")

# The sign-in provider check (a provider named in the environment but
# none in the provider table) cannot live here: it reads the database,
# which is not up while this file is evaluated. It runs in the
# application start sequence, `Pnyx.Oidc.verify_seeded!/0`.

if config_env() == :prod do
  # G4 (2026-11-15): blank-as-unset. A variable exported as an empty
  # string (a template, a `FOO=` line, a stripped secret) is truthy to
  # `System.get_env/1 || raise` — it would slip the guard and configure
  # an empty host / secret / URL instead of failing loudly at boot.
  # The case guards below treat "" exactly like unset: raise.
  database_url =
    case System.get_env("DATABASE_URL") do
      v when is_binary(v) and v != "" ->
        v

      _ ->
        raise """
        environment variable DATABASE_URL is missing.
        For example: ecto://USER:PASS@HOST/DATABASE
        """
    end

  # TLS is attempted by default: a production database normally lives on
  # another host behind a TLS listener. A local Postgres container with SSL
  # off (the fresh deploy recipe) cannot answer the handshake at all, so
  # DATABASE_SSL=false disables TLS entirely instead of only relaxing
  # certificate verification the way DATABASE_SSL_VERIFY=false does.
  database_ssl_opts =
    if System.get_env("DATABASE_SSL", "true") == "false" do
      false
    else
      if System.get_env("DATABASE_SSL_VERIFY", "true") == "false" do
        [verify: :verify_none]
      else
        ssl_opts = [
          verify: :verify_peer,
          cacertfile: CAStore.file_path(),
          customize_hostname_check: [
            match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
          ]
        ]

        case URI.parse(database_url).host do
          host when is_binary(host) ->
            Keyword.put(ssl_opts, :server_name_indication, String.to_charlist(host))

          _ ->
            ssl_opts
        end
      end
    end

  config :pnyx, Pnyx.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    ssl: database_ssl_opts

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    case System.get_env("SECRET_KEY_BASE") do
      v when is_binary(v) and v != "" ->
        v

      _ ->
        raise """
        environment variable SECRET_KEY_BASE is missing.
        You can generate one by calling: mix phx.gen.secret
        """
    end

  host =
    case System.get_env("PHX_HOST") do
      v when is_binary(v) and v != "" ->
        v

      _ ->
        raise """
        environment variable PHX_HOST is missing.
        Set it to the instance's real public host, e.g. pnyx.local
        """
    end

  port = String.to_integer(System.get_env("PORT") || "4000")

  config :pnyx, PnyxWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    check_origin: ["https://#{host}", "https://www.#{host}"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://hexdocs.pm/bandit/Bandit.html
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: port
    ],
    secret_key_base: secret_key_base


  # Outgoing mail. SMTP (a self-hosted relay, no third-party dependency) is
  # the default for a private instance; the hosted Sendgrid adapter stays
  # available as an opt-in by setting MAILER=sendgrid. Dev and test resolve
  # their own adapters in config.exs / config/test.exs and are untouched.
  #
  # The relay's TLS parameters are verified against the bundled CA store by
  # default. SMTP_TLS_VERIFY=false relaxes certificate verification only
  # (the connection stays encrypted), mirroring DATABASE_SSL_VERIFY=false.
  smtp_tls_options =
    Pnyx.MailerTLS.relay_options(
      System.get_env("SMTP_HOST"),
      verify:
        if(System.get_env("SMTP_TLS_VERIFY", "true") == "false",
          do: :verify_none,
          else: :verify_peer
        )
    )

  mailer_config =
    if System.get_env("MAILER", "smtp") == "sendgrid" do
      [
        adapter: Swoosh.Adapters.Sendgrid,
        api_key: System.get_env("SENDGRID_API_KEY")
      ]
    else
      smtp_ssl = System.get_env("SMTP_SSL") == "true"

      smtp_config = [
        adapter: Swoosh.Adapters.SMTP,
        relay: System.get_env("SMTP_HOST"),
        port: String.to_integer(System.get_env("SMTP_PORT") || "587"),
        username: System.get_env("SMTP_USERNAME"),
        password: System.get_env("SMTP_PASSWORD"),
        ssl: smtp_ssl,
        # STARTTLS policy for a plain relay socket. With implicit TLS
        # (SMTP_SSL=true) the whole connection is already TLS, the relay
        # does not advertise STARTTLS, and gen_smtp treats "always"
        # without STARTTLS as a missing requirement; there the policy
        # defaults to :never unless SMTP_TLS is set explicitly.
        tls:
          case System.get_env("SMTP_TLS") do
            "never" -> :never
            "if_available" -> :if_available
            _ when smtp_ssl -> :never
            _ -> :always
          end,
        # Explicit TLS options. gen_smtp's default carries no trust
        # anchors and is rejected by :ssl on OTP 28 before the handshake
        # (every failure then surfaces as the opaque :tls_failed). See
        # Pnyx.MailerTLS for the reproduced failure.
        tls_options: smtp_tls_options
      ]

      # sockopts reach :ssl.connect only for the implicit-TLS connect; on a
      # plain socket gen_smtp would hand them to :gen_tcp, which rejects
      # them.
      if smtp_ssl, do: Keyword.put(smtp_config, :sockopts, smtp_tls_options), else: smtp_config
    end

  config :pnyx, Pnyx.Mailer, mailer_config

  config :swoosh, :api_client, Swoosh.ApiClient.Finch
end

if config_env() in [:dev, :prod] do
  config :pnyx, :orcid_client_id, System.get_env("ORCID_CLIENT_ID")
  config :pnyx, :orcid_client_secret, System.get_env("ORCID_CLIENT_SECRET")
  config :pnyx, :orcid_callback_url, System.get_env("ORCID_CALLBACK_URL")
  config :pnyx, :orcid_base_url, System.get_env("ORCID_BASE_URL") || "https://orcid.org"

  # Public-record reads (the person's employments) go to the Public API
  # host, not the OAuth host: pub.orcid.org, or pub.sandbox.orcid.org when
  # ORCID_BASE_URL points at the sandbox.
  orcid_api_base_url =
    System.get_env("ORCID_API_BASE_URL") ||
      case System.get_env("ORCID_BASE_URL") do
        "https://sandbox.orcid.org" <> _ -> "https://pub.sandbox.orcid.org"
        _ -> "https://pub.orcid.org"
      end

  config :pnyx, :orcid_api_base_url, orcid_api_base_url

  # Cloudflare Turnstile
  config :pnyx, :turnstile_site_key, System.get_env("TURNSTILE_SITE_KEY")
  config :pnyx, :turnstile_secret_key, System.get_env("TURNSTILE_SECRET_KEY")

  # Contact / outgoing-mail sender address. ORCID_MAIL is the preferred name;
  # CONTACT_EMAIL is accepted as a legacy fallback.
  config :pnyx,
         :contact_email,
         System.get_env("ORCID_MAIL") || System.get_env("CONTACT_EMAIL")
end

if redis_url = System.get_env("MCP_SESSION_REDIS_URL") do
  # Default 2 hours — should match or exceed session_idle_timeout in application.ex
  ttl = (System.get_env("MCP_SESSION_TTL_MS") || "7200000") |> String.to_integer()
  pool_size = (System.get_env("MCP_SESSION_REDIS_POOL") || "5") |> String.to_integer()
  # Self-hosted: the namespace is fixed per this instance (single deployment
  # per Redis DB). Rename only if you share one Redis DB across instances.
  namespace_prefix = "pnyx"

  config :anubis_mcp, :session_store,
    enabled: true,
    adapter: Anubis.Server.Session.Store.Redis,
    redis_url: redis_url,
    namespace: "#{namespace_prefix}:mcp_sessions",
    connection_name: :mcp_session_store,
    pool_size: pool_size,
    ttl: ttl
end
