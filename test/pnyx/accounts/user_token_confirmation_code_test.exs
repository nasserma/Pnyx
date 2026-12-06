defmodule Pnyx.Accounts.UserTokenConfirmationCodeTest do
  @moduledoc """
  A six-digit confirmation code must not be recoverable from the database, so
  `users_tokens.token` holds a slow, per-token-salted PBKDF2-HMAC-SHA256
  derivation of the code rather than a plain digest (see
  `Pnyx.Accounts.UserToken`).
  """

  use Pnyx.DataCase

  alias Pnyx.Accounts
  alias Pnyx.Accounts.{User, UserToken}

  import Pnyx.AccountsFixtures

  # Every test except "the production default iteration count works once"
  # runs at this count, so the suite does not pay ~100 ms per derivation.
  # The setting is installed from this file's own setup and restored on exit;
  # config/test.exs stays untouched.
  @fast_iterations 1_000

  setup do
    previous = Application.get_env(:pnyx, :confirmation_code_iterations)
    Application.put_env(:pnyx, :confirmation_code_iterations, @fast_iterations)

    on_exit(fn ->
      case previous do
        nil -> Application.delete_env(:pnyx, :confirmation_code_iterations)
        value -> Application.put_env(:pnyx, :confirmation_code_iterations, value)
      end
    end)

    :ok
  end

  defp wrong_code(code), do: if(code == "000000", do: "111111", else: "000000")

  defp request_code(user) do
    extract_confirmation_code(fn url ->
      Accounts.deliver_user_confirmation_instructions(user, url)
    end)
  end

  test "a correct code verifies and a wrong code does not" do
    user = user_fixture(%{}, %{}, false)
    {code, token} = UserToken.build_confirmation_code(user)

    assert UserToken.confirmation_code_matches?(token.token, code)
    refute UserToken.confirmation_code_matches?(token.token, wrong_code(code))
  end

  test "the stored value is not a plain SHA-256 hash of the code" do
    user = user_fixture(%{}, %{}, false)
    {code, token} = UserToken.build_confirmation_code(user)

    assert is_binary(token.token)
    refute token.token == UserToken.hash_token(code)
    assert String.starts_with?(token.token, "pbkdf2-sha256$")
  end

  test "two tokens for the same code hash differently (a fresh salt each time)" do
    first = UserToken.hash_confirmation_code("123456")
    second = UserToken.hash_confirmation_code("123456")

    refute first == second
    assert [_, _, first_salt, first_hash] = String.split(first, "$")
    assert [_, _, second_salt, second_hash] = String.split(second, "$")
    refute first_salt == second_salt
    refute first_hash == second_hash

    assert UserToken.confirmation_code_matches?(first, "123456")
    assert UserToken.confirmation_code_matches?(second, "123456")
  end

  test "the iteration count comes from the application setting and travels with the value" do
    stored = UserToken.hash_confirmation_code("123456")
    assert [_, "1000", _salt, _hash] = String.split(stored, "$")

    Application.put_env(:pnyx, :confirmation_code_iterations, 2_500)
    stored = UserToken.hash_confirmation_code("123456")
    assert [_, "2500", _salt, _hash] = String.split(stored, "$")

    # Verification reads the count from the stored value, so a value written
    # under a different setting still verifies.
    assert UserToken.confirmation_code_matches?(stored, "123456")
  end

  test "a stored value in the old plain-hash format fails verification" do
    user = user_fixture(%{}, %{}, false)
    code = "123456"
    old_value = UserToken.hash_token(code)

    Repo.insert!(%UserToken{
      user_id: user.id,
      context: "confirm",
      sent_to: user.email,
      token: old_value
    })

    refute UserToken.confirmation_code_matches?(old_value, code)

    # The same generic error as any wrong code, and no confirmation.
    assert {:error, :invalid_code} = Accounts.confirm_user_with_code(user, code)
    refute Repo.get!(User, user.id).email_confirmed_at

    # Asking for a new code replaces the old row and confirms normally.
    fresh_code = request_code(user)

    assert {:ok, confirmed} =
             Accounts.confirm_user_with_code(Accounts.get_user!(user.id), fresh_code)

    assert confirmed.email_confirmed_at
  end

  test "the fifth wrong code still deletes the confirmation token" do
    user = user_fixture(%{}, %{}, false)
    code = request_code(user)
    token = Repo.get_by!(UserToken, user_id: user.id, context: "confirm")

    for _ <- 1..4 do
      assert {:error, :invalid_code} = Accounts.confirm_user_with_code(user, wrong_code(code))
    end

    assert Repo.get!(UserToken, token.id).failed_attempts == 4

    assert {:error, :code_invalidated} =
             Accounts.confirm_user_with_code(user, wrong_code(code))

    refute Repo.get(UserToken, token.id)
    refute Repo.get!(User, user.id).email_confirmed_at
  end

  test "the production default iteration count works once, end to end" do
    Application.delete_env(:pnyx, :confirmation_code_iterations)
    iterations = UserToken.confirmation_code_iterations()
    assert iterations > 100_000

    user = user_fixture(%{}, %{}, false)

    {request_us, code} =
      :timer.tc(fn -> request_code(user) end)

    assert code =~ ~r/^\d{6}$/

    stored = Repo.get_by!(UserToken, user_id: user.id, context: "confirm")
    assert [_, stored_iterations, _salt, _hash] = String.split(stored.token, "$")
    assert stored_iterations == Integer.to_string(iterations)

    {confirm_us, result} =
      :timer.tc(fn ->
        Accounts.confirm_user_with_code(Accounts.get_user!(user.id), code)
      end)

    assert {:ok, confirmed} = result
    assert confirmed.email_confirmed_at

    # Both paths stay well under half a second at the production count.
    assert request_us / 1000 < 500
    assert confirm_us / 1000 < 500
  end
end
