defmodule PnyxWeb.AuthorLive.Show do
  use PnyxWeb, :live_view

  require Logger

  alias Pnyx.Accounts
  alias Pnyx.Accounts.User
  alias Pnyx.Authors
  alias Pnyx.Delegations
  alias Phoenix.LiveView.Socket
  alias Pnyx.Votes
  alias Pnyx.Likes
  alias Pnyx.Statements
  alias PnyxWeb.StatementLive.VoteComponent
  alias PnyxWeb.Tools.Tooltip
  alias PnyxWeb.StatementLive.CastVoteComponent
  alias PnyxWeb.Components.SwitchComponent
  alias Pnyx.Halls
  alias Pnyx.Tools.StringUtils
  alias PnyxWeb.ReturnTo
  alias PnyxWeb.SEO

  @impl true
  def mount(_params, session, socket) do
    socket =
      socket
      |> assign_current_user(session["user_token"])
      |> assign(:order_by_date, true)
      |> assign(:pending_guest_votes, %{})
      |> assign(:pending_vote_prompt, nil)
      |> assign(:vote_auth_return_to, nil)
      |> assign(:show_vote_auth_modal, false)

    if connected?(socket) do
    end

    {:ok, socket}
  end

  @impl true
  def handle_params(params, url, socket) do
    order_by_date = socket.assigns.order_by_date
    hall_name = params["hall"]

    author = get_author!(params)

    votes = load_votes(author.id, order_by_date, hall_name)

    halls =
      votes
      |> Enum.flat_map(fn vote ->
        if vote.direct do
          Enum.map(vote.statement.halls, fn hall -> hall.name end)
        else
          []
        end
      end)
      |> Enum.frequencies()
      |> Enum.sort_by(fn {_name, count} -> count end, :desc)
      |> Enum.take(15)

    other_authors =
      halls
      |> Enum.map(fn {hall_name, _count} -> hall_name end)
      |> Halls.list_top_authors_for_halls(exclude_author_ids: [author.id], limit: 9)

    name = author.name || author.twitter_username || "Anonymous user"

    current_user = socket.assigns.current_user

    {:noreply,
     socket
     |> assign(:return_to, ReturnTo.from_url(url))
     |> assign_page_meta(socket.assigns.live_action, author, name, halls)
     |> assign(:author, author)
     |> assign(:votes, votes)
     |> assign(:halls, halls)
     |> assign(:other_authors, other_authors)
     |> assign(:hall_name, hall_name)
     |> assign(:regenerating_opinion_id, nil)
     |> assign(:delegators, load_delegators(author.id))
     |> assign(:my_delegates, load_my_delegates(current_user, author))
     |> assign(:incoming_count, incoming_count(current_user, author))
     |> assign(:held_statements, load_held_statements(current_user, author))
     |> assign(
       :current_user_votes_by_statement_id,
       get_current_user_votes_by_statement_id(current_user)
     )
     |> assign_delegating?()
     |> assign(:liked_opinion_ids, Likes.get_liked_opinion_ids(current_user))
     |> assign_author_user(author)
     |> assign_email_account_section()}
  end

  def get_current_user_votes_by_statement_id(nil), do: %{}

  def get_current_user_votes_by_statement_id(current_user) do
    [author_ids: [current_user.author_id]]
    |> Votes.list_votes()
    |> Enum.reduce(%{}, fn vote, acc -> Map.put(acc, vote.statement_id, vote) end)
  end

  defp get_author!(%{"id" => user_id}) do
    Authors.get_author!(user_id, include: [:country])
  end

  defp get_author!(%{"twitter_username" => twitter_username}) do
    [twitter_username: twitter_username]
    |> Authors.get_author_by!()
    |> Authors.preload([:country])
  end

  defp get_author!(%{"username" => username}) do
    [username: username]
    |> Authors.get_author_by!()
    |> Authors.preload([:country])
  end

  # Identity provenance: a member's ORCID iD is shown on their author page
  # when they signed in through ORCID. This reuses the single
  # Accounts.get_user_by_author_id/1 lookup the page already performed for
  # the "I am this person!" affordance — no extra query.
  defp assign_author_user(socket, author) do
    user = Accounts.get_user_by_author_id(author.id)

    socket
    |> assign(:author_user, user)
    |> assign(:author_has_user?, user != nil)
  end

  # Members who delegate their vote to this author, surfaced as a simple list:
  # delegating is a public, opt-in act of transparency.
  defp load_delegators(author_id) do
    case Delegations.deleguee_ids_by_delegate_id(author_id) do
      [] -> []
      delegator_ids -> Authors.list_authors(ids: delegator_ids, preload: [:country])
    end
  end

  # The current member's own outgoing delegations, shown only when viewing
  # their own profile. Managed here (not the old /delegations page) so
  # delegation lives in the Profile page.
  # Lane D P2-8: the profile "My delegates" list is the STANDING list — a
  # question-scoped row belongs to its question's delegation control, not
  # here; listing it would invite the standing remove-button onto a scoped
  # row. The standing-only helper keeps removal semantics consistent.
  # P2-9: rows carry their expiry so the section can show the renewal term
  # and a Renew control (renew_delegation/2 has existed without a surface).
  defp load_my_delegates(current_user, author) do
    if current_user.author_id == author.id do
      rows = Delegations.list_standing_delegations_with_expiry(author.id)

      authors =
        if rows == [] do
          []
        else
          Authors.list_authors(ids: Enum.map(rows, & &1.delegate_id), preload: [:country])
        end

      for %{delegate_id: id} = row <- rows,
          author = Enum.find(authors, &(&1.id == id)) do
        author
        |> Map.put(:delegation_expires_at, row.expires_at)
        |> Map.put(:delegation_active, row.active)
      end
    else
      []
    end
  end

  # P2-9: the profile row's expiry text — present only when the standing row
  # carries an expiry (legacy rows have none and read as permanent; the
  # review record's honesty note becomes untrue once this exists, which is
  # the point of the fix).
  # 2026-11-08 review fix: a LAPSED row lists too (its renewal trail), so its
  # line names the lapse instead of promising a future expiry — and the Renew
  # control next to it is the member's way back to an active delegation.
  defp expiry_line(%{delegation_expires_at: %DateTime{} = dt, delegation_active: false}) do
    "lapsed " <> Calendar.strftime(dt, "%b %-d, %Y")
  end

  defp expiry_line(%{delegation_expires_at: %DateTime{} = dt}) do
    "until " <> Calendar.strftime(dt, "%b %-d, %Y")
  end

  defp expiry_line(_), do: nil

  # R4: the incoming delegation count shown on the member's own profile;
  # the count powers the "delegating will cancel..." warning.
  defp incoming_count(nil, _author), do: 0

  defp incoming_count(current_user, author)
       when current_user.author_id == author.id do
    Delegations.count_incoming_delegations(current_user.author_id)
  end

  defp incoming_count(_current_user, _author), do: 0

  # A question that resembles an earlier one never opens: it waits for an
  # operator's approval, or is declined. Its author can still reach it by its
  # public address, but nothing listed those questions for them. The member's
  # own profile lists them; another member's page and signed-out visits show
  # nothing, and so does an empty list.
  defp load_held_statements(%{author_id: author_id, id: user_id}, %{id: author_id})
       when is_integer(user_id) do
    Statements.list_held_statements_for_user(user_id)
  end

  defp load_held_statements(_current_user, _author), do: []

  # R4 (delegationDecisions): a member holding incoming delegations who
  # chooses to delegate onward dissolves those incoming delegations —
  # the context create path owns that cascade; this handler only
  # refreshed both directions after the context resolves.
  def handle_event(
        "remove-delegation",
        %{"author_id" => author_id},
        %{assigns: %{current_user: current_user, author: author}} = socket
      )
      when current_user.author_id == author.id do
    if delegation_enabled?() do
      delegate_id = String.to_integer(author_id)

      case Delegations.delete_delegation(%{
             deleguee_id: current_user.author_id,
             delegate_id: delegate_id
           }) do
        {:ok, _} ->
          {:noreply,
           socket
           |> assign(:my_delegates, load_my_delegates(current_user, author))
           |> assign(:delegators, load_delegators(author.id))
           |> put_flash(:info, "Delegate removed.")}

        _ ->
          {:noreply, put_flash(socket, :error, "Error deleting delegation.")}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("remove-delegation", _, socket) do
    if delegation_enabled?() do
      {:noreply, put_flash(socket, :error, "You can only manage your own delegation.")}
    else
      {:noreply, socket}
    end
  end

  # P2-9: renew the member's standing delegation to this delegate — resets the
  # 4-month term. Scoped rows carry no expiry and never show Renew.
  @impl true
  def handle_event(
        "renew-delegation",
        %{"author_id" => author_id},
        %{assigns: %{current_user: current_user, author: author}} = socket
      )
      when current_user.author_id == author.id do
    if delegation_enabled?() do
      delegate_id = String.to_integer(author_id)

      case Delegations.renew_delegation(current_user, delegate_id) do
        {:ok, %Pnyx.Delegations.Delegation{}} ->
          {:noreply,
           socket
           |> assign(:my_delegates, load_my_delegates(current_user, author))
           |> put_flash(:info, "Delegation renewed for another 4 months.")}

        {:ok, :not_found} ->
          {:noreply, socket}

        # E-6: a lapsed row cannot be revived while another standing
        # delegation is active — reviving it would mint a second active row,
        # which the one-delegation model forbids. The member's way back is a
        # create-replace from the current delegate's page, so name that path
        # instead of the generic error.
        {:error, :another_active_delegation} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "You already delegate to someone else - re-delegate from their page instead."
           )}

        _ ->
          {:noreply, put_flash(socket, :error, "Error renewing delegation.")}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("renew-delegation", _, socket) do
    if delegation_enabled?() do
      {:noreply, put_flash(socket, :error, "You can only manage your own delegation.")}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event(
        "toggle-delegate",
        %{"author_id" => author_id},
        %{assigns: %{delegating?: true}} = socket
      ) do
    if delegation_enabled?() do
      %{assigns: %{current_user: current_user}} = socket

      deleguee_id = current_user.author_id
      delegate_id = String.to_integer(author_id)

      case Delegations.delete_delegation(%{deleguee_id: deleguee_id, delegate_id: delegate_id}) do
        {:ok, _} ->
          send(self(), :update_current_user_votes_by_statement_id)

          {:noreply, assign(socket, :delegating?, false)}

        _ ->
          {:noreply, put_flash(socket, :error, "Error deleting delegation.")}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("toggle-delegate", _, %{assigns: %{current_user: nil}} = socket) do
    if delegation_enabled?() do
      {:noreply, put_flash(socket, :warning, "Log in to unlock delegate voting.")}
    else
      {:noreply, socket}
    end
  end

  def handle_event("toggle-delegate", %{"author_id" => delegate_id}, socket) do
    if delegation_enabled?() do
      %{assigns: %{current_user: current_user}} = socket

      case Delegations.create_delegation(current_user, delegate_id) do
        {:ok, _} ->
          send(self(), :update_current_user_votes_by_statement_id)

          {:noreply, assign(socket, :delegating?, true)}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "Error creating delegation.")}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("toggle-switch", _, socket) do
    %{assigns: %{order_by_date: order_by_date, author: author}} = socket
    order_by_date = !order_by_date

    socket =
      socket
      |> assign(:order_by_date, order_by_date)
      |> assign(:votes, load_votes(author.id, order_by_date, socket.assigns.hall_name))

    {:noreply, socket}
  end

  def handle_event("close-vote-auth-modal", _, socket) do
    socket =
      socket
      |> assign(:show_vote_auth_modal, false)
      |> assign(:pending_vote_prompt, nil)

    {:noreply, socket}
  end

  def handle_event(
        "validate-email-change",
        %{"email_change" => %{"new_email" => new_email}},
        socket
      ) do
    if owner_of_page?(socket) do
      {:noreply,
       assign(
         socket,
         :email_change_form,
         to_form(%{"new_email" => new_email}, as: "email_change")
       )}
    else
      {:noreply, refuse_not_owner(socket)}
    end
  end

  def handle_event("validate-email-change", _params, socket) do
    {:noreply, socket}
  end

  def handle_event(
        "request-email-change",
        %{"email_change" => %{"new_email" => new_email}},
        %{assigns: %{current_user: current_user}} = socket
      ) do
    if owner_of_page?(socket) do
      case Accounts.request_email_change(current_user, String.trim(new_email)) do
        {:ok, %{pending_email: pending_email}} ->
          {:noreply,
           socket
           |> assign(:email_change_form, to_form(%{"new_email" => ""}, as: "email_change"))
           |> assign(:email_change_pending_email, pending_email)
           |> put_flash(
             :info,
             "We sent a six-digit code to #{pending_email}. Enter it below to confirm the new address."
           )}

        {:error, %Ecto.Changeset{} = changeset} ->
          # The refusal is said in words under the form (the form is a
          # plain map, so the changeset's error has no field to sit on).
          {:noreply,
           socket
           |> assign(:email_change_form, to_form(%{"new_email" => ""}, as: "email_change"))
           |> put_flash(:error, refused_address_message(changeset))}

        {:error, :rate_limited} ->
          {:noreply,
           notice(socket, :error, "You have asked for too many codes. Try again in a while.")}

        {:error, :not_confirmed} ->
          {:noreply,
           notice(
             socket,
             :error,
             "Confirm your email address before changing it. It is confirmed on the account completion page."
           )}

        {:error, _reason} ->
          {:noreply, notice(socket, :error, "We could not send a code. Try again in a moment.")}
      end
    else
      {:noreply, refuse_not_owner(socket)}
    end
  end

  def handle_event("request-email-change", _params, socket) do
    {:noreply, refuse_not_owner(socket)}
  end

  def handle_event(
        "confirm-email-change",
        %{"email_change_code" => %{"code" => code}},
        %{assigns: %{current_user: current_user}} = socket
      ) do
    if owner_of_page?(socket) do
      case Accounts.confirm_email_change(current_user, String.trim(code)) do
        {:ok, updated} ->
          {:noreply,
           socket
           |> assign_email_account_member(updated)
           |> put_flash(:info, "Your email address is now #{updated.email}.")}

        {:error, :invalid_code} ->
          {:noreply,
           notice(
             socket,
             :error,
             "That code is not valid. Check the code in your email and try again."
           )}

        {:error, :code_invalidated} ->
          {:noreply,
           notice(socket, :error, "Too many wrong codes. Ask for a new code and try again.")}

        {:error, :expired} ->
          {:noreply, notice(socket, :error, "That code has expired. Ask for a new one.")}

        {:error, :rate_limited} ->
          {:noreply,
           notice(socket, :error, "Too many attempts. Wait a while before trying again.")}

        {:error, _reason} ->
          {:noreply,
           notice(socket, :error, "The address could not be changed. Try again in a moment.")}
      end
    else
      {:noreply, refuse_not_owner(socket)}
    end
  end

  def handle_event("confirm-email-change", _params, socket) do
    {:noreply, refuse_not_owner(socket)}
  end

  # The choices form re-renders as the member picks: the list choice
  # appears once a frequency other than No email is chosen.
  def handle_event("validate-email-choices", %{"email_choices" => choices}, socket) do
    if owner_of_page?(socket) do
      {:noreply, assign(socket, :email_choices_form, to_form(choices, as: "email_choices"))}
    else
      {:noreply, refuse_not_owner(socket)}
    end
  end

  def handle_event("validate-email-choices", _params, socket) do
    {:noreply, socket}
  end

  def handle_event(
        "save-email-choices",
        %{"email_choices" => choices},
        %{assigns: %{current_user: current_user}} = socket
      ) do
    if owner_of_page?(socket) do
      case Accounts.update_email_choices(current_user, choices) do
        {:ok, updated} ->
          {:noreply,
           socket
           |> assign_email_account_member(updated)
           |> put_flash(:info, "Your email settings are saved.")}

        {:error, %Ecto.Changeset{}} ->
          {:noreply,
           notice(socket, :error, "Some choices are not valid. Choose again, then save.")}
      end
    else
      {:noreply, refuse_not_owner(socket)}
    end
  end

  def handle_event("save-email-choices", _params, socket) do
    {:noreply, refuse_not_owner(socket)}
  end

  defp owner_of_page?(socket) do
    owner_of_page?(socket.assigns.current_user, socket.assigns.author_user)
  end

  defp refuse_not_owner(socket) do
    notice(socket, :error, "You can only change email settings on your own profile.")
  end

  # Every message of the section is shown inside the section, in place:
  # a new message replaces the one before it, and the page's flash boxes
  # (one per kind, each with the same element id) never carry two
  # messages at once.
  defp notice(socket, kind, message) do
    assign(socket, :email_account_notice, %{kind: kind, message: message})
  end

  defp refused_address_message(changeset) do
    case Keyword.fetch(changeset.errors, :email) do
      {:ok, {"has already been taken", _}} -> "That address is already used by another account."
      {:ok, {"did not change", _}} -> "That is already your email address."
      _ -> "That is not a valid email address."
    end
  end

  @impl true
  def handle_info(:update_current_user_votes_by_statement_id, socket) do
    current_user = socket.assigns.current_user

    socket =
      assign(
        socket,
        :current_user_votes_by_statement_id,
        get_current_user_votes_by_statement_id(current_user)
      )

    {:noreply, socket}
  end

  @impl true
  def handle_info({:put_flash, kind, msg}, socket) do
    socket =
      socket
      |> clear_flash()
      |> put_flash(kind, msg)

    {:noreply, socket}
  end

  def handle_info({:require_auth_to_vote, payload}, socket) do
    {:noreply, record_guest_vote(socket, payload)}
  end

  @impl true
  def handle_info(_, socket), do: {:noreply, socket}

  ## Email and account (owner ruling 2026-12-06, design of record parts 1
  ## and 4): a section on the member's own profile page, where the
  ## member changes the email address through a code and chooses what
  ## email about questions they receive. Another member's page shows
  ## nothing of it, and every handler below refuses a member who is not
  ## the page's member: hiding the section is not the gate.

  # The words on the page for the stored values.
  @email_frequency_labels [
    {"none", "No email"},
    {"daily", "Daily"},
    {"weekly", "Weekly"},
    {"biweekly", "Biweekly"}
  ]
  @open_question_list_labels [
    {"activity", "By activity"},
    {"closing_date", "By closing date"},
    {"both", "Both"}
  ]
  @ended_question_labels [{"true", "Yes"}, {"false", "No"}]

  def email_frequency_labels, do: @email_frequency_labels
  def open_question_list_labels, do: @open_question_list_labels
  def ended_question_labels, do: @ended_question_labels

  # The section is shown when the signed-in member is the page's member,
  # the own-page rule the Held questions section rests on too; here it is
  # compared member to member, and the handlers below enforce the same
  # comparison themselves.
  defp assign_email_account_section(%{assigns: assigns} = socket) do
    current_user = assigns.current_user
    member = assigns.author_user

    visible? = owner_of_page?(current_user, member)

    socket
    |> assign(:email_account_visible?, visible?)
    |> assign(:email_account_notice, nil)
    |> assign_email_account_member(member)
  end

  defp owner_of_page?(%User{id: id}, %User{id: id}), do: true
  defp owner_of_page?(_current_user, _member), do: false

  # Everything the section shows comes from the stored row, read again
  # here: after a save, the page shows what was written, not what the
  # form held.
  defp assign_email_account_member(socket, %User{id: member_id}) do
    member = Accounts.get_user!(member_id)

    socket
    |> assign(:email_account_member, member)
    |> assign(:email_change_form, to_form(%{"new_email" => ""}, as: "email_change"))
    |> assign(:email_change_pending_email, Accounts.pending_email_change_address(member))
    |> assign(:email_change_code_form, to_form(%{"code" => ""}, as: "email_change_code"))
    |> assign(:email_choices_form, email_choices_form(member))
  end

  defp assign_email_account_member(socket, _member) do
    assign(socket, :email_account_member, nil)
  end

  defp email_choices_form(member) do
    to_form(
      %{
        "email_frequency" => member.email_frequency,
        "email_open_question_lists" => member.email_open_question_lists,
        "email_include_ended_questions" =>
          if(member.email_include_ended_questions, do: "true", else: "false")
      },
      as: "email_choices"
    )
  end

  defdelegate author_path(author), to: SEO

  # Question-format title/description so author pages rank for
  # "what does {name} say about {topic}" queries. Authors without a real
  # name are thin pages and get noindex instead.
  defp assign_page_meta(socket, :show, author, name, halls) do
    socket
    |> assign(:canonical_url, SEO.author_url(author))
    |> assign(:og_type, "profile")
    |> assign(:page_image, url(~p"/images/social-author.png"))
    |> assign(:page_image_alt, "Sourced quotes and positions from #{name} on Pnyx")
    |> assign(:page_image_width, 1730)
    |> assign(:page_image_height, 909)
    |> then(fn socket ->
      if author.name do
        socket
        |> assign(:page_title, SEO.author_title(name, halls))
        |> assign(:skip_page_suffix, true)
        |> assign(:page_description, SEO.author_description(name, halls))
      else
        socket
        |> assign(:page_title, name)
        |> assign(:page_description, "Delegate to #{name} to vote on your behalf.")
        |> assign(:noindex, true)
      end
    end)
  end

  defp assign_page_meta(socket, :edit, _author, name, _halls) do
    assign(socket, :page_title, "Edit Author #{name}")
  end

  defp assign_delegating?(%{assigns: %{current_user: nil}} = socket) do
    assign(socket, :delegating?, false)
  end

  @spec assign_delegating?(Socket.t()) :: Socket.t()
  defp assign_delegating?(%{assigns: %{author: author, current_user: current_user}} = socket) do
    delegating = Delegations.delegating?(current_user.author_id, author.id)
    assign(socket, :delegating?, delegating)
  end

  defp load_votes(author_id, false, nil) do
    args = [
      author_ids: [author_id],
      order_by_strong_opinions_first: true,
      preload: [:opinion, statement: [:halls]],
      without_opinion: false
    ]

    args
    |> Votes.list_votes()
    |> Votes.with_alternate_sourced_opinions()
  end

  defp load_votes(author_id, false, hall_name) do
    case Halls.get_by_name(hall_name, preload: [:statements]) do
      nil ->
        load_votes(author_id, false, nil)

      hall ->
        statement_ids = Enum.map(hall.statements, fn statement -> statement.id end)

        args = [
          author_ids: [author_id],
          order_by_strong_opinions_first: true,
          preload: [:opinion, statement: [:halls]],
          statement_ids: statement_ids,
          without_opinion: false
        ]

        args
        |> Votes.list_votes()
        |> Votes.with_alternate_sourced_opinions()
    end
  end

  defp load_votes(author_id, true, nil) do
    args = [
      author_ids: [author_id],
      order_by_recent_opinions_first: true,
      preload: [:opinion, statement: [:halls]],
      without_opinion: false
    ]

    args
    |> Votes.list_votes()
    |> Votes.with_alternate_sourced_opinions()
  end

  defp load_votes(author_id, true, hall_name) do
    case Halls.get_by_name(hall_name, preload: [:statements]) do
      nil ->
        load_votes(author_id, true, nil)

      hall ->
        statement_ids = Enum.map(hall.statements, fn statement -> statement.id end)

        args = [
          author_ids: [author_id],
          order_by_recent_opinions_first: true,
          preload: [:opinion, statement: [:halls]],
          statement_ids: statement_ids,
          without_opinion: false
        ]

        args
        |> Votes.list_votes()
        |> Votes.with_alternate_sourced_opinions()
    end
  end
end
