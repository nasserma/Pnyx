defmodule Mix.Tasks.Pnyx.SetOperator do
  @moduledoc """
  Grants or revokes the operator role (stored as "admin") out-of-band.

  Per the 2026-10-04 role redesign (review/roleRedesignPlan-2026-10-04.md):
  the operator NEVER participates in content (no voting, no editing any
  member's vote, opinion, or statement).

  Operators are normally declared and changed in two ways: the first ones
  are declared at deployment by `OPERATOR_OIDC_IDS`, a list of
  provider-plus-identifier entries whose accounts are bound to the role at
  sign-in, and further operators are promoted and removed by an operator
  on `/admin/operators`. This task remains for recovery — a deployment
  whose operator list is wrong, or an instance reached only through a
  shell. Member accounts are OIDC self-serve and never pass through here.

  ## Usage

      # Grant the operator role to an approved member account (role must be
      # "user"; refuses unknown emails and waiting-list accounts):
      mix pnyx.set_operator operator@example.com

      # Revoke (back to "user"); refused for a founding operator:
      mix pnyx.set_operator operator@example.com --revoke

      # One-time data fixup: legacy "creator" rows (the retired role of
      # the removed AI-vote pipeline) become plain "user" members.
      mix pnyx.set_operator --fixup-creator

  The operator account may authenticate with a password set directly in
  the database or via OIDC; the membership gate never demotes an explicit
  operator grant (it only rewrites accounts in the member or waiting-list
  roles).
  """

  use Mix.Task

  alias Pnyx.Accounts
  alias Pnyx.Accounts.User
  alias Pnyx.Repo

  import Ecto.Query, only: [from: 2]

  @shortdoc "Grants/revokes the operator role (out-of-band), or fixes up retired creator rows"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, argv, invalid} =
      OptionParser.parse(args, strict: [revoke: :boolean, fixup_creator: :boolean], aliases: [])

    unless invalid == [] do
      Mix.raise("Unknown options: #{inspect(invalid)}")
    end

    cond do
      opts[:fixup_creator] ->
        fixup_creator()

      argv == [] ->
        Mix.raise("Usage: mix pnyx.set_operator <email> [--revoke] | --fixup-creator")

      true ->
        email = Enum.at(argv, 0)

        if opts[:revoke] do
          revoke(email)
        else
          grant(email)
        end
    end
  end

  defp grant(email) do
    case find_eligible(email) do
      {:ok, user} ->
        case Accounts.update_role(user, "admin") do
          {:ok, _} ->
            Mix.shell().info("Operator role granted to #{email}. " <> operator_duties_note())

          {:error, reason} ->
            Mix.raise("Failed to grant operator role: #{inspect(reason)}")
        end

      {:error, reason} ->
        Mix.raise("#{email}: #{format_error(reason)}")
    end
  end

  defp revoke(email) do
    user = Accounts.get_user_by_email(email)

    cond do
      is_nil(user) ->
        Mix.raise("#{email}: unknown account")

      user.role != "admin" ->
        Mix.raise("#{email}: not an operator (role is #{user.role}); nothing to revoke")

      true ->
        case Accounts.update_role(user, "user") do
          {:ok, _} ->
            Mix.shell().info("Operator role revoked for #{email}; now a plain member.")

          {:error, :founding_operator} ->
            Mix.raise(
              "#{email}: a founding operator's role cannot be removed. " <>
                "The provider-plus-identifier entry was in OPERATOR_OIDC_IDS at the instance's first production start."
            )

          {:error, reason} ->
            Mix.raise("Failed to revoke operator role: #{inspect(reason)}")
        end
    end
  end

  defp fixup_creator do
    creator_rows =
      Repo.all(from(u in User, where: u.role == "creator"))

    count = length(creator_rows)

    Enum.each(creator_rows, fn user ->
      {:ok, _} = Accounts.update_role(user, "user")

      # The retired creator role could have accumulated delegation weight;
      # derived weights are recomputed on next tally read anyway, so no
      # cache surgery is needed here.
      :ok
    end)

    Mix.shell().info(
      "Fixup complete: #{count} creator #{if count == 1, do: "row", else: "rows"} moved to \"user\"."
    )
  end

  # The operator grant only ever applies to a confirmed member: never to the
  # waiting list (the approval gate — promoting past it would leave the person
  # a full member without ever being approved), never to spam/blocked (that
  # would launder a ban), and never over another admin (single-operator
  # posture; use --revoke first).
  defp find_eligible(email) do
    case Accounts.get_user_by_email(email) do
      nil -> {:error, :unknown_account}
      %User{role: "user"} = user -> {:ok, user}
      %User{role: role} -> {:error, {:role_not_eligible, role}}
    end
  end

  defp format_error(:unknown_account),
    do: "unknown account — create it first or check the email"

  defp format_error({:role_not_eligible, "waiting_list"}),
    do:
      "the account is on the waiting list (role \"waiting_list\"), not an approved member; " <>
        "approve it on the membership worklist first, then grant the operator role"

  defp format_error({:role_not_eligible, role}),
    do:
      "role \"#{role}\" is not eligible for the operator grant " <>
        "(only \"user\"; revoke or clean up first)"

  defp operator_duties_note do
    "The operator configures the instance and does NOT participate in " <>
      "content: tallies, votes, and member content are off limits by design."
  end
end
