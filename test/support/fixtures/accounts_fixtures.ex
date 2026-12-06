defmodule Pnyx.AccountsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Pnyx.Accounts` context.
  """

  def unique_user_email, do: "user#{System.unique_integer()}@example.com"
  def valid_user_password, do: "hello world!"

  def valid_user_attributes(attrs \\ %{}) do
    attrs
    |> ensure_keys_are_strings()
    |> Enum.into(%{
      "email" => unique_user_email(),
      "password" => valid_user_password()
    })
  end

  @spec ensure_keys_are_strings(map) :: map
  defp ensure_keys_are_strings(attrs) do
    Enum.map(attrs, fn {k, v} -> {to_string(k), v} end)
  end

  def user_fixture(attrs \\ %{}, author_attrs \\ nil, confirm_email_and_phone_number? \\ true) do
    author_attrs =
      author_attrs ||
        %{
          name: Faker.Person.name(),
          twitter_username: "#{Faker.Internet.user_name()}#{System.unique_integer()}",
          bio: Faker.Lorem.sentence(),
          wikipedia_url:
            "https://en.wikipedia.org/wiki/#{Faker.Internet.user_name()}#{System.unique_integer()}",
          twin_origin: false
        }

    author_attrs =
      author_attrs
      |> ensure_keys_are_strings()
      |> Map.new()

    {:ok, %{user: user}} =
      attrs
      |> valid_user_attributes()
      |> Pnyx.Accounts.register_passwordless_user(author_attrs)

    if confirm_email_and_phone_number? do
      {:ok, user} = Pnyx.Accounts.confirm_user_email(user)
      {:ok, user} = Pnyx.Accounts.confirm_user_phone(user)

      user
    else
      user
    end
  end

  @doc """
  Builds an account-holding member linked to an existing author.

  Registers through the email (passwordless) path so no X profile data is
  involved. The user is left unconfirmed, like the retired X fixture path.
  """
  def user_fixture_for_author(%Pnyx.Authors.Author{} = author, attrs \\ %{}) do
    user_attrs =
      attrs
      |> valid_user_attributes()
      |> Map.put("author_id", author.id)
      |> Map.put("signup_method", "email")

    %Pnyx.Accounts.User{}
    |> Pnyx.Accounts.User.passwordless_registration_changeset(user_attrs)
    |> Pnyx.Repo.insert!()
  end

  def admin_fixture(attrs \\ %{}, author_attrs \\ %{}) do
    {:ok, user} =
      attrs
      |> user_fixture(author_attrs)
      |> Pnyx.Accounts.update_role("admin")

    user
  end

  def extract_user_token(fun) do
    {:ok, captured_email} = fun.(&"[TOKEN]#{&1}[TOKEN]")
    [_, token | _] = String.split(captured_email.text_body, "[TOKEN]")
    token
  end

  def extract_confirmation_code(fun) do
    {:ok, captured_email} = fun.(fn _ -> "" end)

    case Regex.run(~r/code is:\s*(\d{6})/i, captured_email.text_body) do
      [_, code] -> code
      _ -> raise "Confirmation code not found in email"
    end
  end
end
