defmodule PnyxWeb.AdminLive.Questions do
  @moduledoc """
  Operator worklist for questions held by the similarity check (owner
  ruling 2026-12-05).

  Lists every question waiting for approval with its text, who posed it and
  when, and the closest earlier questions the comparison found when the
  page was shown, with their scores and links.

  Two actions: approve opens the question and starts its voting period now,
  for the period the member chose (the two-week minimum applies); decline
  marks it not approved, and its author may change the text and submit it
  again. Both are enforced in `Pnyx.Statements` with the acting user, which
  refuses a caller who is not an operator; the handler repeats the check
  for defense in depth, and the route runs through `:require_admin_user`.
  """

  use PnyxWeb, :live_view

  alias Pnyx.Accounts
  alias Pnyx.Statements

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Question Approvals")
     |> load_questions()}
  end

  @impl true
  def handle_event("approve", %{"id" => id}, socket) do
    if Accounts.admin?(socket.assigns.current_user) do
      decide(socket, id, :approve)
    else
      {:noreply, put_flash(socket, :error, "Operator account required.")}
    end
  end

  def handle_event("decline", %{"id" => id}, socket) do
    if Accounts.admin?(socket.assigns.current_user) do
      decide(socket, id, :decline)
    else
      {:noreply, put_flash(socket, :error, "Operator account required.")}
    end
  end

  defp decide(socket, id, action) do
    with {statement_id, ""} <- Integer.parse(to_string(id)),
         %{} = statement <- Statements.get_statement(statement_id) do
      apply_decision(socket, statement, action)
    else
      _ -> {:noreply, put_flash(socket, :error, "Question not found.")}
    end
  end

  defp apply_decision(socket, statement, :approve) do
    case Statements.approve_statement(socket.assigns.current_user, statement) do
      {:ok, _approved} ->
        {:noreply,
         socket
         |> put_flash(:info, "Approved. The question is open for voting.")
         |> load_questions()}

      {:error, reason} ->
        {:noreply, refuse(socket, reason)}
    end
  end

  defp apply_decision(socket, statement, :decline) do
    case Statements.decline_statement(socket.assigns.current_user, statement) do
      {:ok, _declined} ->
        {:noreply,
         socket
         |> put_flash(:info, "Declined. The author can change the text and submit it again.")
         |> load_questions()}

      {:error, reason} ->
        {:noreply, refuse(socket, reason)}
    end
  end

  defp refuse(socket, :not_waiting) do
    socket
    |> put_flash(:error, "That question is no longer waiting for approval.")
    |> load_questions()
  end

  defp refuse(socket, _reason) do
    socket
    |> put_flash(:error, "Operator account required.")
    |> load_questions()
  end

  defp load_questions(socket) do
    waiting =
      Statements.list_statements_waiting_for_approval()
      |> Enum.map(fn statement ->
        %{
          statement: statement,
          similar: Statements.find_similar_statements(statement.title, except_id: statement.id)
        }
      end)

    assign(socket, waiting: waiting, count: length(waiting))
  end

  @doc false
  def poser(%{user: %{email: email}}) when is_binary(email) and email != "", do: email

  def poser(%{user: %{author: %{name: name}}}) when is_binary(name) and name != "", do: name

  def poser(_statement), do: "a member"

  @doc false
  def asked_on(%{inserted_at: %NaiveDateTime{} = at}),
    do: Calendar.strftime(at, "%d %B %Y")

  def asked_on(_statement), do: "an unknown date"
end
