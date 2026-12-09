defmodule PnyxWeb.StatementLive.Show do
  alias Phoenix.LiveView.Socket
  use PnyxWeb, :live_view

  alias Pnyx.Likes
  alias Pnyx.Statements
  alias Pnyx.Statements.Statement
  alias PnyxWeb.VotingPeriod
  alias PnyxWeb.StatementLive.Show.VotesLoader
  alias PnyxWeb.StatementLive.Show.CurrentUserVoteComponent
  alias PnyxWeb.StatementLive.VoteComponent
  alias PnyxWeb.StatementLive.Show.Comments
  alias Pnyx.Accounts.Permissions
  alias PnyxWeb.StatementLive.CastVoteComponent
  alias PnyxWeb.StatementLive.ResultsComponent
  alias Pnyx.HallsStatements
  alias Pnyx.Halls
  alias PnyxWeb.StatementLive.Show.Params
  alias Pnyx.Votes.VoteFrequencies
  alias PnyxWeb.ReturnTo
  alias PnyxWeb.SEO
  alias Pnyx.Tools.StringUtils

  @impl true
  def mount(_, session, socket) do
    socket = assign_current_user(socket, session["user_token"])

    {:ok,
     socket
     |> assign(:random_statements_from_main_hall, [])
     |> assign(:pending_guest_votes, %{})
     |> assign(:pending_vote_prompt, nil)
     |> assign(:vote_auth_return_to, nil)
     |> assign(:show_vote_auth_modal, false)
     |> assign(:show_country_results, false)
     |> assign(:country_vote_frequencies, nil)
     |> assign(:selected_country, nil)
     |> assign(:selected_country_name, nil)
     |> assign(:country_results_filters, VoteFrequencies.default_country_filters())
     |> assign(:show_year_results, false)
     |> assign(:year_vote_frequencies, nil)
     |> assign(:year_results_filters, VoteFrequencies.default_year_filters())
     |> assign(:delegation_picker_open, false)
     |> assign(:delegate_search, nil)
     |> assign(:delegate_results, [])
     |> assign(:standing_delegates, [])
     |> assign(:incoming_count, 0)
     |> assign(:approval_state, :open)
     |> assign(:similar_questions, [])
     |> assign(:resubmit_form, nil)}
  end

  @impl true
  @spec handle_params(map, binary, Socket.t()) :: {:noreply, Socket.t()}
  def handle_params(%{"id" => id} = params, url, socket) do
    statement = Statements.get_by_identifier!(id)

    # Edit authorization (role redesign C1, 2026-10-04) and the voting period
    # (owner ruling 2026-12-05): the author owns the question, and a closed
    # question's edit page is not opened at all. This generic clause serves
    # both actions, so both refusals live here; the previous "edit"-keyed
    # clause below was shadowed by this one and is gone.
    cond do
      socket.assigns.live_action == :edit and not Statement.open?(statement) ->
        {:noreply,
         socket
         |> put_flash(:error, "This question is not open for editing.")
         |> redirect(to: ~p"/question/#{statement.public_number}")}

      socket.assigns.live_action == :edit and Statement.voting_closed?(statement) ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Voting and positions have ended. This question can no longer be edited."
         )
         |> redirect(to: ~p"/question/#{statement.public_number}")}

      socket.assigns.live_action == :edit and Statements.participation?(statement) ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "This question's text can no longer be changed because votes or positions exist."
         )
         |> redirect(to: ~p"/question/#{statement.public_number}")}

      socket.assigns.live_action == :edit and
          not Permissions.can_edit_statement?(statement, socket.assigns.current_user) ->
        {:noreply,
         socket
         |> put_flash(:error, "Only the question's author can edit it.")
         |> redirect(to: ~p"/question/#{statement.public_number}")}

      true ->
        do_handle_params(statement, params, url, socket)
    end
  end

  defp do_handle_params(statement, params, url, socket) do
    statement_page_params = Params.from_params(params)

    socket =
      socket
      |> assign_statement_page_params(statement_page_params)
      |> assign(:return_to, ReturnTo.from_url(url))
      |> assign(:page_title, page_title(socket.assigns.live_action, statement.title))
      |> assign(:canonical_url, url(~p"/question/#{statement.public_number}"))
      |> assign(:og_type, "article")
      |> assign(:page_image, url(~p"/images/social-statement.png"))
      |> assign(
        :page_image_alt,
        "Sourced positions for and against: #{SEO.truncate(statement.title, 140)}"
      )
      |> assign(:page_image_width, 1731)
      |> assign(:page_image_height, 909)
      |> assign(:statement, statement)
      |> assign(reload: false)
      |> assign(full_width: true)
      |> assign(:regenerating_opinion_id, nil)
      |> load_statement_and_likes(statement)
      |> assign(:voting_closed, participation_closed?(statement))
      |> assign(:edit_locked, Statements.participation?(statement))
      |> assign_approval_state(statement)
      |> maybe_reload_country_vote_frequencies()
      |> assign_selected_country_name()
      |> maybe_reload_year_vote_frequencies()
      |> assign_page_description()
      |> load_random_statements(statement.id)
      |> load_delegation_state()
      |> assign_category_control()

    # Comment gate (2026-11-08 review fix): the composer/editor condition keys
    # on a DIRECT vote. A member holding only a synthesized delegated mirror
    # vote (direct: false) has not voted on the question: the composer stays
    # open and the handler refuses their comment until they vote directly.
    current_user = socket.assigns.current_user

    direct_vote =
      if current_user,
        do: Pnyx.Votes.get_current_user_direct_vote(statement.id, current_user.author_id),
        else: nil

    socket = assign(socket, editing: !direct_vote || !direct_vote.opinion_id)

    {:noreply, socket}
  end

  @impl true
  @spec handle_event(binary, map, Socket.t()) :: {:noreply, Socket.t()}

  def handle_event("load-more-opinions", _, socket) do
    {:noreply, VotesLoader.load_more_votes(socket)}
  end

  # Stage 1 comment sorts: newest (default) / most upvoted.
  @impl true
  def handle_event("set-comments-sort", %{"sort" => sort}, socket) do
    sort = if sort in ["newest", "top"], do: String.to_existing_atom(sort), else: :newest

    {:noreply,
     socket
     |> assign(:comments_sort, sort)
     |> assign(:opinions_page, 1)
     |> VotesLoader.load_statement_and_votes(socket.assigns.statement.id)}
  end

  def handle_event("post", %{"comment" => opinion}, socket) do
    Comments.post_event(opinion, socket)
  end

  def handle_event("cancel-edit", _, socket) do
    socket =
      socket
      |> assign(editing: false)
      |> clear_flash()

    {:noreply, socket}
  end

  def handle_event("delete-comment", _, socket) do
    Comments.delete_event(socket)
  end

  def handle_event("reload", _, socket) do
    statement = socket.assigns.statement

    socket =
      socket
      |> load_statement_and_likes(statement)
      |> assign(reload: false)
      |> clear_flash()

    {:noreply, socket}
  end

  def handle_event("edit", _, socket) do
    # Voting period (owner ruling 2026-12-05): a closed question's position
    # may not be edited; the composer is also not rendered.
    if Statement.voting_closed?(socket.assigns.statement) do
      {:noreply, put_flash(socket, :error, "Voting and positions have ended on this question.")}
    else
      {:noreply, assign(socket, editing: true)}
    end
  end

  # Voting period (owner ruling 2026-12-05): once a question is posed only
  # an admin may move its end date. The context refuses any other actor and
  # any end below the floor; this handler passes the acting user through
  # and surfaces the refusal, so a forged event from a member changes
  # nothing.
  def handle_event("change-voting-period", %{"voting_closes_on" => closes_on}, socket) do
    socket = clear_flash(socket)
    current_user = socket.assigns.current_user
    statement = socket.assigns.statement

    with {:ok, %Date{} = date} <- parse_end_date(closes_on) do
      case Statements.change_voting_period(current_user, statement, VotingPeriod.end_of_day(date)) do
        {:ok, statement} ->
          {:noreply,
           socket
           |> assign(:statement, statement)
           |> assign(:voting_closed, Statement.voting_closed?(statement))
           |> put_flash(:info, "Voting period updated. #{VotingPeriod.line(statement)}")}

        {:error, :forbidden} ->
          {:noreply, put_flash(socket, :error, "Only an operator may change the voting period.")}

        {:error, :voting_period_too_short} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "The voting period must run at least two weeks after the question was posed."
           )}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "Error. Please try again.")}
      end
    else
      {:error, :invalid_date} -> {:noreply, put_flash(socket, :error, "Pick a valid end date.")}
    end
  end

  # Category (owner ruling 2026-12-05): a category is instance
  # configuration, so only an operator moves a question into another
  # existing one. The context refuses any other actor, the uncategorized
  # queue as a destination and an unknown name; this handler passes the
  # acting user through and surfaces the refusal, so a forged event from
  # a member changes nothing.
  def handle_event("change-category", %{"category" => category}, socket) do
    socket = clear_flash(socket)
    current_user = socket.assigns.current_user
    statement = socket.assigns.statement

    case HallsStatements.change_main_hall(current_user, statement.id, category) do
      {:ok, statement} ->
        {:noreply,
         socket
         |> assign(:statement, statement)
         |> assign(:current_category, category)
         |> put_flash(:info, "Category set to #{String.replace(category, "-", " ")}.")}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only an operator may change the category.")}

      {:error, _uncategorized_or_unknown} ->
        {:noreply,
         put_flash(socket, :error, "Pick an existing category to move the question into.")}
    end
  end

  def handle_event("change-category", _params, socket) do
    {:noreply, put_flash(socket, :error, "Pick an existing category to move the question into.")}
  end

  # A declined question's author may change its text and submit it again
  # (owner ruling 2026-12-05). The context re-runs the similarity check and
  # decides the new state; this handler surfaces the outcome.
  def handle_event("resubmit", %{"statement" => params}, socket) do
    statement = socket.assigns.statement
    attrs = %{"title" => params["title"]}

    case Statements.resubmit_statement(socket.assigns.current_user, statement, attrs) do
      {:ok, statement} ->
        {:noreply,
         socket
         |> assign(:statement, statement)
         |> assign(:voting_closed, participation_closed?(statement))
         |> assign_approval_state(statement)
         |> put_flash(:info, resubmit_flash(statement))}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only the question's author can change it.")}

      {:error, :not_declined} ->
        {:noreply, put_flash(socket, :error, "This question is not waiting for a new text.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :resubmit_form, to_form(%{changeset | action: :validate}))}
    end
  end

  # --- Lane D D3: question-scoped delegation handlers ---
  # Every write clause gates on the flag FIRST (the same posture as the
  # existing delegation handlers in VoteComponent/OpinionComponent/
  # AuthorLive.Show), and a nil user is refused without a write. Read/open
  # clauses are likewise flag- and nil-safe.

  def handle_event("filter-quotes", _, socket) do
    params = Params.toggle_source(socket.assigns.statement_page_params, :quotes)
    {:noreply, patch_statement_page_params(socket, params)}
  end

  def handle_event("filter-users", _, socket) do
    params = Params.toggle_source(socket.assigns.statement_page_params, :users)
    {:noreply, patch_statement_page_params(socket, params)}
  end

  def handle_event("filter-answer", %{"answer" => answer}, socket) do
    params = Params.toggle_answer(socket.assigns.statement_page_params, answer)
    {:noreply, patch_statement_page_params(socket, params)}
  end

  def handle_event("close-vote-auth-modal", _, socket) do
    socket =
      socket
      |> assign(:show_vote_auth_modal, false)
      |> assign(:pending_vote_prompt, nil)

    {:noreply, socket}
  end

  def handle_event("toggle-country-results", %{"statement_id" => _statement_id}, socket) do
    params =
      Params.put(socket.assigns.statement_page_params, %{
        results: if(socket.assigns.show_country_results, do: nil, else: :country),
        selected_country: nil
      })

    {:noreply, patch_statement_page_params(socket, params)}
  end

  def handle_event("select-country", %{"country" => country}, socket) do
    selected = parse_selected_country(country)

    new_selected =
      if socket.assigns.selected_country == selected, do: nil, else: selected

    params =
      Params.put(socket.assigns.statement_page_params, %{
        results: :country,
        selected_country: new_selected
      })

    {:noreply, patch_statement_page_params(socket, params)}
  end

  def handle_event(
        "toggle-country-results-filter",
        %{"filter" => filter, "statement_id" => _statement_id},
        socket
      ) do
    filters =
      VoteFrequencies.toggle_country_filter(socket.assigns.country_results_filters, filter)

    params =
      Params.put(socket.assigns.statement_page_params, %{
        results: :country,
        country_results_filters: filters
      })

    {:noreply, patch_statement_page_params(socket, params)}
  end

  def handle_event("toggle-year-results", %{"statement_id" => _statement_id}, socket) do
    params =
      Params.put(socket.assigns.statement_page_params, %{
        results: if(socket.assigns.show_year_results, do: nil, else: :year),
        selected_country: nil
      })

    {:noreply, patch_statement_page_params(socket, params)}
  end

  def handle_event(
        "toggle-year-results-filter",
        %{"filter" => filter, "statement_id" => _statement_id},
        socket
      ) do
    filters =
      VoteFrequencies.toggle_year_filter(socket.assigns.year_results_filters, filter)

    params =
      Params.put(socket.assigns.statement_page_params, %{
        results: :year,
        year_results_filters: filters
      })

    {:noreply, patch_statement_page_params(socket, params)}
  end

  @impl true

  def handle_info(:reload, socket) do
    socket = load_statement_and_likes(socket, socket.assigns.statement)

    {:noreply, socket}
  end

  def handle_info({:put_flash, kind, msg}, socket) do
    socket =
      socket
      |> clear_flash()
      |> put_flash(kind, msg)

    {:noreply, socket}
  end

  def handle_info({:require_auth_to_vote, payload}, socket) do
    {:noreply, record_guest_vote(socket, payload)}
  end

  def handle_info({:opinion_like_changed, opinion_id, liked}, socket) do
    liked_opinion_ids =
      if liked do
        Enum.uniq([opinion_id | socket.assigns.liked_opinion_ids])
      else
        Enum.reject(socket.assigns.liked_opinion_ids, &(&1 == opinion_id))
      end

    {:noreply, assign(socket, :liked_opinion_ids, liked_opinion_ids)}
  end

  def handle_info({:voted, _vote}, socket) do
    statement = socket.assigns.statement

    socket =
      socket
      |> load_statement_and_likes(statement)
      |> maybe_reload_country_vote_frequencies()
      |> assign_selected_country_name()
      |> maybe_reload_year_vote_frequencies()

    vote = socket.assigns.current_user_vote
    socket = assign(socket, editing: !vote || !vote.opinion_id)

    {:noreply, socket}
  end

  def handle_info({PnyxWeb.StatementLive.FormComponent, {:saved, statement}}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, "Question updated successfully")
     |> push_patch(to: ~p"/question/#{statement.public_number}")}
  end

  def handle_info(_, socket), do: {:noreply, socket}

  defp parse_end_date(closes_on) when is_binary(closes_on) do
    case Date.from_iso8601(closes_on) do
      {:ok, date} -> {:ok, date}
      {:error, _} -> {:error, :invalid_date}
    end
  end

  defp parse_end_date(_), do: {:error, :invalid_date}

  # Participation (owner ruling 2026-12-05): a question that is waiting for
  # approval or declined takes no member writes, the same as one whose
  # voting period has ended.
  defp participation_closed?(statement) do
    not Statement.open?(statement) or Statement.voting_closed?(statement)
  end

  # The state banner and, while waiting, the closest earlier questions the
  # comparison found. The data layer refuses member writes either way.
  defp assign_approval_state(socket, statement) do
    if Statement.open?(statement) do
      assign(socket, approval_state: :open, similar_questions: [], resubmit_form: nil)
    else
      similar = Statements.find_similar_statements(statement.title, except_id: statement.id)

      assign(socket,
        approval_state: statement.approval_state,
        similar_questions: similar,
        resubmit_form: to_form(Statements.change_statement(statement))
      )
    end
  end

  defp resubmit_flash(statement) do
    if Statement.waiting_for_approval?(statement) do
      "The text is still similar to an earlier question, so it waits for operator approval."
    else
      "Your question is open for voting."
    end
  end

  @spec page_title(atom, binary) :: binary()
  defp page_title(:show, statement_title), do: statement_title
  defp page_title(:edit, _), do: "Edit question"

  # Depends on vote_frequencies, quotes_votes_count and seo_quote_authors, so it must run
  # after VotesLoader has populated the assigns.
  defp assign_page_description(socket) do
    %{
      statement: statement,
      vote_frequencies: vote_frequencies,
      quotes_votes_count: quotes_count,
      seo_quote_authors: seo_quote_authors
    } =
      socket.assigns

    assign(
      socket,
      :page_description,
      SEO.statement_description(
        statement.title,
        vote_frequencies,
        quotes_count,
        seo_quote_authors
      )
    )
  end

  defp load_random_statements(socket, statement_id) do
    random_statements_from_main_hall =
      case HallsStatements.get_main_hall(statement_id) do
        nil ->
          []

        main_hall ->
          statements =
            HallsStatements.get_random_statements_from_hall(main_hall.name, 5, [statement_id])

          if Enum.empty?(statements), do: [], else: [{main_hall, statements}]
      end

    assign(socket, :random_statements_from_main_hall, random_statements_from_main_hall)
  end

  defp assign_statement_page_params(socket, params) do
    socket
    |> assign(:statement_page_params, params)
    # Any filter change restarts the opinion list from the top.
    |> assign(:opinions_page, 1)
    |> assign(:show_country_results, params.results == :country)
    |> assign(:country_vote_frequencies, nil)
    |> assign(:selected_country, params.selected_country)
    |> assign(:country_results_filters, params.country_results_filters)
    |> assign(:show_year_results, params.results == :year)
    |> assign(:year_vote_frequencies, nil)
    |> assign(:year_results_filters, params.year_results_filters)
    |> assign(:source_filter, params.source_filter)
    |> assign(:answer_filter, params.answer_filter)
  end

  defp patch_statement_page_params(socket, params) do
    push_patch(socket,
      to: ~p"/question/#{socket.assigns.statement.public_number}?#{Params.to_query(params)}"
    )
  end

  defp maybe_reload_country_vote_frequencies(%{assigns: %{show_country_results: true}} = socket) do
    assign(
      socket,
      :country_vote_frequencies,
      VoteFrequencies.get_by_country(
        socket.assigns.statement.id,
        socket.assigns.country_results_filters
      )
    )
  end

  defp maybe_reload_country_vote_frequencies(socket), do: socket

  defp parse_selected_country("unknown"), do: :unknown
  defp parse_selected_country("eu"), do: :eu

  defp parse_selected_country(country) when is_binary(country) do
    case Integer.parse(country) do
      {id, ""} -> id
      _ -> nil
    end
  end

  # Resolves the display name of the selected country from the already-loaded
  # per-country frequencies so we can label the active filter.
  defp assign_selected_country_name(%{assigns: %{selected_country: nil}} = socket) do
    assign(socket, :selected_country_name, nil)
  end

  defp assign_selected_country_name(%{assigns: %{country_vote_frequencies: frequencies}} = socket)
       when is_list(frequencies) do
    selected = socket.assigns.selected_country

    name =
      Enum.find_value(frequencies, fn country ->
        if country_matches?(country, selected), do: country.country_name
      end)

    assign(socket, :selected_country_name, name)
  end

  defp assign_selected_country_name(socket), do: assign(socket, :selected_country_name, nil)

  defp country_matches?(%{country_id: nil}, :unknown), do: true
  defp country_matches?(%{country_id: country_id}, selected), do: country_id == selected

  defp maybe_reload_year_vote_frequencies(%{assigns: %{show_year_results: true}} = socket) do
    assign(
      socket,
      :year_vote_frequencies,
      VoteFrequencies.get_by_year(
        socket.assigns.statement.id,
        socket.assigns.year_results_filters
      )
    )
  end

  defp maybe_reload_year_vote_frequencies(socket), do: socket

  defp load_statement_and_likes(socket, statement) do
    socket
    |> VotesLoader.load_statement_and_votes(statement.id)
    |> assign(
      :liked_opinion_ids,
      Likes.get_liked_opinion_ids(socket.assigns.current_user, statement)
    )
  end

  # Per-question delegation assignment was REMOVED by owner ruling
  # (2026-10-13): delegation is standing-only; the question-by-question
  # override is the member's own direct vote. The statement page carries no
  # delegation control and no scoped state; the standing badge on vote cards
  # is computed by the votes loader.
  defp load_delegation_state(socket), do: socket

  # Category control (owner ruling 2026-12-05): the choices and the
  # current category load for an operator only, so members and
  # signed-out visitors carry neither. Hiding the control is not the
  # rule: the handler and `HallsStatements.change_main_hall/3` refuse
  # anyone who is not an operator.
  defp assign_category_control(socket) do
    current_user = socket.assigns.current_user
    statement = socket.assigns.statement

    if Pnyx.Accounts.admin?(current_user) do
      current = HallsStatements.get_main_hall(statement.id)

      choices =
        Halls.list_halls(order_by: [asc: :name])
        |> Enum.reject(&Halls.uncategorized?(&1.name))

      assign(socket, category_choices: choices, current_category: current && current.name)
    else
      assign(socket, category_choices: [], current_category: nil)
    end
  end
end
