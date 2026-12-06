defmodule Pnyx.ReleaseTest do
  @moduledoc """
  The release seeding command must work on a fresh database before the first
  start: no application is booted, so the command starts the repository
  itself (the way `migrate/0` does) and stops it again. Seeding twice must be
  harmless, because the operator re-runs it after changing provider settings.
  """
  # Not async: seeding reads the global system environment and writes the
  # provider table, so the tests serialize and restore what they touch.
  use Pnyx.DataCase, async: false

  alias Pnyx.Oidc
  alias Pnyx.Release

  @redirect_uri "https://pnyx.seed.example/auth/orcid/callback"

  setup do
    previous =
      Map.new(~w(OIDC_PROVIDERS ORCID_CALLBACK_URL ORCID_SCOPES), &{&1, System.get_env(&1)})

    previous_client = Application.get_env(:pnyx, :orcid_client_id)

    on_exit(fn ->
      Enum.each(previous, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)

      if previous_client do
        Application.put_env(:pnyx, :orcid_client_id, previous_client)
      else
        Application.delete_env(:pnyx, :orcid_client_id)
      end
    end)

    System.delete_env("OIDC_PROVIDERS")
    System.put_env("ORCID_CALLBACK_URL", @redirect_uri)
    Application.put_env(:pnyx, :orcid_client_id, "test-client-id")
    :ok
  end

  test "seeds the provider row before the first start and is idempotent" do
    assert Oidc.get_provider_by_name("orcid") == nil

    assert Release.seed_sign_in() == :ok

    provider = Oidc.get_provider_by_name("orcid")
    assert provider
    assert provider.redirect_uri == @redirect_uri

    # A settings change re-runs the command over the same row, not a new one.
    updated = "https://pnyx.seed.example/auth/orcid/callback-v2"
    System.put_env("ORCID_CALLBACK_URL", updated)

    assert Release.seed_sign_in() == :ok

    assert [%{name: "orcid", redirect_uri: ^updated}] = Oidc.list_providers()
  end
end
