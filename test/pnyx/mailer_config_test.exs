defmodule Pnyx.MailerConfigTest do
  @moduledoc """
  Locks the mailer adapter resolution. Production picks SMTP vs Sendgrid at
  runtime from the MAILER env var (config/runtime.exs); this asserts the
  test environment still resolves the in-memory Test adapter so the suite
  never attempts a network send.
  """
  use ExUnit.Case, async: true

  test "test env resolves the in-memory Test adapter (no network)" do
    config = Application.get_env(:pnyx, Pnyx.Mailer)

    assert config[:adapter] == Swoosh.Adapters.Test
    assert Application.get_env(:swoosh, :api_client) == false
  end

  test "gen_smtp is loaded for the production SMTP adapter" do
    assert Code.ensure_loaded?(:gen_smtp_client)
  end
end
