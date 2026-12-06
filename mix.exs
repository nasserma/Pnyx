defmodule Pnyx.MixProject do
  use Mix.Project

  def project do
    [
      app: :pnyx,
      version: "0.1.0",
      elixir: "~> 1.18",
      # The owner adds the repository address (a "Source" link) at publication.
      package: [licences: ["MIT"]],
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:yecc, :leex] ++ Mix.compilers()
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Pnyx.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:bcrypt_elixir, "~> 3.3.2"},
      {:phoenix, "~> 1.7.24"},
      {:phoenix_ecto, "~> 4.4"},
      {:ecto_sql, "~> 3.14"},
      {:postgrex, "~> 0.22.4"},
      {:phoenix_html, "~> 3.3"},
      {:phoenix_live_reload, "~> 1.6", only: :dev},
      {:phoenix_live_view, "~> 1.1.33"},
      {:flop, "~> 0.26.4"},
      {:nimble_csv, "~> 1.2"},
      {:floki, ">= 0.36.3", only: :test},
      {:phoenix_live_dashboard, "~> 0.8.7"},
      {:esbuild, "~> 0.8", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.2.2", runtime: Mix.env() == :dev},
      {:swoosh, "~> 1.28"},
      {:gen_smtp, "~> 1.2"},
      {:finch, "~> 0.19"},
      {:telemetry_metrics, "~> 0.6"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 0.24"},
      {:jason, "~> 1.2"},
      {:bandit, "~> 1.12.5"},
      {:faker, "~> 0.17", only: [:test, :dev]},
      {:mock, "~> 0.3.8", only: :test},
      {:pgvector, "~> 0.3.0"},
      {:oban, "~> 2.20.2"},
      {:oban_web, "~> 2.11.6"},
      {:igniter, "~> 0.5", only: [:dev]},
      {:credo, "~> 1.7.5", only: [:dev, :test]},
      {:slugify, "~> 1.3.1"},
      {:ancestry, "~> 0.1.3"},
      {:lazy_html, ">= 0.1.8", only: :test},
      {:tidewave, "~> 0.5.2", only: :dev},
      {:castore, "~> 1.0"},
      {:req, "~> 0.7.4"},
      # Time zone names for the instance clock (the sending hour of the
      # email about questions follows a named zone, daylight saving included).
      {:tzdata, "~> 1.1"},
      {:redix, "~> 1.5"},
      {:anubis_mcp, github: "hectorperez/anubis-mcp"},
      {:dotenvy, "~> 1.1", only: [:dev, :test]}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  #
  # `mix setup` installs deps, creates/migrates/seeds the dev database,
  # and builds the assets. `mix test` creates and migrates the TEST
  # database first, so it runs on a fresh clone; the full verification
  # protocol (three seeded runs behind a warnings-clean compile gate)
  # is wrapped by the tracked `scripts/battery.sh` — see the Testing
  # section of the README.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      # Test DB is created/migrated here, not in test_helper: a fresh
      # clone can run `mix test` directly.
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["tailwind default", "esbuild default"],
      "assets.deploy": ["tailwind default --minify", "esbuild default --minify", "phx.digest"]
    ]
  end
end
