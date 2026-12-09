defmodule PnyxWeb.Components.FooterComponent do
  @moduledoc """
  The footer component.
  """

  use Phoenix.Component
  use PnyxWeb, :html

  attr :current_user, :any, default: nil
  attr :admin_queue_counts, :any, default: nil

  def footer(assigns) do
    assigns =
      assign(
        assigns,
        :admin_queue_total,
        if(assigns.admin_queue_counts,
          do: Enum.sum(Map.values(assigns.admin_queue_counts)),
          else: 0
        )
      )

    ~H"""
    <footer class="text-center pb-10 text-sm">
      <.link href={~p"/terms"}>Terms</.link>
      · <.link href={~p"/privacy-policy"}>Privacy</.link>
      <!-- Owner ruling 2026-12-06: Help for a signed-in member only; the
           footer never links to a page the visitor cannot open. -->
      <%= if @current_user && Pnyx.Accounts.sign_up_complete?(@current_user) do %>
        · <.link href={~p"/help"}>Help</.link>
      <% end %>
      <%= if Pnyx.Legal.contact_configured?() do %>
        · <.link href={"mailto:" <> Pnyx.Legal.contact()}>Contact</.link>
      <% else %>
        · <.link href={~p"/contact"}>Contact</.link>
      <% end %>
      <!-- Admin entry: operator sessions only (same rule as the header).
           The badge carries the total waiting in the three approval
           queues (owner ruling 2026-12-08) and is left out at zero. -->
      <span :if={Pnyx.Accounts.admin?(@current_user)} id="admin-menu-footer">
        · <.link href={~p"/admin"} class="text-indigo-600 hover:underline">Admin</.link>
        <span
          :if={@admin_queue_total > 0}
          id="admin-queue-badge-footer"
          class="ml-1 inline-flex min-w-5 items-center justify-center rounded-full bg-indigo-600 px-1.5 py-0.5 text-xs font-semibold text-white"
        >
          {@admin_queue_total}
        </span>
      </span>
    </footer>
    """
  end
end
