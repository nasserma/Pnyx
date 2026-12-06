defmodule Pnyx.AccountsEmailChangeTest do
  @moduledoc """
  Changing the email address of a confirmed account (design of record,
  review/emailDigestDesign-2026-12-06.md, part 4): a code goes to the NEW
  address, the stored address stays until the code is confirmed, and the
  code is held to the sign-in code's protections.
  """

  use Pnyx.DataCase

  alias Pnyx.Accounts
  alias Pnyx.Accounts.{User, UserToken}
  alias Pnyx.RateLimiter
  alias Pnyx.RateLimiter.RateLimit

  import Pnyx.AccountsFixtures

  # The stored value is a slow salted derivation; keep the suite fast
  # with a low iteration count (restored on exit, as the other code
  # suites do).
  setup do
    previous = Application.get_env(:pnyx, :confirmation_code_iterations)
    Application.put_env(:pnyx, :confirmation_code_iterations, 1_000)
    on_exit(fn -> restore_confirmation_code_iterations(previous) end)

    user = user_fixture()
    %{user: user}
  end

  defp restore_confirmation_code_iterations(nil) do
    Application.delete_env(:pnyx, :confirmation_code_iterations)
  end

  defp restore_confirmation_code_iterations(iterations) do
    Application.put_env(:pnyx, :confirmation_code_iterations, iterations)
  end

  defp stored(user), do: Repo.get!(User, user.id)

  defp unique_email(prefix \\ "new"),
    do: "#{prefix}-#{System.unique_integer([:positive])}@example.com"

  defp code_from(%{text_body: body}) do
    [_, code] = Regex.run(~r/code is:\s*(\d{6})/i, body)
    code
  end

  defp wrong_code(code), do: if(code == "000000", do: "111111", else: "000000")

  defp request(user, new_email), do: Accounts.request_email_change(user, new_email)

  defp live_token(user), do: Repo.get_by!(UserToken, user_id: user.id, context: "confirm")

  # Repo.all/2 takes options, not a filter, so the rows are selected with
  # an explicit query.
  defp live_codes(user) do
    Repo.all(from t in UserToken, where: t.user_id == ^user.id and t.context == "confirm")
  end

  defp bucket_count(scope, key) do
    case Repo.get_by(RateLimit,
           scope: scope,
           key_hash: :crypto.hash(:sha256, RateLimiter.normalize_identity(key))
         ) do
      nil -> 0
      %RateLimit{count: count} -> count
    end
  end

  describe "request_email_change/2" do
    test "mails a code to the new address and records it there", %{user: user} do
      new_email = unique_email()

      assert {:ok, %{user: current, pending_email: pending, email: delivered}} =
               request(user, new_email)

      assert [{_name, ^new_email}] = delivered.to
      assert pending == new_email
      code = code_from(delivered)
      assert String.length(code) == 6

      token = live_token(user)
      assert token.sent_to == new_email
      assert UserToken.confirmation_code_matches?(token.token, code)

      # The returned member still carries the old address and the
      # confirmed state.
      assert current.email == user.email
      assert current.email_confirmed_at
    end

    test "leaves the stored address, the confirmed state and the role untouched", %{
      user: user
    } do
      assert {:ok, _} = request(user, unique_email())

      row = stored(user)
      assert row.email == user.email
      assert row.email_confirmed_at == user.email_confirmed_at
      assert row.role == user.role
    end

    test "normalises the new address the way the member record does", %{user: user} do
      mixed = "Mixed.Address-#{System.unique_integer([:positive])}@Example.com"

      assert {:ok, %{pending_email: pending}} = request(user, mixed)

      assert pending == String.downcase(mixed)
      assert live_token(user).sent_to == pending
    end

    test "an address used by another account is refused and nothing is mailed or written", %{
      user: user
    } do
      other = user_fixture()

      assert {:error, %Ecto.Changeset{} = changeset} = request(user, other.email)
      assert {"has already been taken", _} = Keyword.fetch!(changeset.errors, :email)

      assert live_codes(user) == []
      assert stored(user).email == user.email
    end

    test "the member's own current address is refused: there is nothing to change", %{
      user: user
    } do
      assert {:error, %Ecto.Changeset{} = changeset} = request(user, user.email)
      assert {"did not change", _} = Keyword.fetch!(changeset.errors, :email)
      assert live_codes(user) == []
    end

    test "a malformed address is refused with its changeset", %{user: user} do
      assert {:error, %Ecto.Changeset{} = changeset} = request(user, "not an address")
      assert Keyword.has_key?(changeset.errors, :email)
      assert live_codes(user) == []
    end

    test "an account whose email is not confirmed is refused: that is the sign-in code's path" do
      unconfirmed = user_fixture(%{}, %{}, false)

      assert {:error, :not_confirmed} = request(unconfirmed, unique_email())

      assert Repo.get_by(UserToken, user_id: unconfirmed.id) == nil
      assert stored(unconfirmed).email == unconfirmed.email
    end

    test "a new request replaces the earlier code: one live code per member", %{user: user} do
      assert {:ok, _} = request(user, unique_email("first"))
      assert {:ok, _} = request(user, unique_email("second"))

      assert length(live_codes(user)) == 1
    end

    test "the request is rate limited per account", %{user: user} do
      for _ <- 1..5 do
        assert {:ok, _} = request(user, unique_email())
      end

      assert {:error, :rate_limited} = request(user, unique_email())

      # The refused request left the last code in place and wrote no
      # new one.
      assert length(live_codes(user)) == 1
      assert bucket_count("email_change_code_account", user.id) == 5
    end

    test "the request is rate limited per address, whoever asks" do
      shared = unique_email("shared")

      for _ <- 1..5 do
        assert {:ok, _} = request(user_fixture(), shared)
      end

      # A sixth account asking for the same address is refused at the
      # address bucket; its own account bucket stays empty, since every
      # bucket is read before any is consumed.
      sixth = user_fixture()

      assert {:error, :rate_limited} = request(sixth, shared)

      assert live_codes(sixth) == []
      assert bucket_count("email_change_code_address", shared) == 5
      assert bucket_count("email_change_code_account", sixth.id) == 0
    end
  end

  describe "confirm_email_change/2" do
    setup %{user: user} do
      new_email = unique_email()
      {:ok, %{email: delivered}} = request(user, new_email)

      %{new_email: new_email, code: code_from(delivered)}
    end

    test "a right code installs the new address and removes the code", %{
      user: user,
      new_email: new_email,
      code: code
    } do
      assert {:ok, updated} = Accounts.confirm_email_change(user, code)

      assert updated.email == new_email
      assert updated.email_confirmed_at == user.email_confirmed_at
      assert updated.role == user.role

      row = stored(user)
      assert row.email == new_email
      assert row.email_confirmed_at == user.email_confirmed_at
      assert live_codes(user) == []
    end

    test "a wrong code leaves the old address in place", %{user: user, code: code} do
      assert {:error, :invalid_code} = Accounts.confirm_email_change(user, wrong_code(code))

      row = stored(user)
      assert row.email == user.email
      assert row.email_confirmed_at == user.email_confirmed_at
      assert live_token(user).failed_attempts == 1
    end

    test "an account whose email is not confirmed is refused" do
      unconfirmed = user_fixture(%{}, %{}, false)
      assert {:error, :not_confirmed} = Accounts.confirm_email_change(unconfirmed, "123456")
    end

    test "the fifth wrong code deletes the code and the right one dies with it", %{
      user: user,
      code: code
    } do
      token = live_token(user)

      for _ <- 1..4 do
        assert {:error, :invalid_code} = Accounts.confirm_email_change(user, wrong_code(code))
      end

      assert Repo.get!(UserToken, token.id).failed_attempts == 4

      assert {:error, :code_invalidated} = Accounts.confirm_email_change(user, wrong_code(code))
      refute Repo.get(UserToken, token.id)

      # The delivered code no longer changes anything.
      assert {:error, :invalid_code} = Accounts.confirm_email_change(user, code)
      assert stored(user).email == user.email
    end

    test "an expired code is refused and does not count as an attempt", %{
      user: user,
      code: code
    } do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      assert {:error, :expired} = Accounts.confirm_email_change(user, code)

      assert stored(user).email == user.email
      assert live_token(user).failed_attempts == 0
    end

    test "the confirm is rate limited per account", %{user: user, code: code} do
      # Five wrong codes delete the code; five more find nothing; the
      # eleventh attempt in the window is refused by the limiter.
      for _ <- 1..10 do
        assert {:error, _} = Accounts.confirm_email_change(user, wrong_code(code))
      end

      assert {:error, :rate_limited} = Accounts.confirm_email_change(user, wrong_code(code))
      assert stored(user).email == user.email
    end

    test "a code sent to one address is refused for another", %{
      user: user,
      new_email: new_email,
      code: code
    } do
      # The member asks again, for a different address: the new request
      # replaces the first code, which is now refused; the address it
      # was mailed to is not installed by it.
      second_email = unique_email("second")
      assert {:ok, %{email: second_delivery}} = request(user, second_email)
      second_code = code_from(second_delivery)
      refute second_code == code

      assert {:error, :invalid_code} = Accounts.confirm_email_change(user, code)

      row = stored(user)
      assert row.email == user.email
      refute row.email == new_email

      # The code for the second address installs that address and no
      # other.
      assert {:ok, updated} = Accounts.confirm_email_change(user, second_code)
      assert updated.email == second_email
    end

    test "a code sent for one member is refused for another", %{
      user: user,
      new_email: new_email,
      code: code
    } do
      other = user_fixture()

      assert {:error, :invalid_code} = Accounts.confirm_email_change(other, code)

      refute stored(other).email == new_email
      assert stored(user).email == user.email
      # The other member's attempt does not touch the first member's code.
      assert live_token(user).failed_attempts == 0
    end
  end

  describe "pending_email_change_address/1" do
    test "is nil until a change is asked for, then the address the code was mailed to", %{
      user: user
    } do
      assert Accounts.pending_email_change_address(user) == nil

      new_email = unique_email()
      assert {:ok, %{email: delivered}} = request(user, new_email)
      assert Accounts.pending_email_change_address(user) == new_email

      assert {:ok, _} = Accounts.confirm_email_change(user, code_from(delivered))
      assert Accounts.pending_email_change_address(user) == nil
    end

    test "is nil for an unconfirmed account, whose code is the sign-in code's" do
      unconfirmed = user_fixture(%{}, %{}, false)

      extract_confirmation_code(fn url ->
        Accounts.deliver_user_confirmation_instructions(unconfirmed, url)
      end)

      assert Repo.get_by!(UserToken, user_id: unconfirmed.id, context: "confirm")
      assert Accounts.pending_email_change_address(unconfirmed) == nil
    end
  end
end
