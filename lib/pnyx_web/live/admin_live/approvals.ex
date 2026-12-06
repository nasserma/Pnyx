defmodule PnyxWeb.AdminLive.Approvals do
  @moduledoc """
  Admin approval worklist (Wave 1 alpha).

  Lists the accounts sitting in `waiting_list` — the membership queue the
  `:membership_approval_mode` gate fills — with the signal that would have
  admitted them under the old email-domain rule: an ORCID identity where
  present, and the matched allowlisted domain where present.

  Two actions, both membership transitions (owner ruling 2026-10-13,
  roadmap §7.1): approve promotes `waiting_list -> user`; deny marks the
  account `blocked`, which is irreversible — the member cannot re-enter and
  nothing re-queues them. An account that is not on the waiting list is
  refused at the write with a flash, so a stale button is a no-op rather
  than a second transition.

  Admin-only twice over, and both writes are enforced at the handler, not
  by hiding the buttons: the route runs through `:require_admin_user`, and
  `UserAuth.required_live_access/1` pins the connected socket to `:admin`
  so a connected socket cannot outlive the role. `handle_event/3` repeats
  the operator check for defense in depth.
  """

  use PnyxWeb, :live_view

  alias Pnyx.Accounts
  alias Pnyx.Oidc

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Membership Approvals")
     |> load_waiting_list()}
  end

  @impl true
  def handle_event("approve", %{"id" => id}, socket) do
    if Accounts.admin?(socket.assigns.current_user) do
      approve(socket, id)
    else
      {:noreply, put_flash(socket, :error, "Operator account required.")}
    end
  end

  # §7.1: deny means `blocked` — irreversible, no re-queue. The handler is the
  # enforcement point (same twice-over admin pattern as approve).
  def handle_event("deny", %{"id" => id}, socket) do
    if Accounts.admin?(socket.assigns.current_user) do
      deny(socket, id)
    else
      {:noreply, put_flash(socket, :error, "Operator account required.")}
    end
  end

  defp approve(socket, id) do
    case Integer.parse(to_string(id)) do
      {user_id, ""} ->
        case Accounts.get_user(user_id) do
          nil ->
            {:noreply, put_flash(socket, :error, "Account not found.")}

          user ->
            do_approve(socket, user)
        end

      _ ->
        {:noreply, put_flash(socket, :error, "Invalid account id.")}
    end
  end

  defp deny(socket, id) do
    case Integer.parse(to_string(id)) do
      {user_id, ""} ->
        case Accounts.get_user(user_id) do
          %{} = user ->
            case Accounts.deny_waiting_list_user(user) do
              {:ok, denied} ->
                {:noreply,
                 socket
                 |> put_flash(:info, "Denied #{denied.email || "the member"} — account blocked.")
                 |> load_waiting_list()}

              {:error, :not_waiting_list} ->
                {:noreply,
                 socket
                 |> put_flash(:error, "That account is not on the waiting list.")
                 |> load_waiting_list()}

              {:error, _changeset} ->
                {:noreply, put_flash(socket, :error, "Could not deny the account.")}
            end

          nil ->
            {:noreply, put_flash(socket, :error, "Account not found.")}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "Invalid account id.")}
    end
  end

  defp do_approve(socket, user) do
    case Accounts.approve_waiting_list_user(user) do
      {:ok, approved} ->
        {:noreply,
         socket
         |> put_flash(:info, "Approved #{approved.email || "the member"}.")
         |> load_waiting_list()}

      {:error, :not_waiting_list} ->
        {:noreply,
         socket
         |> put_flash(:error, "That account is not on the waiting list.")
         |> load_waiting_list()}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not approve the account.")}
    end
  end

  defp load_waiting_list(socket) do
    accounts = Accounts.list_waiting_list_users()
    profiles = Pnyx.Orcid.OrcidProfile.by_user_ids(Enum.map(accounts, & &1.id))

    assign(socket,
      waiting_list: Enum.map(accounts, &with_signal(&1, Map.get(profiles, &1.id))),
      count: length(accounts)
    )
  end

  # The matched-domain signal: for a provider-linked account whose email
  # domain is on the provider allowlist, surface the domain so an operator
  # can approve with the same evidence the old gate would have used. Purely
  # informational — membership is granted by the approve action above.
  #
  # The name and the most recent employer come from what the account
  # already holds: the author's name (captured at ORCID sign-up) and the
  # cached public employments. Both are display signals an operator uses to
  # recognise the person; neither is a gate.
  defp with_signal(user, profile) do
    provider =
      with name when is_binary(name) <- user.provider do
        Oidc.get_provider_by_name(name)
      end

    %{
      user: user,
      matched_domain: Oidc.matched_domain(provider, user.email),
      name: display_name(user),
      employer: Pnyx.Orcid.OrcidProfile.latest_organization_name(profile && profile.employments)
    }
  end

  # "Member" is the placeholder written when no name was captured; it is
  # not a name to show an operator.
  defp display_name(%{author: %{name: name}}) when is_binary(name) do
    case String.trim(name) do
      "" -> nil
      "Member" -> nil
      trimmed -> trimmed
    end
  end

  defp display_name(_user), do: nil
end
