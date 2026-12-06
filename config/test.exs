import Config

# Only in tests, remove the complexity from the password hashing algorithm
config :bcrypt_elixir, :log_rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :pnyx, Pnyx.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "pnyx_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 10

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :pnyx, PnyxWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "y4ccTkzKw/MFuGN1bTNJiWtId10kouKRTM/B0AQ5uFFcVEaAJmF8WnSUJgMrp7YL",
  server: false

# In test we don't send emails.
config :pnyx, Pnyx.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters.
config :swoosh, :api_client, false

# Print only errors during test (suppress warnings from intentional test error paths)
config :logger, level: :error

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

config :pnyx, Oban, testing: :inline

config :pnyx, amplitude_api_key: nil

config :pnyx, :embeddings_implementation, Pnyx.Embeddings.Fake





# Disable the MCP session store during tests to avoid runtime warnings.
config :anubis_mcp, :session_store, enabled: false

# Disable Cloudflare Turnstile verification in tests
config :pnyx, :turnstile_enabled, false

