defmodule PnyxWeb.StatementLive.HallsInputComponent do
  use PnyxWeb, :live_component
  import Phoenix.Component
  import PnyxWeb.CoreComponents

  alias Pnyx.Accounts.Permissions
  alias Pnyx.Halls
  alias Pnyx.Tools.StringUtils

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-4">
      <label class="block text-sm font-medium text-gray-700">
        Halls
      </label>
      <p class="text-xs text-gray-500 mb-2">
        Pick a category for this question, or use Uncategorized if nothing fits.
        Click a selected hall to set it as the main tag.
      </p>

      <div class="flex flex-wrap items-center gap-2 mb-2">
        <button
          type="button"
          id="uncategorized-chip"
          phx-click="pick_uncategorized"
          phx-target={@myself}
          class={[
            "inline-flex items-center gap-1 rounded-md px-2 py-1 text-xs font-medium cursor-pointer ring-1 ring-inset",
            if(@uncategorized_selected?,
              do: "bg-gray-200 text-gray-800 ring-gray-500/30",
              else: "bg-gray-50 text-gray-500 ring-gray-500/10 hover:bg-gray-100"
            )
          ]}
        >
          <.icon :if={@uncategorized_main?} name="hero-star-solid" class="h-3 w-3 text-gray-500" />
          Uncategorized
        </button>

        <%= for hall_name <- @selected_halls do %>
          <span
            id={"hall-chip-#{hall_name}"}
            phx-click="set_main_hall"
            phx-value-hall={hall_name}
            phx-target={@myself}
            class={"inline-flex items-center gap-1 rounded-md px-2 py-1 text-xs font-medium cursor-pointer ring-1 ring-inset #{if hall_name == @main_hall, do: "bg-indigo-100 text-indigo-700 ring-indigo-500/20", else: "bg-gray-50 text-gray-600 ring-gray-500/10 hover:bg-gray-100"}"}
          >
            <%= if hall_name == @main_hall do %>
              <.icon name="hero-star-solid" class="h-3 w-3 text-indigo-500" />
            <% end %>
            {StringUtils.category_label(hall_name)}
            <button
              type="button"
              phx-click="remove_hall"
              phx-value-hall={hall_name}
              phx-target={@myself}
              class="text-gray-400 hover:text-gray-600"
            >
              <.icon name="hero-x-mark" class="h-3 w-3" />
            </button>
          </span>
        <% end %>
      </div>

      <div
        :if={@hall_choices != []}
        id="hall-choices"
        role="group"
        aria-label="Categories"
        class="flex flex-wrap gap-2"
      >
        <button
          :for={hall <- @hall_choices}
          type="button"
          id={"hall-choice-#{hall.name}"}
          phx-click="toggle_hall"
          phx-value-hall={hall.name}
          phx-target={@myself}
          aria-pressed={to_string(hall.name in @selected_halls)}
          class={[
            "rounded-md px-2 py-1 text-xs font-medium ring-1 ring-inset cursor-pointer",
            if(hall.name in @selected_halls,
              do: "bg-indigo-50 text-indigo-700 ring-indigo-500/20",
              else: "bg-white text-gray-600 ring-gray-300 hover:bg-gray-50"
            )
          ]}
        >
          {StringUtils.category_label(hall.name)}
        </button>
      </div>

      <%!-- Creating a category is the operator's work: the name typed here is
      attached to the question and becomes a hall when the operator saves it. --%>
      <div :if={@can_create_hall?} class="flex gap-2">
        <div class="relative flex-grow">
          <div class="flex gap-2">
            <div class="relative flex-grow">
              <label for="hall-search-input" class="sr-only">New category name</label>
              <input
                type="text"
                id="hall-search-input"
                value={@typed_value}
                name="value"
                placeholder="New category name..."
                autocomplete="off"
                phx-change="suggest"
                phx-keydown="handle_key"
                phx-target={@myself}
                phx-debounce="200"
                onkeydown="if(event.key === 'Enter') { event.preventDefault(); return false; }"
                class="block w-full rounded-md border-0 py-1.5 text-gray-900 shadow-sm ring-1 ring-inset ring-gray-300 placeholder:text-gray-400 focus:ring-2 focus:ring-inset focus:ring-indigo-600 sm:text-sm sm:leading-6"
              />

              <%= if @matches != [] do %>
                <div class="absolute z-50 w-full mt-1 bg-white rounded-md shadow-lg border border-gray-200">
                  <ul class="py-1" id="halls-list" role="listbox">
                    <%= for {{name, display_name}, index} <- Enum.with_index(@matches) do %>
                      <li>
                        <button
                          type="button"
                          phx-click="select_match"
                          phx-value-match={name}
                          phx-target={@myself}
                          class={"w-full px-4 py-2 text-sm text-left text-gray-700 hover:bg-gray-100 #{if index == @selected_index, do: "bg-gray-100", else: ""}"}
                          role="option"
                          aria-selected={index == @selected_index}
                        >
                          {display_name}
                        </button>
                      </li>
                    <% end %>
                  </ul>
                </div>
              <% end %>
            </div>

            <button
              type="button"
              id="add-hall-button"
              phx-click="add_typed_hall"
              phx-target={@myself}
              class="rounded-md bg-indigo-600 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-indigo-500 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:ring-indigo-600"
            >
              Add
            </button>
          </div>
        </div>
      </div>

      <p :if={@can_create_hall? and @no_match?} id="no-matching-category-hint" class="text-xs text-amber-700">
        No matching category — pick Uncategorized.
      </p>

      <div
        :if={@category_request?}
        id="category-request-block"
        class="border-t border-gray-100 pt-3"
      >
        <label
          for="requested-category-input"
          class="block text-sm font-medium text-gray-700"
        >
          Requested category
        </label>
        <p class="text-xs text-gray-500 mb-1">
          If no category fits, type the name you would want and press Request.
          The question is posed in Uncategorized and the name is passed to the
          operators.
        </p>
        <div class="flex gap-2">
          <input
            type="text"
            id="requested-category-input"
            name="statement[requested_category]"
            autocomplete="off"
            maxlength="80"
            aria-describedby="requested-category-hint"
            class="block w-full rounded-md border-0 py-1.5 text-gray-900 shadow-sm ring-1 ring-inset ring-gray-300 placeholder:text-gray-400 focus:ring-2 focus:ring-inset focus:ring-indigo-600 sm:text-sm sm:leading-6"
          />
          <button
            type="submit"
            id="request-category-button"
            name="statement[intent]"
            value="request"
            class="rounded-md bg-white px-3 py-2 text-sm font-semibold text-gray-900 shadow-sm ring-1 ring-inset ring-gray-300 hover:bg-gray-50 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:ring-indigo-600 whitespace-nowrap"
          >
            Request
          </button>
        </div>
        <p id="requested-category-hint" class="sr-only">
          The question is posed in Uncategorized when you press Request.
        </p>
        <p :if={@request_error} id="requested-category-error" class="text-xs text-red-600 mt-1">
          {@request_error}
        </p>
      </div>

      <%= for {field, _} <- @form.errors do %>
        <div class="text-sm text-red-600">
          <.error>{Phoenix.Naming.humanize(field)} {elem(@form.errors[field], 0)}</.error>
        </div>
      <% end %>

      <%= for hall_name <- @selected_halls do %>
        <input type="hidden" name={@form[:halls].name <> "[]"} value={hall_name} />
      <% end %>
      <input type="hidden" name="statement[main_hall]" value={@main_hall || ""} />
    </div>
    """
  end

  @impl true
  def update(%{form: form} = assigns, socket) do
    selected_halls = get_selected_halls(form)
    main_hall = get_main_hall(form, selected_halls)
    current_user = assigns[:current_user] || socket.assigns[:current_user]

    socket =
      socket
      |> assign(assigns)
      |> assign(
        current_user: current_user,
        can_create_hall?: Permissions.can_create_hall?(current_user),
        category_request?: Map.get(assigns, :category_request?, false),
        request_error: Map.get(assigns, :request_error),
        uncategorized_hall: Halls.uncategorized_hall(),
        hall_choices: hall_choices(),
        selected_halls: selected_halls,
        main_hall: main_hall,
        uncategorized_selected?: Halls.uncategorized_hall() in selected_halls,
        uncategorized_main?: main_hall == Halls.uncategorized_hall(),
        no_match?: false,
        typed_value: "",
        matches: [],
        selected_index: 0
      )

    {:ok, socket}
  end

  # Every configured category is offered as a choice: the instance carries
  # few enough of them to fit on the screen, so there is nothing to search.
  # `uncategorized` is the escape hatch and has its own chip; `all` is the
  # virtual whole-site feed, not a category.
  defp hall_choices do
    Halls.list_halls(order_by: [asc: :name])
    |> Enum.reject(fn hall -> hall.name in ["all", Halls.uncategorized_hall()] end)
  end

  @impl true
  def handle_event("suggest", %{"value" => prefix}, socket) do
    matches =
      if prefix != "" do
        Halls.list_halls(name_contains: prefix)
        |> Enum.map(fn hall -> {hall.name, StringUtils.category_label(hall.name)} end)
      else
        []
      end

    {:noreply,
     assign(socket, matches: matches, typed_value: prefix, selected_index: 0, no_match?: false)}
  end

  def handle_event("handle_key", %{"key" => "ArrowDown"}, socket) do
    new_index = min(socket.assigns.selected_index + 1, length(socket.assigns.matches) - 1)
    {:noreply, assign(socket, :selected_index, new_index)}
  end

  def handle_event("handle_key", %{"key" => "ArrowUp"}, socket) do
    new_index = max(socket.assigns.selected_index - 1, 0)
    {:noreply, assign(socket, :selected_index, new_index)}
  end

  def handle_event(
        "handle_key",
        %{"key" => "Enter"},
        %{assigns: %{matches: [], typed_value: typed_value}} = socket
      ) do
    {:noreply, submit_typed_value(socket, typed_value)}
  end

  def handle_event(
        "handle_key",
        %{"key" => "Enter"},
        %{assigns: %{matches: matches, selected_index: index}} = socket
      ) do
    if index >= 0 and index < length(matches) do
      {name, _} = Enum.at(matches, index)

      socket =
        socket
        |> add_hall(name)
        |> assign(:typed_value, "")
        |> assign(:selected_index, 0)

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  def handle_event("handle_key", _key, socket), do: {:noreply, socket}

  def handle_event("select_match", %{"match" => match}, socket) do
    {:noreply, add_hall(socket, match)}
  end

  def handle_event("toggle_hall", %{"hall" => hall}, socket) do
    if hall in socket.assigns.selected_halls do
      {:noreply, remove_hall(socket, hall)}
    else
      {:noreply, add_hall(socket, hall)}
    end
  end

  def handle_event("add_typed_hall", _params, %{assigns: %{typed_value: ""}} = socket) do
    {:noreply, socket}
  end

  def handle_event("add_typed_hall", _params, %{assigns: %{typed_value: hall}} = socket) do
    {:noreply, submit_typed_value(socket, hall)}
  end

  def handle_event("pick_uncategorized", _params, socket) do
    {:noreply, add_hall(socket, socket.assigns.uncategorized_hall)}
  end

  def handle_event("remove_hall", %{"hall" => hall}, socket) do
    {:noreply, remove_hall(socket, hall)}
  end

  def handle_event("set_main_hall", %{"hall" => hall}, socket) do
    {:noreply,
     assign(socket,
       main_hall: hall,
       uncategorized_main?: hall == socket.assigns.uncategorized_hall
     )}
  end

  defp remove_hall(socket, hall) do
    selected_halls = List.delete(socket.assigns.selected_halls, hall)

    # If we removed the main hall, set the first remaining hall as main
    main_hall =
      if socket.assigns.main_hall == hall do
        List.first(selected_halls)
      else
        socket.assigns.main_hall
      end

    assign(socket,
      selected_halls: selected_halls,
      main_hall: main_hall,
      matches: [],
      uncategorized_selected?: socket.assigns.uncategorized_hall in selected_halls,
      uncategorized_main?: main_hall == socket.assigns.uncategorized_hall
    )
  end

  # Admins keep free-text hall creation: they curate the instance taxonomy.
  defp submit_typed_value(%{assigns: %{can_create_hall?: true}} = socket, value) do
    add_hall(socket, normalize_typed_hall(value))
  end

  # Members choose from the configured categories and the uncategorized
  # escape hatch. Anything else is not minted: the requested-category field
  # records the name they would want, so the operator review of that demand
  # signal is the way a new category comes about.
  defp submit_typed_value(socket, value) do
    hall = normalize_typed_hall(value)

    cond do
      hall == "" ->
        socket

      Halls.uncategorized?(hall) ->
        add_hall(socket, hall)

      Halls.get_by_name(hall) ->
        add_hall(socket, hall)

      true ->
        assign(socket, no_match?: true)
    end
  end

  defp normalize_typed_hall(value) do
    value
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
  end

  defp get_selected_halls(form) do
    values = Phoenix.HTML.Form.input_value(form, :halls)

    case values do
      halls when is_list(halls) ->
        Enum.map(halls, fn
          %{name: name} -> name
          name when is_binary(name) -> name
        end)

      %Ecto.Association.NotLoaded{} ->
        []

      nil ->
        []
    end
  end

  defp get_main_hall(form, selected_halls) do
    # Try to get main_hall from form data (if user already set it)
    main_hall = Phoenix.HTML.Form.input_value(form, :main_hall)

    if is_binary(main_hall) and main_hall != "" do
      main_hall
    else
      main_hall_from_associations(form.data, selected_halls)
    end
  end

  defp main_hall_from_associations(
         %{halls_statements: halls_statements} = statement,
         selected_halls
       )
       when is_list(halls_statements) do
    case Enum.find(halls_statements, & &1.is_main) do
      nil -> List.first(selected_halls)
      main_hs -> main_hall_name(statement, main_hs, selected_halls)
    end
  end

  defp main_hall_from_associations(_statement, selected_halls), do: List.first(selected_halls)

  defp main_hall_name(statement, main_hs, selected_halls) do
    case Enum.find(statement.halls || [], &(&1.id == main_hs.hall_id)) do
      nil -> List.first(selected_halls)
      hall -> hall.name
    end
  end

  defp add_hall(socket, hall) do
    if hall in socket.assigns.selected_halls do
      assign(socket, typed_value: "", matches: [], selected_index: 0, no_match?: false)
    else
      # If this is the first hall, set it as main
      main_hall =
        if socket.assigns.selected_halls == [] do
          hall
        else
          socket.assigns.main_hall
        end

      selected_halls = [hall | socket.assigns.selected_halls]

      assign(socket,
        selected_halls: selected_halls,
        main_hall: main_hall,
        typed_value: "",
        matches: [],
        selected_index: 0,
        no_match?: false,
        uncategorized_selected?: socket.assigns.uncategorized_hall in selected_halls,
        uncategorized_main?: main_hall == socket.assigns.uncategorized_hall
      )
    end
  end
end
