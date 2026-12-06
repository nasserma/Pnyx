defmodule Pnyx.Legal do
  @moduledoc """
  Instance legal-page configuration (owner ruling 2026-10-04, Stage 4.6).

  The terms and privacy pages render from these values so an instance
  configures its own legal posture instead of editing page markup. Every
  value is optional: when one is unset the page shows a neutral
  non-committal placeholder (for example "the operators") rather than any
  hardcoded name, jurisdiction, or retention period. A production instance
  is expected to set all four.

  Configuration keys under `:pnyx`:

      config :pnyx,
        legal_host: "Host of record"                  # named in both pages
        legal_contact: "contact@example.org"          # Contact lines
        legal_jurisdiction: "Ontario, Canada"         # Terms governing law
        legal_log_retention_days: 14                  # log deletion window
        legal_backup_retention_days: 30               # backup rotation window

  Environment wiring happens in config files or runtime.exs per instance;
  each instance sets its own values at deploy time.
  """

  @host_default "the operators"
  @contact_default "the operators, through the instance administrator"
  @jurisdiction_default "the laws applicable at the instance's place of operation"

  @spec host() :: String.t()
  def host, do: value(:legal_host, @host_default)

  @spec contact() :: String.t()
  def contact, do: value(:legal_contact, @contact_default)

  @doc """
  True only when a real contact address is configured (LEGAL_CONTACT).
  Gates contact links in member surfaces: with no configured address the
  fallback is plain-text guidance, never a dead mailto.
  """
  @spec contact_configured?() :: boolean()
  def contact_configured? do
    case Application.get_env(:pnyx, :legal_contact) do
      v when is_binary(v) and v != "" -> true
      _ -> false
    end
  end

  @spec jurisdiction() :: String.t()
  def jurisdiction, do: value(:legal_jurisdiction, @jurisdiction_default)

  @spec log_retention_days() :: pos_integer() | nil
  def log_retention_days, do: day_value(:legal_log_retention_days)

  @spec backup_retention_days() :: pos_integer() | nil
  def backup_retention_days, do: day_value(:legal_backup_retention_days)

  @doc "Human phrase for the log-retention window, or nil when unconfigured."
  @spec log_retention_phrase() :: String.t() | nil
  def log_retention_phrase, do: retention_phrase(log_retention_days())

  @doc "Human phrase for the backup-retention window, or nil when unconfigured."
  @spec backup_retention_phrase() :: String.t() | nil
  def backup_retention_phrase, do: retention_phrase(backup_retention_days())

  defp value(key, default) do
    case Application.get_env(:pnyx, key) do
      v when is_binary(v) and v != "" -> v
      _ -> default
    end
  end

  defp day_value(key) do
    case Application.get_env(:pnyx, key) do
      v when is_integer(v) and v > 0 -> v
      _ -> nil
    end
  end

  defp retention_phrase(nil), do: nil
  defp retention_phrase(1), do: "1 day"
  defp retention_phrase(days), do: "#{days} days"
end