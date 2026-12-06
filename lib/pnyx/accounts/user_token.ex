defmodule Pnyx.Accounts.UserToken do
  @hash_algorithm :sha256
  @rand_size 32
  @confirmation_code_length 6
  @live_login_validity_in_minutes 10

  @confirm_validity_in_days 1
  @session_validity_in_days 60

  # Confirmation-code storage (see moduledoc): PBKDF2-HMAC-SHA256 with a
  # per-token random salt, encoded into the existing `token` column.
  @pbkdf2_prefix "pbkdf2-sha256"
  @pbkdf2_salt_size 16
  @pbkdf2_key_length 32
  # Measured on the deployment host (OTP 28): ~100 ms per derivation. That
  # keeps one code request or one confirm well under half a second and puts a
  # million-guess sweep of the six-digit space at days of processor time.
  @default_confirmation_code_iterations 1_200_000

  @moduledoc """
  The UserToken context.

  ## Confirmation-code storage

  A six-digit email confirmation code has only one million possible values, so
  storing a plain `SHA-256` digest of it in `users_tokens.token` would let
  anyone with read access to the database recover the live code in under a
  second by hashing the whole space — a salt next to the digest would not help
  either, since the salt is known too. Confirmation-code tokens therefore store
  a slow, salted PBKDF2-HMAC-SHA256 derivation of the code, encoded as one
  self-describing ASCII value in the existing `token` column (no schema change;
  the column is `:binary` and holds the encoded bytes):

      pbkdf2-sha256$<iterations>$<salt>$<hash>

  - `<iterations>` — decimal PBKDF2 iteration count. It is read at run time
    from `config :pnyx, :confirmation_code_iterations` (default
    #{@default_confirmation_code_iterations}) so tests can lower it.
  - `<salt>` — 16 random bytes generated per token, unpadded URL-safe base64.
  - `<hash>` — the 32-byte derived key, unpadded URL-safe base64.

  The salt is fresh for every issued code, so the same six digits are stored
  differently in two rows, and a database reader must spend one full
  derivation per guess. At the default count one derivation costs on the order
  of a tenth of a second on the deployment host, which puts the whole
  million-code space at days of processor time; the code expires after one day
  anyway (`confirm_validity_in_days/0`).

  Verification cannot look the row up by hash: it selects the member's live
  confirmation tokens by user and context and compares the submitted code
  against each stored value in constant time (`:crypto.hash_equals/2`).

  A value in the old format — a bare 32-byte `SHA-256` digest, written before
  this change — never parses as the encoding above, so it always fails
  verification. There is no migration of existing rows: a member holding an
  unexpired code from before the change simply requests a new one, which
  replaces the row.

  Only confirmation codes get this treatment. Session, `live_login` and other
  link tokens are 256-bit random values whose digest cannot be reversed, and
  keep the plain `hash_token/1` form.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Pnyx.Accounts.User
  alias Pnyx.Accounts.UserToken

  schema "users_tokens" do
    field :token, :binary
    field :context, :string
    field :sent_to, :string
    # Wrong confirmation-code attempts; at the cap the token is deleted
    # (P1 fix, 2026-11-08).
    field :failed_attempts, :integer, default: 0
    belongs_to :user, Pnyx.Accounts.User

    timestamps(updated_at: false)
  end

  @doc """
  Generates a token that will be stored in a signed place,
  such as session or cookie. As they are signed, those
  tokens do not need to be hashed.

  The reason why we store session tokens in the database, even
  though Phoenix already provides a session cookie, is because
  Phoenix' default session cookies are not persisted, they are
  simply signed and potentially encrypted. This means they are
  valid indefinitely, unless you change the signing/encryption
  salt.

  Therefore, storing them allows individual user
  sessions to be expired. The token system can also be extended
  to store additional data, such as the device used for logging in.
  You could then use this information to display all valid sessions
  and devices in the UI and allow users to explicitly expire any
  session they deem invalid.
  """
  def build_session_token(user) do
    token = :crypto.strong_rand_bytes(@rand_size)
    {token, %UserToken{token: token, context: "session", user_id: user.id}}
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any.

  The token is valid if it matches the value in the database and it has
  not expired (after @session_validity_in_days).
  """
  def verify_session_token_query(token) do
    query =
      from token in token_and_context_query(token, "session"),
        join: user in assoc(token, :user),
        where: token.inserted_at > ago(@session_validity_in_days, "day"),
        select: user

    {:ok, query}
  end

  @doc """
  Builds a token and its hash to be delivered to the user's email.

  The non-hashed token is sent to the user email while the
  hashed part is stored in the database. For the 256-bit random tokens this
  builds, the original token cannot be reconstructed, which means anyone with
  read-only access to the database cannot directly use the token in the
  application to gain access. That does NOT extend to a short human-entered
  code: six digits are reversible from a plain digest, so the confirmation-code
  path (`build_confirmation_code/1`) stores a slow salted PBKDF2 derivation
  instead — see the moduledoc. Furthermore, if the user changes their email in
  the system, the tokens sent to the previous email are no longer valid.

  Users can easily adapt the existing code to provide other types of delivery methods,
  for example, by phone numbers.
  """
  def build_email_token(user, context) do
    build_hashed_token(user, context, user.email)
  end

  defp build_hashed_token(user, context, sent_to) do
    token = :crypto.strong_rand_bytes(@rand_size)
    hashed_token = hash_token(token)

    {Base.url_encode64(token, padding: false),
     %UserToken{
       token: hashed_token,
       context: context,
       sent_to: sent_to,
       user_id: user.id
     }}
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any.

  The given token is valid if it matches its hashed counterpart in the
  database and the user email has not changed. This function also checks
  if the token is being used within a certain period, depending on the
  context. The default contexts supported by this function are either
  "confirm", for account confirmation emails.

  Confirmation codes no longer verify through this query: they are stored as
  slow salted derivations in the same column and checked with
  `confirmation_code_matches?/2` against rows looked up by user and context.
  """
  def verify_email_token_query(token, context) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = hash_token(decoded_token)
        days = days_for_context(context)

        query =
          from token in token_and_context_query(hashed_token, context),
            join: user in assoc(token, :user),
            where: token.inserted_at > ago(^days, "day") and token.sent_to == user.email,
            select: user

        {:ok, query}

      :error ->
        :error
    end
  end

  defp days_for_context("confirm"), do: @confirm_validity_in_days

  def confirm_validity_in_days, do: @confirm_validity_in_days

  def hash_token(binary) when is_binary(binary), do: :crypto.hash(@hash_algorithm, binary)

  @doc """
  Returns the PBKDF2 iteration count used for new confirmation codes.

  Read at run time from `config :pnyx, :confirmation_code_iterations`,
  defaulting to the count measured on the deployment host.
  """
  def confirmation_code_iterations do
    case Application.get_env(
           :pnyx,
           :confirmation_code_iterations,
           @default_confirmation_code_iterations
         ) do
      iterations when is_integer(iterations) and iterations > 0 ->
        iterations

      _other ->
        @default_confirmation_code_iterations
    end
  end

  @doc """
  Builds the six-digit confirmation code and the token row to store for it.

  The stored value is `hash_confirmation_code/2`'s encoding, i.e. one slow
  salted derivation, so requesting a code costs exactly one slow hash.

  `sent_to` is the address the code was mailed to, the member's own by
  default. The change of address for a confirmed account passes the new
  address instead: the code is mailed there, and the member's stored
  address stays until that code is confirmed.
  """
  def build_confirmation_code(%User{} = user) do
    build_confirmation_code(user, user.email)
  end

  def build_confirmation_code(%User{} = user, sent_to) do
    code = generate_code()
    hashed_code = hash_confirmation_code(code)

    {code,
     %UserToken{
       token: hashed_code,
       context: "confirm",
       sent_to: sent_to,
       user_id: user.id
     }}
  end

  @doc """
  Encodes a slow salted derivation of `code` for the `token` column.

  Format: `pbkdf2-sha256$<iterations>$<base64url(salt)>$<base64url(hash)>`,
  documented in the moduledoc. `iterations` defaults to
  `confirmation_code_iterations/0`. A fresh 16-byte salt is drawn on every
  call, so the same code never yields the same stored value twice.
  """
  def hash_confirmation_code(code, iterations \\ nil) when is_binary(code) do
    iterations = iterations || confirmation_code_iterations()
    salt = :crypto.strong_rand_bytes(@pbkdf2_salt_size)
    hash = :crypto.pbkdf2_hmac(:sha256, code, salt, iterations, @pbkdf2_key_length)

    Enum.join(
      [@pbkdf2_prefix, Integer.to_string(iterations), encode64(salt), encode64(hash)],
      "$"
    )
  end

  @doc """
  Checks a submitted confirmation `code` against a stored value.

  Returns `true` only when `stored` parses as the encoding above and the code
  derives the same key under the stored salt and iteration count; the
  comparison itself is constant time. Any stored value in another format
  (including the pre-change bare `SHA-256` digest) returns `false`.
  """
  def confirmation_code_matches?(stored, code) when is_binary(stored) and is_binary(code) do
    with [@pbkdf2_prefix, iterations, salt, hash] <- split_stored(stored),
         {iterations, ""} <- Integer.parse(iterations),
         true <- iterations > 0,
         {:ok, salt} <- decode64(salt),
         {:ok, hash} <- decode64(hash),
         true <- byte_size(hash) > 0 do
      candidate = :crypto.pbkdf2_hmac(:sha256, code, salt, iterations, byte_size(hash))
      :crypto.hash_equals(candidate, hash)
    else
      _other -> false
    end
  end

  def confirmation_code_matches?(_stored, _code), do: false

  defp split_stored(stored) do
    case :binary.split(stored, "$", [:global]) do
      [prefix, iterations, salt, hash] -> [prefix, iterations, salt, hash]
      _other -> :error
    end
  end

  defp encode64(binary), do: Base.url_encode64(binary, padding: false)

  defp decode64(encoded) do
    case Base.url_decode64(encoded, padding: false) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> :error
    end
  end

  def build_live_login_token(user) do
    build_hashed_token(user, "live_login", user.email)
  end

  defp generate_code do
    Enum.map_join(1..@confirmation_code_length, fn _ ->
      <<byte>> = :crypto.strong_rand_bytes(1)
      Integer.to_string(rem(byte, 10))
    end)
  end

  def verify_live_login_token_query(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = hash_token(decoded_token)

        query =
          from token in token_and_context_query(hashed_token, "live_login"),
            join: user in assoc(token, :user),
            where: token.inserted_at > ago(@live_login_validity_in_minutes, "minute"),
            select: {token, user}

        {:ok, query}

      :error ->
        :error
    end
  end

  @doc """
  Returns the token struct for the given token value and context.
  """
  def token_and_context_query(token, context) do
    from UserToken, where: [token: ^token, context: ^context]
  end

  @doc """
  Gets all tokens for the given user for the given contexts.
  """
  def user_and_contexts_query(user, :all) do
    from t in UserToken, where: t.user_id == ^user.id
  end

  def user_and_contexts_query(user, [_ | _] = contexts) do
    from t in UserToken, where: t.user_id == ^user.id and t.context in ^contexts
  end
end
