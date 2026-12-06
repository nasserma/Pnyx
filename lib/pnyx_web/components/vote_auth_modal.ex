defmodule PnyxWeb.Components.VoteAuthModal do
  @moduledoc """
  Modal shown to guests when they try to vote, prompting them to log in.

  Closed-instance posture (owner ruling 2026-10-04): the modal offers the
  OIDC login doors only (via `LoginButtons`). The embedded registration
  flow was part of the retired /sign_up surface — no local account
  creation through the web.
  """

  use Phoenix.Component
  use PnyxWeb, :verified_routes

  import PnyxWeb.CoreComponents

  alias Phoenix.LiveView.JS
  alias PnyxWeb.Components.LoginButtons
  alias PnyxWeb.ReturnTo

  attr :socket, :any, required: true
  attr :show, :boolean, default: true
  attr :pending_vote, :map, default: nil
  attr :votes, :map, default: %{}
  attr :return_to, :string, default: nil
  attr :id, :string, default: "vote-auth-modal"

  def vote_auth_modal(assigns) do
    login_buttons_id = login_buttons_id(assigns.id)
    login_heading_id = login_heading_id(assigns.id)

    assigns =
      assigns
      |> assign(:pending_actions_json, pending_actions(assigns.votes))
      |> assign(:return_to, ReturnTo.sanitize(assigns.return_to))
      |> assign(:login_buttons_id, login_buttons_id)
      |> assign(:login_heading_id, login_heading_id)

    ~H"""
    <.modal id={@id} show={@show} on_cancel={JS.push("close-vote-auth-modal")}>
      <div class="space-y-5">
        <div id={@login_heading_id}>
          <h2 class="text-xl font-semibold text-gray-900">
            Log in to vote
          </h2>
        </div>

        <div id={@login_buttons_id}>
          <LoginButtons.render pending_actions={@pending_actions_json} return_to={@return_to} />
        </div>
      </div>
    </.modal>
    """
  end

  defp pending_actions(votes) when map_size(votes) == 0, do: nil

  defp pending_actions(votes) do
    Jason.encode!(%{delegate_ids: [], votes: votes})
  end

  defp login_buttons_id(modal_id) do
    "#{modal_id}-login-buttons"
  end

  defp login_heading_id(modal_id) do
    "#{modal_id}-heading"
  end
end