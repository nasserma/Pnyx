defmodule PnyxWeb.StatementLive.FormComponent do
  use PnyxWeb, :live_component

  alias Pnyx.Statements
  alias Pnyx.Repo
  alias PnyxWeb.StatementLive.HallsInputComponent

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <.header>
        {@title}
      </.header>

      <.simple_form
        for={@form}
        id="statement-form"
        phx-target={@myself}
        phx-change="validate"
        phx-submit="save"
      >
        <.input field={@form[:title]} type="text" label="Title" />
        <.input
          field={@form[:url]}
          type="url"
          label="URL (optional)"
          placeholder="https://example.com/"
        />
        <.live_component
          module={HallsInputComponent}
          id="halls-input"
          form={@form}
          current_user={@current_user}
        />
        <:actions>
          <.button phx-disable-with="Saving...">Save question</.button>

          <.link
            :if={!@edit_locked}
            phx-click="delete"
            phx-target={@myself}
            data-confirm="Are you sure? This will permanently delete all votes and positions."
          >
            Delete
          </.link>
        </:actions>
      </.simple_form>
    </div>
    """
  end

  @impl true
  def update(%{statement: statement} = assigns, socket) do
    statement = Repo.preload(statement, [:halls, :halls_statements])
    changeset = Statements.change_statement(statement)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(current_user: assigns[:current_user] || socket.assigns[:current_user])
     # Participation locks the delete as well as the text: the form offers no
     # Delete control once anyone has voted or added a position, and the
     # context refuses the event if one is forged.
     |> assign(:edit_locked, Map.get(assigns, :edit_locked) || Statements.participation?(statement))
     |> assign_form(changeset)
     |> assign(statement: statement)}
  end

  @impl true
  def handle_event("validate", %{"statement" => statement_params}, socket) do
    changeset =
      socket.assigns.statement
      |> Statements.change_statement(statement_params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"statement" => statement_params}, socket) do
    save_statement(socket, socket.assigns.action, statement_params)
  end

  def handle_event("delete", _, socket) do
    case Statements.delete_statement(socket.assigns.statement, current_user(socket)) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Question deleted successfully")
         |> redirect(to: ~p"/explore")}

      {:error, :forbidden} ->
        {:noreply,
         socket
         |> put_flash(:error, "Only the question's author can delete it.")
         |> redirect(to: ~p"/question/#{socket.assigns.statement.public_number}")}

      {:error, :not_open} ->
        {:noreply, put_flash(socket, :error, "This question is not open for voting.")}

      {:error, :voting_closed} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Voting and positions have ended. This question can no longer be deleted."
         )}

      {:error, :question_locked} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "This question can no longer be deleted because votes or positions exist."
         )}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  defp save_statement(socket, :edit, statement_params) do
    case Statements.update_statement(
           socket.assigns.statement,
           statement_params,
           current_user(socket)
         ) do
      {:ok, statement} ->
        notify_parent({:saved, statement})

        {:noreply,
         socket
         |> put_flash(:info, saved_flash(statement, "Question updated successfully"))
         |> push_patch(to: ~p"/question/#{statement.public_number}")}

      {:error, :forbidden} ->
        {:noreply,
         socket
         |> put_flash(:error, "Only the question's author can edit it.")
         |> push_patch(to: ~p"/question/#{socket.assigns.statement.public_number}")}

      {:error, :not_open} ->
        {:noreply, put_flash(socket, :error, "This question is not open for voting.")}

      {:error, :voting_closed} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Voting and positions have ended. This question can no longer be edited."
         )}

      {:error, :question_locked} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "This question's text can no longer be changed because votes or positions exist."
         )}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  # The author always comes from the signed-in member, and the end time from
  # the period rule; the form passes only the fields it owns, so a crafted
  # parameter for either is ignored.
  defp save_statement(socket, :new, statement_params) do
    attrs = new_statement_attrs(statement_params, current_user(socket))

    case Statements.create_statement(attrs, current_user(socket)) do
      {:ok, statement} ->
        notify_parent({:saved, statement})

        {:noreply,
         socket
         |> put_flash(:info, saved_flash(statement, "Question created successfully"))
         |> redirect(to: ~p"/question/#{statement.public_number}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  defp new_statement_attrs(params, user) do
    %{
      "title" => params["title"],
      "url" => params["url"],
      "halls" => params["halls"] || [],
      "main_hall" => params["main_hall"],
      "voting_period_weeks" => params["voting_period_weeks"],
      "user_id" => user && user.id
    }
  end

  defp saved_flash(statement, default) do
    if statement.approval_state == :waiting,
      do: "This question is waiting for operator approval. A similar question already exists.",
      else: default
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    assign(socket, :form, to_form(changeset))
  end

  defp notify_parent(msg), do: send(self(), {__MODULE__, msg})

  defp current_user(socket), do: socket.assigns[:current_user]
end
