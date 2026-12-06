defmodule Pnyx.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :pnyx

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Seeds the sign-in provider rows from the deployment environment.

  Safe to run on a fresh database before the first start: it starts the
  repository for the duration of the call through
  `Ecto.Migrator.with_repo/2` (the same mechanism `migrate/0` uses) and
  stops it when the call returns, so no application has to be booted.
  Run it once before the first start, and again after the server's
  provider settings change. Idempotent: matching provider names are
  updated, not duplicated.

      bin/pnyx eval 'Pnyx.Release.seed_sign_in()'
  """
  @spec seed_sign_in() :: :ok
  def seed_sign_in do
    load_app()

    # The parsing step of the operator start-up check is cheap and
    # side-effect free, so run it here too and fail before the first
    # start on a malformed OPERATOR_OIDC_IDS. The full check (which
    # also refuses an empty list in production) still runs at start.
    _ = Pnyx.Accounts.operator_oidc_ids()

    for repo <- repos() do
      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn _repo ->
          Pnyx.Oidc.ensure_seeded()

          Pnyx.Oidc.list_providers()
          |> Enum.each(fn provider ->
            IO.puts("seeded sign-in provider: #{provider.name} (#{provider.issuer})")
          end)
        end)
    end

    :ok
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end
end
