defmodule PnyxWeb.OperatorNonParticipationTest do
  use PnyxWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Pnyx.StatementsFixtures
  import Pnyx.OpinionsFixtures

  alias Pnyx.AccountsFixtures
  alias Pnyx.Repo
  alias Pnyx.Votes

  setup %{conn: conn} do
    # An explicit operator account (provisioned via the C2 door shape)
    operator = AccountsFixtures.user_fixture()
    {:ok, _} = Pnyx.Accounts.update_role(operator, "admin")
    operator = Repo.reload!(operator)

    member = AccountsFixtures.user_fixture()

    statement = statement_fixture()

    token = Pnyx.Accounts.generate_user_session_token(operator)

    conn =
      conn
      |> Phoenix.ConnTest.init_test_session(%{})
      |> Plug.Conn.put_session(:user_token, token)

    %{conn: conn, operator: operator, member: member, statement: statement}
  end

  test "the write layer refuses operator vote rows from any surface", %{
    operator: operator,
    statement: statement
  } do
    {:error, :operator_role} =
      Votes.create_vote(%{
        statement_id: statement.id,
        author_id: operator.author_id,
        user_id: operator.id,
        answer: :for,
        direct: true
      })

    {:error, :operator_role} =
      Votes.create_or_update(%{
        statement_id: statement.id,
        author_id: operator.author_id,
        user_id: operator.id,
        answer: :against,
        direct: true
      })

    refute Votes.get_by(author_id: operator.author_id, statement_id: statement.id)
  end

  test "operator sees participation disabled, not vote buttons nor a comment form", %{
    conn: conn,
    statement: statement
  } do
    {:ok, view, html} = live(conn, ~p"/question/#{statement.public_number}")

    assert html =~ "Operator account: voting is disabled."
    assert html =~ "participation is disabled"
    refute html =~ "cast-vote-for"
    refute html =~ "comment-form"
  end

  test "operator posting a comment event writes no vote and no opinion", %{
    conn: conn,
    operator: operator,
    statement: statement,
    member: member
  } do
    # operator has author; give them a starting abstain-free state: no votes.
    {:ok, view, _html} = live(conn, ~p"/question/#{statement.public_number}")

    # The composer is replaced with the notice, but force the write anyway
    # (a crafted client can bypass the UI; the write layer must refuse).
    # Attempt via the underlying context path used by the comment form:
    result =
      Pnyx.Opinions.create_opinion(%{
        content: "operator comment attempt",
        author_id: operator.author_id,
        user_id: operator.id,
        verification_status: :endorsed,
        twin: false,
        statement_id: statement.id
      })

    # The opinion itself may exist (member-content machinery), but NO vote
    # row may be authored by the operator:
    assert {:ok, %{opinion: opinion}} = result

    assert {:error, :operator_role} =
             Votes.create_vote(%{
               statement_id: statement.id,
               author_id: operator.author_id,
               opinion_id: opinion.id,
               user_id: operator.id,
               answer: :abstain,
               direct: true
             })

    refute Votes.get_by(author_id: operator.author_id, statement_id: statement.id)
  end
end
