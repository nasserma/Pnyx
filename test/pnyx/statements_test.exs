defmodule Pnyx.StatementsTest do
  use Pnyx.DataCase
  use Oban.Testing, repo: Pnyx.Repo

  alias Pnyx.Statements
  import Pnyx.AccountsFixtures

  describe "statements" do
    alias Pnyx.Statements.Statement

    import Pnyx.StatementsFixtures

    @invalid_attrs %{title: nil}

    test "list_statements/0 returns all statements" do
      statement = statement_fixture()
      assert Pnyx.Repo.preload(Statements.list_statements(), :halls) == [statement]
    end

    test "get_statement!/1 returns the statement with given id" do
      statement = statement_fixture()
      assert Statements.get_statement!(statement.id, preload: [:halls]) == statement
    end

    test "create_statement/1 with valid data creates a statement" do
      valid_attrs = %{title: "some title"}

      assert {:ok, %Statement{} = statement} = Statements.create_statement(valid_attrs)
      assert statement.title == "some title"
    end

    test "create_statement/1 with invalid data returns error changeset" do
      assert {:error, %Ecto.Changeset{}} = Statements.create_statement(@invalid_attrs)
    end

    test "statement URLs are optional, trimmed, persisted, and clearable" do
      statement = statement_fixture()
      assert is_nil(statement.url)

      for url <- ["https://ai-2040.com/", "http://example.com/plan?year=2040#details"] do
        assert {:ok, updated} = Statements.update_statement(statement, %{url: "  #{url}  "})
        assert Statements.get_statement!(statement.id).url == url

        for blank <- ["", "   ", nil] do
          assert {:ok, cleared} = Statements.update_statement(updated, %{url: blank})
          assert is_nil(cleared.url)
          assert is_nil(Statements.get_statement!(statement.id).url)
        end
      end
    end

    test "rejects URLs without an HTTP or HTTPS scheme and host" do
      statement = statement_fixture()

      for url <- [
            "javascript:alert(1)",
            "ftp://example.com/",
            "//example.com/",
            "example.com",
            "https://",
            "https:///plan",
            "https://example .com/"
          ] do
        assert {:error, changeset} = Statements.update_statement(statement, %{url: url})
        assert "must be a valid HTTP or HTTPS URL" in errors_on(changeset).url
      end

      assert is_nil(Statements.get_statement!(statement.id).url)
    end

    test "create_statement/1 does not enqueue a quote job automatically" do
      user = admin_fixture()

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, %Statement{} = _statement} =
                 Statements.create_statement(%{title: "Auto quote me", user_id: user.id})

        refute_enqueued(worker: Pnyx.Workers.QuotatorWorker)
      end)
    end

    test "update_statement/2 with valid data updates the statement" do
      statement = statement_fixture()
      update_attrs = %{title: "some updated title"}

      assert {:ok, %Statement{} = statement} =
               Statements.update_statement(statement, update_attrs)

      assert statement.title == "some updated title"
    end

    test "update_statement/2 with invalid data returns error changeset" do
      statement = statement_fixture()
      assert {:error, %Ecto.Changeset{}} = Statements.update_statement(statement, @invalid_attrs)
      assert statement == Statements.get_statement!(statement.id, preload: [:halls])
    end

    test "delete_statement/1 deletes the statement" do
      statement = statement_fixture()
      assert {:ok, %Statement{}} = Statements.delete_statement(statement)
      assert_raise Ecto.NoResultsError, fn -> Statements.get_statement!(statement.id) end
    end

    test "change_statement/1 returns a statement changeset" do
      statement = statement_fixture()
      assert %Ecto.Changeset{} = Statements.change_statement(statement)
    end

    test "create_statement/1 gives the question a nine-digit public number" do
      assert {:ok, %Statement{} = statement} =
               Statements.create_statement(%{title: "Build a CERN for AI"})

      assert statement.slug == nil
      assert is_integer(statement.id)
      assert is_integer(statement.public_number)
      assert statement.public_number >= 100_000_000
      assert statement.public_number <= 999_999_999
      assert statement.public_number != statement.id
    end

    test "the public number is unique across questions" do
      {:ok, first} = Statements.create_statement(%{title: "First question"})

      changeset =
        %Statement{}
        |> Statement.changeset(%{title: "Second question"})
        |> Ecto.Changeset.put_change(:public_number, first.public_number)
        |> Ecto.Changeset.put_change(
          :voting_closes_at,
          DateTime.utc_now() |> DateTime.add(14, :day) |> DateTime.truncate(:second)
        )

      assert {:error, changeset} = Pnyx.Repo.insert(changeset)
      assert {"has already been taken", _} = changeset.errors[:public_number]
    end

    test "create_statement/1 ignores a slug passed in the attributes" do
      assert {:ok, %Statement{} = statement} =
               Statements.create_statement(%{title: "Build a CERN for AI", slug: "build-cern-ai"})

      assert statement.slug == nil
    end

    test "get_by_identifier!/1 finds the question by the public number of its link" do
      statement = statement_fixture()

      assert Statements.get_by_identifier!(to_string(statement.public_number)).id ==
               statement.id

      assert Statements.get_by_identifier!(statement.public_number).id == statement.id
    end

    test "get_by_identifier!/1 raises for a value that is not a stored public number" do
      assert_raise Ecto.NoResultsError, fn ->
        Statements.get_by_identifier!("not-a-number")
      end

      assert_raise Ecto.NoResultsError, fn -> Statements.get_by_identifier!("999_999_999") end
    end

    test "get_by_identifier!/1 accepts exactly nine digits and nothing else" do
      statement = statement_fixture()
      number = to_string(statement.public_number)

      # A leading zero and a plus sign name no question, even when the
      # digits after them are right.
      assert_raise Ecto.NoResultsError, fn ->
        Statements.get_by_identifier!("0" <> String.slice(number, 1, 8))
      end

      assert_raise Ecto.NoResultsError, fn ->
        Statements.get_by_identifier!("+" <> number)
      end

      # Eight digits, ten digits, and a number far beyond the column's range
      # are all a not-found value, never a database error.
      for value <- [
            String.slice(number, 1, 8),
            number <> "0",
            "123456789012345678901234567890",
            "99999999999999999999"
          ] do
        assert_raise Ecto.NoResultsError, fn -> Statements.get_by_identifier!(value) end
      end
    end

    test "the title rule matches the 255-character column" do
      assert {:ok, %Statement{} = longest} =
               Statements.create_statement(%{title: String.duplicate("a", 255)})

      assert String.length(longest.title) == 255

      assert {:error, changeset} =
               Statements.create_statement(%{title: String.duplicate("b", 256)})

      assert errors_on(changeset).title
      assert Statements.get_by(title: String.duplicate("b", 256)) == nil
    end

    test "update_statement/2 leaves a stored slug untouched and accepts no new one" do
      statement = statement_fixture() |> store_slug("original-slug")

      assert {:ok, %Statement{} = updated} =
               Statements.update_statement(statement, %{title: "Updated title"})

      assert updated.slug == "original-slug"

      fresh = statement_fixture(%{title: "A fresh question"})

      assert {:ok, %Statement{} = updated} =
               Statements.update_statement(fresh, %{slug: "typed-by-hand"})

      assert updated.slug == nil
    end
  end

  describe "authorship" do
    import Pnyx.StatementsFixtures

    test "an edit by someone other than the author is refused and the row stays" do
      author = user_fixture()
      other = user_fixture()
      statement = statement_fixture(%{user_id: author.id})

      assert {:error, :forbidden} =
               Statements.update_statement(statement, %{title: "Hijacked title"}, other)

      stored = Statements.get_statement!(statement.id)
      assert stored.title == statement.title
      assert stored.user_id == author.id
      assert is_nil(stored.url)
    end

    test "a delete by someone other than the author is refused" do
      author = user_fixture()
      other = user_fixture()
      statement = statement_fixture(%{user_id: author.id})

      assert {:error, :forbidden} = Statements.delete_statement(statement, other)
      assert Statements.get_statement!(statement.id).id == statement.id
    end

    test "an edit cannot move the question to another member" do
      author = user_fixture()
      other = user_fixture()
      statement = statement_fixture(%{user_id: author.id})

      assert {:ok, updated} =
               Statements.update_statement(
                 statement,
                 %{url: "https://example.com/", user_id: other.id},
                 author
               )

      assert updated.user_id == author.id
      assert Statements.get_statement!(statement.id).user_id == author.id
    end

    test "creation takes the author from the acting member, never from the params" do
      member = user_fixture()
      other = user_fixture()

      assert {:ok, created} =
               Statements.create_statement(
                 %{title: "Who authored this one?", user_id: other.id},
                 member
               )

      assert created.user_id == member.id
      assert Statements.get_statement!(created.id).user_id == member.id
    end
  end
end
