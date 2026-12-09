defmodule Pnyx.Workers.OperatorEmailWorker do
  @moduledoc """
  The scheduled email to operators listing the actions waiting on them.

  One email goes to every operator account with a confirmed address. It
  lists what the three operator worklists list at the moment of sending:
  the accounts on Membership, the questions on Question
  Approvals and the questions on Uncategorized. Nothing is sent when all
  three lists are empty.

  The run follows the instance's time zone (`:instance_time_zone`, from
  `INSTANCE_TIME_ZONE`) and sends at 07:00 there, so daylight saving is
  followed; the job queue wakes the worker every hour and the worker
  sends only in the hour that is 07:00 in that zone. The cadence comes
  from `:operator_email_frequency` (`OPERATOR_EMAIL_FREQUENCY`): daily
  sends on every such run, weekly sends on Mondays only.

  A failed send to one operator is logged without the address and does
  not stop the run for the others.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  alias Pnyx.Accounts
  alias Pnyx.Accounts.User
  alias Pnyx.Accounts.UserNotifier
  alias Pnyx.Mailer
  alias Pnyx.Workers.QuestionEmailWorker

  @run_hour 7
  @monday 1
  @default_frequency "weekly"
  @frequencies ["daily", "weekly"]

  @empty_summary %{sent: 0, nothing_to_send: 0, failed: 0}

  @impl Oban.Worker
  def perform(_job) do
    run(DateTime.utc_now())
    :ok
  end

  @doc """
  The sending run at a given moment (UTC). Test and development call it
  with a fixed time; the scheduled job calls it with the current time.

  Returns `{:ok, :not_the_hour}` when the moment is not 07:00 in the
  instance's time zone, `{:ok, :not_due}` when the cadence does not call
  for a send that day, and `{:ok, summary}` with the counts of operators
  written to, operators with nothing to write about and failed sends.
  """
  @spec run(DateTime.t()) :: {:ok, map()} | {:ok, :not_the_hour | :not_due}
  def run(%DateTime{} = now) do
    now = DateTime.truncate(now, :second)

    local_now =
      DateTime.shift_zone!(now, QuestionEmailWorker.instance_time_zone(), Tzdata.TimeZoneDatabase)

    cond do
      local_now.hour != @run_hour ->
        Logger.debug("Operator email: not the sending hour in the instance's time zone")
        {:ok, :not_the_hour}

      not due?(DateTime.to_date(local_now)) ->
        Logger.debug("Operator email: not a sending day for the configured cadence")
        {:ok, :not_due}

      true ->
        send_run(now)
    end
  end

  @doc """
  Whether the configured cadence calls for a send on a given day in the
  instance's time zone: daily on every day, weekly on a Monday.
  """
  @spec due?(Date.t()) :: boolean()
  def due?(%Date{} = local_date) do
    case frequency() do
      "daily" -> true
      "weekly" -> Date.day_of_week(local_date) == @monday
    end
  end

  @doc """
  The configured cadence of the email, `"daily"` or `"weekly"`.
  """
  @spec frequency() :: String.t()
  def frequency,
    do: Application.get_env(:pnyx, :operator_email_frequency, @default_frequency)

  @doc """
  Reads the cadence from the environment. Absent or empty means weekly;
  any other value must be one of the two words, so a typo does not
  silently change how often operators are written to.
  """
  @spec frequency_from_env(nil | binary()) :: String.t()
  def frequency_from_env(nil), do: @default_frequency
  def frequency_from_env(""), do: @default_frequency

  def frequency_from_env(raw) when is_binary(raw) do
    value = String.trim(raw)

    cond do
      value == "" ->
        @default_frequency

      value in @frequencies ->
        value

      true ->
        raise("OPERATOR_EMAIL_FREQUENCY must be \"daily\" or \"weekly\", got: #{inspect(raw)}")
    end
  end

  defp send_run(now) do
    summary =
      Accounts.list_operators()
      |> Enum.filter(&confirmed_address?/1)
      |> Enum.reduce(@empty_summary, fn operator, counts -> send_to(operator, counts) end)

    Logger.info(
      "Operator email run at #{now}: #{summary.sent} sent, " <>
        "#{summary.nothing_to_send} with nothing to write about, #{summary.failed} failed"
    )

    {:ok, summary}
  end

  # A confirmed address is one the member has confirmed and that is not
  # blank; an operator without one is skipped.
  defp confirmed_address?(%User{email: email, email_confirmed_at: %NaiveDateTime{}})
       when is_binary(email),
       do: String.trim(email) != ""

  defp confirmed_address?(_user), do: false

  defp send_to(operator, counts) do
    case deliver(operator) do
      :sent ->
        %{counts | sent: counts.sent + 1}

      :nothing_to_send ->
        %{counts | nothing_to_send: counts.nothing_to_send + 1}

      {:failed, reason} ->
        # The operator is named by its row id only: the address stays out
        # of the log, as does the body.
        Logger.error(
          "Operator email not sent (operator id #{operator.id}): #{Mailer.redact_error(reason)}"
        )

        %{counts | failed: counts.failed + 1}
    end
  end

  # An exception raised on the way to the relay counts as a failed send
  # too, so one operator's failure never stops the run for the others.
  defp deliver(operator) do
    UserNotifier.deliver_operator_email(operator)
  rescue
    error -> {:failed, Exception.message(error)}
  else
    {:ok, _email} -> :sent
    {:error, :nothing_to_send} -> :nothing_to_send
    {:error, reason} -> {:failed, reason}
  end
end
