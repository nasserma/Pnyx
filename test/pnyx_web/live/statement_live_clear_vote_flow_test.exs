defmodule PnyxWeb.StatementLive.ClearVoteFlowTest do
  use PnyxWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Pnyx.StatementsFixtures
  import Pnyx.OpinionsFixtures

  alias Pnyx.AccountsFixtures
  alias Pnyx.Repo
  alias Pnyx.Votes

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture()
    {:ok, _} = Pnyx.Accounts.update_role(user, "user")
    user = Repo.reload!(user)

    statement = statement_fixture()

    opinion =
      opinion_fixture(%{
        content: "My test position",
        author_id: user.author_id,
        user_id: user.id,
        verification_status: :endorsed
      })

    {:ok, _} =
      Votes.create_vote(%{
        statement_id: statement.id,
        author_id: user.author_id,
        opinion_id: opinion.id,
        answer: :for,
        direct: true,
        user_id: user.id
      })

    token = Pnyx.Accounts.generate_user_session_token(user)

    conn =
      conn
      |> Phoenix.ConnTest.init_test_session(%{})
      |> Plug.Conn.put_session(:user_token, token)

    %{conn: conn, user: user, statement: statement, opinion: opinion}
  end

  # Semantics (verified against the schema): a comment IS a vote row's
  # opinion; votes.opinion_id has ON DELETE CASCADE, so deleting the comment
  # deletes the whole vote+comment row. "Delete" therefore clears the
  # position entirely, and the flash says so.
  test "deleting the comment clears the whole position (vote row cascaded)", %{
    conn: conn,
    statement: statement,
    user: user
  } do
    {:ok, view, html} = live(conn, ~p"/question/#{statement.public_number}")

    assert html =~ "Clear"
    assert html =~ "My test position"

    view
    |> element(~s(a[phx-click="delete-comment"]))
    |> render_click()

    html = render(view)

    refute Votes.get_by(author_id: user.author_id, statement_id: statement.id)
    assert html =~ "Your position has been cleared"

    # With no vote of their own, no Clear button renders; the member can vote again.
    refute html =~ "Clear"
  end
end
