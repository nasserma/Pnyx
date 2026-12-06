defmodule Pnyx.Mailer do
  @moduledoc """
  Define project Mailer

  `redact_error/1` renders a delivery failure for the log without echoing
  the relay credentials.
  """

  use Swoosh.Mailer, otp_app: :pnyx

  @credential_keys [:username, :password]
  @max_error_length 500

  # `inspect/1` escapes quotes and backslashes inside binaries, so a
  # credential carrying either appears in the rendered failure in that
  # escaped form as well as verbatim.
  defp occurrences(value) do
    escaped = value |> String.replace("\\", "\\\\") |> String.replace("\"", "\\\"")

    [value, escaped] |> Enum.uniq()
  end

  @doc """
  Renders a delivery failure as a bounded, credential-free string.

  The reason an adapter returns is passed through `inspect/2` and then has
  the configured relay username and password replaced. The log line
  therefore carries the failure class (`:tls_failed`, an SMTP rejection,
  a timeout) and never a secret, the same rule the OIDC callback rescue
  follows for exception messages.
  """
  @spec redact_error(term()) :: String.t()
  def redact_error(reason) do
    rendered = inspect(reason, limit: 10, printable_limit: 200)

    config = Application.get_env(:pnyx, __MODULE__, [])

    Enum.reduce(Keyword.take(config, @credential_keys), rendered, fn
      {_key, value}, text when is_binary(value) and value != "" ->
        Enum.reduce(occurrences(value), text, &String.replace(&2, &1, "[redacted]"))

      {_key, _value}, text ->
        text
    end)
    |> String.slice(0, @max_error_length)
  end
end
