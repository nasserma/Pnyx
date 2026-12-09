defmodule Pnyx.AdminQueuesTest do
  @moduledoc """
  Owner ruling 2026-12-08: each number the Admin page, the Admin badge and
  the operator email report is the count query that sits beside its
  worklist's list query, so a count and its page cannot disagree. These
  tests hold the two together on data that mixes items in each queue with
  items that look similar and are not in it.
  """

  use Pnyx.DataCase

  import Ecto.Query
  import Pnyx.AccountsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.Accounts
  alias Pnyx.AdminQueues
  alias Pnyx.Halls
  alias Pnyx.HallsStatements
  alias Pnyx.Repo
  alias Pnyx.Statements
  alias Pnyx.Statements.Statement

  defp waiting_list_account! do
    {:ok, user} = Accounts.update_role(user_fixture(), "waiting_list")
    user
  end

  defp with_approval_state(statement, state) do
    Repo.update_all(
      from(s in Statement, where: s.id == ^statement.id),
      set: [approval_state: state]
    )

    Statements.get_statement!(statement.id)
  end

  defp statement_in_hall!(title, hall_name) do
    statement = statement_fixture(%{title: title})
    {:ok, _} = HallsStatements.sync!(statement.id, %{main_tag: hall_name, other_tags: []})
    statement
  end

  describe "count_waiting_list_users/0" do
    test "equals the length of the list on mixed roles" do
      waiting_list_account!()
      waiting_list_account!()

      # Accounts that look similar and are not on the waiting list.
      _approved = user_fixture()
      _operator = admin_fixture()
      {:ok, _blocked} = Accounts.update_role(user_fixture(), "blocked")

      list = Accounts.list_waiting_list_users()

      assert Accounts.count_waiting_list_users() == length(list)
      assert length(list) == 2
    end
  end

  describe "count_statements_waiting_for_approval/0" do
    test "equals the length of the list on mixed approval states" do
      _first = with_approval_state(statement_fixture(%{title: "Waiting one"}), :waiting)
      _second = with_approval_state(statement_fixture(%{title: "Waiting two"}), :waiting)

      # Questions that look similar and are not waiting for approval.
      _declined = with_approval_state(statement_fixture(%{title: "Declined one"}), :declined)
      _open = statement_fixture(%{title: "Already open"})

      list = Statements.list_statements_waiting_for_approval()

      assert Statements.count_statements_waiting_for_approval() == length(list)
      assert length(list) == 2
    end
  end

  describe "count_statements_by_main_hall/1" do
    test "equals the length of the list on mixed hall positions and states" do
      _first = statement_in_hall!("Uncategorized one", Halls.uncategorized_hall())
      _second = statement_in_hall!("Uncategorized two", Halls.uncategorized_hall())

      # A statement that carries the queue as a second tag, not as its main
      # hall, and one in the queue that is no longer open.
      lookalike = statement_fixture(%{title: "Second tag only"})

      {:ok, _} =
        HallsStatements.sync!(lookalike.id, %{
          main_tag: "ai",
          other_tags: [Halls.uncategorized_hall()]
        })

      declined =
        statement_in_hall!("Declined in the queue", Halls.uncategorized_hall())
        |> with_approval_state(:declined)

      assert declined.approval_state == :declined

      list = HallsStatements.list_statements_by_main_hall(Halls.uncategorized_hall())

      assert HallsStatements.count_statements_by_main_hall(Halls.uncategorized_hall()) ==
               length(list)

      assert length(list) == 2
    end
  end

  describe "counts/0" do
    test "returns the three queue sizes, in step with their lists" do
      waiting_list_account!()
      _waiting = with_approval_state(statement_fixture(%{title: "A held question"}), :waiting)
      _uncategorized = statement_in_hall!("A queue question", Halls.uncategorized_hall())

      assert %{
               membership_approvals: 1,
               question_approvals: 1,
               uncategorized_questions: 1
             } = AdminQueues.counts()
    end

    test "reports zero for each empty queue" do
      assert AdminQueues.counts() == %{
               membership_approvals: 0,
               question_approvals: 0,
               uncategorized_questions: 0
             }
    end
  end
end
