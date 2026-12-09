defmodule Pnyx.Statements do
  @moduledoc """
  The Statements context.

  A statement is a claim or proposal that authors can support, oppose, abstain and add opinions to.
  """

  import Ecto.Query, warn: false
  alias Pnyx.Repo

  alias Pnyx.Accounts.User
  alias Pnyx.Statements.Statement
  alias Pnyx.Halls
  alias Pnyx.HallsStatements
  alias Pnyx.Opinions.Opinion
  alias Pnyx.OpinionsStatements.OpinionStatement
  alias Pnyx.Votes.Vote

  @doc """
  Returns the list of statements.

  ## Examples

      iex> list_statements()
      [%Statement{}, ...]

  """
  def list_statements do
    Repo.all(from(s in Statement, where: s.approval_state == :open))
  end

  @doc """
  Returns the list of statements ordered by `order_by`.

  ## Examples

      iex> list_statements(order: desc)
      [%Statement{}, ...]

  """
  def list_statements(opts) do
    preload = opts[:preload] || []

    opts
    |> build_list_query()
    |> Repo.all()
    |> Repo.preload(preload)
  end

  def list_random_statements(except_id, limit) do
    Repo.all(
      from v in Statement,
        where: v.id != ^except_id and v.approval_state == :open,
        order_by: fragment("RANDOM()"),
        limit: ^limit
    )
  end

  def list_statements_with_opinions_by_authors(author_ids) do
    opinions_query =
      from o in Opinion,
        where: o.author_id in ^author_ids,
        order_by: [desc: :likes_count],
        preload: [:author]

    votes_query =
      from v in Vote,
        where: v.author_id in ^author_ids

    from(v in Statement)
    |> join(:inner, [v], ov in "opinions_statements", on: ov.statement_id == v.id)
    |> join(:inner, [v, ov], o in Opinion, on: ov.opinion_id == o.id)
    |> where([v, ov, o], o.author_id in ^author_ids and v.approval_state == :open)
    |> distinct(true)
    |> preload(opinions: ^opinions_query, votes: ^votes_query)
    |> Repo.all()
    |> filter_latest_opinions_for_statements()
  end

  @doc """
  Returns statements that have opinions from the given author_ids,
  with support for pagination and hall filtering.
  Ordered by opinion_likes_count descending.
  """
  def list_statements_by_top_authors_first(top_author_ids, hall_name, offset, limit) do
    base_query =
      from(s in Statement,
        as: :opinion,
        join: ov in "opinions_statements",
        on: ov.statement_id == s.id,
        join: o in Opinion,
        on: ov.opinion_id == o.id,
        where: s.approval_state == :open
      )

    query =
      case hall_name do
        "all" ->
          base_query

        _ ->
          from(s in base_query,
            join: h in assoc(s, :halls),
            where: h.name == ^hall_name
          )
      end

    query =
      from(s in query,
        group_by: s.id,
        order_by: [
          desc:
            fragment(
              "MAX(CASE WHEN ? = ANY(?) THEN 1 ELSE 0 END)",
              as(:opinion).author_id,
              ^top_author_ids
            ),
          desc: s.opinion_likes_count,
          desc: s.inserted_at
        ],
        offset: ^offset,
        limit: ^limit
      )

    Repo.all(query)
  end

  defp filter_latest_opinions_for_statements(statements) do
    Enum.map(statements, fn statement ->
      unique_opinions =
        statement.opinions
        |> Enum.group_by(& &1.author_id)
        |> Enum.map(fn {_author_id, opinions} ->
          Enum.max_by(opinions, & &1.id)
        end)
        |> Enum.sort_by(& &1.likes_count, :desc)

      %{statement | opinions: unique_opinions}
    end)
  end

  @doc """
  Gets a statement given some params.

  ## Examples

      iex> get_statement!(%{title: "Yey"})
      %Statement{}

      iex> get_statement!(33)
      %Statement{}
  """
  @spec get_statement!(list | integer) :: Statement.t()
  def get_statement!(options) when is_list(options) do
    Repo.get_by!(Statement, options)
  end

  def get_statement!(id), do: Repo.get!(Statement, id)

  def get_statement(id) do
    Repo.get(Statement, id)
  end

  def get_statement(id, preload: tables) do
    case Repo.get(Statement, id) do
      nil -> nil
      statement -> Repo.preload(statement, tables)
    end
  end

  @doc """
  Gets a single statement with a table preloaded such as votes and authors.

  Raises `Ecto.NoResultsError` if the Statement does not exist.

  ## Examples

      iex> get_statement!(123, preload: [:votes])
      %Statement{}
  """
  def get_statement!(id, preload: tables) do
    Repo.get!(Statement, id) |> Repo.preload(tables)
  end

  @doc """
  Creates a statement.

  Categories (halls) are the questioner's manual choice; nothing is
  classified automatically. When the caller supplies halls, those halls are
  authoritative and `main_hall` is flagged as the main one. When no halls
  are supplied, the statement lands in the uncategorized review queue as
  its main hall, so a question without a category is never left without one.

  Voting and positions end at `voting_closes_at` (owner ruling
  2026-12-05): fourteen days after the question is posed by default,
  longer when the caller passes `voting_period_weeks` or a
  `voting_closes_at`. An end earlier than fourteen days after the
  creation time is refused.

  ## Examples

      iex> create_statement(%{field: value})
      {:ok, %Statement{}}

      iex> create_statement(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  @public_number_attempts 5

  def create_statement(attrs \\ %{}, user \\ nil) do
    attrs = attrs |> attribute_author_to(user) |> filter_halls_attrs(user)

    # Owner ruling 2026-12-05: a question always gets an end time for
    # voting and positions. Fourteen days by default; the caller may
    # ask for a longer one. Anything earlier than the floor is refused
    # before anything is written. A member's question whose text closely
    # resembles an earlier one instead waits for an operator's approval
    # (see put_approval_state/4).
    case voting_closes_at_for_new_statement(attrs) do
      {:ok, closes_at} ->
        insert_new_statement(attrs, closes_at, user, @public_number_attempts)

      {:error, message} ->
        changeset =
          %Statement{}
          |> Statement.changeset(attrs)
          |> Ecto.Changeset.put_change(:voting_closes_at, nil)

        {:error, Ecto.Changeset.add_error(changeset, :voting_closes_at, message)}
    end
  end

  # The public number is random, so a collision with an existing
  # question is possible though rare: the unique index refuses the
  # insert and the value is redrawn. Any other refusal is returned as
  # it is.
  defp insert_new_statement(attrs, closes_at, user, attempts) do
    changeset =
      %Statement{}
      |> Statement.changeset(attrs)
      |> Ecto.Changeset.put_change(:voting_closes_at, closes_at)
      |> put_approval_state(attrs, user, closes_at)

    case Repo.insert(changeset) do
      {:ok, statement} ->
        {:ok, link_halls(statement, attrs)}

      {:error, %Ecto.Changeset{errors: errors} = changeset} ->
        if Keyword.has_key?(errors, :public_number) and attempts > 1 do
          insert_new_statement(attrs, closes_at, user, attempts - 1)
        else
          {:error, changeset}
        end
    end
  end

  @voting_period_too_short "must be at least two weeks after the question is posed"

  # Resolves the end time for a question being posed. The caller may pass
  # `voting_period_weeks` (the question form choice, whole weeks) or an
  # exact `voting_closes_at` (a DateTime or an ISO 8601 string). With
  # neither, the default is the floor itself: fourteen days.
  defp voting_closes_at_for_new_statement(attrs) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    floor = DateTime.add(now, Statement.minimum_voting_period_days(), :day)

    case requested_voting_closes_at(attrs, now) do
      {:ok, nil} ->
        {:ok, floor}

      {:ok, %DateTime{} = closes_at} ->
        if DateTime.compare(closes_at, floor) == :lt do
          {:error, @voting_period_too_short}
        else
          {:ok, closes_at}
        end

      {:error, message} ->
        {:error, message}
    end
  end

  defp requested_voting_closes_at(attrs, now) do
    case value_from_attrs(attrs, :voting_period_weeks) do
      nil ->
        case value_from_attrs(attrs, :voting_closes_at) do
          nil -> {:ok, nil}
          value -> parse_datetime(value)
        end

      weeks ->
        case parse_weeks(weeks) do
          {:ok, weeks} -> {:ok, DateTime.add(now, weeks * 7, :day)}
          :error -> {:error, "must be a whole number of weeks"}
        end
    end
  end

  defp parse_weeks(weeks) when is_integer(weeks) and weeks > 0, do: {:ok, weeks}

  defp parse_weeks(weeks) when is_binary(weeks) do
    case Integer.parse(String.trim(weeks)) do
      {n, ""} when n > 0 -> {:ok, n}
      _ -> :error
    end
  end

  defp parse_weeks(_), do: :error

  defp parse_datetime(%DateTime{} = dt), do: {:ok, DateTime.truncate(dt, :second)}

  defp parse_datetime(%NaiveDateTime{} = ndt),
    do: {:ok, ndt |> DateTime.from_naive!("Etc/UTC") |> DateTime.truncate(:second)}

  defp parse_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} -> {:ok, DateTime.truncate(dt, :second)}
      {:error, _} -> {:error, "must be a valid date and time"}
    end
  end

  defp parse_datetime(_), do: {:error, "must be a valid date and time"}

  defp value_from_attrs(attrs, key) when is_map(attrs) do
    case Map.get(attrs, key) do
      nil -> Map.get(attrs, Atom.to_string(key))
      value -> value
    end
  end

  # Similarity check at posing (owner ruling 2026-12-05): a member's
  # question whose text is similar to an earlier question at or above the
  # threshold waits for an operator's approval, with no voting end time
  # yet. Operators' questions are never checked, and a question posed with
  # no signed-in member (seeds, system fixtures) is not a member
  # submission.
  defp put_approval_state(changeset, attrs, user, closes_at) do
    if approval_check_applies?(user) do
      case closest_similar_statement(question_text(attrs)) do
        %{score: score} ->
          if Pnyx.QuestionSimilarity.at_or_above_threshold?(score) do
            changeset
            |> Ecto.Changeset.put_change(:approval_state, :waiting)
            |> Ecto.Changeset.put_change(:voting_closes_at, nil)
            |> Ecto.Changeset.put_change(
              :requested_voting_period_days,
              voting_period_days(closes_at)
            )
          else
            changeset
          end

        nil ->
          changeset
      end
    else
      changeset
    end
  end

  defp approval_check_applies?(%User{} = user), do: not Pnyx.Accounts.admin?(user)
  defp approval_check_applies?(_user), do: false

  defp question_text(attrs) when is_map(attrs),
    do: Map.get(attrs, :title) || Map.get(attrs, "title")

  defp question_text(_attrs), do: nil

  # A text edit runs the same comparison as posing (owner ruling
  # 2026-12-05): a member's edit that turns an open, unvoted question into a
  # near-duplicate of an earlier one puts it back in the approval queue, with
  # the voting period it had remembered for the decision. The comparison
  # leaves the question itself out, since it is revising its own text.
  defp put_edit_approval_state(changeset, %Statement{} = statement, user) do
    changed_text = Ecto.Changeset.get_change(changeset, :title)

    cond do
      not approval_check_applies?(user) ->
        changeset

      not is_binary(changed_text) or changed_text == statement.title ->
        changeset

      true ->
        case closest_similar_statement(changed_text, except_id: statement.id) do
          %{score: score} ->
            if Pnyx.QuestionSimilarity.at_or_above_threshold?(score) do
              changeset
              |> Ecto.Changeset.put_change(:approval_state, :waiting)
              |> Ecto.Changeset.put_change(:voting_closes_at, nil)
              |> Ecto.Changeset.put_change(
                :requested_voting_period_days,
                voting_period_days(statement.voting_closes_at)
              )
            else
              changeset
            end

          nil ->
            changeset
        end
    end
  end

  defp voting_period_days(nil), do: Statement.minimum_voting_period_days()

  # The chosen period in whole days, at least the two-week floor, so an
  # approval can start the period from the moment of the decision.
  defp voting_period_days(%DateTime{} = closes_at) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    seconds = max(DateTime.diff(closes_at, now, :second), 0)
    max(div(seconds + 86_399, 86_400), Statement.minimum_voting_period_days())
  end

  @doc """
  Changes the voting period of a question (owner ruling
  2026-12-05).

  Once a question is posed, only an admin (role `"admin"`) may move its
  end time. The new end may not be earlier than the creation time plus
  fourteen days; an admin may extend the period at any time and may move
  the end earlier only as far as that floor. Nothing else writes the
  column: an ordinary `update_statement/3` cannot reach it.

  Returns `{:ok, statement}` or:

    * `{:error, :forbidden}` for any actor who is not an admin;
    * `{:error, :voting_period_too_short}` for an end below the floor.
  """
  @spec change_voting_period(User.t() | term(), Statement.t(), DateTime.t()) ::
          {:ok, Statement.t()} | {:error, :forbidden | :voting_period_too_short}
  def change_voting_period(
        %User{role: "admin"} = _actor,
        %Statement{} = statement,
        %DateTime{} = closes_at
      ) do
    closes_at = DateTime.truncate(closes_at, :second)

    if DateTime.compare(closes_at, Statement.minimum_voting_closes_at(statement)) == :lt do
      {:error, :voting_period_too_short}
    else
      statement
      |> Ecto.Changeset.change(voting_closes_at: closes_at)
      |> Repo.update()
    end
  end

  def change_voting_period(_actor, _statement, _closes_at), do: {:error, :forbidden}

  @voting_period_choices_weeks [2, 3, 4, 6, 8]

  @doc """
  The whole-week periods the question form offers. The first one is the
  minimum; the form offers no free text, and the context refuses any
  period below the floor anyway.
  """
  @spec voting_period_choices() :: [pos_integer()]
  def voting_period_choices, do: @voting_period_choices_weeks

  # `Statement.changeset/2` only inserts the join rows, and `is_main` is
  # what every hall feed and the admin review worklist key on, so the
  # halls are always linked here with the main one flagged. Same shape as
  # the `update_statement/3` hall branch. With no halls supplied the
  # uncategorized hall is the main hall: it is the escape hatch a
  # questioner picks when nothing fits, and the same default for a
  # question that arrives with no category at all.
  defp link_halls(statement, attrs) do
    {main_hall, other_halls} =
      case hall_attrs(attrs) do
        halls when halls in [nil, []] -> {Halls.uncategorized_hall(), []}
        halls -> {main_hall_attrs(attrs) || List.first(halls), halls}
      end

    {:ok, statement} =
      HallsStatements.sync!(statement.id, %{
        main_tag: main_hall,
        other_tags: other_halls -- [main_hall]
      })

    statement
  end

  defp hall_attrs(attrs) do
    case attrs["halls"] || attrs[:halls] do
      halls when is_list(halls) -> Enum.map(halls, &to_string/1)
      _ -> nil
    end
  end

  defp main_hall_attrs(attrs) do
    case attrs["main_hall"] || attrs[:main_hall] do
      hall when is_binary(hall) and hall != "" -> hall
      _ -> nil
    end
  end

  @doc """
  Updates a statement.

  ## Examples

      iex> update_statement(statement, %{field: new_value})
      {:ok, %Statement{}}

      iex> update_statement(statement, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_statement(%Statement{} = statement, attrs, user \\ nil) do
    attrs = attrs |> drop_author_attr() |> filter_halls_attrs(user)

    with :ok <- ensure_actor_may_edit(statement, user),
         :ok <- ensure_statement_edit_open(statement, attrs) do
      result =
        statement
        |> Statement.changeset(attrs)
        |> put_edit_approval_state(statement, user)
        |> Repo.update()

      with {:ok, new_statement} <- result do
        cond do
          # Categories are a manual choice: a title edit never changes them.
          # If halls or main_hall changed, sync with the provided halls.
          attrs["halls"] || attrs["main_hall"] ->
            halls = attrs["halls"] || []
            main_hall = attrs["main_hall"] || List.first(halls)
            main_hall = if main_hall in halls, do: main_hall, else: List.first(halls)

            if halls != [] do
              classification = %{main_tag: main_hall, other_tags: halls -- [main_hall]}
              HallsStatements.sync!(new_statement.id, classification)
            end

          true ->
            :ok
        end

        {:ok, new_statement}
      end
    end
  end

  # Voting period (owner ruling 2026-12-05): after the end time a question's
  # text, source link and category are frozen for every member, its author
  # included. The counter columns (`opinion_likes_count`, `opinions_count`)
  # are written by system workers, not by a member edit, and pass. An admin
  # moves the end time through `change_voting_period/3` and the category
  # through `HallsStatements.change_main_hall/3`; neither comes through here.
  #
  # Participation (owner ruling 2026-12-05): the same gate refuses a member
  # edit once the question has at least one vote or at least one position,
  # whether or not its period is still open. Votes written by the system for
  # a delegation count as participation; see `participation?/1`.
  @member_statement_fields [:title, :url, :halls, :main_hall]

  # Authorship (owner ruling 2026-12-05, adversarial review): the author of a
  # question never moves. `update_statement` is never handed a new author, and
  # only the question's own author — or an operator, who already changes the
  # category and the end time — may edit or delete it. A caller that passes no
  # actor is a system write (counters, seeds, fixtures) and passes.
  defp ensure_actor_may_edit(%Statement{} = _statement, nil), do: :ok
  defp ensure_actor_may_edit(%Statement{} = _statement, %User{role: "admin"}), do: :ok

  defp ensure_actor_may_edit(%Statement{user_id: id}, %User{id: id}) when id != nil, do: :ok

  defp ensure_actor_may_edit(%Statement{}, %User{}), do: {:error, :forbidden}

  defp ensure_actor_may_edit(%Statement{}, _other), do: {:error, :forbidden}

  defp drop_author_attr(attrs) when is_map(attrs),
    do: Map.drop(attrs, [:user_id, "user_id"])

  defp drop_author_attr(attrs), do: attrs

  # At creation the author is the signed-in member, never a value the caller
  # supplied; a create with no actor (seeds, system fixtures) keeps the
  # author it was given. The key family of the caller's map is preserved,
  # because Ecto refuses a params map that mixes atom and string keys.
  defp attribute_author_to(attrs, %User{id: id}) when is_map(attrs) do
    if Enum.any?(Map.keys(attrs), &is_binary/1) do
      attrs |> Map.drop([:user_id]) |> Map.put("user_id", id)
    else
      attrs |> Map.drop(["user_id"]) |> Map.put(:user_id, id)
    end
  end

  defp attribute_author_to(attrs, _user), do: attrs

  # The two refusals are distinct because their sentences are: a question
  # whose period has ended says so, while one that is waiting for approval or
  # was declined never opened for voting and says that instead.
  defp ensure_statement_edit_open(%Statement{} = statement, attrs) do
    cond do
      not member_statement_edit?(attrs) ->
        :ok

      not Statement.open?(statement) ->
        {:error, :not_open}

      Statement.voting_closed?(statement) ->
        {:error, :voting_closed}

      participation?(statement) ->
        {:error, :question_locked}

      true ->
        :ok
    end
  end

  @doc """
  True when at least one vote or one position exists on the question.

  Owner ruling 2026-12-05: the text of a question cannot be changed once
  anyone has taken part in it. Every vote counts, including the rows the
  system writes for a delegation, and every opinion linked to the question
  counts as a position.
  """
  @spec participation?(Statement.t()) :: boolean()
  def participation?(%Statement{id: id}) do
    is_integer(id) and
      (Repo.exists?(from v in Vote, where: v.statement_id == ^id) or
         Repo.exists?(from os in OpinionStatement, where: os.statement_id == ^id))
  end

  defp member_statement_edit?(attrs) when is_map(attrs) do
    Enum.any?(@member_statement_fields, fn field ->
      Map.has_key?(attrs, field) or Map.has_key?(attrs, Atom.to_string(field))
    end)
  end

  defp member_statement_edit?(_attrs), do: false

  # Halls are instance configuration: the halls input only offers existing
  # ones to members, and this keeps a directly posted form (or any other
  # caller that knows the user) from minting a new one behind that input.
  # Admins mint freely; the uncategorized escape hatch always passes.
  defp filter_halls_attrs(attrs, user) do
    cond do
      is_map(attrs) and is_list(attrs["halls"]) ->
        Map.put(attrs, "halls", Halls.filter_creatable(attrs["halls"], user))

      is_map(attrs) and is_list(attrs[:halls]) ->
        Map.put(attrs, :halls, Halls.filter_creatable(attrs[:halls], user))

      true ->
        attrs
    end
  end

  @doc """
  Deletes a statement.

  Refused with `{:error, :question_locked}` once the question has at least
  one vote or one position: deleting it would remove every other member's
  vote with it, which is the change the text lock exists to prevent.

  ## Examples

      iex> delete_statement(statement)
      {:ok, %Statement{}}

      iex> delete_statement(statement)
      {:error, %Ecto.Changeset{}}

  """
  def delete_statement(%Statement{} = statement, user \\ nil) do
    # Voting period (owner ruling 2026-12-05): a closed question is frozen;
    # its author cannot delete it either. Only an admin may still move the
    # end time (which re-opens it) or the category. A question that is not
    # open (waiting for approval or declined) is closed the same way.
    #
    # Participation (owner ruling 2026-12-05): the same lock that refuses a
    # text edit once anyone has voted or added a position refuses the
    # delete. Deleting the question would remove every other member's vote
    # on it, which is the change the lock exists to prevent.
    cond do
      ensure_actor_may_edit(statement, user) != :ok ->
        {:error, :forbidden}

      not Statement.open?(statement) ->
        {:error, :not_open}

      Statement.voting_closed?(statement) ->
        {:error, :voting_closed}

      participation?(statement) ->
        {:error, :question_locked}

      true ->
        Pnyx.HallsStatements.delete_halls_statements(statement)
        Repo.delete(statement)
    end
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking statement changes.

  ## Examples

      iex> change_statement(statement)
      %Ecto.Changeset{data: %Statement{}}

  """
  def change_statement(%Statement{} = statement, attrs \\ %{}) do
    Statement.changeset(statement, attrs)
  end

  @doc """
  Returns the number of statements.

  ## Examples

      > count()
      42

  """
  def count(opts \\ []) do
    opts
    |> build_list_query()
    |> exclude(:order_by)
    |> exclude(:limit)
    |> exclude(:offset)
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Returns the statement matching the given fields: nil from
  `get_by/1`, an exception from `get_by!/1`.

  A question is linked by its public number (owner ruling
  2026-12-05): `get_by_identifier!/1` resolves that number, the path
  segment of `/question/<public_number>`. A stored slug resolves only
  for the permanent redirect of old readable links.
  """

  def get_by(opts) do
    Repo.get_by(Statement, opts)
  end

  def get_by!(opts) do
    Repo.get_by!(Statement, opts)
  end

  @doc """
  Finds a question by the identifier in its link,
  `/question/<public_number>`, which is its random public number.

  Exactly nine digits, with no leading zero and no sign (owner ruling
  2026-12-05): the number is a whole number of nine digits drawn from
  `Statement.generate_public_number/0`. Anything else — a shorter or
  longer value, a leading zero, a `+`, a word — raises
  `Ecto.NoResultsError` (404); it is never handed to the database, so an
  absurdly long number cannot become a server error.
  """
  @public_number_format ~r/\A[1-9]\d{8}\z/

  def get_by_identifier!(identifier) when is_binary(identifier) or is_integer(identifier) do
    text = to_string(identifier)

    if Regex.match?(@public_number_format, text) do
      get_by!(public_number: String.to_integer(text))
    else
      raise Ecto.NoResultsError, queryable: "statements"
    end
  end

  def get_by_identifier!(_identifier), do: raise(Ecto.NoResultsError, queryable: "statements")

  def sync_opinion_likes_count(statement) do
    count =
      from(o in Opinion,
        join: ov in "opinions_statements",
        on: ov.opinion_id == o.id,
        where: ov.statement_id == ^statement.id and is_nil(o.ancestry),
        select: coalesce(sum(o.likes_count), 0)
      )
      |> Repo.one() || 0

    update_statement(statement, %{opinion_likes_count: count})
  end

  def sync_opinions_count(statement) do
    count =
      from(v in "votes",
        where: v.statement_id == ^statement.id and not is_nil(v.opinion_id),
        select: count(v.id)
      )
      |> Repo.one() || 0

    update_statement(statement, %{opinions_count: count})
  end

  def statements_count_created_in_the_last_hour do
    from(v in Statement, where: v.inserted_at > ago(1, "hour"), select: count(v.id))
    |> Repo.one()
  end

  def touch_statement(statement) do
    statement
    |> Statement.changeset(%{updated_at: DateTime.utc_now()})
    |> Repo.update()
  end

  @doc """
  The closest earlier questions to `text`, with their database trigram
  similarity scores, three at most and closest first (owner ruling
  2026-12-05).

  The comparison is `similarity/2` from `pg_trgm` in a single query; no
  AI and no network call are involved. `:except_id` leaves one question
  out, for a question that is comparing itself while it is revised.
  """
  @spec find_similar_statements(binary(), keyword()) :: [
          %{statement: Statement.t(), score: float()}
        ]
  def find_similar_statements(text, opts \\ [])

  def find_similar_statements(text, opts) when is_binary(text) do
    limit = Keyword.get(opts, :limit, 3)
    # Both sides of the comparison are normalised: the stored title at
    # storage (see `Statement.changeset/2`), folded to lower case here, and
    # the incoming text by `QuestionSimilarity.normalize/1`.
    text = Pnyx.QuestionSimilarity.normalize(text)

    if String.valid?(text) do
      from(s in Statement,
        where: fragment("similarity(lower(?), ?) > 0", s.title, ^text),
        order_by: [desc: fragment("similarity(lower(?), ?)", s.title, ^text), desc: s.id],
        limit: ^limit,
        select: %{statement: s, score: fragment("similarity(lower(?), ?)", s.title, ^text)}
      )
      |> except_similar_id(Keyword.get(opts, :except_id))
      |> Repo.all()
    else
      # Text that is not valid UTF-8 cannot be sent to the database; there is
      # nothing to compare, and the changeset refuses it as a form error.
      []
    end
  end

  def find_similar_statements(_text, _opts), do: []

  defp except_similar_id(query, nil), do: query
  defp except_similar_id(query, id), do: where(query, [s], s.id != ^id)

  @doc """
  The single closest earlier question to `text`, or nil when no earlier
  question shares any trigram with it.
  """
  @spec closest_similar_statement(binary() | nil, keyword()) ::
          %{statement: Statement.t(), score: float()} | nil
  def closest_similar_statement(text, opts \\ []) do
    text |> find_similar_statements(Keyword.put(opts, :limit, 1)) |> List.first()
  end

  @doc """
  Questions waiting for an operator's decision, oldest first, with the
  member who posed each one.
  """
  @spec list_statements_waiting_for_approval() :: [Statement.t()]
  def list_statements_waiting_for_approval do
    from(s in Statement,
      where: s.approval_state == :waiting,
      order_by: [asc: s.inserted_at, asc: s.id],
      preload: [user: :author]
    )
    |> Repo.all()
  end

  @doc """
  Number of questions waiting for an operator's decision.

  The WHERE clause is the one `list_statements_waiting_for_approval/0`
  uses, so the number on the Admin page and the rows on the worklist page
  can never disagree.
  """
  @spec count_statements_waiting_for_approval() :: non_neg_integer()
  def count_statements_waiting_for_approval do
    from(s in Statement,
      where: s.approval_state == :waiting,
      select: count(s.id)
    )
    |> Repo.one()
  end

  @doc """
  Questions a member posed that are held back from voting: waiting for an
  operator's approval or declined, newest first. Their author reaches each one
  by its public address; this is the list their own profile shows.
  """
  @spec list_held_statements_for_user(integer()) :: [Statement.t()]
  def list_held_statements_for_user(user_id) when is_integer(user_id) do
    from(s in Statement,
      where: s.user_id == ^user_id and s.approval_state in [:waiting, :declined],
      order_by: [desc: s.inserted_at, desc: s.id]
    )
    |> Repo.all()
  end

  @doc """
  Approves a waiting question (owner ruling 2026-12-05): it opens and its
  voting period starts now, for the period the member chose, with the
  two-week minimum applied.

  Only an operator may approve, and only a question that is waiting.
  """
  @spec approve_statement(User.t() | term(), Statement.t()) ::
          {:ok, Statement.t()} | {:error, :forbidden | :not_waiting}
  def approve_statement(%User{role: "admin"} = _actor, %Statement{} = statement) do
    if Statement.waiting_for_approval?(statement) do
      days =
        max(
          statement.requested_voting_period_days || Statement.minimum_voting_period_days(),
          Statement.minimum_voting_period_days()
        )

      closes_at =
        DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(days, :day)

      statement
      |> Ecto.Changeset.change(
        approval_state: :open,
        voting_closes_at: closes_at,
        requested_voting_period_days: nil
      )
      |> Repo.update()
    else
      {:error, :not_waiting}
    end
  end

  def approve_statement(_actor, _statement), do: {:error, :forbidden}

  @doc """
  Declines a waiting question (owner ruling 2026-12-05): it is not open
  for voting, and its author may change the text and submit it again.

  Only an operator may decline, and only a question that is waiting.
  """
  @spec decline_statement(User.t() | term(), Statement.t()) ::
          {:ok, Statement.t()} | {:error, :forbidden | :not_waiting}
  def decline_statement(%User{role: "admin"} = _actor, %Statement{} = statement) do
    if Statement.waiting_for_approval?(statement) do
      statement
      |> Ecto.Changeset.change(approval_state: :declined)
      |> Repo.update()
    else
      {:error, :not_waiting}
    end
  end

  def decline_statement(_actor, _statement), do: {:error, :forbidden}

  @doc """
  Changes the text of a declined question and submits it again (owner
  ruling 2026-12-05). The similarity comparison runs again on the new
  text: still similar means the question waits for approval again; no
  longer similar means it opens and its voting period starts now.

  Only the question's author may resubmit it, and only while it is
  declined.
  """
  @spec resubmit_statement(User.t() | term(), Statement.t(), map()) ::
          {:ok, Statement.t()}
          | {:error, :forbidden | :not_declined | Ecto.Changeset.t()}
  def resubmit_statement(%User{} = actor, %Statement{} = statement, attrs) do
    cond do
      not Pnyx.Accounts.Permissions.can_edit_statement?(statement, actor) ->
        {:error, :forbidden}

      not Statement.declined?(statement) ->
        {:error, :not_declined}

      true ->
        # The author of a question never moves, on resubmit as on an edit:
        # a supplied author field is dropped before the changeset sees it.
        attrs = drop_author_attr(attrs)
        changeset = Statement.changeset(statement, attrs)

        if changeset.valid? do
          changeset
          |> put_resubmitted_state(Ecto.Changeset.get_field(changeset, :title), statement)
          |> Repo.update()
        else
          {:error, changeset}
        end
    end
  end

  def resubmit_statement(_actor, _statement, _attrs), do: {:error, :forbidden}

  defp put_resubmitted_state(changeset, text, statement) do
    days =
      max(
        statement.requested_voting_period_days || Statement.minimum_voting_period_days(),
        Statement.minimum_voting_period_days()
      )

    case closest_similar_statement(text, except_id: statement.id) do
      %{score: score} ->
        if Pnyx.QuestionSimilarity.at_or_above_threshold?(score) do
          changeset
          |> Ecto.Changeset.put_change(:approval_state, :waiting)
          |> Ecto.Changeset.put_change(:voting_closes_at, nil)
          |> Ecto.Changeset.put_change(:requested_voting_period_days, days)
        else
          changeset
          |> Ecto.Changeset.put_change(:approval_state, :open)
          |> Ecto.Changeset.put_change(:voting_closes_at, closes_at_now(days))
          |> Ecto.Changeset.put_change(:requested_voting_period_days, nil)
        end

      nil ->
        changeset
        |> Ecto.Changeset.put_change(:approval_state, :open)
        |> Ecto.Changeset.put_change(:voting_closes_at, closes_at_now(days))
        |> Ecto.Changeset.put_change(:requested_voting_period_days, nil)
    end
  end

  defp closes_at_now(days) do
    DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(days, :day)
  end

  defp build_list_query(opts) do
    base_query = from(v in Statement, where: v.approval_state == :open)

    Enum.reduce(
      opts,
      base_query,
      fn
        {:hall_name, hall_name}, query ->
          from(v in query,
            join: h in assoc(v, :halls),
            where: h.name == ^hall_name,
            distinct: true
          )

        {:title_contains, title}, query ->
          where(query, [v], ilike(v.title, ^"%#{title}%"))

        {:exclude_ids, ids}, query ->
          where(query, [v], v.id not in ^ids)

        {:id_less_than, id}, query ->
          where(query, [v], v.id < ^id)

        {:id_greater_than, id}, query ->
          where(query, [v], v.id > ^id)

        {:search, search}, query ->
          terms = Pnyx.SearchParser.parse(search)

          Enum.reduce(terms, query, fn term, query_acc ->
            term_pattern = "%#{term}%"
            where(query_acc, [v], ilike(v.title, ^term_pattern))
          end)

        {:order, :updated_at_desc}, query ->
          order_by(query, desc: :updated_at)

        {:order, :opinion_likes_count_desc}, query ->
          order_by(query, desc: :opinion_likes_count, desc: :inserted_at)

        {:order, :inserted_at_desc}, query ->
          order_by(query, desc: :inserted_at)

        {:order, :desc}, query ->
          order_by(query, desc: :updated_at)

        {:order, :random}, query ->
          order_by(query, fragment("RANDOM()"))

        {:order, :id_desc}, query ->
          order_by(query, desc: :id)

        {:order, :id_asc}, query ->
          order_by(query, asc: :id)

        {:limit, limit}, query ->
          limit(query, ^limit)

        {:offset, offset}, query ->
          offset(query, ^offset)

        _, query ->
          query
      end
    )
  end
end
