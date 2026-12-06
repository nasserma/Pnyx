defmodule Pnyx.AccountsEmailChoicesTest do
  @moduledoc """
  The member's three email choices (owner ruling 2026-12-06,
  review/emailDigestDesign-2026-12-06.md, part 1): the frequency, the
  open-question lists, and whether ended questions are included.
  """

  use Pnyx.DataCase

  alias Pnyx.Accounts
  alias Pnyx.Accounts.User

  import Pnyx.AccountsFixtures

  defp stored(user), do: Repo.get!(User, user.id)

  describe "the stored defaults" do
    test "a new member has no email, both lists and ended questions included" do
      user = user_fixture()

      assert user.email_frequency == "none"
      assert user.email_open_question_lists == "both"
      assert user.email_include_ended_questions == true

      row = stored(user)
      assert row.email_frequency == "none"
      assert row.email_open_question_lists == "both"
      assert row.email_include_ended_questions == true
    end

    test "the allowed sets are the ones of the design" do
      assert User.email_frequency_choices() == ["none", "daily", "weekly", "biweekly"]
      assert User.open_question_list_choices() == ["activity", "closing_date", "both"]
    end
  end

  describe "update_email_choices/2" do
    test "stores the three choices and they read back from the row" do
      user = user_fixture()

      assert {:ok, updated} =
               Accounts.update_email_choices(user, %{
                 "email_frequency" => "biweekly",
                 "email_open_question_lists" => "closing_date",
                 "email_include_ended_questions" => false
               })

      assert updated.email_frequency == "biweekly"
      assert updated.email_open_question_lists == "closing_date"
      assert updated.email_include_ended_questions == false

      row = stored(user)
      assert row.email_frequency == "biweekly"
      assert row.email_open_question_lists == "closing_date"
      assert row.email_include_ended_questions == false
    end

    test "a value written as a string reads as yes or no" do
      user = user_fixture()

      assert {:ok, _} =
               Accounts.update_email_choices(user, %{"email_include_ended_questions" => "false"})

      refute stored(user).email_include_ended_questions
    end

    test "an absent attribute keeps its stored value" do
      user = user_fixture()
      {:ok, _} = Accounts.update_email_choices(user, %{"email_frequency" => "weekly"})

      assert {:ok, _} =
               Accounts.update_email_choices(user, %{"email_open_question_lists" => "activity"})

      row = stored(user)
      assert row.email_frequency == "weekly"
      assert row.email_open_question_lists == "activity"
      assert row.email_include_ended_questions == true
    end

    test "a frequency outside the allowed set is refused and nothing is written" do
      user = user_fixture()
      {:ok, _} = Accounts.update_email_choices(user, %{"email_frequency" => "weekly"})

      assert {:error, %Ecto.Changeset{} = changeset} =
               Accounts.update_email_choices(user, %{
                 "email_frequency" => "hourly",
                 "email_open_question_lists" => "activity"
               })

      assert {"is invalid", _} = Keyword.fetch!(changeset.errors, :email_frequency)
      assert stored(user).email_frequency == "weekly"
      assert stored(user).email_open_question_lists == "both"
    end

    test "a list choice outside the allowed set is refused and nothing is written" do
      user = user_fixture()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Accounts.update_email_choices(user, %{
                 "email_open_question_lists" => "newest",
                 "email_frequency" => "daily"
               })

      assert {"is invalid", _} = Keyword.fetch!(changeset.errors, :email_open_question_lists)
      assert stored(user).email_open_question_lists == "both"
      assert stored(user).email_frequency == "none"
    end

    test "an ended-questions value that is not yes or no is refused and nothing is written" do
      user = user_fixture()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Accounts.update_email_choices(user, %{
                 "email_include_ended_questions" => "maybe"
               })

      assert Keyword.has_key?(changeset.errors, :email_include_ended_questions)
      assert stored(user).email_include_ended_questions == true
    end

    test "a choice is written on the stored row, not on the caller's stale struct" do
      user = user_fixture()
      {:ok, _} = Accounts.update_email_choices(user, %{"email_frequency" => "biweekly"})

      # The caller still holds the struct from before the biweekly save and
      # sends only the list choice: the frequency on the row stays biweekly.
      assert {:ok, _} =
               Accounts.update_email_choices(user, %{"email_open_question_lists" => "activity"})

      row = stored(user)
      assert row.email_frequency == "biweekly"
      assert row.email_open_question_lists == "activity"
    end
  end

  describe "list_members_with_email_frequency/1" do
    test "lists only the members with that frequency, oldest account first" do
      silent = user_fixture()
      daily_one = user_fixture()
      daily_two = user_fixture()
      weekly = user_fixture()

      {:ok, _} = Accounts.update_email_choices(daily_one, %{"email_frequency" => "daily"})
      {:ok, _} = Accounts.update_email_choices(daily_two, %{"email_frequency" => "daily"})
      {:ok, _} = Accounts.update_email_choices(weekly, %{"email_frequency" => "weekly"})

      daily_ids = Enum.map(Accounts.list_members_with_email_frequency("daily"), & &1.id)
      assert daily_ids == [daily_one.id, daily_two.id]
      refute silent.id in daily_ids

      assert Enum.map(Accounts.list_members_with_email_frequency("weekly"), & &1.id) == [weekly.id]
      assert Accounts.list_members_with_email_frequency("biweekly") == []
    end

    test "none is not a frequency to list members for: it would return every member who never chose" do
      user_fixture()

      assert_raise ArgumentError, ~r/none/, fn ->
        Accounts.list_members_with_email_frequency("none")
      end
    end

    test "an unknown frequency raises" do
      assert_raise ArgumentError, ~r/hourly/, fn ->
        Accounts.list_members_with_email_frequency("hourly")
      end
    end
  end
end
