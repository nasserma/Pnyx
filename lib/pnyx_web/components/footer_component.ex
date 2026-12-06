defmodule PnyxWeb.Components.FooterComponent do
  @moduledoc """
  The footer component.
  """

  use Phoenix.Component
  use PnyxWeb, :html

  attr :current_user, :any, default: nil

  def footer(assigns) do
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
      <!-- Admin entry: operator sessions only (same rule as the header). -->
      <span :if={Pnyx.Accounts.admin?(@current_user)} id="admin-menu-footer">
        · <.link href={~p"/admin"} class="text-indigo-600 hover:underline">Admin</.link>
      </span>
    </footer>
    """
  end
end
