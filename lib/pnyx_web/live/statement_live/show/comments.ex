defmodule PnyxWeb.StatementLive.Show.Comments do
  @moduledoc """
  Handle post events to create, update and delete a comment
  """

  import Phoenix.LiveView, only: [put_flash: 3]
  import Phoenix.Component, only: [assign: 2]
  import PnyxWeb.StatementLive.Show.VotesLoader, only: [load_statement_and_votes: 2]

  alias Pnyx.Accounts
  alias Pnyx.Votes
  alias Pnyx.Opinions
  alias Pnyx.Statements.Statement

  # Vote-first gate (Stage 1 comment policy): a member may comment on a question
  # only after voting on it. Enforced here at the handler, never by hiding the
  # composer. With no vote row the event is refused and nothing is written; the
  # former auto-abstain vote that used to make a comment self-contained is gone.
  # The one-comment precheck runs FIRST, so a member who already holds their one
  # comment (e.g. a legacy comment from before the direct-vote gate) is told so
  # instead of being sent to vote.
  def post_event(_opinion, %{assigns: %{current_user_vote: nil}} = socket) do
    %{assigns: %{current_user: current_user, statement: statement}} = socket

    socket =
      cond do
        current_user && Accounts.admin?(current_user) ->
          put_flash(socket, :error, "Operator account: participation is disabled.")

        current_user && Opinions.comment_exists?(current_user.id, statement.id) ->
          put_flash(socket, :error, "You already have a position on this question.")

        true ->
          put_flash(socket, :error, "Vote first, then take a position on this question.")
      end

    {:noreply, socket}
  end

  def post_event(opinion, socket) do
    # Voting period (owner ruling 2026-12-05): once the period has ended
    # the position is refused here, before any write, in the same shape as
    # the context refusal.
    if Statement.voting_closed?(socket.assigns.statement) do
      {:noreply, put_flash(socket, :error, "Voting and positions have ended on this question.")}
    else
      do_post_event(opinion, socket)
    end
  end

  defp do_post_event(opinion, socket) do
    # current_user_vote is not nil
    %{assigns: %{current_user_vote: current_user_vote, statement: statement}} = socket

    opinion = clean_opinion(opinion)
    no_answer = :abstain

    cond do
      is_nil(opinion) && is_nil(current_user_vote.opinion) ->
        {:noreply, put_flash(socket, :error, "Position can't be blank.")}

      opinion || current_user_vote.answer != no_answer ->
        update_comment(statement, current_user_vote, opinion, socket)

      true ->
        delete_comment(statement, current_user_vote, socket)
    end
  end

  defp update_comment(statement, current_user_vote, nil, socket) do
    case Opinions.delete_opinion(current_user_vote.opinion) do
      {:ok, _} ->
        current_user_vote =
          Votes.get_current_user_vote(statement.id, socket.assigns.current_user.author_id)

        socket =
          socket
          |> load_statement_and_votes(statement.id)
          |> assign(current_user_vote: current_user_vote, editing: false)
          |> put_flash(:info, "Your position has been deleted.")

        {:noreply, socket}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Error. Please try again.")}
    end
  end

  defp update_comment(statement, %{opinion_id: nil} = current_user_vote, opinion_content, socket) do
    args = %{
      content: opinion_content,
      author_id: current_user_vote.author_id,
      user_id: socket.assigns.current_user.id,
      verification_status: :endorsed,
      twin: false,
      statement_id: statement.id
    }

    with {:ok, %{opinion: opinion}} <- Opinions.create_comment(args),
         {:ok, _} <-
           Votes.update_vote(current_user_vote, %{
             opinion_id: opinion.id,
             user_id: socket.assigns.current_user.id,
             twin: false
           }) do
      current_user_vote =
        Votes.get_current_user_vote(statement.id, socket.assigns.current_user.author_id)

      socket =
        socket
        |> load_statement_and_votes(statement.id)
        |> assign(current_user_vote: current_user_vote, editing: false)
        |> put_flash(:info, "Position created successfully.")

      {:noreply, socket}
    else
      {:error, :rate_limited} ->
        {:noreply,
         put_flash(socket, :error, "Too many submissions. Please wait before trying again.")}

      # Stage 1 position policy refusals, enforced at the context.
      {:error, :voting_closed} ->
        {:noreply, put_flash(socket, :error, "Voting and positions have ended on this question.")}

      {:error, :vote_required} ->
        {:noreply, put_flash(socket, :error, "Vote first, then take a position on this question.")}

      {:error, :comment_exists} ->
        {:noreply, put_flash(socket, :error, "You already have a position on this question.")}

      {:error, :replies_disabled} ->
        {:noreply,
         put_flash(socket, :error, "Replies are disabled. Post a new position instead.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Error. Please try again.")}
    end
  end

  defp update_comment(statement, current_user_vote, opinion, socket) do
    update_twin = !!current_user_vote.twin

    case Opinions.update_opinion(current_user_vote.opinion, %{content: opinion, twin: false},
           actor_user: socket.assigns.current_user
         ) do
      {:ok, opinion} ->
        if update_twin,
          do:
            Votes.update_vote(current_user_vote, %{
              twin: false,
              user_id: socket.assigns.current_user.id
            })

        current_user_vote =
          Votes.get_current_user_vote(statement.id, socket.assigns.current_user.author_id)

        socket =
          socket
          |> load_statement_and_votes(statement.id)
          |> assign(current_user_vote: current_user_vote, editing: !opinion)

        {:noreply, socket}

      {:error, :voting_closed} ->
        {:noreply, put_flash(socket, :error, "Voting and positions have ended on this question.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Error. Please try again.")}
    end
  end

  defp delete_comment(statement, current_user_vote, socket) do
    case Votes.delete_vote(current_user_vote) do
      {:ok, _} ->
        socket =
          socket
          |> load_statement_and_votes(statement.id)
          |> assign(editing: true)
          |> put_flash(:info, "Your position has been deleted.")

        {:noreply, socket}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Error. Please try again.")}
    end
  end

  def delete_event(socket) do
    %{assigns: %{current_user_vote: current_user_vote, statement: statement}} = socket

    # Voting period (owner ruling 2026-12-05): deleting a position removes
    # the question's row, so it is refused once the period has ended — the
    # same refusal the context applies.
    if Statement.voting_closed?(statement) do
      {:noreply, put_flash(socket, :error, "Voting and positions have ended on this question.")}
    else
      do_delete_event(current_user_vote, statement, socket)
    end
  end

  defp do_delete_event(current_user_vote, statement, socket) do
    if current_user_vote.opinion do
      {_count, nil} =
        Opinions.delete_opinion_and_descendants(current_user_vote.opinion)
    end

    current_user_vote =
      Votes.get_current_user_vote(statement.id, socket.assigns.current_user.author_id)

    socket =
      socket
      |> load_statement_and_votes(statement.id)
      |> assign(current_user_vote: current_user_vote, editing: true)
      |> put_flash(:info, "Your position has been cleared.")

    {:noreply, socket}
  end

  defp clean_opinion(opinion) do
    opinion
    |> String.trim()
    |> case do
      "" -> nil
      opinion -> opinion
    end
  end
end
