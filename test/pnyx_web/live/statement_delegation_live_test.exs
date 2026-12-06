defmodule PnyxWeb.StatementDelegationLiveTest do
  @moduledoc """
  Lane D D4 (2026-10-03): the question-scoped delegation UI on the statement
  page.

  Covers the UI-facing paths that differ from the D1 context tests:
  delegating on ONE question writes a scoped row and leaves the member's
  standing (global) delegation list untouched; the scoped badge is
  copy-distinct from the standing badge (both shown when both are held); the
  scoped remove is idempotent; and the `:delegation_enabled` flag hides the
  control AND refuses the write. Plus the admin-only "Add quotes manually"
  button.

  `async: false` (ConnCase default): the flag test toggles a global
  application-env flag, mirroring DelegationDisabledTest.
  """

  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.AuthorsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.VotesFixtures
  import Ecto.Query

  alias Pnyx.Delegations
  alias Pnyx.Delegations.Delegation
  alias Pnyx.Opinions
  alias Pnyx.Repo
  alias PnyxWeb.StatementLive.Show, as: StatementShow

  defp set_flag(value) do
    Application.put_env(
      :pnyx,
      :feature_flags,
      Map.put(Application.get_env(:pnyx, :feature_flags, %{}), :delegation_enabled, value)
    )
  end

  # A bare socket carries only what a flag-off handler touch would need; the
  # guards short-circuit before any socket function runs.
  defp plain_socket(assigns), do: %{assigns: Map.put(assigns, :__changed__, %{})}

  # A vote-with-opinion by `author` on `statement`, so the vote card renders
  # for that author (show.html.heex passes the opinion's author to the card).
  defp vote_with_opinion(statement, author) do
    opinion = opinion_fixture(%{author_id: author.id})
    {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement.id)

    vote_fixture(%{
      statement_id: statement.id,
      author_id: author.id,
      opinion_id: opinion.id,
      answer: :for
    })
  end



  # PER-QUESTION DELEGATION RETIRED (owner ruling 2026-10-13): delegation is
  # standing-only; the question-by-question override is the member's own
  # direct vote. The statement page carries no delegation control, no scoped
  # picker/badge/remove — this module's former describe blocks tested the
  # retired surface and are gone. Standing delegation behavior is covered in
  # delegations_live_test.exs (profile section), delegation_weights / tally
  # / disabled suites, and statement_live_test.exs.

  test "the statement page renders no scoped delegation control", %{conn: conn} do
    current_user = user_fixture()
    conn = log_in_user(conn, current_user)
    statement = statement_fixture()

    {:ok, _view, html} = live(conn, ~p"/question/#{statement.public_number}")

    refute html =~ "Delegating (this question)"
    refute html =~ "Delegate for this question"
  end
end
