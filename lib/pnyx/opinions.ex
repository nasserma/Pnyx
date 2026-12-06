defmodule Pnyx.Opinions do
  @moduledoc """
  The context for sourced quotes and user opinions.

  `create_comment/1` is the single write path for member comments and
  enforces the Stage 1 comment policy at the context boundary — vote
  first, one comment per member per question, no replies, operator
  non-participation (see its moduledoc). Every member-facing comment
  surface (the statement-page composer, the index opinate form, the
  opinion page) routes through it.
  """

  import Ecto.Query, warn: false
  import Pgvector.Ecto.Query, only: [cosine_distance: 2]
  alias Pnyx.Repo

  alias Pnyx.Accounts
  alias Pnyx.Accounts.Permissions
  alias Pnyx.Accounts.User
  alias Pnyx.Embeddings
  alias Pnyx.Endorsements
  alias Pnyx.Likes
  alias Pnyx.Opinions.ContentEmbedding
  alias Pnyx.Opinions.Opinion
  alias Pnyx.OpinionsStatements.OpinionStatement
  alias Pnyx.Votes
  alias Pnyx.Votes.Vote
  alias Pnyx.Workers.UpdateOpinionDescendantsCountWorker
  alias Pnyx.Workers.SyncStatementOpinionsCountWorker

  @quote_reverification_fields [
    :content,
    :source_url,
    :source_text,
    :date,
    :date_precision,
    :author_id
  ]
  @positive_verification_statuses [:endorsed, :verified, :ai_verified]

  @doc """
  Returns the list of opinions.

  ## Examples

      iex> list_opinions()
      [%Opinion{}, ...]

  """
  def list_opinions(opts \\ []) do
    query = build_query(opts)
    Repo.all(query)
  end

  @doc """
  Gets a single opinion.

  Raises `Ecto.NoResultsError` if the Opinion does not exist.

  ## Examples

      iex> get_opinion!(123)
      %Opinion{}

      iex> get_opinion!(456)
      ** (Ecto.NoResultsError)

  """
  def get_opinion!(id), do: Repo.get!(Opinion, id)

  def get_opinion!(id, preload: tables) do
    Repo.get!(Opinion, id)
    |> Repo.preload(tables)
  end

  @doc """
  Gets a single opinion.

  Returns `nil` if the Opinion does not exist.

  ## Examples

      iex> get_opinion(123)
      %Opinion{}

      iex> get_opinion(456)
      nil

  """
  def get_opinion(nil), do: nil

  def get_opinion(opts) when is_list(opts),
    do: opts |> Keyword.put_new(:limit, 1) |> build_query() |> Repo.one()

  def get_opinion(id) when is_integer(id) or is_binary(id), do: Repo.get(Opinion, id)

  def get_opinion(id, preload: tables) do
    Repo.get(Opinion, id)
    |> Repo.preload(tables)
  end

  def get_by(opts) do
    query = build_query(opts)
    Repo.one(query)
  end

  @doc """
  Returns sourced quotes ordered by content embedding cosine similarity.

  Each returned opinion has its `:similarity` virtual field populated with the
  cosine similarity (1.0 - cosine distance) to the query text.

  Accepts `:statuses`, a list of `verification_status` values (use `nil` for
  unverified quotes) to restrict the results to.
  """
  def get_by_content_similarity(text, opts \\ [])

  def get_by_content_similarity(text, opts) when is_binary(text) do
    if String.trim(text) == "" do
      []
    else
      case Embeddings.embed(text) do
        {:ok, embedding} when is_list(embedding) ->
          query_embedding = Pgvector.new(embedding)

          from(o in Opinion,
            where:
              not (is_nil(o.source_url) and is_nil(o.source_text)) and
                not is_nil(o.content_embedding),
            order_by: cosine_distance(o.content_embedding, ^query_embedding),
            limit: 100,
            select_merge: %{
              similarity: 1.0 - cosine_distance(o.content_embedding, ^query_embedding)
            }
          )
          |> filter_by_statuses(opts[:statuses])
          |> Repo.all()

        _ ->
          []
      end
    end
  end

  def get_by_content_similarity(_text, _opts), do: []

  @doc """
  Creates a opinion.

  ## Examples

      iex> create_opinion(%{field: value})
      {:ok, %Opinion{}}

      iex> create_opinion(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  Options:

    - `:link_to_question` - when true, a position written with a
      `statement_id` and a `user_id` is linked to that question in the
      same transaction (`enqueue_opinion_statement/3`). The member
      comment surface `create_comment/1` sets it; a bare opinion write
      leaves the position unlinked, as before.

  """
  def create_opinion(attrs \\ %{}, opts \\ []) when is_list(opts) do
    attrs =
      attrs
      |> Opinion.normalize_attrs()

    user_id = value_from_attrs(attrs, :user_id)

    # R-18 (2026-11-15): consume-on-proceed, the same shape the login and
    # completion controllers use (user_session_controller.ex). The previous
    # `and` chain consumed the per-user bucket BEFORE the global bucket
    # could refuse, so a global-bucket refusal burned one of the member's
    # own 60/hour slots without the opinion ever landing. Both buckets are
    # now PRE-FLIGHTED read-only and consumed only when every bucket has
    # room. The shared global bucket is listed first so a concurrent race
    # loses a shared slot rather than the member's own quota. A nil user_id
    # keeps the old behavior: only the global bucket is consulted.
    buckets =
      [{:opinion_creation_global, :global, 50_000, 24 * 60 * 60}] ++
        if is_nil(user_id),
          do: [],
          else: [{:opinion_creation, user_id, 60, 60 * 60}]

    if within_limits?(buckets) do
      do_create_opinion(attrs, user_id, opts)
    else
      {:error, :rate_limited}
    end
  end

  # R-18 (2026-11-15): the read-only half of the limiter's fixed window,
  # mirroring `RateLimiter.check/4`'s bucket arithmetic — the same helper
  # shape as UserSessionController.within_limits?/1 and
  # AccountCompletionController's: one row per (scope, hashed key, window
  # bucket), and a request may proceed while the stored count is below the
  # limit. The limiter exposes only consuming checks, so the pre-flight
  # reads the row through the limiter's own public key normalization — the
  # hash and bucket start must stay in step with `check/4`. If they drift
  # the pre-flight reads an empty bucket and the consume in
  # `within_limits?/1` still enforces the cap, so the degradation is back
  # to the pre-fix behaviour (a refused request consuming a slot), never an
  # admitted request over the limit.
  defp within_limits?(buckets) do
    Enum.all?(buckets, &bucket_has_room?/1) and
      Enum.all?(buckets, fn {scope, key, limit, window_seconds} ->
        Pnyx.RateLimiter.allowed?(scope, key, limit, window_seconds)
      end)
  end

  defp bucket_has_room?({scope, key, limit, window_seconds}) do
    bucket_start =
      DateTime.utc_now()
      |> DateTime.truncate(:second)
      |> DateTime.to_unix()
      |> div(window_seconds)
      |> Kernel.*(window_seconds)
      |> DateTime.from_unix!()
      |> DateTime.to_naive()

    Pnyx.RateLimiter.RateLimit
    |> Repo.get_by(
      scope: to_string(scope),
      key_hash: :crypto.hash(:sha256, Pnyx.RateLimiter.normalize_identity(key)),
      bucket_start: bucket_start
    )
    |> case do
      nil -> true
      %Pnyx.RateLimiter.RateLimit{count: count} -> count < limit
    end
  end

  @doc """
  Creates a member comment (a root position on a question) after enforcing the
  Stage 1 comment policy at the context boundary. Every member-facing comment
  surface routes through here: the statement-page composer, the index opinate
  form, and the opinion page.

  Policy (checks run in this order):

    * **Voting period.** A position may be written only while the voting period
      of the question is open. Once it has ended the
      call returns `{:error, :voting_closed}`; the vote layer applies the
      same refusal to votes.
    * **Replies are disabled.** A comment must be root; passing a non-nil
      `ancestry` is refused with `{:error, :replies_disabled}`. Threads already
      in the database stay readable - only new replies are refused.
    * **Operator non-participation.** An `admin` account authors no comment:
      `{:error, :operator_role}` (the same refusal the vote layer applies).
    * **One comment per member per question.** The per-question precheck
      `comment_exists?/2` returns `{:error, :comment_exists}` when the member
      already holds a comment on the question. This check runs BEFORE the
      vote gate: a member who already commented - including the legacy
      population that commented when a synthesized mirror vote still
      satisfied the old gate - is told they already commented, not sent
      to vote again.
    * **Vote first.** The member must already hold a DIRECT vote on the
      question (`Votes.get_current_user_direct_vote/2`); any answer
      counts, including `:abstain`. A synthesized delegated mirror vote
      (direct: false) does not satisfy the gate. Without a direct vote
      the call returns `{:error, :vote_required}`; no abstain vote is
      auto-cast on the member's behalf.

  Returns the same `{:ok, %{opinion: opinion}}` / `{:error, ...}` shapes as
  `create_opinion/1`.
  """
  def create_comment(attrs) do
    with :ok <- ensure_question_voting_open(attrs),
         :ok <- ensure_comment_is_root(attrs),
         :ok <- ensure_comment_author_is_member(attrs),
         :ok <- ensure_no_existing_comment(attrs),
         :ok <- ensure_comment_member_voted(attrs) do
      # The position is linked to its question in its own transaction
      # (`enqueue_opinion_statement/3`): the home page feed and the
      # one-comment precheck read a position through that link row.
      create_opinion(attrs, link_to_question: true)
    end
  end

  # Voting period (owner ruling 2026-12-05): positions end with voting.
  # The check reads the stored end time right before the write; the vote
  # layer applies the same refusal to votes. The same shape as the other
  # position policy refusals: `{:error, :voting_closed}`.
  defp ensure_question_voting_open(attrs) do
    statement_id = value_from_attrs(attrs, :statement_id)

    cond do
      is_integer(statement_id) -> Votes.question_voting_open?(statement_id)
      true -> :ok
    end
  end

  @doc """
  Per-question one-comment precheck: does the member already hold a comment on
  the question?

  A comment is a root, non-twin opinion authored by the member and linked to
  the question - either through the `opinions_statements` join (the index /
  opinate and position-quote surfaces) or as the opinion attached to the
  member's own vote on the question (the statement-page comment surface). This
  is the enforcement guard for the one-comment rule; see the module notes in
  `create_comment/1` for why no single database constraint expresses it.
  """
  def comment_exists?(user_id, statement_id)
      when is_integer(user_id) and is_integer(statement_id) do
    Repo.exists?(
      from o in Opinion,
        where:
          o.user_id == ^user_id and is_nil(o.ancestry) and o.twin == false and
            (fragment(
               "EXISTS (SELECT 1 FROM opinions_statements os WHERE os.opinion_id = ? AND os.statement_id = ?)",
               o.id,
               ^statement_id
             ) or
               fragment(
                 "EXISTS (SELECT 1 FROM votes v WHERE v.opinion_id = ? AND v.statement_id = ? AND v.twin = false)",
                 o.id,
                 ^statement_id
               ))
    )
  end

  def comment_exists?(_user_id, _statement_id), do: false

  defp ensure_comment_is_root(attrs) do
    case value_from_attrs(attrs, :ancestry) do
      nil -> :ok
      "" -> :ok
      _ancestry -> {:error, :replies_disabled}
    end
  end

  # Operator non-participation: the operator configures the instance and takes
  # no position. The vote layer refuses the operator row (Votes.ensure_not_operator);
  # comments are reached through the member composer, so the context refuses here
  # too, with the same reason, before any opinion row is written.
  defp ensure_comment_author_is_member(attrs) do
    case value_from_attrs(attrs, :user_id) do
      nil ->
        :ok

      user_id ->
        if Accounts.admin?(Accounts.get_user!(user_id)),
          do: {:error, :operator_role},
          else: :ok
    end
  end

  # Vote-first gate. The gate only applies to a comment bound to a question and
  # an author (both present on every member comment surface); a bare opinion
  # (no statement link) is not gated here.
  # 2026-11-08 review fix: the gate keys on a DIRECT vote. A member holding
  # only a synthesized delegated mirror vote (direct: false) has not voted on
  # the question themselves and is refused until they do.
  defp ensure_comment_member_voted(attrs) do
    statement_id = value_from_attrs(attrs, :statement_id)
    author_id = value_from_attrs(attrs, :author_id)

    cond do
      is_nil(statement_id) or is_nil(author_id) -> :ok
      Votes.get_current_user_direct_vote(statement_id, author_id) -> :ok
      true -> {:error, :vote_required}
    end
  end

  defp ensure_no_existing_comment(attrs) do
    statement_id = value_from_attrs(attrs, :statement_id)
    user_id = value_from_attrs(attrs, :user_id)

    cond do
      is_nil(statement_id) or is_nil(user_id) -> :ok
      comment_exists?(user_id, statement_id) -> {:error, :comment_exists}
      true -> :ok
    end
  end

  defp do_create_opinion(attrs, user_id, opts) do
    result =
      case Opinion.changeset(%Opinion{}, attrs) do
        %{valid?: false} = changeset ->
          {:error, :opinion, changeset, %{}}

        _valid_changeset ->
          attrs = ContentEmbedding.put(attrs, %Opinion{})

          Ecto.Multi.new()
          |> Ecto.Multi.insert(:opinion, Opinion.changeset(%Opinion{}, attrs))
          |> enqueue_update_ancestor_counts(attrs["ancestry"])
          |> enqueue_opinion_statement(attrs, Keyword.get(opts, :link_to_question, false))
          |> Repo.transaction()
          |> maybe_endorse_created_opinion(user_id)
      end

    result
  end

  # A member position written for a question belongs to that question
  # through an `opinions_statements` row. The home page feed
  # (`StatementQueries.get_newest_opinion_cards/1`) and the one-comment
  # precheck (`comment_exists?/2`) read positions through that row, and
  # the question-page composer used to write the position and the vote
  # only, which left the member's position out of the feed.
  #
  # The row is the one `add_opinion_to_statement/3,4` writes for an
  # unverified member row (`opinion_statement_changeset/3`): the
  # position, the question and the writer's user id, no verification
  # status. It is inserted in the position's own transaction, so a
  # position and its link row stand or fall together. The counter
  # refresh is the one `add_opinion_to_statement/4` enqueues after the
  # same row.
  defp enqueue_opinion_statement(multi, attrs, link_to_question) do
    statement_id = value_from_attrs(attrs, :statement_id)
    user_id = value_from_attrs(attrs, :user_id)

    if link_to_question and is_integer(statement_id) and is_integer(user_id) do
      multi
      |> Ecto.Multi.insert(:opinion_statement, fn %{opinion: opinion} ->
        opinion_statement_changeset(opinion.id, statement_id, user_id)
      end)
      |> Ecto.Multi.insert(
        :sync_opinions_count,
        SyncStatementOpinionsCountWorker.new(%{"statement_id" => statement_id})
      )
    else
      multi
    end
  end

  # The shape of an unverified member `opinions_statements` row, shared
  # by `add_opinion_to_statement/3,4` and the member comment surface.
  defp opinion_statement_changeset(opinion_id, statement_id, user_id) do
    OpinionStatement.changeset(%OpinionStatement{}, %{
      opinion_id: opinion_id,
      statement_id: statement_id,
      user_id: user_id
    })
  end

  defp enqueue_update_ancestor_counts(multi, nil), do: multi

  defp enqueue_update_ancestor_counts(multi, ancestry) do
    ascestor_ids = String.split(ancestry, "/")

    Enum.reduce(ascestor_ids, multi, fn ascestor_id, multi ->
      Ecto.Multi.insert(
        multi,
        "update_ancestor_id_#{ascestor_id}",
        UpdateOpinionDescendantsCountWorker.new(%{"opinion_id" => ascestor_id})
      )
    end)
  end

  defp enqueue_sync_opinions_count(multi, []), do: multi

  defp enqueue_sync_opinions_count(multi, statement_ids) do
    Enum.reduce(statement_ids, multi, fn statement_id, multi ->
      Ecto.Multi.insert(
        multi,
        "sync_opinions_count_#{statement_id}",
        SyncStatementOpinionsCountWorker.new(%{"statement_id" => statement_id})
      )
    end)
  end

  defp handle_transaction_result({:ok, %{opinion: opinion}}), do: {:ok, opinion}

  defp handle_transaction_result({:error, _, failed_operation, _changes}) do
    {:error, failed_operation}
  end

  @doc """
  Updates a opinion.

  ## Examples

      iex> update_opinion(opinion, %{field: new_value})
      {:ok, %Opinion{}}

      iex> update_opinion(opinion, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_opinion(%Opinion{} = opinion, attrs, opts \\ []) when is_list(opts) do
    with :ok <- ensure_member_position_edit_open(opinion, attrs, opts) do
      attrs = Opinion.normalize_attrs(attrs)

      case Opinion.changeset(opinion, attrs) do
        %{valid?: false} = changeset ->
          {:error, changeset}

        _valid_changeset ->
          attrs = ContentEmbedding.put(attrs, opinion)
          changeset = Opinion.changeset(opinion, attrs)
          result = Repo.update(changeset)
          maybe_update_vote_author_on_opinion_update(result, opinion, changeset, opts)
          maybe_endorse_updated_opinion(result, changeset, opts)
      end
    end
  end

  # Voting period (owner ruling 2026-12-05): a position on a closed question
  # may not be edited, its author included. A write carrying an acting user
  # is a member edit; a write with none is a system flow (the embedding
  # backfill, counter refreshes) and stays outside this rule. Attrs that name
  # the question are checked too, so an edit cannot skip the gate by naming a
  # question the row is not linked to yet.
  defp ensure_member_position_edit_open(opinion, attrs, opts) do
    if match?(%User{}, Keyword.get(opts, :actor_user)) do
      statement_ids =
        [value_from_attrs(attrs, :statement_id) | position_statement_ids(opinion)]
        |> Enum.filter(&is_integer/1)
        |> Enum.uniq()

      ensure_statements_open(statement_ids)
    else
      :ok
    end
  end

  @doc """
  `:ok` when every question the position is attached to is still open, else
  `{:error, :voting_closed}`.

  A position belongs to every question it is attached to: through the
  `opinions_statements` join, or as the opinion attached to a vote on the
  question. The write is refused while ANY of those questions is closed,
  because the like, edit, delete or vote would change that question's
  rows. A position attached to no question has no period and passes.
  """
  @spec position_voting_open(Opinion.t()) :: :ok | {:error, :voting_closed}
  def position_voting_open(%Opinion{} = opinion) do
    opinion |> position_statement_ids() |> ensure_statements_open()
  end

  defp ensure_statements_open(statement_ids) do
    Enum.reduce_while(statement_ids, :ok, fn statement_id, :ok ->
      case Votes.question_voting_open?(statement_id) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp position_statement_ids(%Opinion{id: opinion_id}) when is_integer(opinion_id) do
    linked =
      from(os in "opinions_statements",
        where: os.opinion_id == ^opinion_id,
        select: os.statement_id
      )
      |> Repo.all()

    voted =
      from(v in Vote, where: v.opinion_id == ^opinion_id, select: v.statement_id)
      |> Repo.all()

    Enum.uniq(linked ++ voted)
  end

  defp position_statement_ids(_opinion), do: []

  @doc """
  Updates an opinion using only fields permitted in user-facing edit forms.

  This boundary prevents crafted form parameters from changing internal fields
  accepted by the broader changeset used by trusted application workflows.
  """
  def update_opinion_from_user(%Opinion{} = opinion, attrs, opts \\ []) when is_list(opts) do
    update_opinion(opinion, Opinion.user_editable_attrs(attrs), opts)
  end

  # R-1 closure (A1, adversarial review 2026-11-15): an opinion-author
  # change may move the member's canonical vote rows to the new author, so
  # the move goes through the guarded Votes.update_author_for_opinion_votes/3
  # with the acting user from opts (every member-facing update caller passes
  # actor_user). Without an actor the move is skipped - trusted/synthetic
  # callers never change an opinion's author today, and an unknown actor
  # must never re-attribute member votes. Refusals (target author claimed by
  # another member, or a unique (author_id, statement_id) collision) leave
  # every vote row untouched while the opinion's own attribution change
  # stands.
  defp maybe_update_vote_author_on_opinion_update(
         {:ok, %Opinion{} = updated},
         opinion,
         changeset,
         opts
       ) do
    if Map.has_key?(changeset.changes, :author_id) and updated.author_id != opinion.author_id do
      case Keyword.get(opts, :actor_user) do
        %User{} = actor ->
          Votes.update_author_for_opinion_votes(actor, updated.id, updated.author_id)

        nil ->
          :ok
      end
    end

    :ok
  end

  defp maybe_update_vote_author_on_opinion_update(_result, _opinion, _changeset, _opts), do: :ok

  @doc """
  Deletes a opinion.

  ## Examples

      iex> delete_opinion(opinion)
      {:ok, %Opinion{}}

      iex> delete_opinion(opinion)
      {:error, %Ecto.Changeset{}}

  """
  def delete_opinion(%Opinion{} = opinion) do
    with :ok <- position_voting_open(opinion) do
      # Get affected statement IDs before deletion
      statement_ids =
        from(os in "opinions_statements",
          where: os.opinion_id == ^opinion.id,
          select: os.statement_id,
          distinct: true
        )
        |> Repo.all()

      Ecto.Multi.new()
      |> maybe_delete_inferred_quote_votes(opinion, statement_ids)
      |> Ecto.Multi.delete(:opinion, opinion)
      |> enqueue_update_ancestor_counts(opinion.ancestry)
      |> enqueue_sync_opinions_count(statement_ids)
      |> Repo.transaction()
      |> handle_transaction_result()
    end
  end

  # Not a quote (no source_url and no source_text): nothing to clean up.
  defp maybe_delete_inferred_quote_votes(
         multi,
         %Opinion{source_url: nil, source_text: nil},
         _statement_ids
       ),
       do: multi

  defp maybe_delete_inferred_quote_votes(multi, %Opinion{author_id: nil}, _statement_ids),
    do: multi

  defp maybe_delete_inferred_quote_votes(multi, _opinion, []), do: multi

  defp maybe_delete_inferred_quote_votes(
         multi,
         %Opinion{id: opinion_id, author_id: author_id},
         statement_ids
       ) do
    Ecto.Multi.run(multi, :inferred_quote_votes, fn _repo, _changes ->
      votes =
        from(v in Vote,
          where:
            v.author_id == ^author_id and v.statement_id in ^statement_ids and
              v.opinion_id == ^opinion_id
        )
        |> Repo.all()

      reassign_or_delete_current_quote_votes(votes, author_id, opinion_id)
    end)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking opinion changes.

  ## Examples

      iex> change_opinion(opinion)
      %Ecto.Changeset{data: %Opinion{}}

  """
  def change_opinion(%Opinion{} = opinion, attrs \\ %{}) do
    Opinion.changeset(opinion, attrs)
  end

  def exists?(opts) do
    query = build_query(opts)
    Repo.exists?(query)
  end

  def list_sourced_statement_opinions_by_author(_statement_id, []), do: %{}

  def list_sourced_statement_opinions_by_author(statement_id, author_ids)
      when is_integer(statement_id) and is_list(author_ids) do
    author_ids = Enum.reject(author_ids, &is_nil/1)

    from(o in Opinion,
      join: os in "opinions_statements",
      on: os.opinion_id == o.id,
      where:
        os.statement_id == ^statement_id and o.author_id in ^author_ids and
          not (is_nil(o.source_url) and is_nil(o.source_text)),
      order_by: [
        desc:
          fragment(
            "CASE WHEN ? IN ('verified', 'ai_verified', 'endorsed') THEN 1 ELSE 0 END",
            o.verification_status
          ),
        desc_nulls_last: o.date,
        desc: o.id
      ],
      preload: [:author]
    )
    |> Repo.all()
    |> Enum.group_by(& &1.author_id)
  end

  def list_sourced_statement_opinions_by_statement_and_author(statement_ids, author_ids)
      when is_list(statement_ids) and is_list(author_ids) do
    statement_ids = statement_ids |> Enum.reject(&is_nil/1) |> Enum.uniq()
    author_ids = author_ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    if statement_ids == [] or author_ids == [] do
      %{}
    else
      from(o in Opinion,
        join: os in "opinions_statements",
        on: os.opinion_id == o.id,
        where:
          os.statement_id in ^statement_ids and o.author_id in ^author_ids and
            not (is_nil(o.source_url) and is_nil(o.source_text)),
        order_by: [
          asc: os.statement_id,
          asc: o.author_id,
          desc:
            fragment(
              "CASE WHEN ? IN ('verified', 'ai_verified', 'endorsed') THEN 1 ELSE 0 END",
              o.verification_status
            ),
          desc_nulls_last: o.date,
          desc: o.id
        ],
        preload: [:author],
        select: {os.statement_id, o}
      )
      |> Repo.all()
      |> Enum.group_by(
        fn {statement_id, opinion} -> {statement_id, opinion.author_id} end,
        fn {_statement_id, opinion} -> opinion end
      )
    end
  end

  defp build_query(opts) do
    base_query = from(o in Opinion)

    Enum.reduce(opts, base_query, fn
      {:ids, ids}, query ->
        from q in query, where: q.id in ^ids

      {:exclude_ids, exclude_ids}, query ->
        from q in query, where: q.id not in ^exclude_ids

      {:id_less_than, id}, query ->
        from q in query, where: q.id < ^id

      {:id_greater_than, id}, query ->
        from q in query, where: q.id > ^id

      {:quote_date_cursor, {:desc, nil, id}}, query ->
        from q in query, where: is_nil(q.date) and q.id < ^id

      {:quote_date_cursor, {:desc, date, id}}, query ->
        from q in query,
          where:
            is_nil(q.date) or q.date < ^date or
              (q.date == ^date and q.id < ^id)

      {:quote_date_cursor, {:asc, nil, id}}, query ->
        from q in query, where: is_nil(q.date) and q.id > ^id

      {:quote_date_cursor, {:asc, date, id}}, query ->
        from q in query,
          where:
            is_nil(q.date) or q.date > ^date or
              (q.date == ^date and q.id > ^id)

      {:author_ids, author_ids}, query ->
        from q in query, where: q.author_id in ^author_ids

      {:statement_ids, statement_ids}, query ->
        from q in query,
          join: ov in "opinions_statements",
          on: ov.opinion_id == q.id,
          where: ov.statement_id in ^statement_ids

      {:hall_name, hall_name}, query when not is_nil(hall_name) ->
        # Use a subquery to avoid DISTINCT ON ordering issues
        hall_opinion_ids =
          from q in Opinion,
            join: ov in "opinions_statements",
            on: ov.opinion_id == q.id,
            join: v in "statements",
            on: ov.statement_id == v.id,
            join: hv in "halls_statements",
            on: hv.statement_id == v.id,
            join: h in "halls",
            on: hv.hall_id == h.id,
            where: h.name == ^hall_name,
            select: q.id

        from q in query, where: q.id in subquery(hall_opinion_ids)

      {:has_statements, true}, query ->
        from q in query,
          where:
            fragment(
              "EXISTS (SELECT 1 FROM opinions_statements os WHERE os.opinion_id = ?)",
              q.id
            )

      {:content, content}, query ->
        from q in query, where: q.content == ^content

      {:content_contains, content}, query ->
        from q in query, where: ilike(q.content, ^"%#{content}%")

      {:search, search}, query ->
        terms = Pnyx.SearchParser.parse(search)

        Enum.reduce(terms, query, fn term, query_acc ->
          term_pattern = "%#{term}%"

          from q in query_acc,
            join: a in assoc(q, :author),
            where: ilike(q.content, ^term_pattern) or ilike(a.name, ^term_pattern)
        end)

      {:initial_ancestry, ancestry}, query ->
        from q in query, where: fragment("? LIKE ?", q.ancestry, ^"#{ancestry}/%")

      {:ancestry, nil}, query ->
        from q in query, where: is_nil(q.ancestry)

      {:ancestry, ancestry}, query ->
        from q in query, where: q.ancestry == ^"#{ancestry}"

      {:only_quotes, true}, query ->
        from q in query, where: not (is_nil(q.source_url) and is_nil(q.source_text))

      {:year, year}, query ->
        from q in query,
          where: fragment("EXTRACT(YEAR FROM ?)::integer = ?", q.date, ^year)

      {:exclude_source_prefixes, prefixes}, query ->
        prefixes
        |> List.wrap()
        |> Enum.reject(&is_nil/1)
        |> Enum.reduce(query, fn prefix, query_acc ->
          pattern = "#{prefix}%"

          from q in query_acc,
            where: is_nil(q.source_url) or not ilike(q.source_url, ^pattern)
        end)

      {:twin, twin_value}, query ->
        from q in query, where: q.twin == ^twin_value

      {:include_twins, include_twins}, query ->
        from q in query, where: q.twin == ^include_twins or q.twin == false

      {:is_verified, true}, query ->
        from q in query, where: not is_nil(q.verification_status)

      {:is_verified, false}, query ->
        from q in query, where: is_nil(q.verification_status)

      {:statuses, statuses}, query when is_list(statuses) ->
        filter_by_statuses(query, statuses)

      {:statuses, nil}, query ->
        query

      {:needs_verification, true}, query ->
        # Any of the three dimensions still pending: the quote's own authenticity,
        # the relevance of any of its statement links, or any of its votes' answers.
        from q in query,
          where:
            is_nil(q.verification_status) or
              fragment(
                "EXISTS (SELECT 1 FROM opinions_statements os WHERE os.opinion_id = ? AND os.verification_status IS NULL)",
                q.id
              ) or
              fragment(
                """
                EXISTS (
                  SELECT 1
                  FROM votes v
                  WHERE v.opinion_id = ?
                    AND v.verification_status IS NULL
                    AND EXISTS (
                      SELECT 1
                      FROM opinions_statements os
                      WHERE os.opinion_id = ?
                        AND os.statement_id = v.statement_id
                        AND os.verification_status IN ('endorsed', 'verified', 'ai_verified')
                    )
                    AND (
                      v.author_id = ?
                      OR NOT EXISTS (
                        SELECT 1
                        FROM votes author_vote
                        WHERE author_vote.statement_id = v.statement_id
                          AND author_vote.author_id = ?
                      )
                    )
                )
                """,
                q.id,
                q.id,
                q.author_id,
                q.author_id
              )

      {:needs_quote_review, true}, query ->
        from q in query,
          where:
            is_nil(q.verification_status) or
              (q.verification_status in ^@positive_verification_statuses and
                 (fragment(
                    """
                    EXISTS (
                      SELECT 1
                      FROM opinions_statements os
                      WHERE os.opinion_id = ?
                        AND os.verification_status IS NULL
                    )
                    """,
                    q.id
                  ) or
                    fragment(
                      """
                      EXISTS (
                        SELECT 1
                        FROM votes v
                        WHERE v.opinion_id = ?
                          AND v.verification_status IS NULL
                          AND EXISTS (
                            SELECT 1
                            FROM opinions_statements os
                            WHERE os.opinion_id = ?
                              AND os.statement_id = v.statement_id
                              AND os.verification_status IN ('endorsed', 'verified', 'ai_verified')
                          )
                          AND (
                            v.author_id = ?
                            OR NOT EXISTS (
                              SELECT 1
                              FROM votes author_vote
                              WHERE author_vote.statement_id = v.statement_id
                                AND author_vote.author_id = ?
                            )
                          )
                      )
                      """,
                      q.id,
                      q.id,
                      q.author_id,
                      q.author_id
                    )))

      {:preload, preloads}, query ->
        from q in query, preload: ^preloads

      {:order_by, order}, query ->
        from q in query, order_by: ^order

      {:limit, limit}, query ->
        from q in query, limit: ^limit

      {:offset, offset}, query ->
        from q in query, offset: ^offset

      {key, value}, query when is_atom(key) ->
        from q in query, where: field(q, ^key) == ^value

      _, query ->
        query
    end)
  end

  # Restricts a query to opinions whose `verification_status` is in `statuses`.
  # A `nil` entry matches unverified quotes (those without a status).
  defp filter_by_statuses(query, statuses) when is_list(statuses) do
    {nils, concrete} = Enum.split_with(statuses, &is_nil/1)

    cond do
      concrete == [] and nils == [] ->
        query

      concrete == [] ->
        from q in query, where: is_nil(q.verification_status)

      nils == [] ->
        from q in query, where: q.verification_status in ^concrete

      true ->
        from q in query,
          where: is_nil(q.verification_status) or q.verification_status in ^concrete
    end
  end

  defp filter_by_statuses(query, _statuses), do: query

  def delete_opinion_and_descendants(%Opinion{} = opinion) do
    with :ok <- position_voting_open(opinion) do
      subtree_ids = Opinion.subtree_ids(opinion)

      # Get affected statement IDs before deletion
      statement_ids =
        from(os in "opinions_statements",
          where: os.opinion_id in ^subtree_ids,
          select: os.statement_id,
          distinct: true
        )
        |> Repo.all()

      result = Repo.delete_all(from o in Opinion, where: o.id in ^subtree_ids)

      Ecto.Multi.new()
      |> enqueue_update_ancestor_counts(opinion.ancestry)
      |> enqueue_sync_opinions_count(statement_ids)
      |> Repo.transaction()

      result
    end
  end

  def update_descendants_count(%Opinion{} = opinion) do
    count = length(Opinion.descendant_ids(opinion))

    changeset = Opinion.changeset(opinion, %{descendants_count: count})
    Repo.update(changeset)
  end

  def update_opinion_likes_count(opinion_id) when is_number(opinion_id) do
    case get_opinion(opinion_id) do
      nil -> {:error, "Opinion not found"}
      opinion -> update_opinion_likes_count(opinion)
    end
  end

  def update_opinion_likes_count(%Opinion{} = opinion) do
    count = Likes.count(opinion_id: opinion.id)

    changeset = Opinion.changeset(opinion, %{likes_count: count})
    Repo.update(changeset)
  end

  def delete_subopinions(%Opinion{} = opinion) do
    descendant_ids = Opinion.descendant_ids(opinion)
    result = Repo.delete_all(from o in Opinion, where: o.id in ^descendant_ids)
    update_descendants_count(opinion)
    result
  end

  def count(opts \\ []) do
    opts
    |> build_query()
    |> exclude(:preload)
    |> exclude(:order_by)
    |> exclude(:limit)
    |> exclude(:offset)
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Adds an opinion to a statement by creating an association in the
  opinions_statements table.

  PRODUCTION-UNREACHABLE since the 2026-11-15 add-to-statement door
  retirement (review R-2): no web surface calls this anymore - the
  opinion-page door was removed and statement-page commenting goes
  through create_comment/1, which enforces the vote-first and
  one-comment policies this entry historically bypassed. Retained as
  test data-setup infrastructure only (also used to build state for the
  remove_opinion_from_statement/3 behavior tests). Do not add
  production callers. create_comment/1 writes the same join row
  (opinion_statement_changeset/3) inside the position's own
  transaction, without the quote-vote repointing and endorsements this
  entry performs after its row.

  ## Examples

      iex> add_opinion_to_statement(opinion, statement)
      {:ok, %Opinion{}}

      iex> add_opinion_to_statement(opinion, statement)
      {:error, %Ecto.Changeset{}}
  """
  def add_opinion_to_statement(%Opinion{} = opinion, statement_id)
      when is_integer(statement_id) do
    statement = Pnyx.Statements.get_statement!(statement_id)
    add_opinion_to_statement(opinion, statement)
  end

  def add_opinion_to_statement(
        %Opinion{} = opinion,
        %Pnyx.Statements.Statement{} = statement
      ) do
    add_opinion_to_statement(opinion, statement, opinion.user_id)
  end

  def add_opinion_to_statement(
        %Opinion{} = opinion,
        %Pnyx.Statements.Statement{} = statement,
        user_id
      )
      when not is_nil(user_id) do
    add_opinion_to_statement(opinion, statement, user_id, [])
  end

  def add_opinion_to_statement(
        %Opinion{} = _opinion,
        %Pnyx.Statements.Statement{} = _statement,
        _user_id
      ) do
    {:error, :user_id_required}
  end

  def add_opinion_to_statement(
        %Opinion{} = opinion,
        %Pnyx.Statements.Statement{} = statement,
        user_id,
        opts
      )
      when not is_nil(user_id) and is_list(opts) do
    # A question that is not open takes no positions (owner ruling
    # 2026-12-05): the same gate that refuses votes refuses the join row, so
    # a waiting or declined question cannot collect a position through any
    # caller of this context function.
    with :ok <- Votes.question_voting_open?(statement.id),
         :ok <- ensure_not_already_associated(opinion.id, statement.id) do
      result =
        Ecto.Multi.new()
        |> Ecto.Multi.insert(
          :opinion_statement,
          opinion_statement_changeset(opinion.id, statement.id, user_id)
        )
        |> Ecto.Multi.insert(
          :sync_opinions_count,
          SyncStatementOpinionsCountWorker.new(%{"statement_id" => statement.id})
        )
        |> maybe_update_current_quote_vote(opinion, statement)
        |> Repo.transaction()

      case result do
        {:ok, %{opinion_statement: opinion_statement}} ->
          Endorsements.endorse_opinion(opinion, user_id, include_existing_context: false)
          Endorsements.endorse_opinion_statement(opinion_statement, user_id)

          {:ok, Repo.preload(opinion, :statements)}

        {:error, :opinion_statement, changeset, _} ->
          {:error, changeset}

        {:error, _, _, _} ->
          {:error, :transaction_failed}
      end
    end
  end

  def add_opinion_to_statement(
        %Opinion{} = _opinion,
        %Pnyx.Statements.Statement{} = _statement,
        _user_id,
        _opts
      ) do
    {:error, :user_id_required}
  end

  defp ensure_not_already_associated(opinion_id, statement_id) do
    case Repo.get_by(OpinionStatement, opinion_id: opinion_id, statement_id: statement_id) do
      nil -> :ok
      _ -> {:error, :already_associated}
    end
  end

  defp maybe_endorse_created_opinion({:ok, %{opinion: opinion} = changes}, user_id) do
    Endorsements.endorse_opinion(opinion, user_id, include_existing_context: false)

    {:ok, %{changes | opinion: get_opinion!(opinion.id)}}
  end

  defp maybe_endorse_created_opinion(result, _user_id), do: result

  defp maybe_endorse_updated_opinion({:ok, %Opinion{} = opinion}, changeset, opts) do
    actor_user = opts[:actor_user] || value_from_attrs(changeset.params || %{}, :user_id)

    if endorsement_field_changed?(changeset) do
      Endorsements.endorse_opinion(opinion, actor_user, allow_twin: true)
      {:ok, get_opinion!(opinion.id)}
    else
      {:ok, opinion}
    end
  end

  defp maybe_endorse_updated_opinion(result, _changeset, _opts), do: result

  defp endorsement_field_changed?(changeset) do
    Enum.any?(@quote_reverification_fields ++ [:twin], &Map.has_key?(changeset.changes, &1))
  end

  defp value_from_attrs(attrs, key) when is_map(attrs) do
    Map.get(attrs, key) || Map.get(attrs, Atom.to_string(key))
  end

  @doc """
  Removes an opinion's association with a statement on behalf of the acting
  member (A4, adversarial review 2026-11-15).

  Own opinion only: the removal deletes or repoints the opinion AUTHOR's
  canonical quote vote (maybe_reassign_or_delete_current_quote_vote), so a
  member must never be able to run it against another author's sourced
  position. Both layers gate: the LiveView handler checks
  `Permissions.can_edit_opinion?/2`, and this context entry re-checks it —
  `{:error, :forbidden}` for anyone who does not own the opinion.

  ## Examples

      iex> remove_opinion_from_statement(actor, opinion, statement_id)
      {:ok, %Opinion{}}

  """
  def remove_opinion_from_statement(%User{} = actor, %Opinion{} = opinion, statement_id)
      when is_integer(statement_id) do
    statement = Pnyx.Statements.get_statement!(statement_id)
    remove_opinion_from_statement(actor, opinion, statement)
  end

  def remove_opinion_from_statement(
        %User{} = actor,
        %Opinion{} = opinion,
        %Pnyx.Statements.Statement{} = statement
      ) do
    # Voting period (owner ruling 2026-12-05): unlinking a position from a
    # closed question changes that question's rows (the join row and the
    # author's quote vote), so it is refused before the ownership check.
    with :ok <- Votes.question_voting_open?(statement.id),
         true <- Permissions.can_edit_opinion?(opinion, actor) do
      do_remove_opinion_from_statement(opinion, statement)
    else
      {:error, :voting_closed} = error -> error
      false -> {:error, :forbidden}
    end
  end

  def remove_opinion_from_statement(_actor, _opinion, _statement), do: {:error, :forbidden}

  defp do_remove_opinion_from_statement(
         %Opinion{} = opinion,
         %Pnyx.Statements.Statement{} = statement
       ) do
    case Repo.get_by(OpinionStatement,
           opinion_id: opinion.id,
           statement_id: statement.id
         ) do
      nil ->
        {:error, :not_associated}

      %OpinionStatement{} = opinion_statement ->
        result =
          Ecto.Multi.new()
          |> Ecto.Multi.delete(:opinion_statement, opinion_statement)
          |> Ecto.Multi.insert(
            :sync_opinions_count,
            SyncStatementOpinionsCountWorker.new(%{"statement_id" => statement.id})
          )
          |> maybe_reassign_or_delete_current_quote_vote(opinion, statement)
          |> Repo.transaction()

        case result do
          {:ok, _} ->
            {:ok, Repo.preload(opinion, :statements)}

          {:error, :opinion_statement, changeset, _} ->
            {:error, changeset}

          {:error, _, _, _} ->
            {:error, :transaction_failed}
        end
    end
  end

  defp maybe_update_current_quote_vote(
         multi,
         %Opinion{source_url: source_url, source_text: source_text, author_id: author_id} =
           opinion,
         statement
       )
       when not (is_nil(source_url) and is_nil(source_text)) and not is_nil(author_id) do
    Ecto.Multi.run(multi, :current_quote_vote, fn _repo, _changes ->
      case Votes.get_by(%{author_id: author_id, statement_id: statement.id}) do
        nil -> {:ok, nil}
        vote -> Votes.update_vote(vote, %{opinion_id: opinion.id, twin: false})
      end
    end)
  end

  defp maybe_update_current_quote_vote(multi, _opinion, _statement), do: multi

  defp maybe_reassign_or_delete_current_quote_vote(
         multi,
         %Opinion{source_url: source_url, source_text: source_text, author_id: author_id} =
           opinion,
         statement
       )
       when not (is_nil(source_url) and is_nil(source_text)) and not is_nil(author_id) do
    Ecto.Multi.run(multi, :current_quote_vote, fn _repo, _changes ->
      case Votes.get_by(%{
             author_id: author_id,
             statement_id: statement.id,
             opinion_id: opinion.id
           }) do
        nil ->
          {:ok, nil}

        vote ->
          reassign_or_delete_current_quote_votes([vote], author_id, opinion.id)
      end
    end)
  end

  defp maybe_reassign_or_delete_current_quote_vote(multi, _opinion, _statement), do: multi

  defp reassign_or_delete_current_quote_votes(votes, author_id, removed_opinion_id) do
    Enum.reduce_while(votes, {:ok, []}, fn vote, {:ok, changed_votes} ->
      case next_sourced_statement_opinion(vote.statement_id, author_id, removed_opinion_id) do
        %Opinion{} = replacement ->
          case Votes.update_vote(vote, %{opinion_id: replacement.id, twin: false}) do
            {:ok, updated_vote} -> {:cont, {:ok, [updated_vote | changed_votes]}}
            {:error, reason} -> {:halt, {:error, reason}}
          end

        nil ->
          case Votes.delete_vote(vote) do
            {:ok, deleted_vote} -> {:cont, {:ok, [deleted_vote | changed_votes]}}
            {:error, reason} -> {:halt, {:error, reason}}
          end
      end
    end)
  end

  defp next_sourced_statement_opinion(statement_id, author_id, removed_opinion_id) do
    from(o in Opinion,
      join: os in "opinions_statements",
      on: os.opinion_id == o.id,
      where:
        os.statement_id == ^statement_id and o.author_id == ^author_id and
          o.id != ^removed_opinion_id and not (is_nil(o.source_url) and is_nil(o.source_text)),
      order_by: [fragment("? DESC NULLS LAST", o.date), desc: o.id],
      limit: 1
    )
    |> Repo.one()
  end
end
