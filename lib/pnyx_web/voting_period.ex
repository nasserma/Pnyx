defmodule PnyxWeb.VotingPeriod do
  @moduledoc """
  Member-facing wording for the voting period of a
  question (owner ruling 2026-12-05).

  Every question states when voting and positions end. The results stay
  visible as they are; only voting and the writing of positions stop.
  """

  alias Pnyx.Statements.Statement

  @doc """
  The sentence shown on the question page: when voting and position
  end, or that they closed on the end date.

  ## Examples

      iex> line(%Statement{voting_closes_at: ~U[2026-12-12 18:00:00Z]}, ~U[2026-12-01 10:00:00Z])
      "Voting and positions end on 12 December 2026."

      iex> line(%Statement{voting_closes_at: ~U[2026-12-12 18:00:00Z]}, ~U[2026-12-13 10:00:00Z])
      "Voting and positions closed on 12 December 2026."
  """
  @spec line(Statement.t(), DateTime.t() | nil) :: String.t()
  def line(%Statement{} = statement, now \\ nil) do
    if Statement.voting_closed?(statement, now) do
      "Voting and positions closed on #{format_date(statement.voting_closes_at)}."
    else
      "Voting and positions end on #{format_date(statement.voting_closes_at)}."
    end
  end

  @doc """
  A date written for members: day, month and year, no padding.
  """
  @spec format_date(DateTime.t() | Date.t()) :: String.t()
  def format_date(%DateTime{year: year, month: month, day: day}),
    do: "#{day} #{Calendar.strftime(Date.new!(year, month, day), "%B %Y")}"

  def format_date(%Date{} = date), do: "#{date.day} #{Calendar.strftime(date, "%B %Y")}"

  @doc """
  The moment voting ends on a chosen end date: the last second of that
  day, so the whole day is open and the page states the date.
  """
  @spec end_of_day(Date.t()) :: DateTime.t()
  def end_of_day(%Date{} = date) do
    {:ok, end_of_day} = DateTime.new(date, ~T[23:59:59], "Etc/UTC")
    end_of_day
  end
end
