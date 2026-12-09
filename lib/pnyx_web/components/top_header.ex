defmodule PnyxWeb.TopHeaderComponent do
  @moduledoc """
  The top header component.
  """

  use Phoenix.Component
  use PnyxWeb, :html

  defdelegate author_path(path), to: PnyxWeb.AuthorLive.Show, as: :author_path

  attr :current_user, :any, default: nil
  attr :votes_count, :any, default: nil
  attr :user_votes_count, :any, default: nil
  attr :page, :any, default: nil
  attr :return_to, :any, default: nil
  attr :admin_queue_counts, :any, default: nil

  def top_header(assigns) do
    ~H"""
    <header class="px-4 sm:px-6 lg:px-8">
      <div class="flex items-center justify-between border-b border-zinc-100 py-3 text-sm">
        <div class="flex items-center gap-4">
          <.link href={~p"/"} class="text-lg font-semibold">
            Pnyx <span class="font-normal text-gray-500">(Πνύξ)</span>
          </.link>
        </div>
        <!-- Desktop Navigation -->
        <div class="hidden md:flex text-sm items-center gap-6 leading-6 text-zinc-900">
          <.link
            :if={@current_user && Pnyx.Accounts.sign_up_complete?(@current_user)}
            href={~p"/"}
            class="px-3 py-2 hover:text-zinc-700 transition-colors"
          >
            Home
          </.link>
          <.link href={~p"/explore"} class="px-3 py-2 hover:text-zinc-700 transition-colors">
            Explore
          </.link>
          <!-- Owner ruling 2026-12-06: a signed-in member sees Help in place
               of About; a signed-out visitor keeps About and the FAQ. -->
          <.link
            :if={@current_user && Pnyx.Accounts.sign_up_complete?(@current_user)}
            href={~p"/help"}
            class="px-3 py-2 hover:text-zinc-700 transition-colors"
          >
            Help
          </.link>
          <.link
            :if={!@current_user || !Pnyx.Accounts.sign_up_complete?(@current_user)}
            href={~p"/about"}
            class="px-3 py-2 hover:text-zinc-700 transition-colors"
          >
            About
          </.link>
          
    <!-- Admin entry: operator sessions only. The administration
               pages refuse any other role at the router, so the item only
               saves the operator the walk; it grants nothing. -->
          <.link
            :if={Pnyx.Accounts.admin?(@current_user)}
            id="admin-menu-desktop"
            href={~p"/admin"}
            class="px-3 py-2 hover:text-zinc-700 transition-colors"
          >
            Admin<.admin_queue_badge
              :if={@admin_queue_counts}
              id="admin-queue-badge-desktop"
              counts={@admin_queue_counts}
            />
          </.link>

          <%= if @current_user do %>
            <.link
              :if={Pnyx.Accounts.sign_up_complete?(@current_user)}
              href={author_path(@current_user.author)}
              class="px-3 py-2 hover:text-zinc-700 transition-colors"
            >
              Profile
            </.link>
            <.link
              href={~p"/log_out"}
              method="delete"
              class="px-3 py-2 hover:text-zinc-700 transition-colors"
            >
              Log out
            </.link>
          <% else %>
            <.link
              href={~p"/log_in"}
              class={button_classes(variant: "primary", size: "md")}
            >
              Log in
            </.link>
          <% end %>
        </div>
        <!-- Mobile Navigation (Optimized Touch Targets) -->
        <div class="md:hidden flex flex-col items-end gap-3 text-sm">
          <div class="flex items-center gap-4">
            <.link
              href={~p"/explore"}
              class="px-1 py-3 text-zinc-900 hover:text-zinc-700 hover:bg-zinc-50 rounded-md transition-colors min-w-[44px] text-center"
            >
              Explore
            </.link>
            <!-- Owner ruling 2026-12-06: Help replaces About for a signed-in
                 member; a signed-out visitor keeps About and the FAQ. -->
            <.link
              :if={@current_user && Pnyx.Accounts.sign_up_complete?(@current_user)}
              href={~p"/help"}
              class="px-1 py-3 text-zinc-900 hover:text-zinc-700 hover:bg-zinc-50 rounded-md transition-colors min-w-[44px] text-center"
            >
              Help
            </.link>
            <.link
              :if={!@current_user || !Pnyx.Accounts.sign_up_complete?(@current_user)}
              href={~p"/about"}
              class="px-1 py-3 text-zinc-900 hover:text-zinc-700 hover:bg-zinc-50 rounded-md transition-colors min-w-[44px] text-center"
            >
              About
            </.link>
            <.link
              :if={Pnyx.Accounts.admin?(@current_user)}
              id="admin-menu-mobile"
              href={~p"/admin"}
              class="px-1 py-3 text-zinc-900 hover:text-zinc-700 hover:bg-zinc-50 rounded-md transition-colors min-w-[44px] text-center"
            >
              Admin<.admin_queue_badge
                :if={@admin_queue_counts}
                id="admin-queue-badge-mobile"
                counts={@admin_queue_counts}
              />
            </.link>
            <%= if @current_user do %>
              <.link
                :if={Pnyx.Accounts.sign_up_complete?(@current_user)}
                href={author_path(@current_user.author)}
                class="px-1 py-3 text-zinc-900 hover:text-zinc-700 hover:bg-zinc-50 rounded-md transition-colors min-w-[44px] text-center"
              >
                Profile
              </.link>
              <.link
                href={~p"/log_out"}
                method="delete"
                class="px-1 py-3 text-zinc-600 hover:text-zinc-800 hover:bg-zinc-50 rounded-md transition-colors min-w-[44px] text-center"
              >
                Logout
              </.link>
            <% else %>
              <.link
                href={~p"/log_in"}
                class={["px-1 py-3", button_classes(variant: "secondary", size: "sm"), "min-w-[44px]"]}
              >
                Log in
              </.link>
            <% end %>
          </div>
        </div>
      </div>
    </header>
    """
  end

  # The number of actions waiting in the three approval queues, beside the
  # Admin item (owner ruling 2026-12-08). Nothing is shown at zero, and the
  # whole badge is left out for a session that is not an operator, because
  # the layout passes no counts then.
  attr :id, :string, required: true
  attr :counts, :map, required: true

  defp admin_queue_badge(assigns) do
    assigns = assign(assigns, :total, Enum.sum(Map.values(assigns.counts)))

    ~H"""
    <span
      :if={@total > 0}
      id={@id}
      class="ml-1 inline-flex min-w-5 items-center justify-center rounded-full bg-indigo-600 px-1.5 py-0.5 text-xs font-semibold text-white"
    >
      {@total}
    </span>
    """
  end
end
