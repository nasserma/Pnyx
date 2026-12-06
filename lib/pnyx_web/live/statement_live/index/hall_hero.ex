defmodule PnyxWeb.StatementLive.Index.HallHero do
  @moduledoc """
  Topic-hub intro for hall pages: H1, description, stats and top-author
  links, plus CollectionPage JSON-LD, so /h/:hall pages rank for
  "expert opinions on {topic}" queries and AI assistants can cite them.
  """
  use Phoenix.Component
  use PnyxWeb, :verified_routes

  import PnyxWeb.SEOComponents

  alias Pnyx.Tools.StringUtils
  alias PnyxWeb.SEO

  attr :hall_name, :string, required: true
  attr :stats, :map, default: nil

  def render(%{stats: nil} = assigns) do
    ~H"""
    <div class="text-center pt-2 pb-4">
      <h1 class="text-2xl font-bold leading-8 text-gray-600">
        Questions on {StringUtils.titleize_hall(@hall_name)}
      </h1>
    </div>
    """
  end

  def render(assigns) do
    ~H"""
    <div class="text-center pt-2 pb-4">
      <.json_ld data={collection_page(@hall_name, @stats)} />
      <div class="leading-8 text-gray-600">
        <h1 class="text-2xl font-bold">
          Questions on {StringUtils.titleize_hall(@hall_name)}
        </h1>
        <p class="text-lg">{intro(@hall_name, @stats)}</p>
        <.summary stats={@stats} />
      </div>
    </div>
    """
  end

  @doc """
  Hero for the home feed (the virtual "all" hall), where the headline names
  the topics we cover instead of a single hall.
  """
  attr :stats, :map, default: nil

  def home(assigns) do
    ~H"""
    <div class="text-center pt-2 pb-4">
      <div class="leading-8 text-gray-600">
        <h1 class="text-2xl font-bold">
          Where the organization stands
        </h1>
        <p class="text-lg">{home_intro(@stats)}</p>
        <.summary stats={@stats} show_counts={false} />
      </div>
    </div>
    """
  end

  attr :stats, :map, required: true
  attr :show_counts, :boolean, default: true

  def summary(%{stats: nil} = assigns) do
    ~H"""
    """
  end

  def summary(assigns) do
    ~H"""
    <p :if={@show_counts} id="site-intro-stats" class="text-sm text-gray-500">
      {@stats.statement_count} open {plural(@stats.statement_count, "question")}
    </p>
    """
  end

  defp collection_page(hall_name, stats) do
    statement_urls = Enum.map(stats.statements, &url(~p"/question/#{&1.public_number}"))
    SEO.collection_page(hall_name, intro(hall_name, stats), statement_urls)
  end

  defp intro(hall_name, stats) do
    stats.hall.description ||
      "Questions members are voting on in #{StringUtils.titleize_hall(hall_name)}."
  end

  defp home_intro(nil), do: "Compare arguments, vote directly, or delegate your vote."

  defp home_intro(stats) do
    "#{stats.statement_count} open questions. Compare arguments, vote directly, or delegate your vote."
  end

  defp plural(1, word), do: word
  defp plural(_, word), do: word <> "s"
end
