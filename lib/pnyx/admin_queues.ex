defmodule Pnyx.AdminQueues do
  @moduledoc """
  The three operator action queues, counted in one place.

  The Admin page, the Admin entry badge in the header and the footer, and
  the operator email all report the size of the same three queues:
  Membership, Question Approvals and Uncategorized Questions.
  `counts/0` is the one function they read, and each number it returns is
  the count query that sits beside the list query its worklist page reads:

    * `Pnyx.Accounts.count_waiting_list_users/0` beside
      `Pnyx.Accounts.list_waiting_list_users/0`
    * `Pnyx.Statements.count_statements_waiting_for_approval/0` beside
      `Pnyx.Statements.list_statements_waiting_for_approval/0`
    * `Pnyx.HallsStatements.count_statements_by_main_hall/1` beside
      `Pnyx.HallsStatements.list_statements_by_main_hall/2`, for
      `Pnyx.Halls.uncategorized_hall/0`

  A number and its page therefore cannot disagree: they are the same
  definition over the same rows.
  """

  alias Pnyx.Accounts
  alias Pnyx.Halls
  alias Pnyx.HallsStatements
  alias Pnyx.Statements

  @doc """
  The number of items waiting on operator action in each of the three
  approval queues.
  """
  @spec counts() :: %{
          membership_approvals: non_neg_integer(),
          question_approvals: non_neg_integer(),
          uncategorized_questions: non_neg_integer()
        }
  def counts do
    %{
      membership_approvals: Accounts.count_waiting_list_users(),
      question_approvals: Statements.count_statements_waiting_for_approval(),
      uncategorized_questions:
        HallsStatements.count_statements_by_main_hall(Halls.uncategorized_hall())
    }
  end
end
