defmodule Pnyx.OperatorEmailWorkerTest do
  @moduledoc """
  The scheduled email to operators: which operators are written to on a
  given day, what the email lists, and the cadence and sending hour drawn
  from the instance's settings.
  """

  use Pnyx.DataCase

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog
  import Pnyx.AccountsFixtures
  import Pnyx.HallsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Accounts
  alias Pnyx.Halls
  alias Pnyx.HallsStatements
  alias Pnyx.Mailer
  alias Pnyx.Repo
  alias Pnyx.Statements
  alias Pnyx.Statements.Statement
  alias Pnyx.Workers.OperatorEmailWorker

  # The sending hour at the default offset of 0 (UTC).
  @monday ~U[2026-12-07 07:00:00Z]
  @tuesday ~U[2026-12-08 07:00:00Z]

  defp waiting_account(name) do
    {:ok, account} =
      user_fixture(%{}, %{name: name})
      |> Accounts.update_role("waiting_list")

    account
  end

  defp waiting_question(title, halls \\ nil) do
    attrs = %{title: title}
    attrs = if halls, do: Map.put(attrs, :halls, halls), else: attrs

    statement = statement_fixture(attrs)

    Repo.update_all(
      from(s in Statement, where: s.id == ^statement.id),
      set: [approval_state: :waiting]
    )

    Statements.get_statement!(statement.id)
  end

  defp uncategorized_question(title) do
    statement = statement_fixture(%{title: title})

    {:ok, _} =
      HallsStatements.sync!(statement.id, %{
        main_tag: Halls.uncategorized_hall(),
        other_tags: []
      })

    statement
  end

  defp with_frequency(frequency) do
    previous = Application.get_env(:pnyx, :operator_email_frequency)

    Application.put_env(:pnyx, :operator_email_frequency, frequency)

    on_exit(fn -> Application.put_env(:pnyx, :operator_email_frequency, previous) end)
  end

  defp with_failing_mailer(_context) do
    previous = Application.get_env(:pnyx, Mailer)

    Application.put_env(:pnyx, Mailer, adapter: Pnyx.OperatorEmailWorkerTest.FailingAdapter)

    on_exit(fn -> Application.put_env(:pnyx, Mailer, previous) end)

    :ok
  end

  describe "which operators are chosen on a given day" do
    test "weekly sends on a Monday and not on another weekday" do
      operator = admin_fixture()
      uncategorized_question("A question for the weekly run")

      assert {:ok, :not_due} = OperatorEmailWorker.run(@tuesday)
      refute_sent_to(operator.email)

      assert {:ok, summary} = OperatorEmailWorker.run(@monday)

      assert summary.sent == 1
      assert_sent_to(operator.email)
    end

    test "daily sends on a day that is not a Monday" do
      with_frequency("daily")

      operator = admin_fixture()
      uncategorized_question("A question for the daily run")

      assert {:ok, summary} = OperatorEmailWorker.run(@tuesday)

      assert summary.sent == 1
      assert_sent_to(operator.email)
    end

    test "nothing is sent outside the sending hour in the instance's time zone" do
      operator = admin_fixture()
      uncategorized_question("A question outside the hour")

      assert {:ok, :not_the_hour} = OperatorEmailWorker.run(~U[2026-12-07 08:00:00Z])
      assert {:ok, :not_the_hour} = OperatorEmailWorker.run(~U[2026-12-07 06:59:00Z])
      refute_sent_to(operator.email)
    end

    test "the sending hour follows the instance's time zone, daylight saving included" do
      previous = Application.get_env(:pnyx, :instance_time_zone)
      Application.put_env(:pnyx, :instance_time_zone, "America/Toronto")
      on_exit(fn -> Application.put_env(:pnyx, :instance_time_zone, previous) end)

      operator = admin_fixture()
      uncategorized_question("A question at the Toronto hour")

      # 07:00 at Toronto in December (UTC-5) is 12:00 UTC; 07:00 UTC is
      # 02:00 there.
      assert {:ok, :not_the_hour} = OperatorEmailWorker.run(@monday)
      assert {:ok, summary} = OperatorEmailWorker.run(~U[2026-12-07 12:00:00Z])

      assert summary.sent == 1
      assert_sent_to(operator.email)

      # 07:00 at Toronto in July (UTC-4) is 11:00 UTC.
      assert {:ok, :not_the_hour} = OperatorEmailWorker.run(~U[2026-07-06 12:00:00Z])
    end

    test "the cadence is read from the environment as one of two words" do
      assert OperatorEmailWorker.frequency_from_env(nil) == "weekly"
      assert OperatorEmailWorker.frequency_from_env("") == "weekly"
      assert OperatorEmailWorker.frequency_from_env("   ") == "weekly"
      assert OperatorEmailWorker.frequency_from_env(" daily ") == "daily"
      assert OperatorEmailWorker.frequency_from_env("weekly") == "weekly"

      for bad <- ["monthly", "Weekly", "1"] do
        error =
          assert_raise RuntimeError, ~r/OPERATOR_EMAIL_FREQUENCY/, fn ->
            OperatorEmailWorker.frequency_from_env(bad)
          end

        assert error.message =~ bad
      end
    end
  end

  describe "the content of the email" do
    test "nothing is sent when all three lists are empty" do
      operator = admin_fixture()

      assert {:ok, summary} = OperatorEmailWorker.run(@monday)

      assert summary.sent == 0
      assert summary.nothing_to_send == 1
      assert summary.failed == 0
      refute_sent_to(operator.email)
    end

    test "one email lists every waiting item with its count, its text and its link" do
      operator = admin_fixture()
      account = waiting_account("Ada Lovelace")
      held = waiting_question("Should the city build a new library on the east side?")
      uncategorized = uncategorized_question("Where should the new market stand?")

      assert {:ok, summary} = OperatorEmailWorker.run(@monday)
      assert summary.sent == 1

      # The three counts in the email are the three counts the Admin page
      # and the Admin badge read (owner ruling 2026-12-08), on the same rows.
      counts = Pnyx.AdminQueues.counts()

      assert counts == %{
               membership_approvals: 1,
               question_approvals: 1,
               uncategorized_questions: 1
             }

      assert [email] = sent_to(operator.email)
      body = email.text_body

      assert email.subject == "Actions waiting on Pnyx"

      assert body =~
               "3 actions are waiting for an operator: 1 membership approval, " <>
                 "1 question for approval and 1 uncategorized question."

      assert body =~ "Membership (#{counts.membership_approvals})"
      assert body =~ "Ada Lovelace"
      assert body =~ "Registered #{Calendar.strftime(account.inserted_at, "%-d %B %Y")}"
      assert body =~ "#{instance_url()}/admin/approvals"

      assert body =~ "Questions waiting for approval (#{counts.question_approvals})"
      assert body =~ held.title
      assert body =~ "Posed #{Calendar.strftime(held.inserted_at, "%-d %B %Y")}"
      assert body =~ "#{instance_url()}/admin/questions"

      assert body =~ "Uncategorized questions (#{counts.uncategorized_questions})"
      assert body =~ uncategorized.title
      assert body =~ "Open Uncategorized Questions: #{instance_url()}/admin/uncategorized"
    end

    test "the page label for the uncategorized queue carries its display name" do
      operator = admin_fixture()
      uncategorized_question("Where should the new market stand?")

      assert {:ok, _summary} = OperatorEmailWorker.run(@monday)

      assert [email] = sent_to(operator.email)
      assert email.text_body =~ "Open Uncategorized Questions: "
      refute email.text_body =~ "Open Uncategorized: "
    end

    test "a decided item is no longer listed" do
      operator = admin_fixture()
      hall = hall_fixture(%{name: "housing"})
      account = waiting_account("Grace Hopper")

      held =
        waiting_question("Should the city build a new library on the west side?", [hall.name])

      assert {:ok, summary} = OperatorEmailWorker.run(@monday)
      assert summary.sent == 1

      assert [first] = sent_to(operator.email)
      assert first.text_body =~ "Grace Hopper"
      assert first.text_body =~ held.title

      {:ok, _} = Accounts.approve_waiting_list_user(account)
      {:ok, _} = Statements.approve_statement(operator, held)

      # Both lists are empty now, so the next run builds nothing.
      assert {:ok, summary} = OperatorEmailWorker.run(@monday)
      assert summary.sent == 0
      assert summary.nothing_to_send == 1
      assert [_first] = sent_to(operator.email)
    end

    test "a section with no items is left out" do
      operator = admin_fixture()
      uncategorized_question("The only thing waiting")

      assert {:ok, summary} = OperatorEmailWorker.run(@monday)
      assert summary.sent == 1

      assert [email] = sent_to(operator.email)
      body = email.text_body

      assert body =~ "1 action is waiting for an operator: 1 uncategorized question."
      assert body =~ "Uncategorized questions (1)"
      refute body =~ "Membership ("
      refute body =~ "Questions waiting for approval"
    end
  end

  describe "the recipients" do
    test "a member who is not an operator never receives it" do
      operator = admin_fixture()
      member = user_fixture()
      uncategorized_question("A question for the operators")

      assert {:ok, summary} = OperatorEmailWorker.run(@monday)

      assert summary.sent == 1
      assert_sent_to(operator.email)
      refute_sent_to(member.email)
    end

    test "an operator without a confirmed address is skipped" do
      unconfirmed =
        user_fixture(%{}, %{name: "No Address"}, false)
        |> then(fn user ->
          {:ok, user} = Accounts.update_role(user, "admin")
          user
        end)

      assert is_nil(unconfirmed.email_confirmed_at)

      operator = admin_fixture()
      uncategorized_question("A question for the confirmed operator")

      assert {:ok, summary} = OperatorEmailWorker.run(@monday)

      assert summary.sent == 1
      refute_sent_to(unconfirmed.email)
      assert_sent_to(operator.email)
    end
  end

  describe "a failed send" do
    setup :with_failing_mailer

    @tag capture_log: true
    test "is logged without the address and does not stop the run for the others" do
      first = admin_fixture()
      second = admin_fixture()
      uncategorized_question("A question for the failing run")

      log =
        capture_log(fn ->
          {:ok, summary} = OperatorEmailWorker.run(@monday)
          send(self(), {:run_summary, summary})
        end)

      assert_received {:run_summary, %{sent: 0, failed: 2}}
      assert log =~ "operator id #{first.id}"
      assert log =~ "operator id #{second.id}"
      refute log =~ first.email
      refute log =~ second.email
    end
  end

  # The test adapter sends {:email, email} to the calling process. These
  # read the mailbox by address: an `assert_received` pattern cannot hold
  # an account's address.
  defp sent_to(address) do
    {:messages, messages} = Process.info(self(), :messages)

    for {:email, %{to: [{"", ^address}]} = email} <- messages, do: email
  end

  defp instance_url do
    case Application.get_env(:pnyx, :base_url) do
      url when is_binary(url) and url != "" -> String.trim_trailing(url, "/")
      _ -> PnyxWeb.Endpoint.url()
    end
  end

  defp assert_sent_to(address), do: assert([_ | _] = sent_to(address))
  defp refute_sent_to(address), do: assert([] = sent_to(address))

  defmodule FailingAdapter do
    @moduledoc false
    def deliver(_email, _config), do: {:error, :forced_failure}
    def validate_config(config), do: {:ok, config}
  end
end
