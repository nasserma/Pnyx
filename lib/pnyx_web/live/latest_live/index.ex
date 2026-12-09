defmodule PnyxWeb.LatestLive.Index do
  use PnyxWeb, :live_view

  alias Pnyx.Delegations
  alias Pnyx.Likes
  alias Pnyx.Opinions.Opinion
  alias Pnyx.Statements.QuotesCsv
  alias Pnyx.Statements.StatementQueries
  alias Pnyx.Votes
  alias PnyxWeb.DateGroup
  alias PnyxWeb.ReturnTo
  alias PnyxWeb.SEO
  alias PnyxWeb.StatementLive.VoteComponent
  alias Pnyx.Tools.StringUtils
  alias PnyxWeb.Tools.TimeAgo

  @per_page 15
  @new_questions_per_page 10
  @author_votes_limit 5

  @impl true
  def mount(_params, session, socket) do
    socket = assign_current_user(socket, session["user_token"])
    current_user = socket.assigns.current_user

    socket =
      socket
      |> assign(:page, 1)
      |> assign(:per_page, @per_page)
      |> assign(:new_questions_page, 1)
      |> assign(:has_more_cards, true)
      |> assign(:has_more_questions, true)
      |> assign(:cards, [])
      |> assign(:new_questions, [])
      |> assign(:author_votes, %{})
      |> assign(:liked_opinion_ids, Likes.get_liked_opinion_ids(current_user))
      |> assign(:delegate_ids, current_user_delegation_ids(current_user))
      |> assign(:sourced_position_count, QuotesCsv.dataset_counts().quote_count)
      |> assign_cards(1)

    {:ok, socket}
  end

  @impl true
  def handle_params(_params, url, socket) do
    socket =
      socket
      |> assign(:return_to, ReturnTo.from_url(url))
      |> assign(
        :page_title,
        "Where does the organization stand? | Pnyx (Πνύξ)"
      )
      |> assign(:skip_page_suffix, true)
      |> assign(:full_width, true)
      |> assign(:main_padding_classes, "px-2 pb-6 sm:px-4 lg:px-8")
      |> assign(
        :page_description,
        "See where your colleagues stand on the questions that matter. Questions, positions and delegation in one place."
      )
      |> assign(:canonical_url, url(~p"/"))
      |> assign(:page_image, url(~p"/images/social-home.png"))
      |> assign(
        :page_image_alt,
        "Pnyx: questions and positions from members of the organization"
      )
      |> assign(:page_image_width, 1731)
      |> assign(:page_image_height, 909)
      |> assign(:recently_active, StatementQueries.get_recently_active_statements(limit: 5))
      |> assign(
        :can_create_statement?,
        Pnyx.Accounts.Permissions.can_create_statement?(socket.assigns.current_user)
      )
      |> assign_new_questions(1)

    {:noreply, socket}
  end

  @impl true
  def handle_event("load-more", _, socket) do
    if socket.assigns.has_more_cards do
      {:noreply, assign_cards(socket, socket.assigns.page + 1)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("load-more-questions", _, socket) do
    if socket.assigns.has_more_questions do
      {:noreply, assign_new_questions(socket, socket.assigns.new_questions_page + 1)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:put_flash, kind, msg}, socket) do
    socket =
      socket
      |> clear_flash()
      |> put_flash(kind, msg)

    {:noreply, socket}
  end

  def handle_info(_, socket), do: {:noreply, socket}

  defp assign_cards(socket, page) do
    %{:per_page => per_page} = socket.assigns
    offset = (page - 1) * per_page

    cards =
      StatementQueries.get_newest_opinion_cards(
        offset: offset,
        limit: per_page,
        order_by: :added
      )

    # A card renders its question and the author of its vote. A card whose
    # vote was removed between the feed query and its load is dropped
    # rather than rendered into a crash.
    cards = Enum.reject(cards, &is_nil(&1.statement) or is_nil(&1.vote))

    if cards == [] do
      assign(socket, :has_more_cards, false)
    else
      author_ids = cards |> Enum.map(& &1.vote.author_id) |> Enum.uniq()

      author_votes =
        Votes.list_recent_votes_by_author_ids(author_ids, limit: @author_votes_limit + 1)

      socket
      |> assign(:cards, socket.assigns.cards ++ cards)
      |> assign(:author_votes, Map.merge(socket.assigns.author_votes, author_votes))
      |> assign(:page, page)
      |> assign(:has_more_cards, length(cards) == per_page)
    end
  end

  defp assign_new_questions(socket, page) do
    offset = (page - 1) * @new_questions_per_page

    questions =
      StatementQueries.get_newest_statements(
        offset: offset,
        limit: @new_questions_per_page + 1
      )

    has_more = length(questions) > @new_questions_per_page

    socket
    |> assign(
      :new_questions,
      socket.assigns.new_questions ++ Enum.take(questions, @new_questions_per_page)
    )
    |> assign(:new_questions_page, page)
    |> assign(:has_more_questions, has_more)
  end

  @doc """
  Splits the loaded cards into date groups ("Today", "Yesterday", ...) so the
  feed renders as a timeline. Cards already arrive sorted by added date.
  """
  def date_groups(cards, _feed_order \\ :added) do
    DateGroup.group(cards, &card_date/1)
  end

  defp card_date(%{vote: %{opinion: %Opinion{inserted_at: inserted_at}}}),
    do: inserted_at_date(inserted_at)

  defp card_date(_card), do: nil

  defp inserted_at_date(%DateTime{} = datetime), do: DateTime.to_date(datetime)
  defp inserted_at_date(%NaiveDateTime{} = datetime), do: NaiveDateTime.to_date(datetime)
  defp inserted_at_date(_datetime), do: nil

  defp author_votes(author_votes_by_id, author_id, statement_id) do
    author_votes_by_id
    |> Map.get(author_id, [])
    |> Enum.reject(&(&1.statement_id == statement_id))
    |> Enum.take(@author_votes_limit)
  end

  defp author_name(%{name: name}) when is_binary(name) and name != "", do: name

  defp author_name(_author), do: "Anonymous"

  defp answer_badge(answer) do
    base_classes =
      "shrink-0 inline-flex items-center rounded-full px-2 py-0.5 text-xs font-semibold"

    color_classes =
      case answer do
        :for -> "bg-green-100 text-green-800"
        :against -> "bg-red-100 text-red-800"
        :abstain -> "bg-blue-100 text-blue-800"
        _ -> "bg-gray-100 text-gray-800"
      end

    "#{base_classes} #{color_classes}"
  end

  defp answer_label(:for), do: "For"
  defp answer_label(:against), do: "Against"
  defp answer_label(:abstain), do: "Abstain"
  defp answer_label(answer), do: answer

  defp votes_label(1), do: "1 vote"
  defp votes_label(count) when is_integer(count), do: "#{count} votes"

  defp last_activity(nil), do: ""
  defp last_activity(datetime), do: TimeAgo.short_time(datetime)

  defp current_user_delegation_ids(nil), do: []

  defp current_user_delegation_ids(current_user) do
    Delegations.delegate_ids_by_deleguee_id(current_user.author_id)
  end

  defdelegate author_path(author), to: PnyxWeb.SEO, as: :author_path
end
