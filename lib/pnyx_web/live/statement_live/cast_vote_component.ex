defmodule PnyxWeb.StatementLive.CastVoteComponent do
  use PnyxWeb, :live_component

  require Logger

  alias Pnyx.Votes
  alias Pnyx.Statements.Statement
  alias Pnyx.Votes.VoteFrequencies
  alias PnyxWeb.StatementLive.CastVoteComponent
  alias PnyxWeb.StatementLive.ResultsComponent
  alias PnyxWeb.StatementLive.Index.OpinateComponent
  alias PnyxWeb.Components.LoginButtons
  @impl true
  def render(assigns) do
    if Statement.voting_closed?(assigns[:statement]) do
      closed_view(assigns)
    else
      open_view(assigns)
    end
  end

  defp open_view(assigns) do
    if Pnyx.Accounts.admin?(assigns[:current_user]) do
      operator_view(assigns)
    else
      member_view(assigns)
    end
  end

  # Voting period (owner ruling 2026-12-05): once the period of the
  # question has ended the vote controls are replaced by this line. The
  # context refuses a vote after the end time regardless of what is
  # rendered, and the "vote" event handler refuses too.
  def closed_view(assigns) do
    ~H"""
    <div class="md:ml-0 text-sm text-gray-500" data-testid="voting-closed-note">
      {PnyxWeb.VotingPeriod.line(@statement)}
    </div>
    """
  end

  # Operator (role redesign C3/C1, 2026-10-04): no vote controls at all —
  # the operator configures the instance and does not participate. Server
  # events stay guarded by can_edit_vote? own-vote-only; this hides the
  # affordance too, so the operator's screen reflects their non-role.
  def operator_view(assigns) do
    ~H"""
    <div class="md:ml-0 text-sm text-gray-500" data-testid="operator-no-vote-ui">
      <span title="Operator accounts do not participate">
        Operator account: voting is disabled.
      </span>
    </div>
    """
  end

  def member_view(assigns) do
    ~H"""
    <div class="md:ml-0">
      <div class="flex space-x-2">
        <CastVoteComponent.button
          answer={:for}
          statement={@statement}
          user_vote_answer={if @current_user_vote, do: @current_user_vote.answer}
          myself={@myself}
          button_id_prefix={@id}
        />
        <CastVoteComponent.button
          answer={:abstain}
          statement={@statement}
          user_vote_answer={if @current_user_vote, do: @current_user_vote.answer}
          myself={@myself}
          button_id_prefix={@id}
        />
        <CastVoteComponent.button
          answer={:against}
          statement={@statement}
          user_vote_answer={if @current_user_vote, do: @current_user_vote.answer}
          myself={@myself}
          button_id_prefix={@id}
        />

        <.clear_vote_button
          current_user_vote={@current_user_vote}
          myself={@myself}
          class="pt-3 pl-1 hidden md:block text-xs"
        />
      </div>
      <.clear_vote_button
        current_user_vote={@current_user_vote}
        myself={@myself}
        class="text-xs md:hidden"
      />
      <%= if @display_results do %>
        <ResultsComponent.horizontal_bar
          id={"#{@id}-results"}
          statement_id={@statement.id}
          total_votes={@total_votes}
          vote_frequencies={@vote_frequencies}
          weighted_vote_frequencies={@weighted_vote_frequencies}
          headcount={@headcount}
          registered_members={@registered_members}
          country_vote_frequencies={@country_vote_frequencies}
          show_country_results={@show_country_results}
          country_results_filters={@country_results_filters}
          country_results_target={@myself}
        />

        <div :if={@page == :statements_index && @current_user} class="pt-4">
          <.live_component
            module={OpinateComponent}
            id={@id}
            statement={@statement}
            opinion={@current_user_opinion}
            vote={@current_user_vote}
            current_user={@current_user}
          />
        </div>

        <LoginButtons.render :if={!@current_user} class="pt-4" />
      <% end %>
    </div>
    """
  end

  @impl true
  def update(assigns, socket) do
    # Track if user voted in this session (set by handle_event)
    voted_this_session = socket.assigns[:voted_this_session] || false

    # Preserve the component's internal vote state if user voted this session
    current_vote_internal = socket.assigns[:current_user_vote]

    socket =
      socket
      |> assign(assigns)
      |> assign_country_result_defaults()

    # Preserve the voted_this_session flag and internal vote state
    socket =
      if voted_this_session do
        socket
        |> assign(:voted_this_session, true)
        |> assign(:current_user_vote, current_vote_internal)
      else
        socket
      end

    # Show results if user voted in this session or the caller asks for them.
    if voted_this_session || socket.assigns.display_results do
      {:ok, maybe_assign_results_variables(socket)}
    else
      {:ok, socket}
    end
  end

  attr :answer, :atom, required: true
  attr :statement, :map, required: true
  attr :user_vote_answer, :atom
  attr :myself, :string, required: true

  attr :button_id_prefix, :string, required: true

  def button(assigns) do
    ~H"""
    <div>
      <button
        id={"#{@button_id_prefix}-vote-#{@answer}"}
        phx-click="vote"
        phx-value-response={@answer}
        phx-target={@myself}
        class={[
          "inline-flex h-10 items-center justify-center gap-2 rounded-lg px-4 text-sm font-medium transition-colors",
          if(@user_vote_answer == @answer,
            do:
              "bg-#{ResultsComponent.response_color(@answer)}-700 text-white hover:bg-#{ResultsComponent.response_color(@answer)}-800",
            else: "bg-white text-gray-900 ring-1 ring-inset ring-gray-300 hover:bg-gray-50"
          ),
          @user_vote_answer && @user_vote_answer != @answer && "opacity-40"
        ]}
      >
        <span>
          {if @user_vote_answer == @answer, do: "✓ ", else: ""}{String.capitalize(to_string(@answer))}
        </span>
      </button>
    </div>
    """
  end

  attr :current_user_vote, :any, required: true
  attr :myself, :any, required: true
  attr :class, :string, default: ""

  def clear_vote_button(assigns) do
    ~H"""
    <div :if={@current_user_vote && @current_user_vote.answer} class={@class}>
      <%= if @current_user_vote.direct do %>
        <button
          phx-click="delete-direct-vote"
          phx-target={@myself}
          class="text-sm"
        >
          Clear
        </button>
      <% else %>
        via delegates
      <% end %>
    </div>
    """
  end

  @impl true
  def handle_event("vote", %{"response" => response}, %{assigns: %{current_user: nil}} = socket) do
    %{assigns: %{statement: statement}} = socket

    send(
      self(),
      {:require_auth_to_vote,
       %{
         statement_id: statement.id,
         statement_title: statement.title,
         answer: response
       }}
    )

    {:noreply, socket}
  end

  def handle_event("vote", params, socket) do
    if Statement.voting_closed?(socket.assigns.statement) do
      {:noreply, put_flash(socket, :error, "Voting and positions have ended on this question.")}
    else
      %{
        assigns: %{
          current_user: current_user,
          statement: statement
        }
      } = socket

      case Votes.create_or_update(%{
             statement_id: statement.id,
             answer: params["response"],
             author_id: current_user.author_id,
             user_id: current_user.id,
             direct: true
           }) do
        {:ok, vote} ->
          vote = Votes.get_vote(vote.id, preload: [:opinion])
          send(self(), {:voted, vote})

          socket =
            socket
            |> assign(:current_user_vote, vote)
            |> assign(:voted_this_session, true)
            |> maybe_assign_results_variables()

          {:noreply, socket}

        {:error, :voting_closed} ->
          {:noreply,
           put_flash(socket, :error, "Voting and positions have ended on this question.")}

        {:error, error} ->
          Logger.error("Error creating vote: #{inspect(error)}")
          {:noreply, put_flash(socket, :error, "Error creating vote.")}
      end
    end
  end

  # Voting period (owner ruling 2026-12-05): after the end time an existing
  # vote may not be removed, so the control is refused here as well as at
  # the context. The page also stops rendering it (the cast control is
  # hidden when the period has ended).
  def handle_event("delete-direct-vote", params, socket) do
    if Statement.voting_closed?(socket.assigns.statement) do
      {:noreply, put_flash(socket, :error, "Voting and positions have ended on this question.")}
    else
      do_delete_direct_vote(params, socket)
    end
  end

  def handle_event("toggle-country-results", _params, socket) do
    %{assigns: %{statement: statement}} = socket

    socket =
      if socket.assigns.show_country_results do
        assign(socket, :show_country_results, false)
      else
        socket
        |> assign(:show_country_results, true)
        |> assign(
          :country_vote_frequencies,
          VoteFrequencies.get_by_country(statement.id, socket.assigns.country_results_filters)
        )
      end

    {:noreply, socket}
  end

  def handle_event("toggle-country-results-filter", %{"filter" => filter}, socket) do
    %{assigns: %{statement: statement}} = socket

    filters =
      VoteFrequencies.toggle_country_filter(socket.assigns.country_results_filters, filter)

    socket =
      socket
      |> assign(:show_country_results, true)
      |> assign(:country_results_filters, filters)
      |> assign(:country_vote_frequencies, VoteFrequencies.get_by_country(statement.id, filters))

    {:noreply, socket}
  end

  defp maybe_assign_results_variables(%{assigns: %{page: page}} = socket)
       when page in [:statements_index, :author_show, :home_index] do
    assign_results_variables(socket)
  end

  defp maybe_assign_results_variables(socket), do: socket

  defp assign_country_result_defaults(socket) do
    socket
    |> assign_new(:show_country_results, fn -> false end)
    |> assign_new(:country_vote_frequencies, fn -> nil end)
    |> assign_new(:country_results_filters, fn -> VoteFrequencies.default_country_filters() end)
  end

  defp assign_results_variables(socket) do
    %{assigns: %{statement: statement}} = socket

    socket
    |> assign(:display_results, true)
    |> assign(:vote_frequencies, VoteFrequencies.get(statement.id))
    |> assign(:weighted_vote_frequencies, VoteFrequencies.get_weighted(statement.id))
    |> assign(:headcount, Votes.count_by(statement_id: statement.id, direct: true))
    |> assign(:registered_members, Pnyx.Accounts.count())
    |> assign(:total_votes, Votes.count_by_statement(statement.id))
    |> maybe_reload_country_vote_frequencies()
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

  defp do_delete_direct_vote(_, %{assigns: %{current_user: nil}} = socket) do
    socket =
      socket
      |> assign(:display_results, false)
      |> assign(:current_user_vote, nil)

    {:noreply, assign(socket, current_user_vote: nil)}
  end

  defp do_delete_direct_vote(
         _,
         %{assigns: %{current_user_vote: %{opinion_id: nil}}} = socket
       ) do
    %{
      assigns: %{
        current_user_vote: current_user_vote,
        current_user: current_user,
        statement: statement
      }
    } = socket

    result = Votes.delete_vote(current_user_vote)

    case result do
      {:ok, _} ->
        # Load it in case she's delegating now
        vote =
          Votes.get_by(
            [author_id: current_user.author_id, statement_id: statement.id],
            preload: [:opinion]
          )

        send(self(), {:voted, vote})

        socket =
          socket
          |> assign(:current_user_vote, vote)
          |> maybe_assign_results_variables()

        {:noreply, socket}

      {:error, :voting_closed} ->
        {:noreply, put_flash(socket, :error, "Voting and positions have ended on this question.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Error deleting vote.")}
    end
  end

  defp do_delete_direct_vote(_, socket) do
    extra =
      if socket.assigns.current_user_vote.answer == :abstain do
        ""
      else
        " Or just vote Abstain and keep the position."
      end

    send(
      self(),
      {:put_flash, :error,
       "To delete your direct vote, you must first delete your position.#{extra}"}
    )

    {:noreply, socket}
  end
end
