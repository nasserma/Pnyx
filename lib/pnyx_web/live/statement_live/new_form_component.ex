defmodule PnyxWeb.StatementLive.NewFormComponent do
  use PnyxWeb, :live_component

  alias Pnyx.Halls
  alias Pnyx.Statements
  alias Pnyx.Statements.Statement
  alias PnyxWeb.StatementLive.HallsInputComponent

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-2xl mx-auto bg-white rounded-xl shadow-sm border border-gray-100 p-6 transition-all hover:shadow-md">
      <.form
        for={@form}
        id="statement-form"
        phx-target={@myself}
        phx-change="validate"
        phx-submit="save"
        class="space-y-6"
      >
        <div>
          <h2 class="text-lg font-semibold text-gray-900 mb-2">
            What question should the group decide?
          </h2>
          <p class="text-sm mb-4">
            <span>
              You'll be able to add your own <strong>position</strong>, with an optional link to supporting material.
            </span>
          </p>
          <div class="relative">
            <.input
              field={@form[:title]}
              type="text"
              maxlength="150"
              placeholder="E.g. Should the organization adopt a four-day work week?"
              class="w-full px-4 py-3 rounded-lg border border-gray-300 focus:ring-2 focus:ring-indigo-500 focus:border-indigo-500 transition-colors"
            />
          </div>

          <.live_component
            module={HallsInputComponent}
            id="halls-input"
            form={@form}
            current_user={@current_user}
            category_request?={true}
            request_error={@request_error}
          />

          <div class="mt-4">
            <label for="voting-period-weeks" class="block text-sm font-medium text-gray-700">
              Voting period
            </label>
            <p class="text-xs text-gray-500 mb-1">
              Voting and positions stay open for at least two weeks. Pick a
              longer period if members need more time.
            </p>
            <select
              id="voting-period-weeks"
              name="statement[voting_period_weeks]"
              class="mt-1 block w-full rounded-md border-0 py-1.5 text-gray-900 shadow-sm ring-1 ring-inset ring-gray-300 focus:ring-2 focus:ring-inset focus:ring-indigo-600 sm:text-sm sm:leading-6"
            >
              <%= for weeks <- @voting_period_choices do %>
                <option value={weeks} selected={weeks_chosen?(@form, weeks)}>
                  {voting_period_label(weeks)}
                </option>
              <% end %>
            </select>
          </div>

          <div class="mt-6 flex flex-col sm:flex-row sm:items-center gap-3">
            <button
              type="submit"
              phx-disable-with="Publishing..."
              class="inline-flex items-center justify-center w-full sm:w-auto px-6 py-3 rounded-lg bg-indigo-600 text-white font-medium shadow-sm hover:bg-indigo-500 focus:outline-none focus:ring-2 focus:ring-offset-2 focus:ring-indigo-600 transition-colors duration-200"
            >
              Publish question
            </button>
            <.link
              :if={@cancel_link?}
              href="#"
              phx-click="toggle-new-poll"
              class="text-sm text-gray-500 hover:text-gray-700"
            >
              Cancel
            </.link>
          </div>
        </div>
      </.form>
    </div>
    """
  end

  @impl true
  def update(%{statement: statement} = assigns, socket) do
    changeset = Statements.change_statement(statement)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:voting_period_choices, Statements.voting_period_choices())
     |> assign(:request_error, nil)
     |> assign_form(changeset)
     |> assign(statement: statement)}
  end

  # The period choice (owner ruling 2026-12-05): whole weeks from a fixed
  # list, two weeks being the minimum; no free text. The chosen value is
  # carried by the form params so it survives a refused submit.
  defp weeks_chosen?(form, weeks) do
    case Phoenix.HTML.Form.input_value(form, :voting_period_weeks) do
      nil -> weeks == Statement.minimum_voting_period_days() |> div(7)
      "" -> weeks == Statement.minimum_voting_period_days() |> div(7)
      value -> to_string(value) == to_string(weeks)
    end
  end

  defp voting_period_label(2), do: "2 weeks (minimum)"
  defp voting_period_label(weeks), do: "#{weeks} weeks"

  @impl true
  def handle_event("validate", %{"statement" => statement_params}, socket) do
    changeset =
      socket.assigns.statement
      |> Statements.change_statement(statement_params)
      |> Map.put(:action, :validate)

    socket =
      socket
      |> assign_form(changeset)

    {:noreply, socket}
  end

  # One submit path: the member's own wording and the category picked in
  # the halls input go straight in. Only the fields the form owns are
  # passed on: the author comes from the signed-in user, never from the
  # params, and the halls go through the same member filtering as a
  # directly posted form.
  #
  # The Request button submits the same form with `intent` set to `request`:
  # the question is posed in Uncategorized and the category name the member
  # typed is recorded for the operators. A request cannot be attached to
  # anyone else's question because the question is created here, for the
  # signed-in member, in the same transaction as the request.
  def handle_event("save", %{"statement" => statement_params}, socket) do
    case statement_params["intent"] do
      "request" -> save_with_category_request(socket, statement_params)
      _other -> save_question(socket, statement_params)
    end
  end

  defp save_question(socket, statement_params) do
    %{assigns: %{current_user: current_user}} = socket

    case Statements.create_statement(question_attrs(statement_params, current_user), current_user) do
      {:ok, statement} ->
        notify_parent({:put_flash, :info, created_flash(statement)})

        {:noreply, redirect(socket, to: ~p"/question/#{statement.public_number}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        changeset = Map.put(changeset, :action, :validate)
        {:noreply, assign_form(socket, changeset)}
    end
  end

  defp save_with_category_request(socket, statement_params) do
    %{assigns: %{current_user: current_user}} = socket
    requested = Halls.normalize_category_request(statement_params["requested_category"])

    if requested == "" do
      {:noreply,
       assign(socket,
         request_error: "Enter the name of the category you would like to request."
       )}
    else
      case Halls.create_statement_with_category_request(
             question_attrs(statement_params, current_user),
             current_user,
             requested
           ) do
        {:ok, statement} ->
          {:noreply,
           socket
           |> put_flash(:info, "Your requested category has been passed to the operators.")
           |> redirect(to: ~p"/question/#{statement.public_number}")}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, assign_form(socket, Map.put(changeset, :action, :validate))}

        {:error, _reason} ->
          {:noreply,
           assign(socket,
             request_error: "The request could not be recorded. Try again."
           )}
      end
    end
  end

  defp question_attrs(statement_params, current_user) do
    user_id =
      case current_user do
        nil -> nil
        _ -> current_user.id
      end

    %{
      "title" => statement_params["title"],
      "halls" => statement_params["halls"] || [],
      "main_hall" => statement_params["main_hall"],
      "voting_period_weeks" => statement_params["voting_period_weeks"],
      "user_id" => user_id
    }
  end

  # A question that closely resembles an earlier one waits for an
  # operator's approval instead of opening; the question page names the
  # earlier question it was compared with.
  defp created_flash(statement) do
    if Statement.waiting_for_approval?(statement) do
      "This question is waiting for operator approval. A similar question already exists."
    else
      "Question created successfully"
    end
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    assign(socket, :form, to_form(changeset))
  end

  defp notify_parent(msg), do: send(self(), {__MODULE__, msg})
end
