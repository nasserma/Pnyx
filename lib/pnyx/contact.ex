defmodule Pnyx.Contact do
  @moduledoc """
  Validates and delivers messages submitted through the contact form.

  Delivery is configured-or-refuse. The recipient address comes from the
  `:contact_email` app env, wired from `ORCID_MAIL` (`CONTACT_EMAIL` is
  accepted as a legacy alias). When no address is configured, `deliver/1`
  returns `{:error, :unconfigured}` and no mail is built or sent; the
  contact surface renders a visible notice instead of claiming a message
  was sent.
  """

  use Ecto.Schema

  import Ecto.Changeset
  import Swoosh.Email

  require Logger

  alias Pnyx.Mailer

  # From-header fallback for mail that is NOT the contact form (confirmation
  # codes). The contact form never sends with it: deliver/1 refuses when
  # unconfigured, so no member-facing message ever claims delivery without a
  # real inbox.
  @nonroutable_sender "noreply@localhost"

  @primary_key false
  embedded_schema do
    field :name, :string
    field :email, :string
    field :website, :string
    field :subject, :string
    field :body, :string
  end

  @fields ~w(name email website subject body)a
  @required_fields ~w(name email body)a

  def changeset(contact, attrs \\ %{}) do
    contact
    |> cast(attrs, @fields)
    |> validate_required(@required_fields)
    |> validate_format(:email, ~r/\A[^\s]+@[^\s]+\z/,
      message: "must have the @ sign and no spaces"
    )
    |> validate_format(:website, ~r/\Ahttps?:\/\/[^\s]+\z/,
      message: "must be a valid http or https URL"
    )
    |> validate_format(:name, ~r/\A[^\r\n]+\z/, message: "must be on one line")
    |> validate_format(:subject, ~r/\A[^\r\n]+\z/, message: "must be on one line")
    |> validate_length(:name, max: 100)
    |> validate_length(:email, max: 160)
    |> validate_length(:website, max: 500)
    |> validate_length(:subject, max: 200)
    |> validate_length(:body, max: 10_000)
  end

  def deliver(%__MODULE__{} = contact) do
    case contact_email() do
      nil ->
        {:error, :unconfigured}

      inbox ->
        email =
          new()
          |> to(inbox)
          |> from({"Pnyx", inbox})
          |> reply_to(contact.email)
          |> subject(contact.subject || "Contact form by #{contact.name}")
          |> text_body(
            "Name: #{contact.name}\nEmail: #{contact.email}\nWebsite or social media: #{contact.website || "Not provided"}\n\n#{contact.body}"
          )

        case Mailer.deliver(email) do
          {:ok, metadata} = result ->
            Logger.info("Contact email accepted by mailer: #{inspect(metadata)}")
            result

          {:error, reason} = result ->
            Logger.error("Contact email delivery failed: #{Mailer.redact_error(reason)}")
            result
        end
    end
  end

  @doc """
  Address that receives messages submitted through the contact form, or
  `nil` when the instance has not configured an inbox.
  """
  def contact_email do
    case Application.get_env(:pnyx, :contact_email) do
      v when is_binary(v) and v != "" -> v
      _ -> nil
    end
  end

  @doc """
  True only when a real inbox is configured. Gates delivery and drives the
  contact surface's unconfigured notice.
  """
  def configured?, do: contact_email() != nil

  @doc """
  Address used in the `From:` header of outgoing mail.

  Falls back to a non-routable placeholder so confirmation mail always has
  a header; the contact form refuses delivery rather than send from it.
  """
  def sender_address, do: contact_email() || @nonroutable_sender
end
