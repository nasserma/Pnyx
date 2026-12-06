defmodule PnyxWeb.AdminLive.Operators do
  @moduledoc """
  Operator management page (owner ruling 2026-12-05).

  Lists every account holding the operator role — name, email, sign-in
  provider and identifier, and whether the email is confirmed — and lets
  an operator find an approved member by name, email or ORCID iD and
  make them an operator; a waiting-list account is not offered and its
  promotion is refused with the reason. Any operator except yourself can
  have the role removed — except a founding operator, one whose
  provider-plus-identifier entry was in the deployment list at the
  instance's first production start: that role can never be removed, so
  the page states the reason and offers no control for it.

  The provider and identifier are shown for every operator so a deployment
  can copy the exact `provider, identifier` text into `OPERATOR_OIDC_IDS`
  for a provider other than orcid.

  The first operators are declared at deployment by `OPERATOR_OIDC_IDS`;
  this page carries the promotion path for everyone after them.

  Operator-only twice over, and both writes are enforced at the handler and
  in the context, not by hiding the buttons: the route runs through
  `:require_admin_user`, `UserAuth.required_live_access/1` pins the
  connected socket to `:admin`, `handle_event/3` repeats the operator check,
  and `Accounts.promote_operator/2` / `Accounts.demote_operator/2` refuse a
  caller who is not an operator. Removing the role through
  `Accounts.update_role/2` revokes the target's live sessions, so a removed
  operator loses access at once.
  """

  use PnyxWeb, :live_view

  alias Pnyx.Accounts

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Operators")
     |> assign(:query, "")
     |> assign(:results, [])
     |> load_operators()}
  end

  @impl true
  def handle_event("search", %{"query" => query}, socket) do
    {:noreply,
     socket
     |> assign(:query, query)
     |> assign(:results, Accounts.search_members(query))}
  end

  def handle_event("promote", %{"id" => id}, socket) do
    with_operator(socket, fn ->
      case find_account(id) do
        {:ok, target} ->
          case Accounts.promote_operator(socket.assigns.current_user, target) do
            {:ok, promoted} ->
              reload(socket, :info, "Made #{account_label(promoted)} an operator.")

            {:error, :already_operator} ->
              reload(socket, :error, "That account is already an operator.")

            {:error, :waiting_list} ->
              reload(
                socket,
                :error,
                "That account is on the waiting list; approve it as a member before making it an operator."
              )

            {:error, :role_not_eligible} ->
              reload(socket, :error, "That account cannot be made an operator.")

            {:error, :not_found} ->
              reload(socket, :error, "Account not found.")

            {:error, :forbidden} ->
              reload(socket, :error, "Operator account required.")

            {:error, %Ecto.Changeset{}} ->
              reload(socket, :error, "Could not change the role.")
          end

        :error ->
          reload(socket, :error, "Invalid account id.")
      end
    end)
  end

  def handle_event("demote", %{"id" => id}, socket) do
    with_operator(socket, fn ->
      case find_account(id) do
        {:ok, target} ->
          case Accounts.demote_operator(socket.assigns.current_user, target) do
            {:ok, demoted} ->
              reload(socket, :info, "Removed the operator role from #{account_label(demoted)}.")

            {:error, :self_demotion} ->
              reload(socket, :error, "You cannot remove your own operator role.")

            {:error, :founding_operator} ->
              reload(socket, :error, "A founding operator cannot be removed.")

            {:error, :declared_operator} ->
              reload(
                socket,
                :error,
                "That operator is still declared in the deployment setting (OPERATOR_OIDC_IDS); remove the entry there before removing the role."
              )

            {:error, :not_operator} ->
              reload(socket, :error, "That account is not an operator.")

            {:error, :not_found} ->
              reload(socket, :error, "Account not found.")

            {:error, :forbidden} ->
              reload(socket, :error, "Operator account required.")

            {:error, %Ecto.Changeset{}} ->
              reload(socket, :error, "Could not change the role.")
          end

        :error ->
          reload(socket, :error, "Invalid account id.")
      end
    end)
  end

  # Defense in depth: the route and the socket policy already require an
  # operator, and the context writes refuse a non-operator again.
  defp with_operator(socket, fun) do
    if Accounts.admin?(socket.assigns.current_user) do
      fun.()
    else
      {:noreply, put_flash(socket, :error, "Operator account required.")}
    end
  end

  defp find_account(id) do
    case Integer.parse(to_string(id)) do
      {user_id, ""} ->
        case Accounts.get_user(user_id) do
          nil -> :error
          user -> {:ok, user}
        end

      _ ->
        :error
    end
  end

  defp reload(socket, level, message) do
    {:noreply,
     socket
     |> put_flash(level, message)
     |> assign(:results, Accounts.search_members(socket.assigns.query))
     |> load_operators()}
  end

  defp load_operators(socket) do
    operators = Accounts.list_operators()
    founding_identities = MapSet.new(Accounts.list_founding_operator_identities())
    declared_identities = MapSet.new(Accounts.operator_oidc_ids())

    assign(socket,
      operators: operators,
      count: length(operators),
      founding_identities: founding_identities,
      declared_identities: declared_identities
    )
  end

  defp sign_in_identity(%Accounts.User{} = operator), do: Accounts.sign_in_identity(operator)
  defp sign_in_identity(_), do: nil

  # The page compares the founding set by provider plus identifier, so the
  # stored hyphenation and case of an ORCID iD do not matter.
  defp founding_operator?(founding_identities, operator) do
    case sign_in_identity(operator) do
      nil -> false
      identity -> MapSet.member?(founding_identities, identity)
    end
  end

  # A person still named in OPERATOR_OIDC_IDS is made an operator again at
  # their next sign-in, so the page states why and offers no Remove control.
  defp declared_operator?(declared_identities, operator) do
    case sign_in_identity(operator) do
      nil -> false
      identity -> MapSet.member?(declared_identities, identity)
    end
  end

  # The account's sign-in provider and identifier, in the exact
  # "provider, identifier" text an operator can copy into
  # OPERATOR_OIDC_IDS.
  defp identity_label(%Accounts.User{} = operator) do
    case Accounts.sign_in_identity(operator) do
      nil -> "no sign-in identity on file"
      {provider, identifier} -> "#{provider}, #{identifier}"
    end
  end

  defp confirmed_label(%Accounts.User{email_confirmed_at: nil}), do: "Email not confirmed"
  defp confirmed_label(_user), do: "Email confirmed"

  defp account_label(%Accounts.User{email: email}) when is_binary(email) and email != "",
    do: email

  defp account_label(_user), do: "the account"
end
