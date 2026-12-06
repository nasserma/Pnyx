defmodule Pnyx.Statements.QuestionEmailQueries do
  @moduledoc """
  The queries behind the email about questions (design of record,
  review/emailDigestDesign-2026-12-06.md, part 2).

  An open question is one whose approval state is open and whose voting
  has not ended at the time of the query. An ended question is one whose
  voting end falls inside a time window.

  The two orders of open questions are by activity (the latest of the
  votes and the positions added, most recent first; a question with
  neither goes last, newest first) and by closing date (soonest to end
  first). The front page's activity ordering
  (`StatementQueries.get_recently_active_statements/1`) reads votes
  only and drops a question that has none, so it is not reused here.

  The outcome of an ended question holds the counts for, against and
  abstain (read through `Pnyx.Votes.count_by_response_map_for_statements/2`,
  the same tally the question pages use), the number of members who
  took part (distinct authors among the votes and the positions) and
  the number of positions written. No member is named in it, so an
  operator's email carries the same figures as any member's.
  """

  import Ecto.Query, warn: false

  alias Pnyx.Opinions.Opinion
  alias Pnyx.OpinionsStatements.OpinionStatement
  alias Pnyx.Repo
  alias Pnyx.Statements.Statement
  alias Pnyx.Votes
  alias Pnyx.Votes.Vote

  @type question :: %{
          __struct__: nil,
          id: integer(),
          public_number: integer() | nil,
          title: String.t(),
          category: String.t() | nil,
          voting_closes_at: DateTime.t() | nil,
          last_activity_at: NaiveDateTime.t() | nil
        }

  @type outcome :: %{
          __struct__: nil,
          for: non_neg_integer(),
          against: non_neg_integer(),
          abstain: non_neg_integer(),
          participants: non_neg_integer(),
          positions: non_neg_integer()
        }

  @doc """
  The open questions in one of the two orders of the design.

  `order` is `:activity` (the latest of the votes and the positions
  added, most recent first) or `:closing_date` (soonest to end first).
  """
  @spec open_questions(:activity | :closing_date) :: [question()]
  def open_questions(order) when order in [:activity, :closing_date] do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    base_query()
    |> where_open(now)
    |> order_questions(order)
    |> select_questions(order)
    |> Repo.all()
  end

  @doc """
  The questions whose voting ended inside the window: `since` inclusive,
  `until` exclusive. Most recently ended first.
  """
  @spec ended_questions(DateTime.t(), DateTime.t()) :: [question()]
  def ended_questions(since, until) do
    since = DateTime.truncate(since, :second)
    until = DateTime.truncate(until, :second)

    base_query()
    |> where([s], s.approval_state == :open)
    |> where([s], s.voting_closes_at >= ^since and s.voting_closes_at < ^until)
    |> order_by([s], desc: s.voting_closes_at, desc: s.id)
    |> select_questions(:closing_date)
    |> Repo.all()
  end

  @doc """
  The outcome of each of the questions: the counts for, against and
  abstain, the number of members who took part and the number of
  positions written. A question with no row returns zeroes.
  """
  @spec outcomes([integer()]) :: %{optional(integer()) => outcome()}
  def outcomes([]), do: %{}

  def outcomes(question_ids) when is_list(question_ids) do
    counts = Votes.count_by_response_map_for_statements(question_ids)
    positions = position_counts(question_ids)
    participants = participant_counts(question_ids)

    Map.new(question_ids, fn id ->
      by_answer = Map.get(counts, id, %{})

      {id,
       %{
         for: Map.get(by_answer, :for, 0),
         against: Map.get(by_answer, :against, 0),
         abstain: Map.get(by_answer, :abstain, 0),
         participants: Map.get(participants, id, 0),
         positions: Map.get(positions, id, 0)
       }}
    end)
  end

  defp base_query do
    from(s in Statement,
      left_join: hs in "halls_statements",
      as: :main_link,
      on: hs.statement_id == s.id and hs.is_main == true,
      left_join: h in "halls",
      as: :main_hall,
      on: h.id == hs.hall_id
    )
  end

  # The same two predicates the feed queries use (an open question whose
  # end time is not set counts as not ended).
  defp where_open(query, now) do
    where(query, [s], s.approval_state == :open)
    |> where([s], is_nil(s.voting_closes_at) or s.voting_closes_at > ^now)
  end

  defp order_questions(query, :activity) do
    query
    |> join_activity()
    |> order_by([s, vote_activity: v, position_activity: p],
      desc_nulls_last: fragment("GREATEST(?, ?)", v.at, p.at),
      desc: s.inserted_at,
      desc: s.id
    )
  end

  defp order_questions(query, :closing_date) do
    order_by(query, [s], asc: s.voting_closes_at, asc: s.id)
  end

  defp select_questions(query, :activity) do
    select(query, [s, main_hall: h, vote_activity: v, position_activity: p], %{
      id: s.id,
      public_number: s.public_number,
      title: s.title,
      category: h.name,
      voting_closes_at: s.voting_closes_at,
      last_activity_at: fragment("GREATEST(?, ?)", v.at, p.at)
    })
  end

  defp select_questions(query, _) do
    select(query, [s, main_hall: h], %{
      id: s.id,
      public_number: s.public_number,
      title: s.title,
      category: h.name,
      voting_closes_at: s.voting_closes_at,
      last_activity_at: nil
    })
  end

  # The latest vote on each question and the latest position added to
  # each, as two grouped subqueries joined to the questions. The join
  # rows of positions carry no time of their own, so a position counts
  # at the time its opinion was written.
  defp join_activity(query) do
    vote_activity =
      from(v in Vote,
        group_by: v.statement_id,
        select: %{statement_id: v.statement_id, at: max(v.updated_at)}
      )

    position_activity =
      from(os in OpinionStatement,
        join: o in Opinion,
        on: o.id == os.opinion_id,
        group_by: os.statement_id,
        select: %{statement_id: os.statement_id, at: max(o.inserted_at)}
      )

    query
    |> join(:left, [s], v in subquery(vote_activity), as: :vote_activity, on: v.statement_id == s.id)
    |> join(:left, [s], p in subquery(position_activity),
      as: :position_activity,
      on: p.statement_id == s.id
    )
  end

  defp position_counts(question_ids) do
    from(os in OpinionStatement,
      where: os.statement_id in ^question_ids,
      group_by: os.statement_id,
      select: {os.statement_id, count(os.statement_id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp participant_counts(question_ids) do
    voters =
      from(v in Vote,
        where: v.statement_id in ^question_ids,
        select: %{statement_id: v.statement_id, author_id: v.author_id}
      )

    writers =
      from(os in OpinionStatement,
        join: o in Opinion,
        on: o.id == os.opinion_id,
        where: os.statement_id in ^question_ids,
        select: %{statement_id: os.statement_id, author_id: o.author_id}
      )

    from(x in subquery(union_all(voters, ^writers)),
      group_by: x.statement_id,
      select: {x.statement_id, count(x.author_id, :distinct)}
    )
    |> Repo.all()
    |> Map.new()
  end
end
