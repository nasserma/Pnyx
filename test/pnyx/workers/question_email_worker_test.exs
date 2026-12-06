defmodule Pnyx.QuestionEmailWorkerTest do
  @moduledoc """
  The sending run for the email about questions (design of record,
  review/emailDigestDesign-2026-12-06.md, part 3): which members are
  written to on a given day, the marking of a member after a send, and
  the window of the first and of a later email.
  """

  use Pnyx.DataCase

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog
  import Swoosh.TestAssertions, only: [refute_email_sent: 0]
  import Pnyx.AccountsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Accounts
  alias Pnyx.Accounts.User
  alias Pnyx.Mailer
  alias Pnyx.Repo
  alias Pnyx.Statements.Statement
  alias Pnyx.Workers.QuestionEmailWorker

  # The sending hour at the default offset of 0 (UTC).
  @monday ~U[2026-12-07 07:00:00Z]
  @second_monday ~U[2026-12-14 07:00:00Z]
  @third_monday ~U[2026-12-21 07:00:00Z]
  @tuesday ~U[2026-12-08 07:00:00Z]

  defp member(frequency) do
    {:ok, user} =
      user_fixture()
      |> Accounts.update_email_choices(%{
        "email_frequency" => frequency,
        "email_open_question_lists" => "closing_date"
      })

    user
  end

  defp stored(%User{} = user), do: Repo.get!(User, user.id)

  defp open_question(title), do: statement_fixture(title: title)

  defp ended_question(title, days_before_run) do
    at = DateTime.add(@monday, -days_before_run, :day)

    Repo.update_all(
      from(s in Statement, where: s.id == ^statement_fixture(title: title).id),
      set: [voting_closes_at: DateTime.truncate(at, :second)]
    )
  end

  defp with_failing_mailer(_context) do
    previous = Application.get_env(:pnyx, Mailer)

    Application.put_env(:pnyx, Mailer, adapter: Pnyx.QuestionEmailWorkerTest.FailingAdapter)

    on_exit(fn -> Application.put_env(:pnyx, Mailer, previous) end)

    :ok
  end

  describe "which members are chosen on a given day" do
    test "a daily member is written to on any day" do
      daily = member("daily")
      weekly = member("weekly")
      biweekly = member("biweekly")
      open_question("Open for the daily member")

      assert {:ok, summary} = QuestionEmailWorker.run(@tuesday)

      assert summary.sent == 1
      assert_written_to(daily.email)
      refute_written_to(weekly.email)
      refute_written_to(biweekly.email)
      assert stored(daily).questions_email_sent_at == @tuesday
      assert stored(weekly).questions_email_sent_at == nil
    end

    test "a weekly member is written to on a Monday only" do
      weekly = member("weekly")
      open_question("Open for the weekly member")

      assert {:ok, summary} = QuestionEmailWorker.run(@tuesday)
      assert summary.sent == 0
      refute_written_to(weekly.email)
      assert stored(weekly).questions_email_sent_at == nil

      assert {:ok, summary} = QuestionEmailWorker.run(@monday)
      assert summary.sent == 1
      assert_written_to(weekly.email)
      assert stored(weekly).questions_email_sent_at == @monday
    end

    test "a biweekly member is written to on alternate Mondays only" do
      biweekly = member("biweekly")
      open_question("Open for the biweekly member")

      assert {:ok, summary} = QuestionEmailWorker.run(@second_monday)
      assert summary.sent == 0
      refute_written_to(biweekly.email)
      assert stored(biweekly).questions_email_sent_at == nil

      assert {:ok, summary} = QuestionEmailWorker.run(@third_monday)
      assert summary.sent == 1
      assert_written_to(biweekly.email)
      assert stored(biweekly).questions_email_sent_at == @third_monday
    end

    test "the first biweekly Monday is 5 January 2026 and every second Monday after it" do
      assert QuestionEmailWorker.due_frequencies(~D[2026-01-05]) == [
               "daily",
               "weekly",
               "biweekly"
             ]

      assert QuestionEmailWorker.due_frequencies(~D[2026-01-12]) == ["daily", "weekly"]

      assert QuestionEmailWorker.due_frequencies(~D[2026-01-19]) == [
               "daily",
               "weekly",
               "biweekly"
             ]

      assert QuestionEmailWorker.due_frequencies(~D[2026-12-07]) == [
               "daily",
               "weekly",
               "biweekly"
             ]

      assert QuestionEmailWorker.due_frequencies(~D[2026-12-14]) == ["daily", "weekly"]
      assert QuestionEmailWorker.due_frequencies(~D[2026-12-06]) == ["daily"]
      assert QuestionEmailWorker.due_frequencies(~D[2026-12-31]) == ["daily"]
    end

    test "a member with frequency none is never written to" do
      silent = member("none")
      open_question("Open for nobody who asked")

      assert {:ok, summary} = QuestionEmailWorker.run(@monday)

      assert summary.sent == 0
      refute_written_to(silent.email)
      assert stored(silent).questions_email_sent_at == nil
    end

    test "nothing is sent outside the sending hour in the instance's time zone" do
      daily = member("daily")
      open_question("Open question")

      assert {:ok, :not_the_hour} = QuestionEmailWorker.run(~U[2026-12-08 08:00:00Z])
      assert {:ok, :not_the_hour} = QuestionEmailWorker.run(~U[2026-12-08 06:59:00Z])
      refute_written_to(daily.email)
      assert stored(daily).questions_email_sent_at == nil
    end

    test "the sending hour follows the instance's time zone, daylight saving included" do
      previous = Application.get_env(:pnyx, :instance_time_zone)
      Application.put_env(:pnyx, :instance_time_zone, "America/Toronto")
      on_exit(fn -> Application.put_env(:pnyx, :instance_time_zone, previous) end)

      daily = member("daily")
      open_question("Open question")

      # 07:00 at Toronto in December (UTC-5) is 12:00 UTC.
      assert {:ok, :not_the_hour} = QuestionEmailWorker.run(~U[2026-12-08 07:00:00Z])
      assert {:ok, summary} = QuestionEmailWorker.run(~U[2026-12-08 12:00:00Z])
      assert summary.sent == 1
      assert_written_to(daily.email)

      # 07:00 at Toronto in July (UTC-4) is 11:00 UTC.
      Application.put_env(:pnyx, :instance_time_zone, "America/Toronto")
      assert {:ok, :not_the_hour} = QuestionEmailWorker.run(~U[2026-07-08 12:00:00Z])
    end

    test "the time zone is read from the environment as a zone name" do
      assert QuestionEmailWorker.time_zone_from_env(nil) == "Etc/UTC"
      assert QuestionEmailWorker.time_zone_from_env("") == "Etc/UTC"
      assert QuestionEmailWorker.time_zone_from_env(" America/Toronto ") == "America/Toronto"
      assert QuestionEmailWorker.time_zone_from_env("Europe/Berlin") == "Europe/Berlin"

      for bad <- ["half", "-5", "Toronto", "America/Nowhere"] do
        assert_raise RuntimeError, ~r/INSTANCE_TIME_ZONE/, fn ->
          QuestionEmailWorker.time_zone_from_env(bad)
        end
      end
    end
  end

  describe "the window of the ended questions" do
    test "the first email covers the fourteen days before it" do
      daily = member("daily")
      ended_question("Ended ten days before", 10)
      ended_question("Ended twenty days before", 20)

      assert {:ok, summary} = QuestionEmailWorker.run(@monday)
      assert summary.sent == 1

      assert_written_to(daily.email, ~r/Ended ten days before/)
      refute_written_to(daily.email, ~r/Ended twenty days before/)
    end

    test "a later email covers the time since the previous one" do
      daily = member("daily")
      open_question("Still open")
      ended_question("Ended before the first email", 10)
      ended_question("Ended between the two emails", 0)

      assert {:ok, _} = QuestionEmailWorker.run(@monday)
      assert_written_to(daily.email, ~r/Ended before the first email/)

      {:ok, next_day} = DateTime.new(~D[2026-12-08], ~T[07:00:00], "Etc/UTC")

      assert {:ok, summary} = QuestionEmailWorker.run(next_day)
      assert summary.sent == 1

      # The mailbox keeps the first email; the later one is the last.
      [_first, later] = sent_to(daily.email)
      refute later.text_body =~ "Ended before the first email"
      assert later.text_body =~ "Ended between the two emails"
      assert stored(daily).questions_email_sent_at == next_day
    end

    test "a member whose lists are both empty receives nothing and stays unmarked" do
      daily = member("daily")

      {:ok, silent_daily} =
        Accounts.update_email_choices(daily, %{"email_include_ended_questions" => "false"})

      assert {:ok, summary} = QuestionEmailWorker.run(@monday)

      assert summary.nothing_to_send == 1
      assert summary.sent == 0
      refute_written_to(silent_daily.email)
      assert stored(silent_daily).questions_email_sent_at == nil
    end
  end

  describe "a failed send" do
    setup :with_failing_mailer

    @tag capture_log: true
    test "does not mark the member, logs without the address, and the next run writes again" do
      daily = member("daily")
      open_question("Open question")

      log =
        capture_log(fn ->
          {:ok, summary} = QuestionEmailWorker.run(@monday)
          send(self(), {:run_summary, summary})
        end)

      assert_received {:run_summary, %{sent: 0, failed: 1}}
      assert log =~ "member id #{daily.id}"
      refute log =~ daily.email
      assert stored(daily).questions_email_sent_at == nil

      # The mailer works again: the next run writes to the member and
      # marks it.
      Application.put_env(:pnyx, Mailer, adapter: Swoosh.Adapters.Test)
      assert {:ok, summary} = QuestionEmailWorker.run(~U[2026-12-08 07:00:00Z])
      assert summary.sent == 1
      assert_written_to(daily.email)
      assert stored(daily).questions_email_sent_at == ~U[2026-12-08 07:00:00Z]
    end
  end

  # The test adapter sends {:email, email} to the calling process. These
  # read the mailbox by address: an `assert_received` pattern cannot hold
  # a member's address.
  defp sent_to(address) do
    {:messages, messages} = Process.info(self(), :messages)

    for {:email, %{to: [{"", ^address}]} = email} <- messages, do: email
  end

  defp assert_written_to(address), do: assert([_ | _] = sent_to(address))
  defp refute_written_to(address), do: assert([] = sent_to(address))

  defp assert_written_to(address, text) do
    assert [%{text_body: body} | _] = sent_to(address)
    assert body =~ text
  end

  defp refute_written_to(address, text) do
    refute Enum.any?(sent_to(address), fn email -> email.text_body =~ text end)
  end

  defmodule FailingAdapter do
    @moduledoc false
    def deliver(_email, _config), do: {:error, :forced_failure}
    def validate_config(config), do: {:ok, config}
  end
end
