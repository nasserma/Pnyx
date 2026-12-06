defmodule Pnyx.Accounts.UserNotifier do
  @moduledoc """
  The UserNotifier module.
  """

  import Swoosh.Email
  import Plug.HTML, only: [html_escape: 1]

  require Logger

  alias Pnyx.Mailer
  alias Pnyx.Contact
  alias Pnyx.Accounts.User
  alias Pnyx.Statements.QuestionEmailQueries

  # Delivers the email using the application mailer.
  defp deliver(recipient, subject, text_body_content, html_body_content) do
    new()
    |> to(recipient)
    |> from({"Pnyx", Contact.sender_address()})
    |> subject(subject)
    |> text_body(text_body_content)
    |> html_body(html_body_content)
    |> deliver_built()
  end

  defp deliver_built(%Swoosh.Email{} = email) do
    case Mailer.deliver(email) do
      {:ok, _metadata} ->
        Logger.debug(email)
        # The return contract is {:ok, email}: callers and the account
        # fixtures read the body from the returned struct, not from
        # the adapter's metadata.
        {:ok, email}

      {:error, reason} = failure ->
        # The subject names the mail type; the recipient and body (a one-time
        # code) stay out of the log line.
        Logger.error(
          "Mail not delivered (#{email.subject}): #{Mailer.redact_error(reason)}"
        )

        failure
    end
  end

  def deliver_test do
    # Sweep tail (S6): never ship the upstream maintainer's personal address.
    # Route the test recipient through the instance's configured contact
    # address — the same lookup `deliver/4` already uses for its From header.
    deliver(
      Contact.contact_email(),
      "Test email",
      "Whatever",
      build_html_email("Test email", ["Whatever"], nil, nil)
    )
  end

  defp build_html_email(title, paragraphs, button_label, button_url) do
    paragraph_markup =
      Enum.map_join(paragraphs, "\n", fn
        {:code, code} ->
          text = html_escape_text(code)

          "<p style=\"margin: 24px 0; text-align: center; font-size: 36px; font-weight: 700; letter-spacing: 0.25em; color: #0f172a;\">#{text}</p>"

        paragraph ->
          text = html_escape_text(paragraph)

          "<p style=\"margin: 0 0 16px; font-size: 15px; line-height: 1.6; color: #0f172a;\">#{text}</p>"
      end)

    button_markup =
      case {button_label, button_url} do
        {label, url} when is_binary(label) and is_binary(url) ->
          safe_label = html_escape_text(label)
          safe_url = html_escape_text(url)

          """
          <div style=\"text-align: center; margin: 32px 0;\">
            <a
              href=\"#{safe_url}\"
              style=\"display: inline-block; padding: 14px 28px; background-color: #0f172a; color: #ffffff; text-decoration: none; border-radius: 9999px; font-weight: 600; font-size: 15px;\"
            >#{safe_label}</a>
          </div>
          """

        _ ->
          ""
      end

    safe_title = html_escape_text(title)

    """
    <!DOCTYPE html>
    <html>
      <body style=\"margin: 0; padding: 24px; background-color: #f8fafc; font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif;\">
        <div style=\"max-width: 520px; margin: 0 auto; background-color: #ffffff; border: 1px solid #e2e8f0; border-radius: 16px; padding: 32px; box-shadow: 0 15px 45px rgba(15, 23, 42, 0.08);\">
          <p style=\"margin: 0 0 24px; font-size: 13px; letter-spacing: 0.08em; text-transform: uppercase; color: #94a3b8;\">Pnyx</p>
          <h1 style=\"margin: 0 0 24px; font-size: 22px; color: #0f172a;\">#{safe_title}</h1>
          #{paragraph_markup}
          #{button_markup}
          <p style=\"margin: 32px 0 0; font-size: 13px; color: #64748b;\">— The Pnyx Team</p>
        </div>
        <p style=\"max-width: 520px; margin: 18px auto 0; text-align: center; font-size: 12px; color: #94a3b8;\">
          © #{Date.utc_today().year} Pnyx. All rights reserved.
        </p>
      </body>
    </html>
    """
  end

  defp html_escape_text(text) do
    text
    |> to_string()
    |> html_escape()
    |> IO.iodata_to_binary()
  end

  @doc """
  Deliver instructions to confirm account.
  """
  def deliver_confirmation_instructions(%User{} = user, code) do
    text_body = """
    Hi #{user.email},

    Your six-digit Pnyx confirmation code is: #{code}

    Enter this code on your account completion page within 24 hours to verify your email. If you didn't create an account with us, you can safely ignore this email.
    """

    html_body =
      build_html_email(
        "Confirm your email",
        [
          "Thanks for signing up for Pnyx.",
          "Enter the six-digit code below on your account completion page within 24 hours to confirm your email address.",
          {:code, code}
        ],
        nil,
        nil
      )

    deliver(user.email, "Confirmation instructions", text_body, html_body)
  end

  @doc """
  Delivers the six-digit code that confirms a change of email address.

  The code goes to the NEW address: the member's stored address stays in
  use until the code is confirmed on the profile page (design of record,
  part 4). The wording keeps the `code is:` line the account fixtures
  read.
  """
  def deliver_email_change_code(new_email, code) when is_binary(new_email) and is_binary(code) do
    text_body = """
    Hi #{new_email},

    Your six-digit code is: #{code}

    Enter this code on your Pnyx profile page within 24 hours to confirm this address as your new email address. Until then, your account keeps its current address. If you did not ask to change your Pnyx email address, you can safely ignore this email.
    """

    html_body =
      build_html_email(
        "Confirm your new email address",
        [
          "Someone asked to change the email address of a Pnyx account to this address.",
          "Enter the six-digit code below on your profile page within 24 hours to confirm it. Until then, the account keeps its current address.",
          {:code, code}
        ],
        nil,
        nil
      )

    deliver(new_email, "Confirm your new email address", text_body, html_body)
  end

  @question_email_subject "Questions on Pnyx"
  @first_email_days 14

  @doc """
  Builds the plain text email about questions for a member, from the
  member's own choices (design of record,
  review/emailDigestDesign-2026-12-06.md, parts 1 and 2).

  The open questions appear in the order or orders the member chose: by
  activity, by closing date, or both as two lists. When the member
  includes ended questions, the questions whose voting ended since the
  previous email follow, each with its outcome: the counts for, against
  and abstain, the number of members who took part and the number of
  positions written. No member is named, so an operator's email carries
  the same figures as every member's. Every question carries one link
  to the instance, `/question/<public number>`.

  Options:

    - `:since` - the start of the ended-questions window, a DateTime.
      Absent means fourteen days before `:now`, the window of a first
      email.
    - `:now` - the end of the window and the moment the open questions
      are read, a DateTime. Defaults to the current time.

  Returns `{:ok, email}` or `{:error, :nothing_to_send}` when both
  lists are empty: no email is built then.
  """
  @spec build_question_email(User.t(), keyword()) ::
          {:ok, Swoosh.Email.t()} | {:error, :nothing_to_send}
  def build_question_email(%User{} = user, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now()) |> DateTime.truncate(:second)
    since = Keyword.get(opts, :since) || DateTime.add(now, -@first_email_days, :day)

    open_lists =
      case user.email_open_question_lists do
        "activity" -> [:activity]
        "closing_date" -> [:closing_date]
        _ -> [:activity, :closing_date]
      end
      |> Enum.map(fn order -> {order, QuestionEmailQueries.open_questions(order)} end)

    ended_questions =
      if user.email_include_ended_questions == false,
        do: [],
        else: ended_with_outcome(since, now)

    if Enum.all?(open_lists, fn {_order, questions} -> questions == [] end) and
         ended_questions == [] do
      {:error, :nothing_to_send}
    else
      text = render_question_email(open_lists, ended_questions, since)

      email =
        new()
        |> to(user.email)
        |> from({"Pnyx", Contact.sender_address()})
        |> subject(@question_email_subject)
        |> text_body(text)

      {:ok, email}
    end
  end

  @doc """
  Builds the email about questions with `build_question_email/2` and
  delivers it. Returns `{:ok, email}` when sent, `{:error,
  :nothing_to_send}` when there is nothing to write about, or the
  mailer's `{:error, reason}` when delivery fails.
  """
  @spec deliver_question_email(User.t(), keyword()) ::
          {:ok, Swoosh.Email.t()} | {:error, :nothing_to_send} | {:error, term()}
  def deliver_question_email(%User{} = user, opts \\ []) do
    case build_question_email(user, opts) do
      {:ok, email} -> deliver_built(email)
      {:error, :nothing_to_send} = nothing -> nothing
    end
  end

  defp ended_with_outcome(since, now) do
    questions = QuestionEmailQueries.ended_questions(since, now)
    outcomes = QuestionEmailQueries.outcomes(Enum.map(questions, & &1.id))

    Enum.map(questions, &Map.put(&1, :outcome, outcomes[&1.id]))
  end

  @open_list_headings %{
    activity: "Open questions, most recently active first",
    closing_date: "Open questions, soonest to close first"
  }

  defp render_question_email(open_lists, ended_questions, since) do
    open_sections =
      Enum.map(open_lists, fn {order, questions} ->
        section(@open_list_headings[order], numbered_entries(questions, &open_entry/1))
      end)

    ended_section =
      if ended_questions == [] do
        []
      else
        [
          section(
            "Questions whose voting ended since #{format_date(since)}",
            numbered_entries(ended_questions, &ended_entry/1)
          )
        ]
      end

    footer =
      section(
        "You receive this email because of the email choices on your Pnyx profile, where you can change or stop them.",
        "The Pnyx Team"
      )

    ["Questions on Pnyx" | open_sections ++ ended_section ++ [footer]]
    |> Enum.join("\n\n")
    |> Kernel.<>("\n")
  end

  defp section(heading, body), do: heading <> "\n\n" <> body

  defp numbered_entries([], _entry), do: "There are none right now."

  defp numbered_entries(questions, entry) do
    questions
    |> Enum.with_index(1)
    |> Enum.map_join("\n\n", fn {question, index} -> "#{index}. #{entry.(question)}" end)
  end

  defp open_entry(question) do
    [
      question.title,
      "   Category: #{question.category}",
      "   Voting ends: #{format_date(question.voting_closes_at)}",
      "   #{question_link(question)}"
    ]
    |> Enum.join("\n")
  end

  defp ended_entry(question) do
    outcome = question.outcome

    [
      question.title,
      "   Voting ended: #{format_date(question.voting_closes_at)}",
      "   For: #{outcome.for}",
      "   Against: #{outcome.against}",
      "   Abstain: #{outcome.abstain}",
      "   Members who took part: #{outcome.participants}",
      "   Positions written: #{outcome.positions}",
      "   #{question_link(question)}"
    ]
    |> Enum.join("\n")
  end

  defp question_link(question), do: "#{instance_url()}/question/#{question.public_number}"

  # The instance address a link in an email points at: the configured
  # base URL when the deployment sets one, the endpoint's own URL
  # otherwise.
  defp instance_url do
    case Application.get_env(:pnyx, :base_url) do
      url when is_binary(url) and url != "" -> String.trim_trailing(url, "/")
      _ -> PnyxWeb.Endpoint.url()
    end
  end

  # Dates in the email are UTC: the stored end times are UTC and the
  # instance has no time zone database to render them otherwise.
  defp format_date(%DateTime{} = datetime),
    do: Calendar.strftime(datetime, "%-d %B %Y at %H:%M UTC")

  defp format_date(nil), do: "not set yet"
end
