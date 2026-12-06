defmodule PnyxWeb.StatementController do
  use PnyxWeb, :controller

  alias Pnyx.Statements
  alias Pnyx.Statements.QuotesCsv

  # Owner ruling 2026-12-05: the download is reached by the
  # question's public number, /question/<public_number>/quotes.csv. The
  # old readable form is redirected permanently by legacy_link/2.
  def quotes_csv(conn, %{"id" => id}) do
    statement = Statements.get_by_identifier!(id)

    conn
    |> put_resp_header("cache-control", "no-store")
    |> send_download({:binary, QuotesCsv.generate(statement)},
      filename: "pnyx-question-#{statement.public_number}-#{timestamp()}.csv",
      content_type: "text/csv"
    )
  end

  @doc """
  Keeps old readable question links working for the life of the instance
  (owner ruling 2026-12-05).

  A question is reached by its public number,
  `/question/<public_number>`. A request in the older readable form
  resolves the stored slug and answers with a permanent redirect (301) to
  that address:

    * `/p/<slug>`, with any trailing segment such as `/edit`,
      `/show/edit` or `/quotes.csv`
    * `/v/<slug>`

  The internal row number is not an address (owner ruling 2026-12-05: old
  links need not keep working), so `/p/<number>` answers 404 like any
  unknown value, as does a slug that matches no question. The routes sit
  before the login wall, so a logged-out visitor follows the redirect.
  """

  def legacy_link(conn, %{"path" => [segment | rest]}) do
    redirect_to_question(conn, segment, rest)
  end

  def legacy_link(conn, %{"slug" => slug}) do
    redirect_to_question(conn, slug, [])
  end

  def legacy_new(conn, _params) do
    conn
    |> put_status(:moved_permanently)
    |> redirect(to: ~p"/question/new")
  end

  defp redirect_to_question(conn, slug, rest) do
    statement = Statements.get_by!(slug: slug)

    path = Path.join("/question/#{statement.public_number}", Enum.join(rest, "/"))

    conn
    |> put_status(:moved_permanently)
    |> redirect(to: path)
  end

  defp timestamp, do: Calendar.strftime(DateTime.utc_now(), "%Y%m%d-%H%M%S")
end
