# Creates one test user for manual testing of the local instance.
# Run: mix run priv/repo/seeds_test_user.exs
defmodule Pnyx.SeedsTestUser do
  alias Pnyx.Accounts

  def run do
    email = "test@pnyx.local"
    password = "test:1234"

    if Accounts.get_user_by_email(email) do
      IO.puts("User #{email} already exists.")
    else
      author_attrs = %{"name" => "Test User", "twin_origin" => false}

      case Accounts.register_user(
             %{"email" => email, "password" => password},
             author_attrs
           ) do
        {:ok, %{user: user}} ->
          # Confirm the email so the browser pipeline does not keep
          # redirecting the test user to the signup step.
          {:ok, user} = Accounts.confirm_user_email(user)
          {:ok, user} = Accounts.update_role(user, "admin")
          IO.puts("Test user created: #{email} / #{password} (email confirmed, role admin)")

        {:error, changeset} ->
          IO.inspect(changeset, label: "Failed to create test user")
      end
    end
  end
end

Pnyx.SeedsTestUser.run()