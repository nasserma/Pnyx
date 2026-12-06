defmodule PnyxWeb.UserLoginLive do
  @moduledoc """
  The login page.

  Closed-instance posture (owner ruling 2026-10-04): members authenticate
  through OIDC providers (ORCID, or the generic /auth/oidc/:provider
  doors rendered from `Oidc.Provider` config). The email+password form
  exists ONLY for the provisioned operator account (mix pnyx.set_operator
  out-of-band) and any password-holding local accounts the operator
  creates out-of-band. There is no local email/password signup: /sign_up
  is retired, so the page must not link to it. Magic-link login is retired
  with local signup (its request form was the enumeration-surface twin
  of the retired registration flow, and a magic-link session must never
  become the first-run path for a locally-provisioned account).
  """
  use PnyxWeb, :live_view
  alias PnyxWeb.ReturnTo

  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-sm">
      <%= unless @embedded do %>
        <div class="mt-6 space-y-3">
          <%= if Application.get_env(:pnyx, :orcid_client_id) do %>
            <.link
              href={ReturnTo.auth_path(:orcid, @pending_actions, @return_to)}
              class={button_classes(variant: "secondary", size: "lg", class: "w-full")}
            >
              <svg class="w-5 h-5" viewBox="0 0 256 256" aria-hidden="true">
                <circle cx="128" cy="128" r="128" fill="#A6CE39" />
                <path
                  fill="#fff"
                  d="M86.3 186.2H70.9V79.1h15.4v48.4c0 0 0 0 0 0s0 0 0 0V186.2zM112.5 79.1h15.4v107.1h-15.4V79.1z M173.9 186.2h-15.4V79.1h16.4c16.5 0 29.9 13.4 29.9 29.9v47.3c0 16.5-13.4 29.9-29.9 29.9H173.9V186.2z"
                />
              </svg>
              Continue with ORCID
            </.link>
          <% end %>

          <.link
            :for={provider <- @oidc_providers}
            href={~p"/auth/oidc/#{provider.name}"}
            class={button_classes(variant: "secondary", size: "lg", class: "w-full")}
          >
            <svg class="w-5 h-5" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true">
              <path stroke-linecap="round" stroke-linejoin="round" d="M15.75 5.25a3 3 0 0 1 3 3m3 0a6 6 0 0 1-7.029 5.912c-.563-.097-1.159.026-1.563.43L10.5 17.25H8.25v2.25H6v2.25H2.25v-2.818c0-.597.237-1.17.659-1.591l6.499-6.499c.404-.404.527-1 .43-1.563A6 6 0 1 1 21.75 8.25Z" />
            </svg>
            Continue with {provider.name}
          </.link>
        </div>

        <%= if @show_password_form do %>
          <div class="mt-6">
            <div class="relative">
              <div class="absolute inset-0 flex items-center">
                <div class="w-full border-t border-gray-300"></div>
              </div>
              <div class="relative flex justify-center text-sm">
                <span class="px-2 bg-white text-gray-500">or use your password</span>
              </div>
            </div>
          </div>

          <.header class="text-center">
            Log in to account
          </.header>
        <% end %>
      <% end %>

      <%= if @show_password_form do %>
        <%= if @operator_only do %>
          <p class="mt-4 text-center text-sm text-gray-600">
            Operators only — the password form is for accounts provisioned
            out-of-band by this instance's operators. Members sign in with
            the provider button above.
          </p>
        <% end %>

        <.simple_form for={@form} id="login_form" action={~p"/log_in"} phx-update="ignore" class="mt-6">
          <.input field={@form[:email]} type="email" label="Email" required />
          <.input field={@form[:password]} type="password" label="Password" required />

          <:actions>
            <.input field={@form[:remember_me]} type="checkbox" label="Keep me logged in" />
          </:actions>
          <:actions>
            <%= if @pending_actions do %>
              <input type="hidden" name="user[pending_actions]" value={@pending_actions} />
            <% end %>
            <%= if @return_to do %>
              <input type="hidden" name="user[return_to]" value={@return_to} />
            <% end %>
            <.button phx-disable-with="Signing in..." class="w-full">
              Log in <span aria-hidden="true">→</span>
            </.button>
          </:actions>
        </.simple_form>
      <% end %>

      <%= unless @embedded do %>
        <%= if @show_password_form do %>
          <p class="mt-4 text-center text-sm text-gray-500">
            Accounts are created by signing in with one of the providers above;
            after your first sign-in you confirm an email address with a
            six-digit code before your membership is decided. There is no
            separate email/password signup — the password form is for
            operator-provisioned local accounts.
          </p>
        <% else %>
          <p class="mt-4 text-center text-sm text-gray-500">
            Accounts are created by signing in with one of the providers above;
            after your first sign-in you confirm an email address with a
            six-digit code before your membership is decided. There is no
            separate email/password signup.
          </p>
        <% end %>
      <% end %>
    </div>
    """
  end

  def mount(params, session, socket) do
    params = normalize_params(params)
    email = Phoenix.Flash.get(socket.assigns.flash, :email)
    form = to_form(%{"email" => email}, as: "user")

    delegate_ids = session["delegate_ids"] || []
    votes = session["votes"] || %{}

    return_to =
      ReturnTo.sanitize(
        params["return_to"] || session["user_return_to"] || session["registration_return_to"]
      )

    pending_actions =
      cond do
        is_binary(params["pending_actions"]) ->
          params["pending_actions"]

        delegate_ids != [] or map_size(votes) > 0 ->
          Jason.encode!(%{delegate_ids: delegate_ids, votes: votes})

        true ->
          nil
      end

    # Generic OIDC doors (enabled providers only; the orcid legacy door
    # keeps its dedicated button above).
    enabled_providers = Pnyx.Oidc.list_enabled_providers()
    external_sign_in_enabled = enabled_providers != []
    oidc_providers = Enum.reject(enabled_providers, &(&1.name == "orcid"))

    # Owner ruling 2026-12-05: while an external provider is enabled the
    # password form is hidden from members. The POST stays (rate limits and
    # handler unchanged); an operator reaches the form by typing
    # /log_in?local=1, which adds operator-only text.
    local_request = params["local"] == "1"
    show_password_form = local_request or not external_sign_in_enabled

    {:ok,
     assign(socket,
       form: form,
       pending_actions: pending_actions,
       return_to: return_to,
       oidc_providers: oidc_providers,
       show_password_form: show_password_form,
       operator_only: show_password_form and external_sign_in_enabled,
       embedded: session["embedded"] || false
     ), temporary_assigns: [form: form]}
  end

  defp normalize_params(params) when is_map(params), do: params
  defp normalize_params(_params), do: %{}
end