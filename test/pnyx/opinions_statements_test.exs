defmodule Pnyx.OpinionsStatementsTest do
  use Pnyx.DataCase
  use Oban.Testing, repo: Pnyx.Repo

  import Pnyx.AccountsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures

  alias Pnyx.OpinionsStatements
  alias Pnyx.Verifications

  describe "create_opinion_statement/1" do
    test "refuses a question that is not open when its id arrives as text" do
      member = user_fixture()
      statement = statement_fixture() |> close_statement_fixture()

      opinion =
        opinion_fixture(%{
          author_id: member.author_id,
          user_id: member.id,
          twin: false,
          verification_status: :endorsed
        })

      assert {:error, :voting_closed} =
               OpinionsStatements.create_opinion_statement(%{
                 "opinion_id" => opinion.id,
                 "statement_id" => "#{statement.id}",
                 "user_id" => member.id
               })

      assert OpinionsStatements.get_opinion_statement(opinion.id, statement.id) == nil
    end
  end
end
