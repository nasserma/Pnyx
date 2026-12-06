defmodule PnyxWeb.WelcomeLive.Index do
  use PnyxWeb, :live_view

  alias Pnyx.Accounts.User
  alias PnyxWeb.ReturnTo

  @impl true
  def mount(_params, session, socket) do
    socket = assign_current_user(socket, session["user_token"])

    case socket.assigns.current_user do
      %User{} = current_user ->
        changeset = User.welcome_changeset(current_user, %{})

        if connected?(socket) do
        end

        {:ok, assign_form(socket, changeset)}

      _ ->
        {:ok,
         socket
         |> put_flash(:error, "Please sign in to continue.")
         |> redirect(to: ~p"/log_in")}
    end
  end

  @impl true
  def handle_params(params, _url, socket) do
    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :index, %{"return_to" => return_to}) do
    socket
    |> assign(:page_title, "Welcome")
    |> assign(:statement, nil)
    |> assign(:return_to, ReturnTo.sanitize(return_to))
  end

  defp apply_action(socket, :index, _params) do
    socket
    |> assign(:page_title, "Welcome")
    |> assign(:statement, nil)
    |> assign(:return_to, nil)
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    assign(socket, :form, to_form(changeset))
  end

  @impl true
  def handle_event("save", _params, socket) do
    {:noreply, redirect(socket, to: socket.assigns[:return_to] || ~p"/")}
  end

  @impl true
end
