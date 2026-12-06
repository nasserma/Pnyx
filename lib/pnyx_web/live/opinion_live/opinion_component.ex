defmodule PnyxWeb.OpinionLive.OpinionComponent do
  use PnyxWeb, :live_component

  use Phoenix.VerifiedRoutes, endpoint: PnyxWeb.Endpoint, router: PnyxWeb.Router

  alias PnyxWeb.AuthorLive
  alias PnyxWeb.StatementLive.VoteComponent.QuoteMenu
  alias PnyxWeb.Tools.Tooltip
  alias PnyxWeb.OpinionLive.OpinionComponent
  alias Pnyx.Opinions.Opinion
  alias Pnyx.Likes
  alias Pnyx.Delegations
  alias PnyxWeb.Tools.TimeAgo

  def update(assigns, socket) do
    %{
      current_user: current_user,
      statement: statement,
      opinion: opinion,
      page: page
    } = assigns

    socket =
      socket
      |> assign(:current_user, current_user)
      |> assign(:delegating, assigns[:delegating] || false)
      |> assign(:statement, statement)
      |> assign(:opinable, assigns[:opinable] || false)
      |> assign(:delegable, assigns[:delegable] || false)
      |> assign(:opinion, opinion)
      |> assign(:liked, assigns[:liked] || false)
      |> assign(:page, page)

    {:ok, socket}
  end

  def handle_event("like", _, %{assigns: %{current_user: nil}} = socket) do
    send(self(), {:put_flash, :warning, "Log in to like."})
    {:noreply, socket}
  end

  def handle_event("like", %{"opinion_id" => opinion_id}, socket) do
    %{assigns: %{current_user: current_user, opinion: opinion}} = socket
    opinion_id = String.to_integer(opinion_id)

    case Likes.like(opinion_id, current_user) do
      {:ok, :liked} ->
        opinion = %{opinion | likes_count: opinion.likes_count + 1}

        socket =
          socket
          |> assign(:opinion, opinion)
          |> assign(:liked, true)

        {:noreply, socket}

      {:ok, :already_liked} ->
        {:noreply, assign(socket, :liked, true)}

      {:error, :voting_closed} ->
        send(self(), {:put_flash, :error, "Voting and positions have ended on this question."})
        {:noreply, socket}

      {:error, _} ->
        send(self(), {:put_flash, :error, "Failed to like position."})
        {:noreply, socket}
    end
  end

  def handle_event("unlike", %{"opinion_id" => opinion_id}, socket) do
    %{assigns: %{current_user: current_user, opinion: opinion}} = socket

    opinion_id = String.to_integer(opinion_id)

    case Likes.unlike(opinion_id, current_user) do
      {:ok, :unliked} ->
        opinion =
          opinion
          |> Map.put(:likes_count, max(opinion.likes_count - 1, 0))

        socket =
          socket
          |> assign(:opinion, opinion)
          |> assign(:liked, false)

        {:noreply, socket}

      {:ok, :already_unliked} ->
        {:noreply, assign(socket, :liked, false)}

      {:error, :voting_closed} ->
        send(self(), {:put_flash, :error, "Voting and positions have ended on this question."})
        {:noreply, socket}

      {:error, _} ->
        send(self(), {:put_flash, :error, "Failed to unlike position."})
        {:noreply, socket}
    end
  end

  def handle_event("add-delegation", _, %{assigns: %{current_user: nil}} = socket) do
    if delegation_enabled?() do
      send(
        self(),
        {:put_flash, :warning, "Log in to unlock delegate voting."}
      )

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  def handle_event("add-delegation", %{"author_id" => delegate_id}, socket) do
    if delegation_enabled?() do
      %{assigns: %{current_user: current_user}} = socket

      case Delegations.create_delegation(current_user, delegate_id) do
        {:ok, _} ->
          {:noreply, assign(socket, :delegating, true)}

        {:error, _} ->
          send(self(), {:put_flash, :error, "Failed to add delegation."})
          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("remove-delegation", %{"author_id" => delegate_id}, socket) do
    if delegation_enabled?() do
      %{assigns: %{current_user: current_user}} = socket

      case Delegations.delete_delegation(current_user, delegate_id) do
        {:ok, _} ->
          {:noreply, assign(socket, :delegating, false)}

        {:error, _} ->
          send(self(), {:put_flash, :error, "Failed to remove delegation."})
          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  attr :opinion, :map, required: true

  def comment_icon(assigns) do
    ~H"""
    <.link href={~p"/c/#{@opinion.id}"}>
      <img
        src="/images/comment.svg"
        alt="Position"
        class="h-5 w-5 inline"
      />
      <span class="text-gray-600 pl-1 text-xs">
        {if @opinion.descendants_count > 0, do: @opinion.descendants_count}
      </span>
    </.link>
    """
  end

  attr :opinion, :map, required: true
  attr :liked, :boolean, default: false
  attr :target, :string, default: nil

  def like_icon(assigns) do
    ~H"""
    <img
      phx-click={if @liked, do: "unlike", else: "like"}
      phx-value-opinion_id={@opinion.id}
      phx-target={@target}
      src={"/images/#{if @liked, do: "filled-heart", else: "heart"}.svg"}
      alt="Like"
      class="h-5 w-5 inline cursor-pointer"
    />
    <span class="text-gray-600 pl-1 text-xs">
      {if @opinion.likes_count > 0, do: @opinion.likes_count}
    </span>
    """
  end

  attr :profile_image_url, :string, default: nil

  def avatar_icon(assigns) do
    ~H"""
    <%= if @profile_image_url do %>
      <img
        src={@profile_image_url}
        alt="Avatar"
        class="inline-block h-10 w-10 min-w-[2.5rem] shrink-0 rounded-full object-cover align-middle"
      />
    <% else %>
      <img
        src="/images/human-avatar.svg"
        alt="Human avatar"
        class="inline-block h-10 w-10 min-w-[2.5rem] shrink-0 rounded-full object-cover align-middle"
      />
    <% end %>
    """
  end
end
