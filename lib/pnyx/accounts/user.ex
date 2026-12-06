defmodule Pnyx.Accounts.User do
  @moduledoc """
  The User context.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @user_roles ["user", "creator", "moderator", "admin", "spam", "blocked", "waiting_list"]
  @signup_methods ["email", "x", "orcid", "oidc"]

  # The member's email choices (owner ruling 2026-12-06,
  # review/emailDigestDesign-2026-12-06.md, part 1). Every member starts
  # with no email (none), both open-question lists and ended questions
  # included; a member who never chooses is never sent anything.
  @email_frequencies ["none", "daily", "weekly", "biweekly"]
  @email_open_question_lists ["activity", "closing_date", "both"]

  schema "users" do
    field :email, :string
    field :phone_number, :string
    field :password, :string, virtual: true, redact: true
    field :hashed_password, :string, redact: true
    field :name, :string, virtual: true
    field :email_confirmed_at, :naive_datetime
    field :phone_number_confirmed_at, :naive_datetime
    field :phone_verification_prompt_dismissed_at, :naive_datetime
    field :newsletter_subscription_prompt_dismissed_at, :naive_datetime
    field :role, :string, default: "user"
    field :newsletter, :boolean, default: false
    field :signup_method, :string
    field :orcid_id, :string
    field :provider, :string
    field :provider_subject, :string
    field :email_frequency, :string, default: "none"
    field :email_open_question_lists, :string, default: "both"
    field :email_include_ended_questions, :boolean, default: true

    # Owner ruling 2026-12-06: when the last email about questions was
    # sent to this member. nil until a first email goes out; written only
    # after a successful send.
    field :questions_email_sent_at, :utc_datetime

    belongs_to :author, Pnyx.Authors.Author
    has_many :api_keys, Pnyx.Accounts.ApiKey

    timestamps()
  end

  @type t :: %__MODULE__{
          email: String.t(),
          phone_number: String.t() | nil,
          password: String.t() | nil,
          hashed_password: String.t() | nil,
          email_confirmed_at: NaiveDateTime.t() | nil,
          phone_number_confirmed_at: NaiveDateTime.t() | nil,
          phone_verification_prompt_dismissed_at: NaiveDateTime.t() | nil,
          newsletter_subscription_prompt_dismissed_at: NaiveDateTime.t() | nil,
          role: String.t(),
          author_id: integer() | nil,
          inserted_at: NaiveDateTime.t(),
          updated_at: NaiveDateTime.t(),
          newsletter: boolean(),
          signup_method: String.t() | nil,
          email_frequency: String.t(),
          email_open_question_lists: String.t(),
          email_include_ended_questions: boolean() | nil,
          questions_email_sent_at: DateTime.t() | nil
        }

  @doc "The frequencies a member may choose for email about questions."
  def email_frequency_choices, do: @email_frequencies

  @doc "The open-question lists a member may choose from for the email."
  def open_question_list_choices, do: @email_open_question_lists

  def normalize_email(email) when is_binary(email), do: String.downcase(email)
  def normalize_email(email), do: email

  def password_registration_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:email, :password, :author_id, :signup_method])
    |> validate_email(opts)
    |> validate_password(opts)
    |> validate_inclusion(:signup_method, @signup_methods)
  end

  def passwordless_registration_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:email, :author_id, :newsletter, :signup_method])
    |> validate_email(opts)
    |> validate_inclusion(:signup_method, @signup_methods)
  end

  def twitter_registration_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:email, :author_id, :role, :signup_method])
    |> validate_optional_email(opts)
    |> validate_inclusion(:signup_method, @signup_methods)
  end

  def orcid_registration_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:email, :author_id, :role, :signup_method, :orcid_id])
    |> validate_optional_email(opts)
    |> validate_inclusion(:signup_method, @signup_methods)
    |> validate_format(:orcid_id, ~r/^\d{4}-\d{4}-\d{4}-\d{3}[\dX]$/,
      message: "must be a valid ORCID iD"
    )
    |> unique_constraint(:orcid_id)
  end

  # Generic OIDC signup: provider name + subject pinned; no email yet
  # (the member confirms one to complete signup, which is when the
  # provider's email-domain allowlist gates the role).
  def oidc_registration_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:email, :author_id, :role, :provider, :provider_subject, :orcid_id, :signup_method])
    |> validate_signup_method()
    |> validate_required([:provider, :provider_subject])
    |> validate_optional_email(opts)
  end

  # signup_method values: the static set plus "oidc:<provider-name>" for
  # any configured provider.
  defp validate_signup_method(changeset) do
    validate_change(changeset, :signup_method, fn :signup_method, method ->
      cond do
        is_nil(method) or method in @signup_methods ->
          []

        is_binary(method) and String.starts_with?(method, "oidc:") and
            byte_size(method) > 5 ->
          []

        true ->
          [signup_method: "is invalid"]
      end
    end)
  end

  def welcome_changeset(user, attrs) do
    user
    |> cast(attrs, [:newsletter])
  end

  @doc """
  A changeset for the member's three email choices.

  Each choice is kept when the attribute is absent, so a caller may send
  one choice or all three. A value outside the allowed set is an error on
  that field, and the ended-questions choice must be yes or no.
  """
  def email_choices_changeset(user, attrs) do
    user
    |> cast(attrs, [:email_frequency, :email_open_question_lists, :email_include_ended_questions])
    |> validate_inclusion(:email_frequency, @email_frequencies)
    |> validate_inclusion(:email_open_question_lists, @email_open_question_lists)
    |> validate_ended_questions_choice()
  end

  # The boolean is validated on the resolved value (the change, or the
  # stored value when the attribute is absent), so a present value must be
  # yes or no; a string the cast could not read as a boolean already has
  # its own error.
  defp validate_ended_questions_choice(changeset) do
    case Ecto.Changeset.fetch_field(changeset, :email_include_ended_questions) do
      {_, value} when is_boolean(value) -> changeset
      _ -> add_error(changeset, :email_include_ended_questions, "must be yes or no")
    end
  end

  def account_completion_prompt_changeset(user, attrs) do
    user
    |> cast(attrs, [
      :phone_verification_prompt_dismissed_at,
      :newsletter_subscription_prompt_dismissed_at
    ])
  end

  defp validate_email(changeset, opts) do
    changeset
    |> normalize_email_change()
    |> validate_required([:email])
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+$/, message: "must have the @ sign and no spaces")
    |> validate_length(:email, max: 160)
    |> maybe_validate_unique_email(opts)
  end

  # Validates email only if present (for X OAuth where email may not be available)
  defp validate_optional_email(changeset, opts) do
    changeset = normalize_email_change(changeset)

    if get_change(changeset, :email) do
      changeset
      |> validate_format(:email, ~r/^[^\s]+@[^\s]+$/,
        message: "must have the @ sign and no spaces"
      )
      |> validate_length(:email, max: 160)
      |> maybe_validate_unique_email(opts)
    else
      changeset
    end
  end

  defp normalize_email_change(changeset) do
    update_change(changeset, :email, &normalize_email/1)
  end

  defp validate_password(changeset, opts) do
    changeset
    |> validate_required([:password])
    |> validate_length(:password, min: 8, max: 72)
    # Examples of additional password validation:
    # |> validate_format(:password, ~r/[a-z]/, message: "at least one lower case character")
    # |> validate_format(:password, ~r/[A-Z]/, message: "at least one upper case character")
    # |> validate_format(:password, ~r/[!?@#$%^&*_0-9]/, message: "at least one digit or punctuation character")
    |> maybe_hash_password(opts)
  end

  defp maybe_hash_password(changeset, opts) do
    hash_password? = Keyword.get(opts, :hash_password, true)
    password = get_change(changeset, :password)

    if hash_password? && password && changeset.valid? do
      changeset
      # If using Bcrypt, then further validate it is at most 72 bytes long
      |> validate_length(:password, max: 72, count: :bytes)
      # Hashing could be done with `Ecto.Changeset.prepare_changes/2`, but that
      # would keep the database transaction open longer and hurt performance.
      |> put_change(:hashed_password, Bcrypt.hash_pwd_salt(password))
      |> delete_change(:password)
    else
      changeset
    end
  end

  defp maybe_validate_unique_email(changeset, opts) do
    if Keyword.get(opts, :validate_email, true) do
      changeset
      |> unsafe_validate_unique(:email, Pnyx.Repo)
      |> unique_constraint(:email)
    else
      changeset
    end
  end

  @doc """
  A user changeset for changing the email.

  It requires the email to change otherwise an error is added.
  """
  def email_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:email])
    |> validate_email(opts)
    |> case do
      %{changes: %{email: _}} = changeset -> changeset
      %{} = changeset -> add_error(changeset, :email, "did not change")
    end
  end

  def phone_number_changeset(user, attrs) do
    user
    |> cast(attrs, [:phone_number])
    |> validate_required([:phone_number])
    |> validate_format(:phone_number, ~r/^\+?[0-9]{10,14}$/,
      message: "must be a valid phone number"
    )
  end

  @doc """
  A user changeset for changing the password.

  ## Options

    * `:hash_password` - Hashes the password so it can be stored securely
      in the database and ensures the password field is cleared to prevent
      leaks in the logs. If password hashing is not needed and clearing the
      password field is not desired (like when using this changeset for
      validations on a LiveView form), this option can be set to `false`.
      Defaults to `true`.
  """
  def password_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:password])
    |> validate_confirmation(:password, message: "does not match password")
    |> validate_password(opts)
  end

  @doc """
  Confirms the account by setting `confirmed_at`.
  """
  def email_confirm_changeset(user) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
    change(user, email_confirmed_at: now)
  end

  def phone_number_confirm_changeset(user) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
    change(user, phone_number_confirmed_at: now)
  end

  def role_changeset(user, attrs) do
    user
    |> cast(attrs, [:role])
    |> validate_inclusion(:role, @user_roles)
  end

  @doc """
  Verifies the password.

  If there is no user or the user doesn't have a password, we call
  `Bcrypt.no_user_verify/0` to avoid timing attacks.
  """
  def valid_password?(%Pnyx.Accounts.User{hashed_password: hashed_password}, password)
      when is_binary(hashed_password) and byte_size(password) > 0 do
    Bcrypt.verify_pass(password, hashed_password)
  end

  def valid_password?(_, _) do
    Bcrypt.no_user_verify()
    false
  end

  @doc """
  Validates the current password otherwise adds an error to the changeset.
  """
  def validate_current_password(changeset, password) do
    if valid_password?(changeset.data, password) do
      changeset
    else
      add_error(changeset, :current_password, "is not valid")
    end
  end
end
