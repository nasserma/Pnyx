defmodule PnyxWeb.AdminLive.Uncategorized do
  @moduledoc """
  Admin worklist for questions whose main hall is `uncategorized`.

  `uncategorized` is a review queue, not a topic: a questioner picks it when
  no configured category fits, and an administrator either moves the
  question into a real hall or escalates it for confidentiality triage.
  The queue itself is the demand signal for a new category — if several
  questions cluster on a theme no hall covers, that cluster is the evidence
  for adding one.

  Admin-only: the route runs through `:require_admin_user`, and
  `UserAuth.required_live_access/1` pins the live view to `:admin` so a
  connected socket cannot outlive the role.
  """

  use PnyxWeb, :live_view

  alias Pnyx.Halls
  alias Pnyx.HallsStatements
  alias Pnyx.Tools.StringUtils

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Uncategorized Questions")
     |> assign(:halls, Halls.list_halls(order_by: [asc: :name]))
     |> assign(:recategorizing_id, nil)}
  end

  @impl true
  def handle_params(_params, _url, socket) do
    {:noreply, load_uncategorized(socket)}
  end

  @impl true
  def handle_event("pick-hall", %{"id" => id}, socket) do
    {:noreply,
     assign(socket,
       recategorizing_id: String.to_integer(id),
       selected_hall: nil
     )}
  end

  def handle_event("cancel-recategorize", _params, socket) do
    {:noreply, assign(socket, recategorizing_id: nil, selected_hall: nil)}
  end

  def handle_event("recategorize", %{"statement_id" => id, "hall" => hall}, socket)
      when is_binary(hall) and hall != "" do
    statement_id = String.to_integer(id)

    # The move goes through the context function, the same rule the
    # question page control uses: the operator is the actor, the
    # destination must be an existing hall, and the queue itself is
    # never a destination.
    case HallsStatements.change_main_hall(socket.assigns.current_user, statement_id, hall) do
      {:ok, _statement} ->
        {:noreply,
         socket
         |> assign(:recategorizing_id, nil)
         |> assign(:selected_hall, nil)
         |> put_flash(:info, "Question moved to #{String.replace(hall, "-", " ")}.")
         |> load_uncategorized()}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only an operator may move a question.")}

      {:error, _uncategorized_or_unknown} ->
        {:noreply, put_flash(socket, :error, "Pick a hall to move the question into.")}
    end
  end

  def handle_event("recategorize", _params, socket) do
    {:noreply, put_flash(socket, :error, "Pick a hall to move the question into.")}
  end

  defp load_uncategorized(socket) do
    hall = Halls.uncategorized_hall()

    assign(socket,
      uncategorized_hall: hall,
      statements: HallsStatements.list_statements_by_main_hall(hall),
      count: HallsStatements.count_statements_by_main_hall(hall),
      category_request_groups: Halls.list_category_request_groups()
    )
  end

  # Category options an admin can move a question into: every hall except
  # the queue itself.
  defp destination_halls(halls, uncategorized_hall) do
    Enum.reject(halls, &(&1.name == uncategorized_hall))
  end

  defp statement_hall_names(%{halls: halls}) when is_list(halls) do
    Enum.map(halls, & &1.name) |> Enum.sort()
  end

  defp statement_hall_names(_statement), do: []

  # Anchor for one requested-category line. The grouping key may hold spaces
  # or characters an id cannot; only the anchor is tidied, the name shown is
  # the one the member typed.
  defp requested_category_id(name_key) do
    "requested-category-" <> String.replace(name_key, ~r/[^a-zA-Z0-9]+/u, "-")
  end
end
