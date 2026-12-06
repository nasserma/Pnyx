defmodule PnyxWeb.SettingsLive do
  use PnyxWeb, :live_view

  alias Pnyx.{Authors, Countries}

  @impl true
  def mount(_params, session, socket) do
    socket =
      socket
      |> assign_current_user(session["user_token"])
      |> assign_profile_author()
      |> assign_country_options()

    changeset =
      Authors.change_profile_author(
        socket.assigns.profile_author,
        profile_allowed_fields(socket.assigns.current_user)
      )

    {:ok, assign_form(socket, changeset)}
  end

  @impl true
  def handle_event("validate", %{"author" => author_params}, socket) do
    author_params = profile_author_params(author_params, socket)

    changeset =
      author(socket)
      |> Authors.change_profile_author(
        author_params,
        profile_allowed_fields(socket.assigns.current_user)
      )
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"author" => author_params}, socket) do
    author_params = profile_author_params(author_params, socket)

    case Authors.update_profile_author(
           author(socket),
           author_params,
           profile_allowed_fields(socket.assigns.current_user)
         ) do
      {:ok, author} ->
        author = Authors.preload(author, [:country])

        {:noreply,
         socket
         |> assign_profile_author(author)
         |> assign(:current_user, %{socket.assigns.current_user | author: author})
         |> assign_form(
           Authors.change_profile_author(
             author,
             profile_allowed_fields(socket.assigns.current_user)
           )
         )
         |> put_flash(:info, "Settings updated successfully")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  def handle_event("send_password_setup_instructions", _params, socket) do
    # The token-reset delivery routes to /reset_password/:token, retired
    # with local signup (2026-10-04). Delivering a reset link for an
    # account would 404 at the token page, and the "set a password"
    # affordance invited members into local-credential flows that no
    # longer exist. Operator accounts get credentials out-of-band.
    {:noreply,
     put_flash(
       socket,
       :error,
       "Passwords are managed by the instance operator. Log in through your organization's provider."
     )}
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    assign(socket, :form, to_form(changeset))
  end

  defp assign_profile_author(socket) do
    assign_profile_author(socket, Authors.preload(socket.assigns.current_user.author, [:country]))
  end

  defp assign_profile_author(socket, author) do
    assign(socket, :profile_author, author)
  end

  defp assign_country_options(socket) do
    assign(socket, :country_options, Countries.country_options())
  end

  defp author(socket), do: socket.assigns.profile_author

  defp profile_author_params(params, socket) when is_map(params) do
    allowed_fields = profile_allowed_fields(socket.assigns.current_user)
    allowed_keys = allowed_fields ++ Enum.map(allowed_fields, &Atom.to_string/1)

    Map.take(params, allowed_keys)
  end

  defp profile_allowed_fields(current_user) do
    [:country_id, :username | profile_text_fields(current_user)]
  end

  defp profile_text_fields(%{hashed_password: hashed_password}) when not is_nil(hashed_password),
    do: [:name, :bio]

  defp profile_text_fields(%{signup_method: "email"}), do: [:name, :bio]

  defp profile_text_fields(_current_user), do: []
end
