defmodule PnyxWeb.WaitingListLive.Index do
  @moduledoc """
  The waiting-list notice. `waiting_list` members are logged in but not
  authorized for content; the wall sends them here instead of to /log_in.
  """

  use PnyxWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, "Membership pending approval")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-xl px-4 py-8 sm:px-6 text-center">
      <.header class="text-center">
        Your membership is pending approval
        <:subtitle>
          An administrator reviews new members before they can browse content
          and participate. You can sign in, and you will get access as soon as
          your account is approved.
        </:subtitle>
      </.header>

      <p class="mt-8">
        <.link navigate={~p"/log_in"} class="font-semibold text-brand hover:underline">
          Back to log in
        </.link>
      </p>
    </div>
    """
  end
end
