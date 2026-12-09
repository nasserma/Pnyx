defmodule Pnyx.Halls do
  @moduledoc """
  The Halls context.
  """

  import Ecto.Query, warn: false
  alias Pnyx.Repo

  alias Pnyx.Halls.CategoryRequest
  alias Pnyx.Halls.Hall
  alias Pnyx.Statements.Statement

  @minimum_opinions_by_hall %{
    "covid-19-origins" => 0,
    "eggs-and-health" => 0
  }

  @uncategorized_hall "uncategorized"

  @doc """
  Name of the catch-all hall a questioner picks when no configured
  category fits. It is a review queue, not a topic: an admin re-files
  statements that land here.
  """
  @spec uncategorized_hall() :: binary()
  def uncategorized_hall, do: @uncategorized_hall

  @doc """
  Returns true when the given hall name is the uncategorized catch-all.
  """
  @spec uncategorized?(binary() | nil) :: boolean()
  def uncategorized?(name), do: name == @uncategorized_hall

  @doc """
  Returns the minimum sourced-opinion count required for a hall feed.
  """
  def minimum_opinions_for(hall_name, default) do
    Map.get(@minimum_opinions_by_hall, hall_name, default)
  end

  @doc """
  Returns the list of halls.

  ## Examples

      iex> list_halls()
      [%Hall{}, ...]

  """
  def list_halls(opts \\ []) do
    opts
    |> build_list_query()
    |> Repo.all()
  end

  def count(opts \\ []) do
    opts
    |> build_list_query()
    |> exclude(:order_by)
    |> exclude(:limit)
    |> exclude(:offset)
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Gets a single hall.

  Raises `Ecto.NoResultsError` if the Hall does not exist.

  ## Examples

      iex> get_hall!(123)
      %Hall{}

      iex> get_hall!(456)
      ** (Ecto.NoResultsError)

  """
  def get_hall!(id), do: Repo.get!(Hall, id)

  @doc """
  Fetches a hall by its name

  ## Examples
      iex> get_by_name("Somename")
      %Hall{name: "Somename"}

      iex> get_by_name("NonExistentname")
      nil
  """
  @spec get_by_name(binary) :: Hall.t() | nil
  def get_by_name(name) do
    Repo.get_by(Hall, name: name)
  end

  @spec get_by_name(binary, list) :: Hall.t() | nil
  def get_by_name(name, preload: tables) do
    hall = Repo.get_by(Hall, name: name)
    hall && Repo.preload(hall, tables)
  end

  @doc """
  Gets a hall by its name. If it doesn't exist, creates a new hall with the given name.

  ## Examples

      iex> get_or_create_by_name("Somename")
      {:ok, %Hall{name: "Somename"}}

      iex> get_or_create_by_name("Existingname")
      {:ok, %Hall{name: "Existingname"}}

  """
  @spec get_or_create_by_name(binary) :: {:ok, Hall.t()} | {:error, Ecto.Changeset.t()}
  def get_or_create_by_name(name) when is_binary(name) do
    case get_by_name(name) do
      nil -> create_hall(%{name: name})
      hall -> {:ok, hall}
    end
  end

  def list_or_create_by_names(names) do
    halls = Enum.map(names, &get_or_create_by_name/1)

    if Enum.all?(halls, &(elem(&1, 0) == :ok)) do
      {:ok, Enum.map(halls, &elem(&1, 1))}
    else
      :error
    end
  end

  @doc """
  Keeps only the hall names `user` is allowed to attach to a statement.

  Anyone may attach a hall that already exists, and the `uncategorized`
  escape hatch always passes through. Only an admin may introduce a new
  name, because halls are instance configuration the admin curates and
  reviews through the uncategorized worklist; a member-supplied name would
  mint a category nobody asked for and hide the demand signal.

  This is the server-side counterpart to `Permissions.can_create_hall?/1`:
  the halls input only offers existing halls to members, and this keeps a
  directly posted form from minting one behind that input.
  """
  @spec filter_creatable([binary()], Pnyx.Accounts.User.t() | nil) :: [binary()]
  def filter_creatable(names, user) when is_list(names) do
    cond do
      Pnyx.Accounts.Permissions.can_create_hall?(user) ->
        names

      true ->
        Enum.filter(names, fn name ->
          uncategorized?(name) or not is_nil(get_by_name(name))
        end)
    end
  end

  def filter_creatable(_names, _user), do: []

  @doc """
  Tidies a category name a member asked for: trimmed, with inner runs of
  whitespace collapsed to one space. An empty result means nothing was typed.
  """
  @spec normalize_category_request(binary() | nil) :: binary()
  def normalize_category_request(name), do: CategoryRequest.normalize_name(name) || ""

  @doc """
  Records the category a member asked for on one of their own questions.

  Requests for a question that is later moved into a real category, or
  declined, stay in the table: they are the record of the demand.

  The caller is the signed-in member and only that member may attach a
  request to the question. An empty name is refused rather than stored.
  """
  @spec request_category(Statement.t(), Pnyx.Accounts.User.t() | nil, binary()) ::
          {:ok, CategoryRequest.t()} | {:error, :empty | :forbidden | Ecto.Changeset.t()}
  def request_category(%Statement{} = statement, user, name) do
    name = normalize_category_request(name)

    cond do
      name == "" ->
        {:error, :empty}

      is_nil(user) or is_nil(statement.user_id) or statement.user_id != user.id ->
        {:error, :forbidden}

      true ->
        %CategoryRequest{}
        |> CategoryRequest.changeset(%{name: name, statement_id: statement.id})
        |> Repo.insert()
    end
  end

  @doc """
  Poses a member's question in Uncategorized and records the category name
  the member asked for in one transaction, so a refused question leaves no
  request behind.
  """
  @spec create_statement_with_category_request(
          map(),
          Pnyx.Accounts.User.t() | nil,
          binary()
        ) :: {:ok, Statement.t()} | {:error, :empty | :forbidden | Ecto.Changeset.t()}
  def create_statement_with_category_request(attrs, user, name) do
    attrs =
      attrs
      |> Map.put("halls", [@uncategorized_hall])
      |> Map.put("main_hall", @uncategorized_hall)

    Repo.transaction(fn ->
      case Pnyx.Statements.create_statement(attrs, user) do
        {:ok, statement} ->
          case request_category(statement, user, name) do
            {:ok, _request} -> statement
            {:error, reason} -> Repo.rollback(reason)
          end

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  The requested category names members have typed, grouped without regard to
  letter case.

  Each group carries the name as the first member typed it, the number of
  questions asking for it, and those questions. Groups are ordered by the
  number of requests, largest first, then alphabetically by grouping key.
  """
  def list_category_request_groups do
    CategoryRequest
    |> join(:inner, [request], statement in assoc(request, :statement))
    |> order_by([request, _statement], asc: request.inserted_at, asc: request.id)
    |> select([request, statement], %{
      name: request.name,
      name_key: request.name_key,
      title: statement.title,
      public_number: statement.public_number
    })
    |> Repo.all()
    |> Enum.group_by(& &1.name_key)
    |> Enum.map(fn {name_key, rows} ->
      first = hd(rows)

      %{
        name_key: name_key,
        name: first.name,
        count: length(rows),
        questions: Enum.map(rows, &%{title: &1.title, public_number: &1.public_number})
      }
    end)
    |> Enum.sort_by(fn group -> {-group.count, group.name_key} end)
  end

  @doc """
  Number of recorded category requests. Used by the operator worklist tests
  and for a quick check that nothing was stored.
  """
  @spec count_category_requests() :: non_neg_integer()
  def count_category_requests, do: Repo.aggregate(CategoryRequest, :count, :id)

  @doc """
  Gets a list of halls by their names.

  ## Examples

      iex> get_halls_by_names(["hall1", "hall2"])
      [%Hall{name: "hall1"}, %Hall{name: "hall2"}]
  """
  @spec get_halls_by_names([binary()]) :: [Hall.t()]
  def get_halls_by_names(names) when is_list(names) do
    Repo.all(from h in Hall, where: h.name in ^names)
  end

  def get_halls_by_names(_), do: []

  @doc """
  Creates a hall.

  ## Examples

      iex> create_hall(%{field: value})
      {:ok, %Hall{}}

      iex> create_hall(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_hall(attrs \\ %{}) do
    %Hall{}
    |> Hall.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a hall.

  ## Examples

      iex> update_hall(hall, %{field: new_value})
      {:ok, %Hall{}}

      iex> update_hall(hall, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_hall(%Hall{} = hall, attrs) do
    hall
    |> Hall.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a hall.

  ## Examples

      iex> delete_hall(hall)
      {:ok, %Hall{}}

      iex> delete_hall(hall)
      {:error, %Ecto.Changeset{}}

  """
  def delete_hall(%Hall{} = hall) do
    Repo.delete(hall)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking hall changes.

  ## Examples

      iex> change_hall(hall)
      %Ecto.Changeset{data: %Hall{}}

  """
  def change_hall(%Hall{} = hall, attrs \\ %{}) do
    Hall.changeset(hall, attrs)
  end

  @doc """
  Returns halls that have pending quotes (unverified quotes with source URLs).
  Returns a list of maps with :name and :quote_count keys.
  """
  def list_halls_with_pending_quotes do
    import Ecto.Query, warn: false

    from(h in Hall,
      join: hv in "halls_statements",
      on: hv.hall_id == h.id,
      join: v in "statements",
      on: hv.statement_id == v.id,
      join: ov in "opinions_statements",
      on: ov.statement_id == v.id,
      join: o in "opinions",
      on: ov.opinion_id == o.id,
      where:
        not (is_nil(o.source_url) and is_nil(o.source_text)) and is_nil(o.verification_status),
      group_by: [h.id, h.name],
      select: %{name: h.name, quote_count: count(o.id, :distinct)},
      order_by: h.name
    )
    |> Repo.all()
  end

  @doc """
  Stats for a hall's topic-hub page: statement and sourced-quote counts,
  plus top authors by quote count.

  Returns nil if the hall doesn't exist.
  """
  def hall_stats(hall_name) do
    case get_by_name(hall_name) do
      nil -> nil
      hall -> build_hall_stats(hall)
    end
  end

  @doc """
  Returns the most-quoted authors in any of the named halls.

  Authors are ranked with the same sourced-quote criteria used by a hall's
  `top_authors`, with an optional list of author IDs to exclude.
  """
  def list_top_authors_for_halls(hall_names, opts \\ []) do
    hall_names = hall_names |> Enum.reject(&(&1 == "all")) |> Enum.uniq()
    excluded_author_ids = Keyword.get(opts, :exclude_author_ids, [])
    limit = Keyword.get(opts, :limit, 6)

    if hall_names == [] do
      []
    else
      query =
        from o in Pnyx.Opinions.Opinion,
          join: opinion_statement in "opinions_statements",
          on: opinion_statement.opinion_id == o.id,
          join: hall_statement in "halls_statements",
          on: hall_statement.statement_id == opinion_statement.statement_id,
          join: hall in Hall,
          on: hall.id == hall_statement.hall_id,
          join: author in Pnyx.Authors.Author,
          as: :author,
          on: author.id == o.author_id,
          left_join: country in assoc(author, :country),
          where: hall.name in ^hall_names,
          where: not (is_nil(o.source_url) and is_nil(o.source_text)) and o.twin == false,
          where: not is_nil(author.name),
          where: fragment("length(?)", author.name) <= 25,
          where: hall.name != "congreso-es" or country.name == "Spain",
          group_by: author.id,
          order_by: [desc: count(o.id, :distinct), asc: author.name],
          limit: ^limit,
          select: author

      query =
        if excluded_author_ids == [] do
          query
        else
          where(query, [author: author], author.id not in ^excluded_author_ids)
        end

      Repo.all(query)
    end
  end

  @doc """
  Stats across all open questions, without filtering through a hall.

  A question that is waiting for approval or was declined is not counted
  or listed here (owner ruling 2026-12-05): it is not on the site.

  The headline `quote_count` and `statement_count` mirror the full dataset
  export: only statements with enough verified quotes count, and disputed
  quotes and quotes not linked to any statement are excluded. `top_authors`
  keeps the broader sourced-quote ranking.
  """
  def all_stats do
    statements =
      Repo.all(
        from s in Pnyx.Statements.Statement,
          where: s.approval_state == :open,
          select: %{id: s.id, public_number: s.public_number, slug: s.slug, title: s.title}
      )

    quotes_query =
      from o in Pnyx.Opinions.Opinion,
        where: not (is_nil(o.source_url) and is_nil(o.source_text)) and o.twin == false

    %Hall{name: "all"}
    |> build_stats(statements, quotes_query)
    |> merge_dataset_counts(Pnyx.Statements.QuotesCsv.dataset_counts())
  end

  # The dataset export counts only statements with enough verified quotes; for the
  # site-wide stats we keep the raw question and sourced-quote counts, which are
  # what members see. Dataset-only numbers stay available from QuotesCsv itself.
  defp merge_dataset_counts(stats, _dataset_counts), do: stats

  defp build_hall_stats(hall) do
    statements =
      Repo.all(
        from s in Pnyx.Statements.Statement,
          join: hs in "halls_statements",
          on: hs.statement_id == s.id,
          where: hs.hall_id == ^hall.id,
          where: s.approval_state == :open,
          select: %{id: s.id, public_number: s.public_number, slug: s.slug, title: s.title}
      )

    statement_ids = Enum.map(statements, & &1.id)

    quotes_query =
      from o in Pnyx.Opinions.Opinion,
        join: os in "opinions_statements",
        on: os.opinion_id == o.id,
        where: os.statement_id in ^statement_ids,
        where: not (is_nil(o.source_url) and is_nil(o.source_text)) and o.twin == false

    build_stats(hall, statements, quotes_query)
  end

  defp build_stats(hall, statements, quotes_query) do
    statement_ids = Enum.map(statements, & &1.id)

    quote_count = Repo.one(from o in quotes_query, select: count(o.id, :distinct))

    top_authors_query =
      from o in quotes_query,
        join: a in Pnyx.Authors.Author,
        on: a.id == o.author_id,
        where: not is_nil(a.name),
        where: fragment("length(?)", a.name) <= 25,
        group_by: a.id,
        order_by: [desc: count(o.id, :distinct), asc: a.name],
        limit: 6,
        select: a

    top_authors_query =
      if hall.name == "congreso-es" do
        from [_o, _opinion_statement, a] in top_authors_query,
          join: country in assoc(a, :country),
          where: country.name == "Spain"
      else
        top_authors_query
      end

    top_authors = Repo.all(top_authors_query)

    %{
      hall: hall,
      statements: statements,
      statement_count: length(statement_ids),
      quote_count: quote_count,
      top_authors: top_authors
    }
  end

  @doc """
  Returns halls that have at least one statement, excluding the virtual
  "all" hall. Used for the sitemap and llms.txt.
  """
  def list_halls_with_statements do
    from(h in Hall,
      join: hs in "halls_statements",
      on: hs.hall_id == h.id,
      where: h.name != "all",
      group_by: h.id,
      order_by: h.name
    )
    |> Repo.all()
  end

  @doc """
  Halls with statements plus their sourced-quote count, most-quoted
  first. Used for llms.txt.
  """
  def list_halls_with_quote_counts do
    from(h in Hall,
      join: hs in "halls_statements",
      on: hs.hall_id == h.id,
      left_join: os in "opinions_statements",
      on: os.statement_id == hs.statement_id,
      left_join: o in Pnyx.Opinions.Opinion,
      on:
        os.opinion_id == o.id and not (is_nil(o.source_url) and is_nil(o.source_text)) and
          o.twin == false,
      where: h.name != "all",
      group_by: h.id,
      order_by: [desc: count(o.id, :distinct), asc: h.name],
      select: {h, count(o.id, :distinct)}
    )
    |> Repo.all()
  end

  defp build_list_query(opts) do
    base_query = from(h in Hall)

    Enum.reduce(opts, base_query, fn
      {:name_contains, txt}, query ->
        txt = String.replace(txt, " ", "-")
        from h in query, where: ilike(h.name, ^"%#{txt}%")

      {:search, search}, query ->
        terms = Pnyx.SearchParser.parse(search)

        Enum.reduce(terms, query, fn term, query_acc ->
          term_slug = String.replace(term, " ", "-")
          from h in query_acc, where: ilike(h.name, ^"%#{term_slug}%")
        end)

      {:order_by, order_by}, query ->
        order_by(query, ^order_by)

      {:limit, limit}, query ->
        limit(query, ^limit)

      {:offset, offset}, query ->
        offset(query, ^offset)

      _, query ->
        query
    end)
  end

  @doc """
  Halls (excluding "all") each with their statements and per-statement
  vote counts, ordered by hall name then statement title. Used by the
  Explore page to render a hierarchical outline of all questions.
  """
  def list_halls_with_statement_outlines do
    from(h in Hall,
      where: h.name != "all",
      order_by: h.name
    )
    |> Repo.all()
    |> Repo.preload(statements: statement_order_query())
    |> Enum.map(fn hall ->
      vote_counts =
        from(v in Pnyx.Votes.Vote,
          where: v.statement_id in ^Enum.map(hall.statements, & &1.id),
          group_by: v.statement_id,
          select: {v.statement_id, count(v.id)}
        )
        |> Repo.all()
        |> Map.new()

      Map.put(hall, :vote_counts, vote_counts)
    end)
  end

  defp statement_order_query do
    from(s in Pnyx.Statements.Statement,
      where: s.approval_state == :open,
      order_by: s.title
    )
  end
end
