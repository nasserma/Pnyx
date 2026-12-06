defmodule Pnyx.Workers.QuestionEmailWorker do
  @moduledoc """
  The sending run for the email about questions (design of record,
  review/emailDigestDesign-2026-12-06.md, part 3).

  The run sends the email to every member whose frequency is due on the
  day it runs:

    - daily: every day.
    - weekly: on a Monday.
    - biweekly: on every second Monday, counted from Monday 5 January
      2026 (the Mondays 5 and 19 January, 2 and 16 February, and so on).

  The run sends at 07:00 in the instance's time zone. The instance's time
  zone is a zone name (`:instance_time_zone`, from `INSTANCE_TIME_ZONE`),
  so daylight saving is followed; the job queue wakes the worker every
  hour and the worker sends only in the hour that is 07:00 in that zone,
  so one run a day sends.

  The ended-questions window of each email runs from the member's last
  successful send, or from fourteen days before the run when the member
  has received none. A member is marked as sent only after a successful
  send; a failed send is logged without the address and leaves the
  member unmarked, so the next run writes to the member again. A member
  whose lists are both empty receives nothing and stays unmarked.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  alias Pnyx.Accounts
  alias Pnyx.Accounts.User
  alias Pnyx.Accounts.UserNotifier
  alias Pnyx.Mailer

  @run_hour 7
  @first_email_days 14
  @monday 1

  # The Monday the biweekly count starts from.
  @biweekly_first_monday ~D[2026-01-05]

  @default_time_zone "Etc/UTC"

  # A fixed moment used only to check that a configured zone name exists.
  @probe_moment ~U[2026-01-01 00:00:00Z]

  @empty_summary %{sent: 0, nothing_to_send: 0, failed: 0}

  @impl Oban.Worker
  def perform(_job) do
    run(DateTime.utc_now())
    :ok
  end

  @doc """
  The sending run at a given moment (UTC). Test and development call
  it with a fixed time; the scheduled job calls it with the current time.

  Returns `{:ok, summary}` with the counts of members written to,
  members with nothing to write about and failed sends, or `{:ok,
  :not_the_hour}` when the moment is not 07:00 in the instance's time
  zone.
  """
  @spec run(DateTime.t()) :: {:ok, map()} | {:ok, :not_the_hour}
  def run(%DateTime{} = now) do
    now = DateTime.truncate(now, :second)
    local_now = local_time(now)

    if local_now.hour != @run_hour do
      Logger.debug("Question email: not the sending hour in the instance's time zone")
      {:ok, :not_the_hour}
    else
      local_date = DateTime.to_date(local_now)

      summary =
        local_date
        |> due_frequencies()
        |> Enum.reduce(@empty_summary, fn frequency, counts ->
          send_frequency(frequency, now, counts)
        end)

      Logger.info(
        "Question email run at #{now}: #{summary.sent} sent, " <>
          "#{summary.nothing_to_send} with nothing to write about, #{summary.failed} failed"
      )

      {:ok, summary}
    end
  end

  @doc """
  The frequencies due on a given day in the instance's time zone.
  """
  @spec due_frequencies(Date.t()) :: [String.t()]
  def due_frequencies(%Date{} = local_date) do
    daily = ["daily"]
    mondays = if monday?(local_date), do: ["weekly"], else: []
    alternate = if monday?(local_date) and second_monday?(local_date), do: ["biweekly"], else: []
    daily ++ mondays ++ alternate
  end

  @doc """
  Reads the instance's time zone name from the environment. Absent or
  empty keeps the neutral default of `#{@default_time_zone}`; any other
  value must be a zone name the time zone database knows, so a typo does
  not silently move the sending hour or the sending day.
  """
  @spec time_zone_from_env(nil | binary()) :: String.t()
  def time_zone_from_env(nil), do: @default_time_zone
  def time_zone_from_env(""), do: @default_time_zone

  def time_zone_from_env(raw) when is_binary(raw) do
    zone = String.trim(raw)

    try do
      DateTime.shift_zone!(@probe_moment, zone, Tzdata.TimeZoneDatabase)
      zone
    rescue
      ArgumentError ->
        raise("INSTANCE_TIME_ZONE must be a time zone name, got: #{inspect(raw)}")
    end
  end

  @doc """
  The instance's time zone name, as configured.
  """
  @spec instance_time_zone() :: String.t()
  def instance_time_zone,
    do: Application.get_env(:pnyx, :instance_time_zone, @default_time_zone)

  defp local_time(%DateTime{} = utc_now) do
    DateTime.shift_zone!(utc_now, instance_time_zone(), Tzdata.TimeZoneDatabase)
  end

  defp monday?(%Date{} = local_date), do: Date.day_of_week(local_date) == @monday

  # The ended-questions window starts at the member's last successful
  # send, or fourteen days before the run for a member's first email.
  defp window_start(%User{questions_email_sent_at: nil}, now),
    do: DateTime.add(now, -@first_email_days, :day)

  defp window_start(%User{questions_email_sent_at: last_sent}, _now), do: last_sent

  # Whole weeks since the first biweekly Monday: an even count is a
  # biweekly Monday.
  defp second_monday?(%Date{} = local_date),
    do: rem(div(Date.diff(local_date, @biweekly_first_monday), 7), 2) == 0

  defp send_frequency(frequency, now, counts) do
    Enum.reduce(Accounts.list_members_with_email_frequency(frequency), counts, fn user, acc ->
      case send_to(user, now) do
        :sent ->
          {:ok, _marked} = Accounts.mark_questions_email_sent(user, now)
          %{acc | sent: acc.sent + 1}

        :nothing_to_send ->
          %{acc | nothing_to_send: acc.nothing_to_send + 1}

        {:failed, reason} ->
          # The member is named by its row id only: the address stays out
          # of the log, as does the body.
          Logger.error(
            "Question email not sent (#{frequency}, member id #{user.id}): #{Mailer.redact_error(reason)}"
          )

          %{acc | failed: acc.failed + 1}
      end
    end)
  end

  # An exception raised on the way to the relay counts as a failed send
  # too, so one member's failure never stops the run for the others.
  defp send_to(user, now) do
    UserNotifier.deliver_question_email(user, since: window_start(user, now), now: now)
  rescue
    error -> {:failed, Exception.message(error)}
  else
    {:ok, _email} -> :sent
    {:error, :nothing_to_send} -> :nothing_to_send
    {:error, reason} -> {:failed, reason}
  end
end
