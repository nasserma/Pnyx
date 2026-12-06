defmodule Pnyx.AccountsTest do
  use Pnyx.DataCase

  alias Pnyx.Accounts

  import Pnyx.AccountsFixtures
  import Pnyx.CountriesFixtures
  alias Pnyx.Accounts.{ApiKey, User, UserToken}

  describe "get_user_by_email/1" do
    test "does not return the user if the email does not exist" do
      refute Accounts.get_user_by_email("unknown@example.com")
    end

    test "returns the user if the email exists" do
      %{id: id} = user = user_fixture()
      assert %User{id: ^id} = Accounts.get_user_by_email(user.email)
    end

    test "returns the user case-insensitively" do
      %{id: id} = user_fixture(%{"email" => "MixedCase.User@example.com"}, %{}, false)
      assert %User{id: ^id} = Accounts.get_user_by_email("MIXEDCASE.USER@EXAMPLE.COM")
    end
  end

  describe "get_user_by_email_and_password/2" do
    test "does not return the user if the email does not exist" do
      refute Accounts.get_user_by_email_and_password("unknown@example.com", "hello world!")
    end

    test "does not return the user if the password is not valid" do
      user = user_fixture()
      refute Accounts.get_user_by_email_and_password(user.email, "invalid")
    end

    test "returns the user case-insensitively if the password is valid" do
      password = valid_user_password()

      {:ok, %{user: user}} =
        Accounts.register_user(%{
          "email" => "Login.User@example.com",
          "password" => password
        })

      assert %User{id: id} =
               Accounts.get_user_by_email_and_password("LOGIN.USER@EXAMPLE.COM", password)

      assert id == user.id
    end
  end

  describe "get_user!/1" do
    test "raises if id is invalid" do
      assert_raise Ecto.NoResultsError, fn ->
        Accounts.get_user!(-1)
      end
    end

    test "returns the user with the given id" do
      %{id: id} = user = user_fixture()
      assert %User{id: ^id} = Accounts.get_user!(user.id)
    end
  end

  describe "register_user/1" do
    test "validates email uniqueness" do
      %{email: email} = user_fixture()

      {:error, :user, changeset, _} =
        Accounts.register_user(%{"email" => email, "password" => "validpassword123"})

      assert "has already been taken" in errors_on(changeset).email
    end

    test "validates email uniqueness case-insensitively" do
      %{email: email} = user_fixture()

      {:error, :user, changeset, _} =
        Accounts.register_user(%{
          "email" => String.upcase(email),
          "password" => "validpassword123"
        })

      assert "has already been taken" in errors_on(changeset).email
    end

    test "registers with email/password" do
      email = "whatever@gmail.com"
      password = "d?we2424D-D2sm@"

      {:ok, %{user: user}} = Accounts.register_user(%{"email" => email, "password" => password})
      assert user.email == email
      assert user.hashed_password
      assert user.email_confirmed_at == nil
      assert user.phone_number_confirmed_at == nil
    end

    test "normalizes email to lowercase" do
      email = "Whatever#{System.unique_integer()}@Gmail.COM"

      {:ok, %{user: user}} =
        Accounts.register_user(%{"email" => email, "password" => valid_user_password()})

      assert user.email == String.downcase(email)
    end
  end

  describe "register_passwordless_user/2" do
    test "registers an email user without a password" do
      email = "Passwordless.User#{System.unique_integer()}@Example.com"

      assert {:ok, %{user: user, author: author}} =
               Accounts.register_passwordless_user(
                 %{"email" => email},
                 %{"name" => "Passwordless User"}
               )

      assert user.email == String.downcase(email)
      assert user.hashed_password == nil
      assert user.email_confirmed_at == nil
      assert author.name == "Passwordless User"
    end

    test "validates email without requiring a password" do
      assert {:error, :user, changeset, _changes} =
               Accounts.register_passwordless_user(%{"email" => "invalid"})

      assert "must have the @ sign and no spaces" in errors_on(changeset).email
      refute Map.has_key?(errors_on(changeset), :password)
    end
  end

  describe "change_user_registration/2" do
    test "returns a changeset" do
      assert %Ecto.Changeset{} = changeset = Accounts.change_user_registration(%User{})
      assert changeset.required == [:password, :email]
    end

    test "allows fields to be set" do
      email = unique_user_email()
      password = valid_user_password()

      changeset =
        Accounts.change_user_registration(
          %User{},
          valid_user_attributes(%{"email" => email, "password" => password})
        )

      assert changeset.valid?
      assert get_change(changeset, :email) == email
      assert get_change(changeset, :password) == password
      assert is_nil(get_change(changeset, :hashed_password))
    end
  end

  describe "change_passwordless_registration/2" do
    test "requires email but not password" do
      changeset = Accounts.change_passwordless_registration(%User{})

      assert changeset.required == [:email]
      refute :password in changeset.required
    end
  end

  describe "change_user_email/2" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} = changeset = Accounts.change_user_email(%User{})
      assert changeset.required == [:email]
    end
  end

  describe "phone verification" do
    test "confirm_user_phone/1 sets the author country from the phone prefix" do
      phone_country = country_fixture(name: "Phone Spain", phone_prefix: "+34")
      declared_country = country_fixture(name: "Declared Country", phone_prefix: "+999")

      user =
        user_fixture(
          %{},
          %{
            name: "Phone User",
            bio: "Bio",
            twin_origin: false,
            country_id: declared_country.id,
            location: "Declared location"
          },
          false
        )

      {:ok, user} = Accounts.update_user_phone_number(user, "+34611111111")

      assert {:ok, confirmed_user} = Accounts.confirm_user_phone(user)
      assert confirmed_user.phone_number_confirmed_at

      author = Pnyx.Authors.get_author!(user.author_id)
      assert author.country_id == phone_country.id
      assert author.location == nil
    end

    test "update_user_phone_number/2 clears confirmation when the number changes" do
      user = user_fixture(%{}, %{name: "Phone User", bio: "Bio", twin_origin: false}, false)

      {:ok, user} = Accounts.update_user_phone_number(user, "+34611111111")
      {:ok, user} = Accounts.confirm_user_phone(user)
      assert user.phone_number_confirmed_at

      {:ok, user} = Accounts.update_user_phone_number(user, "+33611111111")
      assert user.phone_number_confirmed_at == nil
    end
  end

  describe "apply_user_email/3" do
    setup do
      %{user: user_fixture()}
    end

    test "requires email to change", %{user: user} do
      {:error, changeset} = Accounts.apply_user_email(user, valid_user_password(), %{})
      assert %{email: ["did not change"]} = errors_on(changeset)
    end

    test "validates email", %{user: user} do
      {:error, changeset} =
        Accounts.apply_user_email(user, valid_user_password(), %{email: "not valid"})

      assert %{email: ["must have the @ sign and no spaces"]} = errors_on(changeset)
    end

    test "validates maximum value for email for security", %{user: user} do
      too_long = String.duplicate("db", 100)

      {:error, changeset} =
        Accounts.apply_user_email(user, valid_user_password(), %{email: too_long})

      assert "should be at most 160 character(s)" in errors_on(changeset).email
    end

    test "validates email uniqueness", %{user: user} do
      %{email: email} = user_fixture()
      password = valid_user_password()

      {:error, changeset} = Accounts.apply_user_email(user, password, %{email: email})

      assert "has already been taken" in errors_on(changeset).email
    end

    test "validates email uniqueness case-insensitively", %{user: user} do
      %{email: email} = user_fixture()
      password = valid_user_password()

      {:error, changeset} =
        Accounts.apply_user_email(user, password, %{email: String.upcase(email)})

      assert "has already been taken" in errors_on(changeset).email
    end
  end

  describe "generate_user_session_token/1" do
    setup do
      %{user: user_fixture()}
    end

    test "generates a token", %{user: user} do
      token = Accounts.generate_user_session_token(user)
      assert user_token = Repo.get_by(UserToken, token: token)
      assert user_token.context == "session"

      # Creating the same token for another user should fail
      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%UserToken{
          token: user_token.token,
          user_id: user_fixture().id,
          context: "session"
        })
      end
    end
  end

  describe "get_user_by_session_token/1" do
    setup do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      %{user: user, token: token}
    end

    test "returns user by token", %{user: user, token: token} do
      assert session_user = Accounts.get_user_by_session_token(token)
      assert session_user.id == user.id
    end

    test "does not return user for invalid token" do
      refute Accounts.get_user_by_session_token("oops")
    end

    test "does not return user for expired token", %{token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "delete_user_session_token/1" do
    test "deletes the token" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      assert Accounts.delete_user_session_token(token) == :ok
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "generate_live_login_token/1" do
    test "stores the token with live_login context" do
      user = user_fixture()
      _token = Accounts.generate_live_login_token(user)

      assert %UserToken{context: "live_login", user_id: user_id} =
               Repo.get_by(UserToken, context: "live_login", user_id: user.id)

      assert user_id == user.id
    end
  end

  describe "consume_live_login_token/1" do
    setup do
      user = user_fixture(%{}, %{}, false)
      token = Accounts.generate_live_login_token(user)
      %{user: user, token: token}
    end

    test "returns the user and deletes the token", %{user: user, token: token} do
      assert {:ok, returned_user} = Accounts.consume_live_login_token(token)
      assert returned_user.id == user.id
      assert Repo.all(UserToken) == []
    end

    test "returns error for invalid token" do
      assert Accounts.consume_live_login_token("invalid") == :error
    end

    test "returns error for expired token", %{token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])
      assert Accounts.consume_live_login_token(token) == :error
    end
  end

  describe "get_user_by_api_key/1" do
    test "stores only a token hash and returns the API key owner" do
      user = user_fixture()

      {:ok, api_key} =
        Accounts.create_api_key_for_user(user, %{
          "name" => "CLI",
          "scope" => :write
        })

      assert is_binary(api_key.token)
      persisted_api_key = Repo.get!(ApiKey, api_key.id)
      assert persisted_api_key.token == nil
      assert persisted_api_key.token_hash == ApiKey.hash_token(api_key.token)
      assert persisted_api_key.token_prefix == String.slice(api_key.token, 0, 8)

      assert {:ok, fetched_user} = Accounts.get_user_by_api_key(api_key.token)
      assert fetched_user.id == user.id
    end

    test "enforces required API key scopes" do
      user = user_fixture()

      {:ok, api_key} =
        Accounts.create_api_key_for_user(user, %{
          "name" => "Read only",
          "scope" => :read
        })

      assert {:ok, fetched_user} =
               Accounts.get_user_by_api_key(api_key.token, required_scope: :read)

      assert fetched_user.id == user.id

      assert {:error, :insufficient_scope} =
               Accounts.get_user_by_api_key(api_key.token, required_scope: :write)
    end

    test "rejects API keys for blocked users" do
      user = user_fixture()

      {:ok, api_key} =
        Accounts.create_api_key_for_user(user, %{
          "name" => "CLI",
          "scope" => :write
        })

      {:ok, _blocked_user} = Accounts.update_role(user, "blocked")

      assert {:error, :invalid_api_key} = Accounts.get_user_by_api_key(api_key.token)
    end

    test "returns an error for missing tokens" do
      assert {:error, :missing_api_key} = Accounts.get_user_by_api_key(nil)
      assert {:error, :missing_api_key} = Accounts.get_user_by_api_key("   ")
    end

    test "returns an error for unknown tokens" do
      assert {:error, :invalid_api_key} = Accounts.get_user_by_api_key("invalid")
    end

    test "allows owners to revoke keys and prevents revoking another user's key" do
      owner = user_fixture()
      other_user = user_fixture()

      {:ok, api_key} =
        Accounts.create_api_key_for_user(owner, %{"name" => "CLI", "scope" => :write})

      assert {:error, :not_found} =
               Accounts.revoke_api_key_for_user(other_user, api_key.id)

      assert {:ok, _owner} = Accounts.get_user_by_api_key(api_key.token)
      assert :ok = Accounts.revoke_api_key_for_user(owner, api_key.id)
      assert {:error, :invalid_api_key} = Accounts.get_user_by_api_key(api_key.token)
      refute Repo.get(ApiKey, api_key.id)
    end
  end

  describe "deliver_user_confirmation_instructions/2" do
    setup do
      # The stored confirmation value is a slow salted derivation; keep the
      # suite fast with a low iteration count (restored on exit, no change to
      # config/test.exs). The production count is exercised once, in
      # UserTokenConfirmationCodeTest.
      previous = Application.get_env(:pnyx, :confirmation_code_iterations)
      Application.put_env(:pnyx, :confirmation_code_iterations, 1_000)
      on_exit(fn -> restore_confirmation_code_iterations(previous) end)

      %{user: user_fixture(%{}, %{}, false)}
    end

    test "sends token through notification", %{user: user} do
      code =
        extract_confirmation_code(fn url ->
          Accounts.deliver_user_confirmation_instructions(user, url)
        end)

      assert String.length(code) == 6

      assert user_token =
               Repo.get_by(UserToken, user_id: user.id, context: "confirm")

      assert Pnyx.Accounts.UserToken.confirmation_code_matches?(
               user_token.token,
               code
             )

      refute user_token.token == UserToken.hash_token(code)
      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "confirm"
    end

    # R-16: the delete of the prior code and the insert of the new one are
    # one atomic unit, so a member always has at most one live code.
    test "two sequential code requests leave exactly one live confirmation token", %{user: user} do
      extract_confirmation_code(fn url ->
        Accounts.deliver_user_confirmation_instructions(user, url)
      end)

      extract_confirmation_code(fn url ->
        Accounts.deliver_user_confirmation_instructions(user, url)
      end)

      tokens = Repo.all(UserToken, user_id: user.id, context: "confirm")
      assert length(tokens) == 1
    end
  end

  # The request path writes the address and the code in one locked
  # transaction; two overlapping requests therefore leave the stored
  # address and the only live code pointing at the same address, and the
  # code mailed to the address that lost cannot confirm the stored one.
  describe "request_confirmation_code/3" do
    setup do
      previous = Application.get_env(:pnyx, :confirmation_code_iterations)
      Application.put_env(:pnyx, :confirmation_code_iterations, 1_000)
      on_exit(fn -> restore_confirmation_code_iterations(previous) end)

      %{user: user_fixture(%{}, %{}, false)}
    end

    test "overlapping requests keep the stored address and the live code together", %{user: user} do
      first_address = "first-#{System.unique_integer([:positive])}@example.com"
      second_address = "second-#{System.unique_integer([:positive])}@example.com"

      first_task =
        Task.async(fn ->
          Accounts.request_confirmation_code(user, first_address, fn _ -> "" end)
        end)

      second_task =
        Task.async(fn ->
          Accounts.request_confirmation_code(user, second_address, fn _ -> "" end)
        end)

      results = [Task.await(first_task, 30_000), Task.await(second_task, 30_000)]

      codes_by_address =
        Map.new(results, fn {:ok, %{user: %User{email: email}, email: delivered}} ->
          [_, code] = Regex.run(~r/code is:\s*(\d{6})/i, delivered.text_body)
          {email, code}
        end)

      assert map_size(codes_by_address) == 2

      stored = Repo.get!(User, user.id)
      tokens = Repo.all(UserToken, user_id: user.id, context: "confirm")

      assert length(tokens) == 1
      assert hd(tokens).sent_to == stored.email

      winner_code = Map.fetch!(codes_by_address, stored.email)

      {_loser_address, loser_code} =
        Enum.find(Map.to_list(codes_by_address), fn {address, _code} ->
          address != stored.email
        end)

      # The code mailed to the address that lost the race is refused; the
      # one mailed to the stored address confirms it.
      assert {:error, :invalid_code} =
               Accounts.confirm_user_with_code(Repo.get!(User, user.id), loser_code)

      assert {:ok, confirmed} =
               Accounts.confirm_user_with_code(Repo.get!(User, user.id), winner_code)

      assert confirmed.email == stored.email
      assert confirmed.email_confirmed_at
    end
  end

  describe "confirm_user_with_code/2" do
    setup do
      previous = Application.get_env(:pnyx, :confirmation_code_iterations)
      Application.put_env(:pnyx, :confirmation_code_iterations, 1_000)
      on_exit(fn -> restore_confirmation_code_iterations(previous) end)

      user = user_fixture(%{}, %{}, false)

      code =
        extract_confirmation_code(fn url ->
          Accounts.deliver_user_confirmation_instructions(user, url)
        end)

      %{user: user, code: code}
    end

    test "confirms the email with a valid code", %{user: user, code: code} do
      assert {:ok, confirmed_user} = Accounts.confirm_user_with_code(user, code)
      assert confirmed_user.email_confirmed_at
      assert confirmed_user.email_confirmed_at != user.email_confirmed_at
      assert Repo.get!(User, user.id).email_confirmed_at
      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "refuses a code after the member's address has changed", %{user: user, code: code} do
      assert {:ok, updated} =
               Accounts.set_registration_email(user, "changed-address@example.com")

      assert updated.email == "changed-address@example.com"

      assert {:error, :invalid_code} = Accounts.confirm_user_with_code(user, code)

      refute Repo.get!(User, user.id).email_confirmed_at
      # The wrong-address code still counts against the token like any
      # other bad guess; the token is not deleted before the cap.
      assert Repo.get_by(UserToken, user_id: user.id, context: "confirm").failed_attempts == 1
    end

    test "does not confirm with invalid code", %{user: user} do
      assert {:error, :invalid_code} = Accounts.confirm_user_with_code(user, "000000")
      refute Repo.get!(User, user.id).email_confirmed_at
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not confirm email if code expired", %{user: user, code: code} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])
      assert {:error, :expired} = Accounts.confirm_user_with_code(user, code)
      refute Repo.get!(User, user.id).email_confirmed_at
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    # R-16: an expired matching code is not a brute-force guess — it must
    # not consume the token's attempt budget.
    test "an expired matching code does not count as a failed attempt", %{user: user, code: code} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      assert {:error, :expired} = Accounts.confirm_user_with_code(user, code)
      assert Repo.get_by(UserToken, user_id: user.id).failed_attempts == 0
    end

    # R-16: the fetch, comparison, increment and cap deletion are one
    # transaction on the locked row, so the fifth wrong code invalidates
    # the token and the correct code dies with it.
    test "the fifth wrong code deletes the token and kills the correct code", %{
      user: user,
      code: code
    } do
      token = Repo.get_by(UserToken, user_id: user.id, context: "confirm")

      for _ <- 1..4 do
        assert {:error, :invalid_code} = Accounts.confirm_user_with_code(user, "000000")
      end

      assert Repo.get!(UserToken, token.id).failed_attempts == 4

      assert {:error, :code_invalidated} = Accounts.confirm_user_with_code(user, "000000")
      refute Repo.get(UserToken, token.id)

      # The delivered code no longer confirms anything.
      assert {:error, :invalid_code} = Accounts.confirm_user_with_code(user, code)
      refute Repo.get!(User, user.id).email_confirmed_at
    end
  end

  describe "inspect/2 for the User module" do
    test "does not include password" do
      refute inspect(%User{password: "123456"}) =~ "password: \"123456\""
    end
  end

  describe "update_role/2" do
    test "sets admin role" do
      user = user_fixture()
      {:ok, user} = Accounts.update_role(user, "admin")
      assert user.role == "admin"
      assert Accounts.get_user!(user.id).role == "admin"
    end

    test "revokes every session and disconnects its sockets when a role changes" do
      user = admin_fixture()
      first_token = Accounts.generate_user_session_token(user)
      second_token = Accounts.generate_user_session_token(user)

      Enum.each([first_token, second_token], fn token ->
        PnyxWeb.Endpoint.subscribe("users_sessions:#{Base.url_encode64(token)}")
      end)

      assert {:ok, updated_user} = Accounts.update_role(user, "user")
      assert updated_user.role == "user"
      refute Accounts.get_user_by_session_token(first_token)
      refute Accounts.get_user_by_session_token(second_token)

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    end

    test "revokes API keys when an account is blocked" do
      user = user_fixture()

      {:ok, api_key} =
        Accounts.create_api_key_for_user(user, %{"name" => "Automation", "scope" => :write})

      assert {:ok, blocked_user} = Accounts.update_role(user, "blocked")
      assert blocked_user.role == "blocked"
      assert {:error, :invalid_api_key} = Accounts.get_user_by_api_key(api_key.token)
      refute Repo.get(ApiKey, api_key.id)
    end
  end

  # R-6 regression: the wrong-state refusal must be made on the row under
  # the FOR UPDATE lock, not on the caller's possibly-stale struct. A
  # concurrent decision that moved the row first turns the second call
  # into the same no-op refusal — above all, a deny can never follow a
  # concurrent approve and land an already-admitted member in terminal
  # `blocked`.
  describe "approve_waiting_list_user/1 and deny_waiting_list_user/1" do
    defp waiting_list_member! do
      {:ok, user} = Accounts.update_role(user_fixture(), "waiting_list")
      user
    end

    test "approve promotes a waiting-list member" do
      user = waiting_list_member!()

      assert {:ok, approved} = Accounts.approve_waiting_list_user(user)
      assert approved.role == "user"
      assert Accounts.get_user!(user.id).role == "user"
    end

    test "deny blocks a waiting-list member" do
      user = waiting_list_member!()

      assert {:ok, denied} = Accounts.deny_waiting_list_user(user)
      assert denied.role == "blocked"
      assert Accounts.get_user!(user.id).role == "blocked"
    end

    test "a stale approve (row already moved) is the :not_waiting_list no-op" do
      stale = waiting_list_member!()

      # Behind the stale struct's back another decision admits the member.
      {:ok, _} = Accounts.update_role(Accounts.get_user!(stale.id), "user")

      assert {:error, :not_waiting_list} = Accounts.approve_waiting_list_user(stale)
      assert Accounts.get_user!(stale.id).role == "user"
    end

    test "a stale deny cannot block a member a concurrent decision admitted" do
      stale = waiting_list_member!()

      # The racing approve lands first: the locked row is no longer
      # waiting_list, so the deny must refuse instead of transitioning an
      # admitted member to terminal blocked.
      {:ok, _} = Accounts.update_role(Accounts.get_user!(stale.id), "user")

      assert {:error, :not_waiting_list} = Accounts.deny_waiting_list_user(stale)
      assert Accounts.get_user!(stale.id).role == "user"
    end

    test "a stale deny against an already-blocked account is still a no-op" do
      stale = waiting_list_member!()
      {:ok, _} = Accounts.update_role(Accounts.get_user!(stale.id), "blocked")

      assert {:error, :not_waiting_list} = Accounts.deny_waiting_list_user(stale)
      assert Accounts.get_user!(stale.id).role == "blocked"
    end
  end

  describe "get_user_by_author_id/1" do
    test "returns user when found" do
      user = user_fixture()
      user_with_author = Repo.preload(user, :author)

      found_user = Accounts.get_user_by_author_id(user_with_author.author.id)
      assert found_user.id == user.id
    end

    test "returns nil when no user has the author_id" do
      author = Pnyx.AuthorsFixtures.author_fixture()
      assert Accounts.get_user_by_author_id(author.id) == nil
    end

    test "is deterministic when several users share an author (A6: users.author_id has no unique index)" do
      author = Pnyx.AuthorsFixtures.author_fixture()

      first = user_fixture_for_author(author)
      second = user_fixture_for_author(author)

      lowest_id = Enum.sort([first.id, second.id]) |> List.first()

      assert %User{id: ^lowest_id} = Accounts.get_user_by_author_id(author.id)
    end
  end

  describe "get_user_by_twitter_id_str_or_username/2" do
    test "returns user by twitter_id_str" do
      user =
        user_fixture(%{}, %{
          twitter_id_str: "111222333",
          twitter_username: "user_by_id",
          name: "User By ID",
          twin_origin: false
        })

      found = Accounts.get_user_by_twitter_id_str_or_username("111222333", "other_username")
      assert found.id == user.id
    end

    test "falls back to twitter_username when twitter_id_str is nil" do
      user =
        user_fixture(%{}, %{
          twitter_username: "fallback_user",
          name: "Fallback User",
          twin_origin: false
        })

      found = Accounts.get_user_by_twitter_id_str_or_username(nil, "fallback_user")
      assert found.id == user.id
    end

    test "returns nil when neither match" do
      refute Accounts.get_user_by_twitter_id_str_or_username("nonexistent", "nonexistent")
    end
  end

  # Restores `config :pnyx, :confirmation_code_iterations` after a
  # setup block lowered it for speed; nil means it was never set.
  defp restore_confirmation_code_iterations(nil) do
    Application.delete_env(:pnyx, :confirmation_code_iterations)
  end

  defp restore_confirmation_code_iterations(iterations) do
    Application.put_env(:pnyx, :confirmation_code_iterations, iterations)
  end
end
