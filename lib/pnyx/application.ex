defmodule Pnyx.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      # Start the Telemetry supervisor
      PnyxWeb.Telemetry,
      # Start the Swoosh supervisor
      # Start the Swoosh supervisor
      {Finch,
       name: Swoosh.Finch,
       pools: %{
         :default => [
           conn_opts: [
             transport_opts: [
               cacertfile: CAStore.file_path()
             ]
           ]
         ]
       }},
      # Start the Ecto repository
      Pnyx.Repo,
      # In-memory ETS cache (per-node, TTL based)
      Pnyx.Cache,
      # Start the PubSub system
      {Phoenix.PubSub, name: Pnyx.PubSub},
      # Start the Endpoint (http/https)
      PnyxWeb.Endpoint,
      # Oban
      {Oban, Application.fetch_env!(:pnyx, Oban)},
      # MCP Server
      {PnyxWeb.MCPServer, transport: :streamable_http, session_idle_timeout: :timer.hours(2)}
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Pnyx.Supervisor]
    result = Supervisor.start_link(children, opts)

    # Startup check (owner ruling 2026-12-05): a deployment that named a
    # sign-in provider in the environment but skipped the provider
    # seeding step fails here, before it serves a sign-in page that
    # cannot work. The check reads the provider table, so it cannot live
    # in runtime.exs with the required-variable checks: this is its
    # place, once the repository is up. Boots that name no provider,
    # development and test among them, pass through.
    Pnyx.Oidc.verify_seeded!()

    # Operator declaration check (owner ruling 2026-12-05, revised): a
    # malformed OPERATOR_OIDC_IDS entry refuses the boot, naming the entry;
    # a production boot with an empty list refuses it too; and every
    # provider named in the list must be configured and enabled, read from
    # the provider table this sequence has just seeded and checked.
    # Development and test boots start without the setting.
    Pnyx.Accounts.verify_operator_oidc_ids!()

    # Founding operators (owner ruling 2026-12-05): on the first production
    # start the deployment list is copied into the founding set, once, so
    # the operators the instance began with can never be removed. Later
    # changes to the list leave the founding set alone, and development and
    # test boots write nothing.
    Pnyx.Accounts.record_founding_operators()

    result
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    PnyxWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
