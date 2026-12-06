defmodule PnyxWeb.AuthorLiveEmailAccountTest do
  @moduledoc """
  The Email and account section of the member's own profile page (design
  of record, review/emailDigestDesign-2026-12-06.md, parts 1 and 4): the
  choices are saved and shown again, the section is absent on another
  member's page, a handler call from another member changes nothing, and
  the change of email address runs through its code on the page.
  """

  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AuthorsFixtures
  import Pnyx.AccountsFixtures

  alias Pnyx.Accounts
  alias Pnyx.Accounts.User
  alias Pnyx.Repo
  alias Phoenix.LiveView.Socket

  # The stored code is a slow salted derivation; keep the page's code
  # request fast with a low iteration count (restored on exit).
  setup do
    previous_iterations = Application.get_env(:pnyx, :confirmation_code_iterations)
    Application.put_env(:pnyx, :confirmation_code_iterations, 1_000)

    on_exit(fn ->
      if is_nil(previous_iterations) do
        Application.delete_env(:pnyx, :confirmation_code_iterations)
      else
        Application.put_env(:pnyx, :confirmation_code_iterations, previous_iterations)
      end
    end)

    author =
      author_fixture(%{twitter_username: "email_#{System.unique_integer([:positive])}"})

    member =
      author
      |> user_fixture_for_author()
      |> confirm_email()

    %{author: author, member: member}
  end

  defp confirm_email(member) do
    {:ok, confirmed} = Accounts.confirm_user_email(member)
    confirmed
  end

  defp stored(member), do: Repo.get!(User, member.id)

  defp own_page(conn, member, author) do
    conn = log_in_user(conn, member)
    live(conn, ~p"/x/#{author.twitter_username}")
  end

  defp unique_email(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}@example.com"

  # The code is read from the mail the page sent, which the test
  # adapter delivers to this process.
  defp code_of_email_to(address) do
    assert_received {:email, %{to: to, text_body: body}}

    assert {_name, ^address} = List.keyfind(to, address, 1)
    [_, code] = Regex.run(~r/code is:\s*(\d{6})/i, body)
    code
  end

  describe "the Email and account section" do
    test "shows on the member's own page with the current address and the choices", %{
      conn: conn,
      author: author,
      member: member
    } do
      {:ok, view, html} = own_page(conn, member, author)

      assert html =~ "Email and account"
      assert has_element?(view, "#email-and-account")
      assert has_element?(view, "[data-testid='current-email']", member.email)
      assert html =~ "No email"
      assert html =~ "Daily"
      assert html =~ "Weekly"
      assert html =~ "Biweekly"

      # The frequency is still No email, so the list choice is not shown.
      refute has_element?(view, "#email-open-questions")
      refute html =~ "By activity"
    end

    test "shows the list choice once a frequency other than No email is chosen", %{
      conn: conn,
      author: author,
      member: member
    } do
      {:ok, view, _html} = own_page(conn, member, author)

      html =
        view
        |> form("#email-choices-form")
        |> render_change(%{"email_choices" => %{"email_frequency" => "weekly"}})

      assert has_element?(view, "#email-open-questions")
      assert html =~ "By activity"
      assert html =~ "By closing date"
      assert html =~ "Both"
      assert html =~ "Yes"
      assert html =~ "No"

      # A radio for each frequency and each list is on the page.
      assert has_element?(view, "input[name='email_choices[email_frequency]']")
      assert has_element?(view, "input[name='email_choices[email_open_question_lists]']")

      # Back to No email hides it again, and nothing has been saved yet.
      view
      |> form("#email-choices-form")
      |> render_change(%{"email_choices" => %{"email_frequency" => "none"}})

      refute has_element?(view, "#email-open-questions")
      assert stored(member).email_frequency == "none"
    end

    test "is absent on another member's page", %{conn: conn, author: author} do
      other = user_fixture()
      conn = log_in_user(conn, other)

      {:ok, view, html} = live(conn, ~p"/x/#{author.twitter_username}")

      refute html =~ "Email and account"
      refute has_element?(view, "#email-and-account")
      refute has_element?(view, "#email-choices-form")
    end

    test "a signed-out visit never reaches the page", %{conn: conn, author: author} do
      # The router sends a signed-out visit to sign in first, so there is
      # no page for the section to show on.
      result = live(conn, ~p"/x/#{author.twitter_username}")
      assert elem(result, 0) == :error
      assert match?({:error, {kind, _opts}} when kind in [:live_redirect, :redirect], result)
    end
  end

  describe "saving the choices on the page" do
    test "the choices are saved, confirmed in one sentence and shown again on reload", %{
      conn: conn,
      author: author,
      member: member
    } do
      {:ok, view, _html} = own_page(conn, member, author)

      view
      |> form("#email-choices-form")
      |> render_change(%{"email_choices" => %{"email_frequency" => "biweekly"}})

      view
      |> form("#email-choices-form")
      |> render_change(%{"email_choices" => %{"email_open_question_lists" => "closing_date"}})

      view
      |> form("#email-choices-form")
      |> render_change(%{
        "email_choices" => %{"email_include_ended_questions" => "false"}
      })

      html =
        view
        |> form("#email-choices-form")
        |> render_submit()

      assert html =~ "Your email settings are saved."

      row = stored(member)
      assert row.email_frequency == "biweekly"
      assert row.email_open_question_lists == "closing_date"
      assert row.email_include_ended_questions == false

      # The saved state is what the page shows again, not the form's.
      {:ok, view, _html} = own_page(conn, member, author)

      assert has_element?(view, "input#email_frequency_biweekly[checked]")
      assert has_element?(view, "input#email_open_question_lists_closing_date[checked]")
      assert has_element?(view, "input#email_include_ended_questions_false[checked]")
      refute has_element?(view, "input#email_frequency_none[checked]")
    end

    test "an invalid value sent to the save handler is refused and the stored choices stay", %{
      member: member
    } do
      socket = handler_socket(member, member)

      assert {:noreply, socket} =
               PnyxWeb.AuthorLive.Show.handle_event(
                 "save-email-choices",
                 %{"email_choices" => %{"email_frequency" => "hourly"}},
                 socket
               )

      assert notice_of(socket) =~ "Some choices are not valid."
      assert stored(member).email_frequency == "none"
    end
  end

  describe "a handler call from a member who is not the page's owner" do
    test "save-email-choices changes nothing and says so", %{member: member} do
      intruder = user_fixture()
      socket = handler_socket(intruder, member)

      assert {:noreply, socket} =
               PnyxWeb.AuthorLive.Show.handle_event(
                 "save-email-choices",
                 %{
                   "email_choices" => %{
                     "email_frequency" => "daily",
                     "email_open_question_lists" => "activity",
                     "email_include_ended_questions" => "false"
                   }
                 },
                 socket
               )

      assert notice_of(socket) =~ "only change email settings on your own profile"

      row = stored(member)
      assert row.email_frequency == "none"
      assert row.email_open_question_lists == "both"
      assert row.email_include_ended_questions == true
      # The caller's own row is untouched as well.
      assert stored(intruder).email_frequency == "none"
    end

    test "request-email-change changes nothing and sends no code", %{
      member: member
    } do
      intruder = user_fixture()
      socket = handler_socket(intruder, member)
      new_email = unique_email("intruder")

      assert {:noreply, socket} =
               PnyxWeb.AuthorLive.Show.handle_event(
                 "request-email-change",
                 %{"email_change" => %{"new_email" => new_email}},
                 socket
               )

      assert notice_of(socket) =~ "only change email settings on your own profile"

      assert stored(member).email == member.email
      refute Accounts.pending_email_change_address(member)
      refute Accounts.pending_email_change_address(intruder)
      refute_received {:email, _}
    end

    test "confirm-email-change changes nothing", %{member: member} do
      {:ok, %{pending_email: pending}} =
        Accounts.request_email_change(member, unique_email("pending"))

      intruder = user_fixture()
      socket = handler_socket(intruder, member)

      assert {:noreply, socket} =
               PnyxWeb.AuthorLive.Show.handle_event(
                 "confirm-email-change",
                 %{"email_change_code" => %{"code" => "000000"}},
                 socket
               )

      assert notice_of(socket) =~ "only change email settings on your own profile"
      assert stored(member).email == member.email
      # The owner's pending change still waits for its own code.
      assert Accounts.pending_email_change_address(member) == pending
    end
  end

  # The handler socket carries what the handlers compare: the signed-in
  # member and the page's member.
  defp handler_socket(current_user, page_member) do
    # The handler is called with a socket that carries the assigns it reads.
    struct(%Socket{},
      assigns: %{
        __changed__: %{},
        current_user: current_user,
        author_user: page_member
      }
    )
  end

  defp notice_of(socket) do
    socket.assigns.email_account_notice.message
  end

  describe "the change of email address on the page" do
    test "the full journey: ask for the code, then confirm the new address", %{
      conn: conn,
      author: author,
      member: member
    } do
      {:ok, view, _html} = own_page(conn, member, author)
      new_email = unique_email("new")

      view
      |> form("#email-change-form")
      |> render_change(%{"email_change" => %{"new_email" => new_email}})

      html =
        view
        |> form("#email-change-form")
        |> render_submit()

      assert html =~ "We sent a six-digit code to #{new_email}"
      assert has_element?(view, "#email-change-code")
      assert has_element?(view, "[data-testid='pending-email']")

      # Until the code is confirmed the stored address is the old one.
      assert stored(member).email == member.email
      assert Accounts.pending_email_change_address(member) == new_email

      code = code_of_email_to(new_email)
      wrong_code = if(code == "000000", do: "111111", else: "000000")

      # A wrong code leaves the address in place and says so.
      html =
        view
        |> form("#email-change-code-form")
        |> render_submit(%{"email_change_code" => %{"code" => wrong_code}})

      assert html =~ "That code is not valid"
      assert stored(member).email == member.email

      html =
        view
        |> form("#email-change-code-form")
        |> render_submit(%{"email_change_code" => %{"code" => code}})

      assert html =~ "Your email address is now #{new_email}."
      refute has_element?(view, "#email-change-code")

      row = stored(member)
      assert row.email == new_email
      assert row.email_confirmed_at == member.email_confirmed_at
      assert row.role == member.role
      assert Accounts.pending_email_change_address(stored(member)) == nil

      # The page shows the new address again after a reload.
      {:ok, view, _html} = own_page(conn, stored(member), author)
      assert has_element?(view, "[data-testid='current-email']", new_email)
    end

    test "an address used by another account is refused in words", %{
      conn: conn,
      author: author,
      member: member
    } do
      other = user_fixture()
      {:ok, view, _html} = own_page(conn, member, author)

      html =
        view
        |> form("#email-change-form", %{"email_change[new_email]" => other.email})
        |> render_submit()

      assert html =~ "That address is already used by another account."
      refute has_element?(view, "#email-change-code")
      assert stored(member).email == member.email
    end

    test "a pending change is still asked for after a reload", %{
      conn: conn,
      author: author,
      member: member
    } do
      {:ok, view, _html} = own_page(conn, member, author)
      new_email = unique_email("later")

      view
      |> form("#email-change-form")
      |> render_change(%{"email_change" => %{"new_email" => new_email}})

      view
      |> form("#email-change-form")
      |> render_submit()

      {:ok, view, html} = own_page(conn, member, author)

      assert html =~ new_email
      assert has_element?(view, "#email-change-code-form")
    end
  end
end
