defmodule Pnyx.MailerTest do
  @moduledoc """
  The credential redaction applied to logged delivery failures.

  `async: false`: each test rewrites the mailer's app env, which is global.
  """

  use ExUnit.Case, async: false

  alias Pnyx.Mailer

  setup do
    previous = Application.get_env(:pnyx, Pnyx.Mailer)

    on_exit(fn -> Application.put_env(:pnyx, Pnyx.Mailer, previous) end)

    :ok
  end

  @failure {:retries_exceeded, {:temporary_failure, ~c"198.51.100.7", :tls_failed}}

  test "keeps the failure class of the production error" do
    text = Mailer.redact_error(@failure)

    assert text =~ ":tls_failed"
    assert text =~ "retries_exceeded"
  end

  test "replaces the configured username and password" do
    Application.put_env(:pnyx, Pnyx.Mailer,
      adapter: Swoosh.Adapters.SMTP,
      username: "relay-user@example.org",
      password: "s3cret-pass"
    )

    text =
      Mailer.redact_error(
        {:permanent_failure, ~c"relay.example.org", ~c"535 relay-user@example.org s3cret-pass"}
      )

    refute text =~ "relay-user"
    refute text =~ "s3cret"
    assert text =~ "[redacted]"
  end

  test "replaces a credential that inspect escapes (quote, backslash)" do
    Application.put_env(:pnyx, Pnyx.Mailer,
      adapter: Swoosh.Adapters.SMTP,
      username: "qu\"ote\\user",
      password: "pa\"ss\\word"
    )

    text = Mailer.redact_error({:permanent_failure, ~c"relay.example.org", ~c"535 qu\"ote\\user"})

    refute text =~ "user"
    refute text =~ "word"
    refute text =~ "ote"
    assert text =~ "[redacted]"
  end

  test "leaves empty or missing credentials alone" do
    Application.put_env(:pnyx, Pnyx.Mailer,
      adapter: Swoosh.Adapters.SMTP,
      username: "",
      password: nil
    )

    assert Mailer.redact_error(@failure) =~ ":tls_failed"
  end

  test "bounds the rendered failure" do
    long = String.duplicate("x", 5_000)

    assert byte_size(Mailer.redact_error({:error, long})) <= 500
  end
end
