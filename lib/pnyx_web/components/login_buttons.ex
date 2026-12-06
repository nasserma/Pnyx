defmodule PnyxWeb.Components.LoginButtons do
  @moduledoc """
  Login buttons for the OIDC identity doors (ORCID, and any enabled
  generic OIDC provider), used to prompt non-logged users to log in after
  voting.

  OIDC-only signup posture (owner ruling 2026-10-04): no email/password
  signup button — /sign_up stays retired. New accounts enter only by
  authenticating through an enabled OIDC provider; the confirmation-time
  email-domain gate assigns "user" or "waiting_list".
  """

  use Phoenix.Component
  use PnyxWeb, :verified_routes
  import PnyxWeb.CoreComponents, only: [button_classes: 1]
  alias PnyxWeb.ReturnTo

  attr :class, :string, default: ""
  attr :pending_actions, :string, default: nil
  attr :return_to, :string, default: nil

  def render(assigns) do
    pending_actions = assigns.pending_actions
    return_to = assigns.return_to

    assigns =
      assigns
      |> assign(:orcid_href, ReturnTo.auth_path(:orcid, pending_actions, return_to))
      |> assign(:orcid_enabled, not is_nil(Application.get_env(:pnyx, :orcid_client_id)))
      |> assign(
        :oidc_providers,
        Pnyx.Oidc.list_enabled_providers() |> Enum.reject(&(&1.name == "orcid"))
      )

    ~H"""
    <div class={@class}>
      <div class="flex flex-wrap gap-2">
        <%= if @orcid_enabled do %>
          <.link
            href={@orcid_href}
            class={button_classes(variant: "secondary", size: "lg")}
          >
            <svg class="w-4 h-4" viewBox="0 0 256 256" aria-hidden="true">
              <circle cx="128" cy="128" r="128" fill="#A6CE39" />
              <path
                fill="#fff"
                d="M86.3 186.2H70.9V79.1h15.4v48.4c0 0 0 0 0 0s0 0 0 0V186.2zM112.5 79.1h15.4v107.1h-15.4V79.1z M173.9 186.2h-15.4V79.1h16.4c16.5 0 29.9 13.4 29.9 29.9v47.3c0 16.5-13.4 29.9-29.9 29.9H173.9V186.2z"
              />
            </svg>
            Log in with ORCID
          </.link>
        <% end %>
        <%= for provider <- @oidc_providers do %>
          <.link
            href={~p"/auth/oidc/#{provider.name}"}
            class={button_classes(variant: "secondary", size: "lg")}
          >
            <span>Log in with {provider.name}</span>
          </.link>
        <% end %>
      </div>
    </div>
    """
  end
end