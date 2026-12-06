defmodule Pnyx.Votes do
  @moduledoc """
  The Votes context.

  Trial-critical invariants:

  - **Direct votes decide.** A member's own vote (`direct: true`, any
    answer including `:abstain`) always wins over their delegation on
    that question. The only writer of `direct: false` rows is
    `DelegationVotes` synthesis, which echoes the delegate's position;
    a synthesized mirror vote is not the member's own vote.
  - **The comment gate keys on a DIRECT vote.**
    `get_current_user_direct_vote/2` is what satisfies the
    vote-to-comment rule (`Opinions.create_comment/1`) and what closes
    the statement-page composer condition — a mirror vote does neither.
  - **Stage 1 comment sorts.** The question-page comment feed orders
    newest-first by default or by upvotes
    (`:order_by_newest_comment_first` /
    `:order_by_top_comment_first` on `list_votes/1`); both are
    replacement orderings of the comment rows, not additive ones.
  """

  import Ecto.Query, warn: false

  alias Pnyx.Countries
  alias Pnyx.Accounts
  alias Pnyx.Accounts.Permissions
  alias Pnyx.Accounts.User
  alias Pnyx.DelegationVotes
  alias Pnyx.Endorsements
  alias Pnyx.FeatureFlags
  alias Pnyx.Authors.Author
  alias Pnyx.Opinions
  alias Pnyx.Opinions.Opinion
  alias Pnyx.OpinionsStatements.OpinionStatement
  alias Pnyx.Statements.Statement
  alias Pnyx.Votes.Vote
  alias Pnyx.Repo

  @doc """
  Returns the list of votes.

  ## Examples

      iex> list_votes()
      [%Vote{}, ...]

  """
  def list_votes do
    Repo.all(Vote)
  end

  def list_votes(opts) when is_list(opts) do
    preload_tables = Keyword.get(opts, :preload, [])

    base_query =
      from(v in Vote,
        join: a in assoc(v, :author),
        left_join: o in assoc(v, :opinion),
        select: v
      )

    Enum.reduce(
      opts,
      base_query,
      fn
        {:author_ids, author_ids}, query ->
          where(query, [v], v.author_id in ^author_ids)

        {:statement_ids, statement_ids}, query ->
          where(query, [v], v.statement_id in ^statement_ids)

        {:opinion_ids, opinion_ids}, query ->
          where(query, [v], v.opinion_id in ^opinion_ids)

        {:twin, twin}, query ->
          where(query, [v], v.twin == ^twin)

        {:direct, direct}, query ->
          where(query, [v], v.direct == ^direct)

        {:without_opinion, without_opinion}, query ->
          where(query, [v], is_nil(v.opinion_id) == ^without_opinion)

        {:order_by, order_by}, query ->
          order_by(query, ^order_by)

        {:order_by_strong_opinions_first, true}, query ->
          from [v, _a, o] in query,
            order_by: [
              desc:
                fragment(
                  "CASE
                  WHEN ? = true THEN 1
                  ELSE 0
                  END",
                  v.direct
                ),
              desc:
                fragment(
                  "CASE
                  WHEN ? IS NULL THEN 0
                  ELSE 1
                  END",
                  v.opinion_id
                ),
              desc:
                fragment(
                  "CASE
                  WHEN ? IS NULL THEN 0
                  ELSE 1
                  END",
                  coalesce(o.source_url, o.source_text)
                ),
              desc: o.likes_count,
              desc: o.descendants_count,
              desc: v.answer
            ]

        {:order_by_recent_opinions_first, true}, query ->
          from [_v, _a, o] in query,
            order_by: [desc_nulls_last: o.date, desc: o.id]

        # Stage 1 comment sorts (one-comment rule): newest = the member comment's
        # creation order; top = the existing upvote machinery (likes_count).
        {:order_by_newest_comment_first, true}, query ->
          from [_v, _a, o] in query,
            order_by: [desc: o.inserted_at, desc: o.id]

        {:order_by_top_comment_first, true}, query ->
          from [_v, _a, o] in query,
            order_by: [desc: o.likes_count, desc: o.inserted_at, desc: o.id]

        {:limit, limit}, query ->
          limit(query, ^limit)

        {:offset, offset}, query ->
          offset(query, ^offset)

        _, query ->
          query
      end
    )
    |> preload(^preload_tables)
    |> Repo.all()
  end

  @doc """
  Returns the list of votes for a statement.

  ## Examples

        iex> list_votes("Nuclear Energy")
        [%Vote{}, ...]

  """
  @spec list_votes(integer, Keyword.t() | nil) :: [Vote.t(), ...]
  def list_votes(statement_id, opts \\ []) do
    include_tables = Keyword.get(opts, :include, [])

    Vote
    |> where([v], v.statement_id == ^statement_id)
    |> preload(^include_tables)
    |> Repo.all()
  end

  @doc """
  Returns the list of votes for a statement with opinion.
  """
  @spec list_votes_with_opinion(integer, Keyword.t()) :: [Vote.t(), ...]
  def list_votes_with_opinion(statement_id, opts \\ []) do
    include_tables = Keyword.get(opts, :include, [])
    exclude_ids = Keyword.get(opts, :exclude_ids, [])
    twin_options = Keyword.get(opts, :twin_options, [true, false])
    source_filter = Keyword.get(opts, :source_filter)
    answer = Keyword.get(opts, :answer)
    author_country = Keyword.get(opts, :author_country)
    limit_opt = Keyword.get(opts, :limit)
    offset_opt = Keyword.get(opts, :offset)

    statement_id
    |> votes_with_opinion_query(exclude_ids, twin_options)
    |> filter_by_source(source_filter)
    |> filter_by_answer(answer)
    |> filter_by_author_country(author_country)
    |> order_votes_with_opinion(opts)
    |> maybe_limit(limit_opt)
    |> maybe_offset(offset_opt)
    |> preload(^include_tables)
    |> Repo.all()
    |> with_alternate_sourced_opinions(statement_id)
  end

  # The Stage 1 comment sorts are a replacement ordering, not an extra one:
  # the default verification-first ordering below would otherwise keep deciding
  # the row order and the sort control would be inert. Both sort modes end with
  # a {:desc, v.id} tiebreaker so paginated reads stay stable.
  defp order_votes_with_opinion(query, opts) do
    cond do
      Keyword.get(opts, :order_by_newest_comment_first) == true ->
        order_by(query, [v, _a, o, _os], desc: o.inserted_at, desc: o.id, desc: v.id)

      Keyword.get(opts, :order_by_top_comment_first) == true ->
        order_by(query, [v, _a, o, _os],
          desc: o.likes_count,
          desc: o.inserted_at,
          desc: o.id,
          desc: v.id
        )

      true ->
        order_by(query, [v, a, o, os], [
          {:desc,
           fragment(
             "CASE
                WHEN ? IN ('verified', 'ai_verified', 'endorsed')
                 AND ? IN ('verified', 'ai_verified', 'endorsed')
                 AND ? IN ('verified', 'ai_verified', 'endorsed') THEN 2
                WHEN ? IN ('verified', 'ai_verified', 'endorsed') THEN 1
                ELSE 0
              END",
             o.verification_status,
             os.verification_status,
             v.verification_status,
             o.verification_status
           )},
          fragment("? DESC NULLS LAST", o.date),
          {:desc, o.likes_count},
          fragment("? DESC", o.descendants_count),
          fragment(
            "CASE
                WHEN ? IS NOT NULL THEN 1
                WHEN ? IS NOT NULL THEN 2
                WHEN ? = FALSE THEN 3
                ELSE 4
              END",
            coalesce(o.source_url, o.source_text),
            a.wikipedia_url,
            o.twin
          ),
          {:desc, o.id},
          # Final tiebreaker so paginated reads never repeat or skip a vote.
          {:desc, v.id}
        ])
    end
  end

  defp votes_with_opinion_query(statement_id, exclude_ids, twin_options) do
    Vote
    |> join(:inner, [v], a in Pnyx.Authors.Author, on: v.author_id == a.id)
    |> join(:inner, [v, a], o in Pnyx.Opinions.Opinion, on: v.opinion_id == o.id)
    |> join(:left, [v, a, o], os in OpinionStatement,
      on: os.opinion_id == o.id and os.statement_id == v.statement_id
    )
    |> where(
      [v, a, o, os],
      v.statement_id == ^statement_id and not is_nil(v.opinion_id) and
        v.id not in ^exclude_ids and v.twin in ^twin_options
    )
  end

  defp filter_by_source(query, :quotes),
    do: where(query, [v, a, o, os], not (is_nil(o.source_url) and is_nil(o.source_text)))

  defp filter_by_source(query, :users),
    do: where(query, [v, a, o, os], is_nil(o.source_url) and is_nil(o.source_text))

  defp filter_by_source(query, _source_filter), do: query

  defp filter_by_answer(query, nil), do: query
  defp filter_by_answer(query, answer), do: where(query, [v, a, o, os], v.answer == ^answer)

  defp filter_by_author_country(query, nil), do: query

  defp filter_by_author_country(query, :unknown),
    do: where(query, [v, a, o, os], is_nil(a.country_id))

  defp filter_by_author_country(query, :eu),
    do: where(query, [v, a, o, os], a.country_id in ^Countries.eu_member_ids())

  defp filter_by_author_country(query, country_id),
    do: where(query, [v, a, o, os], a.country_id == ^country_id)

  defp maybe_limit(query, nil), do: query
  defp maybe_limit(query, limit), do: limit(query, ^limit)

  defp maybe_offset(query, nil), do: query
  defp maybe_offset(query, offset), do: offset(query, ^offset)

  def with_alternate_sourced_opinions([]), do: []

  def with_alternate_sourced_opinions(votes) when is_list(votes) do
    sourced_votes = Enum.filter(votes, &sourced_opinion_vote?/1)

    statement_ids =
      sourced_votes
      |> Enum.map(& &1.statement_id)
      |> Enum.uniq()

    author_ids =
      sourced_votes
      |> Enum.map(& &1.author_id)
      |> Enum.uniq()

    opinions_by_statement_author =
      Opinions.list_sourced_statement_opinions_by_statement_and_author(statement_ids, author_ids)

    Enum.map(votes, fn vote ->
      if sourced_opinion_vote?(vote) do
        alternate_opinions =
          vote
          |> ordered_alternate_opinions(
            Map.get(opinions_by_statement_author, {vote.statement_id, vote.author_id}, [])
          )

        Map.put(vote, :alternate_opinions, alternate_opinions)
      else
        vote
      end
    end)
  end

  defp with_alternate_sourced_opinions([], _statement_id), do: []

  defp with_alternate_sourced_opinions(votes, statement_id) do
    author_ids =
      votes
      |> Enum.filter(&sourced_opinion_vote?/1)
      |> Enum.map(& &1.author_id)
      |> Enum.uniq()

    opinions_by_author =
      Opinions.list_sourced_statement_opinions_by_author(statement_id, author_ids)

    Enum.map(votes, fn vote ->
      if sourced_opinion_vote?(vote) do
        alternate_opinions =
          vote
          |> ordered_alternate_opinions(Map.get(opinions_by_author, vote.author_id, []))

        Map.put(vote, :alternate_opinions, alternate_opinions)
      else
        vote
      end
    end)
  end

  defp sourced_opinion_vote?(%Vote{opinion: %{source_url: source_url, source_text: source_text}})
       when not (is_nil(source_url) and is_nil(source_text)),
       do: true

  defp sourced_opinion_vote?(_vote), do: false

  defp ordered_alternate_opinions(%Vote{opinion: current_opinion}, opinions) do
    if Enum.any?(opinions, &(&1.id == current_opinion.id)) do
      opinions
    else
      [current_opinion | opinions]
    end
  end

  @doc """
  Returns the list of votes for a statement without opinion.
  """
  @spec list_votes_without_opinion(integer, Keyword.t()) :: [Vote.t(), ...]
  def list_votes_without_opinion(statement_id, opts \\ []) do
    include_tables = Keyword.get(opts, :include, [])
    exclude_ids = Keyword.get(opts, :exclude_ids, [])
    twin_options = Keyword.get(opts, :twin_options, [true, false])
    answer_filter = Keyword.get(opts, :answer_filter)
    author_country = Keyword.get(opts, :author_country)

    base_query =
      Vote
      |> join(:inner, [v], a in Pnyx.Authors.Author, on: v.author_id == a.id)
      |> where(
        [v, a],
        v.statement_id == ^statement_id and is_nil(v.opinion_id) and v.id not in ^exclude_ids and
          v.twin in ^twin_options
      )

    query =
      if answer_filter do
        base_query
        |> where([v, a], v.answer == ^answer_filter)
      else
        base_query
      end

    query =
      case author_country do
        nil -> query
        :unknown -> where(query, [v, a], is_nil(a.country_id))
        :eu -> where(query, [v, a], a.country_id in ^Countries.eu_member_ids())
        country_id -> where(query, [v, a], a.country_id == ^country_id)
      end

    query
    |> preload(^include_tables)
    |> Repo.all()
  end

  def list_votes_by_author_id(author_id, opts \\ []) do
    tables = Keyword.get(opts, :preload, [])

    Vote
    |> where([v], v.author_id == ^author_id)
    |> preload(^tables)
    |> order_by(
      [v],
      fragment(
        "CASE
      WHEN ? IS NOT NULL AND ? = FALSE THEN 0
      WHEN ? IS NOT NULL AND ? = FALSE THEN 1
      WHEN ? = TRUE THEN 2
      ELSE 3
    END",
        # Conditions for the first WHEN (votes with non-AI opinion)
        v.opinion_id,
        v.twin,
        # Conditions for the second WHEN (votes with AI opinion)
        v.opinion_id,
        v.twin,
        # Conditions for the third WHEN (direct votes without opinion)
        v.direct
        # Else (delegated votes without opinion)
      )
    )
    |> Repo.all()
  end

  @doc """
  Returns a map of author_id => votes with each author's most recent votes,
  ordered by the date of the vote's opinion (descending). Votes without a
  dated opinion come last. AI twin votes are excluded.

  Options:
  - :limit - max votes per author (default 5)
  """
  def list_recent_votes_by_author_ids(author_ids, opts \\ [])

  def list_recent_votes_by_author_ids([], _opts), do: %{}

  def list_recent_votes_by_author_ids(author_ids, opts)
      when is_list(author_ids) and is_list(opts) do
    limit = Keyword.get(opts, :limit, 5)

    ranking_query =
      from(v in Vote,
        left_join: o in assoc(v, :opinion),
        where: v.author_id in ^author_ids and v.twin == false,
        select: %{
          vote_id: v.id,
          author_id: v.author_id,
          rank:
            fragment(
              "ROW_NUMBER() OVER (PARTITION BY ? ORDER BY ? DESC NULLS LAST, ? DESC NULLS LAST, ? DESC)",
              v.author_id,
              o.date,
              o.id,
              v.id
            )
        }
      )

    from(v in Vote,
      join: rv in subquery(ranking_query),
      on: rv.vote_id == v.id,
      where: rv.rank <= ^limit,
      order_by: [asc: rv.author_id, asc: rv.rank],
      preload: [:statement, :opinion]
    )
    |> Repo.all()
    |> Enum.group_by(& &1.author_id)
  end

  @doc """
  Gets a single vote.

  Raises `Ecto.NoResultsError` if the Vote does not exist.

  ## Examples

      iex> get_vote!(123)
      %Vote{}

      iex> get_vote!(456)
      ** (Ecto.NoResultsError)

  """
  def get_vote!(id), do: Repo.get!(Vote, id)

  def get_vote(id) do
    Repo.get(Vote, id)
  end

  def get_vote(id, preload: preload) do
    Vote
    |> Repo.get(id)
    |> Repo.preload(preload)
  end

  @doc """
  Gets a single vote by some options.

  ## Examples

      iex> get_by(%{id: 123})
      %Vote{}

      iex> get_by(%{id: 456})
      nil
  """
  @spec get_by(map) :: Vote.t() | nil
  def get_by(options) do
    Repo.get_by(Vote, options)
  end

  @doc """
  Gets a single vote by some options and preload some tables.
  """
  @spec get_by(Keyword.t(), Keyword.t()) :: Vote.t() | nil
  def get_by(options, preload: tables) do
    Vote
    |> Repo.get_by(options)
    |> Repo.preload(tables)
  end

  @doc """
  Creates a vote.

  ## Examples

      iex> create_vote(%{field: value})
      {:ok, %Vote{}}

      iex> create_vote(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_vote(attrs \\ %{}) do
    user_id = endorsement_user_id(attrs)

    with :ok <- ensure_not_operator(user_id, attrs),
         :ok <- ensure_vote_authorship(attrs, vote_write_author_id(attrs)) do
      %Vote{}
      |> Vote.changeset(attrs)
      |> insert_vote_while_open(attrs)
      |> maybe_endorse_vote(user_id)
      |> maybe_refresh_vote_side_effects_after_create()
    end
  end

  # Voting period (owner ruling 2026-12-05): a vote may be created or
  # changed only while the voting period of its question is open. The
  # end time is read inside the same transaction as the write, right
  # before it, so the refusal is decided against the stored end time
  # and not against a value the caller may have cached. Delegated mirror
  # rows (direct: false, written by the delegation synthesis) are outside
  # this rule.
  defp insert_vote_while_open(changeset, attrs) do
    Ecto.Multi.new()
    |> Ecto.Multi.run(:voting_period, fn _repo, _changes ->
      case ensure_voting_open(
             Ecto.Changeset.get_field(changeset, :statement_id),
             delegated_row?(attrs)
           ) do
        :ok -> {:ok, nil}
        {:error, reason} -> {:error, reason}
      end
    end)
    |> Ecto.Multi.insert(:vote, changeset)
    |> Repo.transaction()
    |> unwrap_vote_write()
  end

  defp update_vote_while_open(changeset, attrs) do
    # A delegated mirror row being re-synthesized (direct stays false)
    # is outside the voting period rule; a write that turns the row
    # into a direct vote is a member vote and is checked.
    mirror? = changeset.data.direct == false and not direct_vote_write?(attrs)

    Ecto.Multi.new()
    |> Ecto.Multi.run(:voting_period, fn _repo, _changes ->
      case ensure_voting_open(
             Ecto.Changeset.get_field(changeset, :statement_id),
             delegated_row?(attrs) or mirror?
           ) do
        :ok -> {:ok, nil}
        {:error, reason} -> {:error, reason}
      end
    end)
    |> Ecto.Multi.update(:vote, changeset)
    |> Repo.transaction()
    |> unwrap_vote_write()
  end

  defp unwrap_vote_write({:ok, %{vote: vote}}), do: {:ok, vote}
  defp unwrap_vote_write({:error, :voting_period, reason, _changes}), do: {:error, reason}
  defp unwrap_vote_write({:error, :vote, changeset, _changes}), do: {:error, changeset}

  defp ensure_voting_open(statement_id, delegated?) do
    cond do
      is_nil(statement_id) -> :ok
      delegated? -> :ok
      true -> question_voting_open?(statement_id)
    end
  end

  defp delegated_row?(attrs) when is_map(attrs) do
    Map.get(attrs, :direct) == false or Map.get(attrs, "direct") == false
  end

  defp delegated_row?(_), do: false

  defp direct_vote_write?(attrs) when is_map(attrs) do
    Map.get(attrs, :direct) == true or Map.get(attrs, "direct") == true
  end

  @doc """
  `:ok` while the question takes member writes: it is open (neither
  waiting for approval nor declined) and its voting period has not ended.

  This is the single gate every member write on a question passes through
  — vote create, change and removal, position write, edit and delete, and
  a like — so a question that is not open is closed for participation
  everywhere. Read from the stored row.
  """
  @spec question_voting_open?(integer()) :: :ok | {:error, :voting_closed}
  def question_voting_open?(statement_id) when is_integer(statement_id) do
    case Repo.get(Statement, statement_id) do
      nil ->
        :ok

      statement ->
        if Statement.open?(statement) and not Statement.voting_closed?(statement) do
          :ok
        else
          {:error, :voting_closed}
        end
    end
  end

  # Operator non-participation (owner ruling 2026-10-04, operator/member
  # split): an operator account authors NO vote row, direct or via any web
  # surface. Comments are opinions attached to votes, so the comment form is
  # covered here too - this is the single chokepoint ahead of every surface
  # (statement page, explore, opinion_live, add-quote). System-generated
  # delegated-vote synthesis passes no user (delegation rows on behalf of a
  # deleguee) and is unaffected: a deleguee is a member by construction
  # (operators cannot receive delegations - operators cannot vote, so they
  # are excluded from the registered-members math).
  defp ensure_not_operator(user_id, attrs) do
    actor_id = user_id || attrs[:user_id] || attrs["user_id"]

    if actor_id && Accounts.get_user!(actor_id).role == "admin" do
      {:error, :operator_role}
    else
      :ok
    end
  end

  # Vote authorship (R-1 defense-in-depth, 2026-11-15): a write whose attrs
  # carry a user_id is a member-authorized write, so the author it stamps
  # must be the author claimed by that same member - the raw create_vote/1,
  # update_vote/2 and create_or_update/1 paths historically bypassed the
  # actor-aware wrappers (update_vote/3 enforcing can_edit_vote?), which is
  # how the retired opinion-page add-to-statement door could forge another
  # member's canonical direct vote. Synthesis paths pass no user_id and are
  # unaffected, mirroring ensure_not_operator. Authors claimed by no account
  # (public figures, system authors) have no member-canonical vote to forge
  # and pass.
  defp ensure_vote_authorship(attrs, author_ids) when is_list(author_ids) do
    Enum.reduce_while(author_ids, :ok, fn author_id, :ok ->
      case ensure_vote_authorship(attrs, author_id) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp ensure_vote_authorship(attrs, author_id) do
    actor_id = attrs[:user_id] || attrs["user_id"]

    if actor_id && author_id do
      case Accounts.get_user_by_author_id(author_id) do
        %User{id: ^actor_id} -> :ok
        %User{} -> {:error, :forbidden}
        nil -> :ok
      end
    else
      :ok
    end
  end

  defp vote_write_author_id(attrs) do
    attrs[:author_id] || attrs["author_id"]
  end

  @doc """
  Creates a vote on behalf of an authenticated actor after enforcing permission
  to edit the target author's canonical vote.
  """
  def create_vote(%User{} = actor, attrs) do
    author_id = attrs[:author_id] || attrs["author_id"]

    if Permissions.can_edit_vote?(%{author_id: author_id}, actor) do
      attrs
      |> actor_attrs(actor)
      |> create_vote()
    else
      {:error, :forbidden}
    end
  end

  def create_vote(_actor, _attrs), do: {:error, :forbidden}

  @doc """
  Updates a vote.

  ## Examples

      iex> update_vote(vote, %{field: new_value})
      {:ok, %Vote{}}

      iex> update_vote(vote, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_vote(%Vote{} = vote, attrs) do
    user_id = endorsement_user_id(attrs)
    new_author_id = vote_write_author_id(attrs)

    # A7 (adversarial review 2026-11-15): when attrs re-attribute the vote
    # (author_id different from the row's existing author), the guard must
    # cover BOTH ends of the move - the NEW author and the author being
    # moved away from. Preferring only the raw attrs value let a caller
    # adopt another member's vote row by re-attributing it to an unclaimed
    # author (the check on the new author passes, the old one never ran).
    guarded_author_ids =
      if new_author_id && new_author_id != vote.author_id do
        [new_author_id, vote.author_id]
      else
        [new_author_id || vote.author_id]
      end

    with :ok <- ensure_not_operator(user_id, attrs),
         :ok <- ensure_vote_authorship(attrs, guarded_author_ids) do
      vote
      |> Vote.changeset(attrs)
      |> update_vote_while_open(attrs)
      |> maybe_endorse_vote(user_id)
      |> maybe_refresh_vote_side_effects_after_update(vote)
    end
  end

  @doc """
  Updates a canonical vote on behalf of an authenticated actor after enforcing
  permission for the vote's author.
  """
  def update_vote(%User{} = actor, %Vote{} = vote, attrs) do
    if Permissions.can_edit_vote?(vote, actor) do
      attrs =
        attrs
        |> Map.drop([:author_id, "author_id"])
        |> Map.put(:author_id, vote.author_id)
        |> actor_attrs(actor)

      update_vote(vote, attrs)
    else
      {:error, :forbidden}
    end
  end

  def update_vote(_actor, _vote, _attrs), do: {:error, :forbidden}

  defp actor_attrs(attrs, actor) do
    attrs
    |> Map.drop([:user_id, "user_id"])
    |> Map.put(:user_id, actor.id)
  end

  @doc """
  Re-attributes every vote tied to an opinion to a new author, on behalf of
  the acting member (A1/A3/A5, adversarial review 2026-11-15).

  The previous writer was a raw, unguarded `Repo.update_all`: any opinion
  update that changed `author_id` re-attributed the member's canonical vote
  rows to an arbitrary author, and when the target author already held a
  vote on the same statement the `votes(author_id, statement_id)` unique
  index raised an unhandled crash. This writer takes the acting user and
  enforces the same vote-authorship guard as every other member-facing
  write:

    * the NEW author claimed by a different member -> `{:error, :forbidden}`
      and no vote row is touched (the opinion's attribution change may
      still stand for the opinion text; the member's canonical vote rows
      do not follow);
    * an unclaimed author (a public figure) or the actor's own author ->
      the votes may follow;
    * a `(author_id, statement_id)` collision - the target author already
      holds a vote on one of the same statements -> the whole move refuses
      with `{:error, {:author_vote_collision, statement_id}}`: no crash and
      no write, so neither the member's nor the third party's canonical
      vote is silently deleted or moved.

  Rows are moved one by one through `update_vote/2`, so the delegated-vote
  refresh/restore side effects of a normal vote write run for both the old
  and the new author. The call is idempotent: re-running it after a
  successful move is a no-op.

  ## Examples

      iex> update_author_for_opinion_votes(actor, 123, 456)
      {:ok, [%Vote{}]}

  """
  def update_author_for_opinion_votes(%User{} = actor, opinion_id, new_author_id) do
    with :ok <- ensure_not_operator(actor.id, %{user_id: actor.id}),
         :ok <- ensure_vote_authorship(%{user_id: actor.id}, new_author_id) do
      votes = Repo.all(from v in Vote, where: v.opinion_id == ^opinion_id)

      case author_vote_collision(votes, new_author_id, opinion_id) do
        [] ->
          Enum.reduce_while(votes, {:ok, []}, fn vote, {:ok, moved} ->
            case update_vote(vote, %{author_id: new_author_id}) do
              {:ok, updated} -> {:cont, {:ok, [updated | moved]}}
              {:error, _reason} = error -> {:halt, error}
            end
          end)

        [%Vote{} = colliding | _] ->
          {:error, {:author_vote_collision, colliding.statement_id}}
      end
    end
  end

  def update_author_for_opinion_votes(_actor, _opinion_id, _new_author_id),
    do: {:error, :forbidden}

  # A (author_id, statement_id) collision for a prospective move: the target
  # author already holds a vote on one of the same statements. The moved
  # rows themselves (same opinion_id) are excluded, which keeps a repeated
  # call idempotent; a target-author vote with a NULL opinion_id counts.
  defp author_vote_collision([], _new_author_id, _opinion_id), do: []

  defp author_vote_collision(votes, new_author_id, opinion_id) do
    statement_ids = Enum.map(votes, & &1.statement_id)

    from(v in Vote,
      where: v.author_id == ^new_author_id,
      where: v.statement_id in ^statement_ids,
      where: is_nil(v.opinion_id) or v.opinion_id != ^opinion_id
    )
    |> Repo.all()
  end

  @doc """
  Creates, updates or deletes a vote.
  """
  @spec create_or_update(map) :: {:ok, Vote.t()} | {:ok, :deleted} | {:error, String.t()}
  def create_or_update(%{statement_id: statement_id, author_id: author_id} = attrs) do
    with :ok <- ensure_not_operator(nil, attrs) do
      case Repo.get_by(Vote, %{statement_id: statement_id, author_id: author_id}) do
        nil -> create_vote(attrs)
        vote -> update_vote(vote, attrs)
      end
    end
  end

  @doc """
  Deletes a vote.

  ## Examples

      iex> delete_vote(vote)
      {:ok, %Vote{}}

      iex> delete_vote(vote)
      {:error, %Ecto.Changeset{}}

  """
  def delete_vote(%Vote{} = vote) do
    with :ok <- ensure_vote_delete_open(vote) do
      result = Repo.delete(vote)

      case result do
        {:ok, deleted_vote} ->
          refresh_vote_side_effects_after_delete(vote)
          {:ok, deleted_vote}

        error ->
          error
      end
    end
  end

  def delete_vote(%{statement_id: statement_id, author_id: author_id}) do
    vote = Repo.get_by(Vote, statement_id: statement_id, author_id: author_id)

    with :ok <- ensure_vote_delete_open(vote) do
      result =
        from(v in Vote,
          where: v.statement_id == ^statement_id and v.author_id == ^author_id
        )
        |> Repo.delete_all()

      case {result, vote} do
        {{count, nil}, %Vote{} = existing_vote} when count > 0 ->
          refresh_vote_side_effects_after_delete(existing_vote)
          result

        _ ->
          result
      end
    end
  end

  # Voting period (owner ruling 2026-12-05): after the end time an
  # existing vote may not be changed or removed. A delegated mirror row
  # (direct: false) is written by the delegation synthesis, not by a
  # member, and keeps the exemption the create/update writers apply.
  defp ensure_vote_delete_open(nil), do: :ok
  defp ensure_vote_delete_open(%Vote{direct: false}), do: :ok

  defp ensure_vote_delete_open(%Vote{statement_id: statement_id}),
    do: ensure_voting_open(statement_id, false)

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking vote changes.

  ## Examples

      iex> change_vote(vote)
      %Ecto.Changeset{data: %Vote{}}

  """
  def change_vote(%Vote{} = vote, attrs \\ %{}) do
    Vote.changeset(vote, attrs)
  end

  @doc """
  Returns the number of votes.
  """
  @spec count() :: integer()
  def count do
    Repo.aggregate(Vote, :count, :id)
  end

  def count_by_statement(statement_id) do
    from(v in Vote,
      where: v.statement_id == ^statement_id,
      select: count(v.id)
    )
    |> Repo.one()
  end

  @doc """
  Returns the number of votes of an author.
  """
  @spec count_by_author_id(integer | nil) :: integer() | nil
  def count_by_author_id(nil), do: nil

  def count_by_author_id(author_id) do
    from(v in Vote,
      where: v.author_id == ^author_id,
      select: count(v.id)
    )
    |> Repo.one()
  end

  @doc """
  Returns the number of votes of a statement.

  Example:
  > count_by_response(1)
  [{"for", 4}, {"against", 2}, {"abstain", 6}]
  """
  def count_by_response(statement_id, opts \\ []) do
    has_opinion_id = Keyword.get(opts, :has_opinion_id, nil)
    twin = Keyword.get(opts, :twin)
    author_country = Keyword.get(opts, :author_country)

    query =
      from(v in Vote,
        where: v.statement_id == ^statement_id,
        group_by: v.answer,
        select: {v.answer, count(v.answer)}
      )

    query =
      if has_opinion_id do
        from(v in query, where: not is_nil(v.opinion_id))
      else
        query
      end

    query =
      if is_nil(twin) do
        query
      else
        from(v in query, where: v.twin == ^twin)
      end

    query
    |> filter_votes_by_country(author_country)
    |> Repo.all()
  end

  # Restricts a vote query to the authors of a given country. `nil` leaves the
  # query untouched, `:unknown` keeps votes whose author has no country.
  defp filter_votes_by_country(query, nil), do: query

  defp filter_votes_by_country(query, :unknown) do
    query
    |> join(:inner, [v], a in assoc(v, :author), as: :country_author)
    |> where([country_author: a], is_nil(a.country_id))
  end

  defp filter_votes_by_country(query, :eu) do
    query
    |> join(:inner, [v], a in assoc(v, :author), as: :country_author)
    |> where([country_author: a], a.country_id in ^Countries.eu_member_ids())
  end

  defp filter_votes_by_country(query, country_id) do
    query
    |> join(:inner, [v], a in assoc(v, :author), as: :country_author)
    |> where([country_author: a], a.country_id == ^country_id)
  end

  def count_by_response_map(statement_id, opts \\ []) do
    count_by_response(statement_id, opts)
    |> Enum.into(%{})
  end

  @doc """
  Returns the number of votes of a statement grouped by country and response.

  Example:
  > count_by_country_and_response(1)
  [{1, "Spain", :for, 4}, {1, "Spain", :against, 2}, {nil, nil, :abstain, 1}]
  """
  def count_by_country_and_response(statement_id) do
    from(v in Vote,
      join: a in assoc(v, :author),
      left_join: c in assoc(a, :country),
      where: v.statement_id == ^statement_id,
      group_by: [a.country_id, c.name, v.answer],
      select: {a.country_id, c.name, v.answer, count(v.id)}
    )
    |> Repo.all()
  end

  def country_result_vote_rows(statement_id) do
    from(v in Vote,
      join: a in assoc(v, :author),
      left_join: c in assoc(a, :country),
      left_join: o in assoc(v, :opinion),
      left_join: u in Pnyx.Accounts.User,
      on: u.author_id == v.author_id,
      where: v.statement_id == ^statement_id,
      select: %{
        answer: v.answer,
        direct: v.direct,
        author_country_id: a.country_id,
        author_country_name: c.name,
        opinion_date: o.date,
        source_url: o.source_url,
        source_text: o.source_text,
        opinion_id: o.id,
        opinion_user_id: o.user_id,
        has_user: not is_nil(u.id),
        user_email_confirmed: not is_nil(u.email_confirmed_at),
        user_phone_confirmed: not is_nil(u.phone_number_confirmed_at),
        user_phone_number: u.phone_number
      }
    )
    |> Repo.all()
  end

  def count_by_response_map_for_statements(statement_ids, opts \\ [])

  def count_by_response_map_for_statements([], _opts), do: %{}

  def count_by_response_map_for_statements(statement_ids, opts) when is_list(statement_ids) do
    has_opinion_id = Keyword.get(opts, :has_opinion_id, nil)

    base_query =
      from(v in Vote,
        where: v.statement_id in ^statement_ids,
        group_by: [v.statement_id, v.answer],
        select: {v.statement_id, v.answer, count(v.id)}
      )

    query =
      case has_opinion_id do
        true -> from(v in base_query, where: not is_nil(v.opinion_id))
        false -> from(v in base_query, where: is_nil(v.opinion_id))
        _ -> base_query
      end

    query
    |> Repo.all()
    |> Enum.reduce(%{}, fn {statement_id, answer, count}, acc ->
      Map.update(acc, statement_id, %{answer => count}, &Map.put(&1, answer, count))
    end)
  end

  def count_with_opinion_source(statement_id, opts \\ []) do
    source_filter = Keyword.get(opts, :source_filter)
    answer = Keyword.get(opts, :answer)
    author_country = Keyword.get(opts, :author_country)

    base_query =
      from v in Vote,
        join: o in Pnyx.Opinions.Opinion,
        on: v.opinion_id == o.id,
        where: v.statement_id == ^statement_id and not is_nil(v.opinion_id),
        select: count(v.id)

    query =
      case source_filter do
        :quotes ->
          from [v, o] in base_query, where: not (is_nil(o.source_url) and is_nil(o.source_text))

        :users ->
          from [v, o] in base_query, where: is_nil(o.source_url) and is_nil(o.source_text)

        _ ->
          base_query
      end

    query =
      if answer do
        from [v, o] in query, where: v.answer == ^answer
      else
        query
      end

    query
    |> filter_votes_by_country(author_country)
    |> Repo.one()
  end

  def list_top_sourced_statement_authors(statement_id, limit \\ 3) do
    from(a in Author,
      join: v in Vote,
      on: v.author_id == a.id,
      join: o in Opinion,
      on: v.opinion_id == o.id,
      where:
        v.statement_id == ^statement_id and not (is_nil(o.source_url) and is_nil(o.source_text)) and
          v.twin == false and o.twin == false and
          not is_nil(a.wikipedia_url) and a.wikipedia_url != "",
      order_by: [desc_nulls_last: a.followers_count, asc: a.name],
      limit: ^limit
    )
    |> Repo.all()
  end

  def count_by_response_map_by_source(statement_id, opts \\ []) do
    source_filter = Keyword.get(opts, :source_filter)
    author_country = Keyword.get(opts, :author_country)

    base_query =
      from v in Vote,
        join: o in Pnyx.Opinions.Opinion,
        on: v.opinion_id == o.id,
        where: v.statement_id == ^statement_id and not is_nil(v.opinion_id),
        group_by: v.answer,
        select: {v.answer, count(v.answer)}

    query =
      case source_filter do
        :quotes ->
          from [v, o] in base_query, where: not (is_nil(o.source_url) and is_nil(o.source_text))

        :users ->
          from [v, o] in base_query, where: is_nil(o.source_url) and is_nil(o.source_text)

        _ ->
          base_query
      end

    query
    |> filter_votes_by_country(author_country)
    |> Repo.all()
    |> Enum.into(%{})
  end

  def count_by(opts) when is_list(opts) do
    base_query = from(v in Vote, select: count(v.id))

    Enum.reduce(
      opts,
      base_query,
      fn
        {:statement_id, statement_id}, query ->
          where(query, [v], v.statement_id == ^statement_id)

        {:twin, twin}, query ->
          where(query, [v], v.twin == ^twin)

        {:direct, direct}, query ->
          where(query, [v], v.direct == ^direct)

        {:has_opinion_id, has_opinion_id}, query ->
          if has_opinion_id do
            where(query, [v], not is_nil(v.opinion_id))
          else
            where(query, [v], is_nil(v.opinion_id))
          end

        {:answer, answer}, query ->
          where(query, [v], v.answer == ^answer)

        {:author_country, author_country}, query ->
          filter_votes_by_country(query, author_country)

        _, query ->
          query
      end
    )
    |> Repo.one()
  end

  # Comment gate (2026-11-08 review fix): "vote before you comment" is
  # satisfied only by a DIRECT vote. A synthesized delegated mirror vote
  # (direct: false) is the delegate's position echoed onto the member, not
  # the member's own vote, so it must not open the comment gate or the
  # comment composer. Other consumers keep get_current_user_vote/2 for the
  # member's rendered vote row (direct or delegated alike).
  @doc """
  Returns the member's DIRECT vote on the statement, if any.

  Used by the comment gate (Opinions.ensure_comment_member_voted/1) and the
  statement-page composer condition: a synthesized delegated vote
  (`direct: false`) does not satisfy the vote-first comment rule.
  """
  @spec get_current_user_direct_vote(integer(), integer()) :: Vote.t() | nil
  def get_current_user_direct_vote(statement_id, author_id) do
    Vote
    |> where(
      [v],
      v.statement_id == ^statement_id and v.author_id == ^author_id and v.direct == true
    )
    |> preload([:opinion])
    |> Repo.one()
  end

  def get_current_user_vote(statement_id, author_id) do
    Vote
    |> join(:inner, [v], a in Pnyx.Authors.Author, on: v.author_id == a.id)
    |> where(
      [v, a],
      v.statement_id == ^statement_id and v.author_id == ^author_id
    )
    |> preload([:opinion])
    |> Repo.one()
  end

  def get_vote_by_opinion_id(opinion_id) do
    Vote
    |> where([v], v.opinion_id == ^opinion_id)
    |> Repo.one()
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking vote changes.

  ## Examples

      iex> change_vote(vote)
      %Ecto.Changeset{data: %Vote{}}

  """
  def public?(%Vote{} = _vote) do
    true
  end

  defp maybe_refresh_vote_side_effects_after_create({:ok, %Vote{} = vote} = result) do
    maybe_enqueue_direct_vote_deleguee_refresh(vote)
    result
  end

  defp maybe_refresh_vote_side_effects_after_create(result), do: result

  defp maybe_refresh_vote_side_effects_after_update({:ok, %Vote{} = updated_vote} = result, vote) do
    maybe_enqueue_direct_vote_deleguee_refresh(vote, updated_vote)
    maybe_restore_delegated_vote_after_direct_vote_removal(vote, updated_vote)
    maybe_refresh_vote_verification_status(vote, updated_vote)
    result
  end

  defp maybe_refresh_vote_side_effects_after_update(result, _vote), do: result

  defp maybe_endorse_vote({:ok, %Vote{} = vote} = result, user_id) do
    Endorsements.endorse_vote(vote, user_id)
    result
  end

  defp maybe_endorse_vote(result, _user_id), do: result

  defp endorsement_user_id(attrs) when is_map(attrs) do
    Map.get(attrs, :user_id) || Map.get(attrs, "user_id")
  end

  # When a vote starts pointing at a different opinion, its prior verifications
  # no longer apply. Recomputing scopes the cached status to the new opinion.
  defp maybe_refresh_vote_verification_status(
         %Vote{opinion_id: old_opinion_id},
         %Vote{opinion_id: new_opinion_id, id: id}
       )
       when old_opinion_id != new_opinion_id do
    Pnyx.VoteVerifications.update_vote_verification_status(id)
  end

  defp maybe_refresh_vote_verification_status(_vote, _updated_vote), do: :ok

  defp refresh_vote_side_effects_after_delete(vote) do
    maybe_enqueue_direct_vote_deleguee_refresh(vote)
    maybe_restore_delegated_vote_after_direct_vote_removal(vote, nil)
  end

  # Delegation-off gate (Wave 1 alpha): when :delegation_enabled is off the
  # delegated-vote synthesis/refresh paths no-op, so residual delegation rows
  # already in the DB simply stop being acted on. Direct-vote behavior is
  # untouched — only the delegated side effects are skipped.
  defp maybe_enqueue_direct_vote_deleguee_refresh(%Vote{} = vote) do
    if FeatureFlags.enabled?(:delegation_enabled) and vote.direct do
      DelegationVotes.enqueue_deleguees_for_delegate_statement(vote.author_id, vote.statement_id)
    end
  end

  defp maybe_enqueue_direct_vote_deleguee_refresh(%Vote{} = original_vote, %Vote{} = updated_vote) do
    if FeatureFlags.enabled?(:delegation_enabled) do
      [
        {original_vote.author_id, original_vote.statement_id, original_vote.direct},
        {updated_vote.author_id, updated_vote.statement_id, updated_vote.direct}
      ]
      |> Enum.filter(fn {_author_id, _statement_id, direct} -> direct end)
      |> Enum.map(fn {author_id, statement_id, _direct} -> {author_id, statement_id} end)
      |> Enum.uniq()
      |> Enum.each(fn {author_id, statement_id} ->
        DelegationVotes.enqueue_deleguees_for_delegate_statement(author_id, statement_id)
      end)
    end
  end

  defp maybe_restore_delegated_vote_after_direct_vote_removal(
         %Vote{direct: false},
         _updated_vote
       ),
       do: :ok

  defp maybe_restore_delegated_vote_after_direct_vote_removal(
         %Vote{} = original_vote,
         %Vote{} = updated_vote
       ) do
    if FeatureFlags.enabled?(:delegation_enabled) and
         (!updated_vote.direct or
            updated_vote.author_id != original_vote.author_id or
            updated_vote.statement_id != original_vote.statement_id) do
      DelegationVotes.update_author_statement_delegated_votes(
        original_vote.author_id,
        original_vote.statement_id
      )
    end
  end

  defp maybe_restore_delegated_vote_after_direct_vote_removal(%Vote{} = original_vote, nil) do
    if FeatureFlags.enabled?(:delegation_enabled) do
      DelegationVotes.update_author_statement_delegated_votes(
        original_vote.author_id,
        original_vote.statement_id
      )
    end
  end
end
