defmodule Pnyx.Accounts do
  @moduledoc """
  The Accounts context.

  Trial-critical invariants (enforced here and at the completion
  controller, never by hiding a UI control):

  - **OIDC self-registration only.** An account is created by provider
    sign-in WITHOUT an email. The member adds one on the
    account-completion surface (`set_registration_email/2`), and
    `deliver_user_confirmation_instructions/2` mails a six-digit code
    valid for one day (`UserToken.confirm_validity_in_days/0`).
  - **The code is attempt-capped.** Each wrong code increments the
    token's failed-attempt counter and the fifth wrong attempt deletes
    the token (`@max_confirmation_code_attempts`), so a code cannot be
    guessed indefinitely. The request and confirm endpoints are
    additionally rate limited per account AND per IP at
    `AccountCompletionController`.
  - **Membership is assigned at confirmation time, never at
    registration.** `confirm_user_with_code/2` applies the gate in
    `Pnyx.Oidc.membership_role/2`: by confirmed-email domain
    against the provider's allowlist, or — with
    `:membership_approval_mode` on — always `waiting_list`, pending an
    operator's Approve/Deny on `/admin/approvals`.
  """

  import Ecto.Query, warn: false
  require Logger

  alias Pnyx.Repo

  alias Pnyx.Accounts.{ApiKey, FoundingOperator, User, UserToken, UserNotifier}
  alias Pnyx.Accounts.Permissions
  alias Pnyx.Authors.Author
  alias Pnyx.Countries
  alias Pnyx.RateLimiter
  alias Pnyx.RateLimiter.RateLimit
  ## Database getters

  @doc """
  Gets a user by email.

  ## Examples

      iex> get_user_by_email("foo@example.com")
      %User{}

      iex> get_user_by_email("unknown@example.com")
      nil

  """
  def get_user_by_email(email) when is_binary(email) do
    Repo.get_by(User, email: User.normalize_email(email))
  end

  @doc """
  Gets a user by username.

  ## Examples

      iex> get_user_by_username("foo")
      %User{}

      iex> get_user_by_username("unknown")
      nil

  """
  def get_user_by_username(username) when is_binary(username) do
    query =
      from u in User,
        join: a in Author,
        on: u.author_id == a.id,
        where: a.twitter_username == ^username,
        select: u,
        preload: [author: a]

    Repo.one(query)
  end

  @doc """
  Gets a user by twitter id or username.

  ## Examples

      iex> get_user_by_twitter_id_or_username("123", "foo")
      %User{}

      iex> get_user_by_twitter_id_or_username("123", "unknown")
      nil

  """
  def get_user_by_twitter_id_str_or_username(nil, twitter_username),
    do: get_user_by_username(twitter_username)

  def get_user_by_twitter_id_str_or_username(twitter_id_str, twitter_username) do
    query =
      from u in User,
        join: a in Author,
        on: u.author_id == a.id,
        where: a.twitter_id_str == ^twitter_id_str,
        select: u,
        preload: [author: a]

    Repo.one(query) || get_user_by_username(twitter_username)
  end

  @doc """
  Gets a user by email and password.

  ## Examples

      iex> get_user_by_email_and_password("foo@example.com", "correct_password")
      %User{}

      iex> get_user_by_email_and_password("foo@example.com", "invalid_password")
      nil

  """
  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = Repo.get_by(User, email: User.normalize_email(email))
    if User.valid_password?(user, password), do: user
  end

  @doc """
  Gets a single user.

  Raises `Ecto.NoResultsError` if the User does not exist.

  ## Examples

      iex> get_user!(123)
      %User{}

      iex> get_user!(456)
      ** (Ecto.NoResultsError)

  """
  def get_user!(id), do: Repo.get!(User, id)

  @doc """
  Gets a single user, or nil.
  """
  @spec get_user(integer()) :: User.t() | nil
  def get_user(id), do: Repo.get(User, id)

  def get_user!(id, include: tables) do
    Repo.get!(User, id) |> Repo.preload(tables)
  end

  ## User registration

  # Local (email/password or email magic-link) registration is DISABLED
  # by owner ruling 2026-10-04: the only self-serve doors are OIDC
  # providers (`oidc_register_user`); local accounts are operator
  # accounts provisioned out-of-band (mix pnyx.set_operator, C2).
  # register_user/2 and register_passwordless_user/2 stay as compile
  # targets for the retired signup flow until C4 removes it.

  @doc false
  def register_user(user_attrs, author_attrs \\ %{}) do
    author_attrs = Map.put(author_attrs, "twin_origin", false)
    user_attrs = Map.put(user_attrs, "signup_method", "email")

    Ecto.Multi.new()
    |> Ecto.Multi.insert(:author, Author.changeset(%Author{}, author_attrs))
    |> Ecto.Multi.insert(:user, fn %{author: author} ->
      User.password_registration_changeset(%User{}, Map.put(user_attrs, "author_id", author.id))
    end)
    |> Repo.transaction()
  end

  @doc """
  Registers an email user without a password. The email must be verified before
  the account can be used.

  DISABLED surface (owner ruling 2026-10-04): no web route may reach this;
  local account creation happens out-of-band only (mix pnyx.set_operator,
  roleRedesignPlan-2026-10-04.md).
  """
  def register_passwordless_user(user_attrs, author_attrs \\ %{}) do
    author_attrs = Map.put(author_attrs, "twin_origin", false)
    user_attrs = Map.put(user_attrs, "signup_method", "email")

    Ecto.Multi.new()
    |> Ecto.Multi.insert(:author, Author.changeset(%Author{}, author_attrs))
    |> Ecto.Multi.insert(:user, fn %{author: author} ->
      User.passwordless_registration_changeset(
        %User{},
        Map.put(user_attrs, "author_id", author.id)
      )
    end)
    |> Repo.transaction()
  end

  @doc """
  Registers a user via ORCID sign-up.

  Creates a new author and user, then caches the employments snapshot in
  an `OrcidProfile`. No role is assigned here: admission happens later,
  at email-confirmation time, through the membership gate
  (`Pnyx.Oidc.membership_role/2`) — the confirmed email's domain
  must be on the provider's allowlist to earn `"user"`, and everything
  else lands `"waiting_list"` (with `membership_approval_mode` on, every
  registration lands `"waiting_list"` for operator approval).
  """
  def orcid_register_user(user_attrs, author_attrs \\ %{}, employments \\ []) do
    author_attrs = author_attrs |> stringify_keys() |> Map.put("twin_origin", false)
    user_attrs = user_attrs |> stringify_keys() |> Map.put("signup_method", "orcid")

    Ecto.Multi.new()
    |> Ecto.Multi.insert(:author, Author.changeset(%Author{}, author_attrs))
    |> Ecto.Multi.insert(:user, fn %{author: author} ->
      User.orcid_registration_changeset(%User{}, Map.put(user_attrs, "author_id", author.id))
    end)
    |> Ecto.Multi.insert(:orcid_profile, fn %{user: user} ->
      Pnyx.Orcid.OrcidProfile.changeset(%Pnyx.Orcid.OrcidProfile{}, %{
        orcid_id: user_attrs["orcid_id"],
        user_id: user.id,
        employments: employments
      })
    end)
    |> Repo.transaction()
  end

  @doc """
  Gets a user by ORCID iD (log-in path for existing ORCID users).
  """
  def get_user_by_orcid_id(orcid_id) when is_binary(orcid_id) do
    Repo.get_by(User, orcid_id: orcid_id)
    |> Repo.preload(:author)
  end

  def get_user_by_orcid_id(_), do: nil

  @doc """
  Registers a user via any configured OIDC provider. The signup_method
  records the provider name; the role is decided at email confirmation
  time by the provider's email-domain allowlist (members here always
  start unconfirmed or waiting — direct "user" role assignment requires
  a verified organizational email).
  """
  def oidc_register_user(
        user_attrs,
        author_attrs,
        %Pnyx.Oidc.Provider{} = provider,
        extras
      ) do
    author_attrs = author_attrs |> stringify_keys() |> Map.put("twin_origin", false)

    user_attrs =
      user_attrs
      |> stringify_keys()
      |> maybe_backfill_orcid_id(provider)
      |> Map.put("signup_method", "oidc:" <> provider.name)
      # Registration never grants membership on its own: the role starts
      # in the waiting list and the confirmation-time email-domain gate
      # promotes it. Admins may still grant roles explicitly afterwards.
      |> Map.put("role", user_attrs["role"] || "waiting_list")
      |> Map.put("provider", provider.name)
      |> Map.put("provider_subject", user_attrs["provider_subject"])

    Ecto.Multi.new()
    |> Ecto.Multi.insert(:author, Author.changeset(%Author{}, author_attrs))
    |> Ecto.Multi.insert(:user, fn %{author: author} ->
      User.oidc_registration_changeset(%User{}, Map.put(user_attrs, "author_id", author.id))
    end)
    |> maybe_record_orcid_profile(provider, user_attrs, extras)
    |> Repo.transaction()
    |> apply_declared_operator_role()
  end

  # A declared operator becomes an operator at the sign-in that creates the
  # account too. The binding runs after the insert transaction commits, so
  # `update_role/2` can take its own row lock without deadlocking against the
  # uncommitted insert.
  defp apply_declared_operator_role({:ok, %{user: user} = changes}) do
    case bind_declared_operator_role(user) do
      {:ok, bound_user} -> {:ok, %{changes | user: bound_user}}
      {:error, changeset} -> {:error, :declared_operator_role, changeset, %{}}
    end
  end

  defp apply_declared_operator_role(other), do: other

  # ORCID-type providers keep the employments cache; standard ones have
  # nothing extra to record.
  defp maybe_record_orcid_profile(
         multi,
         %Pnyx.Oidc.Provider{provider_type: :orcid},
         user_attrs,
         extras
       ) do
    employments = Map.get(extras || %{}, :employments, [])

    Ecto.Multi.insert(multi, :orcid_profile, fn %{user: user} ->
      Pnyx.Orcid.OrcidProfile.changeset(%Pnyx.Orcid.OrcidProfile{}, %{
        orcid_id: user_attrs["provider_subject"],
        user_id: user.id,
        employments: employments
      })
    end)
  end

  defp maybe_record_orcid_profile(multi, %Pnyx.Oidc.Provider{}, _user_attrs, _extras) do
    multi
  end

  # ORCID legacy compatibility: the users/authors orcid_id columns and
  # unique indexes still exist, so the generic registration writes the
  # same columns a pre-Stage-9 account would have had.
  defp maybe_backfill_orcid_id(attrs, %Pnyx.Oidc.Provider{provider_type: :orcid}) do
    Map.put(attrs, "orcid_id", attrs["provider_subject"])
  end

  defp maybe_backfill_orcid_id(attrs, %Pnyx.Oidc.Provider{}), do: attrs

  ## Declared operators (owner ruling 2026-12-05, revised: an entry names
  ## BOTH the sign-in provider and the person's identifier at it)

  @operator_oidc_ids_var "OPERATOR_OIDC_IDS"
  @orcid_id_pattern ~r/^\d{4}-\d{4}-\d{4}-\d{3}[\dX]$/
  @provider_name_pattern ~r/^[a-z0-9]+(-[a-z0-9]+)*$/

  @typedoc """
  A sign-in provider name and the identifier a person has at it: the
  shape of one `OPERATOR_OIDC_IDS` entry and of an account's sign-in
  identity.
  """
  @type operator_identity :: {String.t(), String.t()}

  @doc """
  Parses the `OPERATOR_OIDC_IDS` setting into provider-plus-identifier
  entries.

  The setting holds one or more entries separated by semicolons. Each
  entry is the configured provider's name, a comma, and the person's
  identifier at that provider; spaces around either part are ignored.
  Provider names are compared and returned in lower case, as they are
  stored in the provider table (ORCID is `orcid`). An identifier for
  the `orcid` provider is normalised to the canonical hyphenated
  upper-case ORCID iD form (hyphens optional, final x either case);
  for every other provider the identifier is the provider subject,
  kept exactly as written (non-empty, without whitespace). Blank or
  absent means no declared operators.

  For example:

      orcid, 0000-0002-0000-0000 ; another-provider, abc123

  A malformed entry raises: a bad entry is a configuration error, and
  the application refuses to start rather than quietly declaring fewer
  operators than the server asked for.
  """
  @spec parse_operator_oidc_ids(String.t() | nil) :: [operator_identity()]
  def parse_operator_oidc_ids(nil), do: []
  def parse_operator_oidc_ids(""), do: []

  def parse_operator_oidc_ids(value) when is_binary(value) do
    value
    |> String.split(";")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&parse_operator_oidc_entry!/1)
  end

  defp parse_operator_oidc_entry!(entry) do
    case String.split(entry, ",") do
      [provider, identifier] ->
        provider = provider |> String.trim() |> String.downcase()
        identifier = String.trim(identifier)
        validate_operator_oidc_entry!(provider, identifier, entry)

      _ ->
        raise malformed_operator_entry!(entry)
    end
  end

  defp validate_operator_oidc_entry!(provider, identifier, entry) do
    cond do
      not Regex.match?(@provider_name_pattern, provider) ->
        raise malformed_operator_entry!(entry)

      identifier == "" or Regex.match?(~r/\s/, identifier) ->
        raise malformed_operator_entry!(entry)

      provider == "orcid" ->
        case normalize_orcid_id(identifier) do
          nil -> raise invalid_operator_orcid!(entry)
          orcid_id -> {"orcid", orcid_id}
        end

      true ->
        {provider, identifier}
    end
  end

  defp malformed_operator_entry!(entry) do
    RuntimeError.exception("""
    #{@operator_oidc_ids_var} contains a malformed entry: #{inspect(entry)}
    Every entry must be "provider, identifier": the name of a provider
    configured for this instance, a comma, and the person's identifier at
    that provider. Separate entries with semicolons, for example:
        orcid, 0000-0002-0000-0000 ; another-provider, abc123
    Fix the value; the application will not start while an entry is
    malformed.
    """)
  end

  defp invalid_operator_orcid!(entry) do
    RuntimeError.exception("""
    #{@operator_oidc_ids_var} contains an invalid ORCID iD for provider "orcid": #{inspect(entry)}
    An identifier for the orcid provider must be a valid ORCID iD, for
    example 0000-0002-0000-0000. Fix the value; the application will not
    start while an entry is malformed.
    """)
  end

  @doc """
  Returns the ORCID iD in canonical hyphenated upper-case form, or `nil`
  when the value is not an ORCID iD.
  """
  @spec normalize_orcid_id(String.t() | nil) :: String.t() | nil
  def normalize_orcid_id(value) when is_binary(value) do
    digits =
      value
      |> String.trim()
      |> String.replace("-", "")
      |> String.upcase()

    case digits do
      <<a::binary-size(4), b::binary-size(4), c::binary-size(4), d::binary-size(4)>> ->
        candidate = "#{a}-#{b}-#{c}-#{d}"
        if Regex.match?(@orcid_id_pattern, candidate), do: candidate

      _ ->
        nil
    end
  end

  def normalize_orcid_id(_), do: nil

  @doc """
  The account's sign-in identity as `{provider_name, identifier}`, or
  `nil` when the account carries none.

  An account created through the generic OIDC path stores its provider
  name and provider subject; the legacy ORCID path stored only the ORCID
  iD, so it is reported as provider `"orcid"`. The ORCID identifier is
  returned in canonical form, matching the parser.
  """
  @spec sign_in_identity(User.t() | nil) :: operator_identity() | nil
  def sign_in_identity(%User{provider: provider, provider_subject: subject})
      when is_binary(provider) and provider != "" and is_binary(subject) and subject != "" do
    normalize_operator_identity(provider, subject)
  end

  def sign_in_identity(%User{orcid_id: orcid_id}) when is_binary(orcid_id) do
    case normalize_orcid_id(orcid_id) do
      nil -> nil
      normalized -> {"orcid", normalized}
    end
  end

  def sign_in_identity(_), do: nil

  defp normalize_operator_identity(provider, identifier)
       when is_binary(provider) and is_binary(identifier) do
    provider = String.downcase(String.trim(provider))

    if provider == "orcid" do
      case normalize_orcid_id(identifier) do
        nil -> nil
        normalized -> {"orcid", normalized}
      end
    else
      {provider, identifier}
    end
  end

  defp normalize_operator_identity(_provider, _identifier), do: nil

  defp declared_operator_identity?({provider, identifier}, entries) do
    case normalize_operator_identity(provider, identifier) do
      nil ->
        false

      identity ->
        Enum.any?(entries, fn {entry_provider, entry_identifier} ->
          normalize_operator_identity(entry_provider, entry_identifier) == identity
        end)
    end
  end

  defp declared_operator_identity?(_identity, _entries), do: false

  @doc """
  Reads and parses the declared operator entries from the environment.
  """
  @spec operator_oidc_ids() :: [operator_identity()]
  def operator_oidc_ids do
    @operator_oidc_ids_var |> System.get_env() |> parse_operator_oidc_ids()
  end

  @doc """
  Startup check for `OPERATOR_OIDC_IDS` (owner ruling 2026-12-05).

  A malformed entry raises, naming the entry and the variable, and so
  does an identifier that is not a valid ORCID iD under the `orcid`
  provider. A production boot with an absent or empty list also raises:
  an instance must name its operators in the environment, so a forgotten
  setting stops the server instead of leaving it with no one who can
  administer it.

  Every provider named in the list must be a provider this instance has
  configured AND enabled. The enabled provider names are read from the
  provider table through `Pnyx.Oidc.list_enabled_providers/0` (the table
  is up by the time the application reaches this check), and an entry
  naming anything else refuses the boot, naming the unknown provider.
  This check therefore belongs in the application start sequence, beside
  the provider seeding check — never in `config/runtime.exs`.

  The environment and the enabled names are arguments rather than
  `Mix.env/0` reads, so the check is callable directly from a test and
  works in a release.
  """
  @spec verify_operator_oidc_ids!(String.t() | nil, atom(), [String.t()] | nil) :: :ok
  def verify_operator_oidc_ids!(
        raw_entries \\ System.get_env(@operator_oidc_ids_var),
        env \\ Application.get_env(:pnyx, :env, :dev),
        enabled_provider_names \\ nil
      ) do
    entries = parse_operator_oidc_ids(raw_entries)

    if entries == [] and env == :prod do
      raise RuntimeError, """
      #{@operator_oidc_ids_var} is empty. Set it to one or more entries of
      "provider, identifier", separated by semicolons, for the people who
      should become operators when they sign in. For example:
          orcid, 0000-0002-0000-0000 ; another-provider, abc123
      """
    end

    enabled =
      if entries == [], do: [], else: resolve_enabled_provider_names(enabled_provider_names)

    unknown_providers =
      entries
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()
      |> Enum.reject(&(&1 in enabled))

    if unknown_providers != [] do
      raise RuntimeError, """
      #{@operator_oidc_ids_var} names a provider that is not configured and enabled: #{Enum.map_join(unknown_providers, ", ", &inspect/1)}
      Every provider named in the list must be one this instance has
      configured and enabled. #{enabled_providers_note(enabled)}
      Fix the value or configure the provider; the application will not start
      while an entry names an unknown provider.
      """
    end

    :ok
  end

  defp resolve_enabled_provider_names(nil) do
    Pnyx.Oidc.list_enabled_providers()
    |> Enum.map(&(&1.name |> String.trim() |> String.downcase()))
  end

  defp resolve_enabled_provider_names(names) when is_list(names) do
    Enum.map(names, &(&1 |> String.trim() |> String.downcase()))
  end

  defp enabled_providers_note([]),
    do: "This instance currently has no configured and enabled providers."

  defp enabled_providers_note(enabled) do
    "Configured and enabled providers: #{Enum.join(enabled, ", ")}."
  end

  ## Founding operators (owner ruling 2026-12-05: the list present at the
  ## instance's FIRST production start is kept, and a founding operator can
  ## never lose the role)

  @doc """
  Records the founding operators, once, at the instance's first production
  start.

  The founding set is `OPERATOR_OIDC_IDS` as it stood when the instance
  first started in production: every provider-plus-identifier entry in it
  is written to the `founding_operators` table. The row is keyed by the
  provider and the identifier, not by an account, so a person who has not
  registered yet is recorded too. Once the table holds any row the
  function writes nothing, even when the deployment list has changed
  since — later additions and removals are not founding operators.

  A development or test start writes nothing. The list and the
  environment are arguments rather than reads, so the behaviour is
  callable directly from a test and works in a release, where `Mix.env/0`
  does not exist.
  """
  @spec record_founding_operators([operator_identity()], atom()) ::
          {:ok, :recorded} | {:ok, :already_recorded} | {:ok, :skipped}
  def record_founding_operators(
        identities \\ operator_oidc_ids(),
        env \\ Application.get_env(:pnyx, :env, :dev)
      ) do
    if env == :prod do
      record_founding_operators_once(identities)
    else
      {:ok, :skipped}
    end
  end

  defp record_founding_operators_once(identities) do
    identities =
      identities
      |> Enum.map(fn {provider, identifier} ->
        normalize_operator_identity(provider, identifier)
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    cond do
      identities == [] ->
        {:ok, :skipped}

      founding_operators_recorded?() ->
        {:ok, :already_recorded}

      true ->
        now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

        rows =
          Enum.map(identities, fn {provider, identifier} ->
            %{provider: provider, identifier: identifier, inserted_at: now, updated_at: now}
          end)

        # Two nodes booting at once insert the same set; the unique index
        # and the conflict clause keep one row per provider-plus-identifier.
        Repo.insert_all(FoundingOperator, rows, on_conflict: :nothing)

        Logger.info(
          "Recorded #{length(rows)} founding operator #{if length(rows) == 1, do: "identity", else: "identities"} at the first production start"
        )

        {:ok, :recorded}
    end
  end

  @doc """
  Whether the founding set has already been recorded.
  """
  @spec founding_operators_recorded?() :: boolean()
  def founding_operators_recorded? do
    Repo.exists?(FoundingOperator)
  end

  @doc """
  Lists the founding operators' provider-plus-identifier entries, ordered
  by provider and identifier. The orcid identifier is in canonical
  hyphenated upper-case form.
  """
  @spec list_founding_operator_identities() :: [operator_identity()]
  def list_founding_operator_identities do
    from(f in FoundingOperator,
      order_by: [f.provider, f.identifier],
      select: {f.provider, f.identifier}
    )
    |> Repo.all()
  end

  @doc """
  Whether an account — or a bare provider-plus-identifier entry — belongs
  to the founding set.

  Both parts are compared: the same identifier at a different provider is
  a different person. The check is by identity, so an operator who was
  declared at the first production start is protected whether or not an
  account existed then.
  """
  @spec founding_operator?(User.t() | operator_identity() | nil) :: boolean()
  def founding_operator?(%User{} = user) do
    case sign_in_identity(user) do
      nil -> false
      {provider, identifier} -> founding_operator?({provider, identifier})
    end
  end

  def founding_operator?({provider, identifier})
      when is_binary(provider) and is_binary(identifier) do
    case normalize_operator_identity(provider, identifier) do
      nil ->
        false

      {normalized_provider, normalized_identifier} ->
        Repo.exists?(
          from f in FoundingOperator,
            where: f.provider == ^normalized_provider and f.identifier == ^normalized_identifier
        )
    end
  end

  def founding_operator?(_), do: false

  @doc """
  Binds the operator role to an account whose sign-in provider and
  identifier are declared in `OPERATOR_OIDC_IDS`.

  Called at sign-in for every new and returning account: a listed
  provider-plus-identifier becomes `"admin"` (the stored operator role),
  whether the account was just created or has been a member for months.
  An account that is already an operator is returned untouched, and a
  blocked or spam account is never laundered into the role. Removing an
  entry from the list does not take the role away from an account that
  already holds it.

  The account's identity is the generic path's stored provider name and
  provider subject, or — for a legacy ORCID account — the provider
  `"orcid"` and its ORCID iD.
  """
  @spec bind_declared_operator_role(User.t(), [operator_identity()]) ::
          {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def bind_declared_operator_role(%User{} = user, declared_entries \\ operator_oidc_ids()) do
    cond do
      user.role == "admin" ->
        {:ok, user}

      true ->
        case sign_in_identity(user) do
          nil ->
            {:ok, user}

          identity ->
            if declared_operator_identity?(identity, declared_entries) do
              cond do
                user.role in ["blocked", "spam"] ->
                  log_skipped_declared_operator(user, identity)
                  {:ok, user}

                true ->
                  update_role(user, "admin")
              end
            else
              {:ok, user}
            end
        end
    end
  end

  # A declared identity that is skipped is a deliberate refusal to launder a
  # blocked or spam account into the operator role. It is logged so an
  # operator can see why a person they named is not an operator; the
  # identifier is truncated so the log does not carry the full value.
  defp log_skipped_declared_operator(%User{id: id, role: role}, {provider, identifier}) do
    Logger.warning(
      "Declared operator identity #{provider}, #{redact_operator_identifier(identifier)} " <>
        "not applied: account #{id} is #{role}"
    )
  end

  defp redact_operator_identifier(identifier) when is_binary(identifier) do
    if String.length(identifier) > 6 do
      String.slice(identifier, 0, 4) <> "…"
    else
      "…"
    end
  end

  @doc """
  Finds a user by generic provider identity (log-in path).
  """
  def get_user_by_provider_subject(provider_name, subject)
      when is_binary(provider_name) and is_binary(subject) do
    Repo.get_by(User, provider: provider_name, provider_subject: subject)
    |> Repo.preload(:author)
  end

  def get_user_by_provider_subject(_provider, _subject), do: nil

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), v} end)
  end

  @doc """
  Gets a user by author_id.

  Deterministic when several user rows claim the same author (A6,
  adversarial review 2026-11-15): `users.author_id` has no unique index, and
  this lookup runs in the vote-authorship guard on every member-facing vote
  write, so a duplicate claim must not raise `Ecto.MultipleResultsError`
  mid-write. Always returns the lowest matching id.
  """
  def get_user_by_author_id(author_id) do
    Repo.one(from u in User, where: u.author_id == ^author_id, order_by: u.id, limit: 1)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking user changes.

  ## Examples

      iex> change_user_registration(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_registration(%User{} = user, attrs \\ %{}) do
    User.password_registration_changeset(user, attrs, hash_password: false, validate_email: false)
  end

  def change_passwordless_registration(%User{} = user, attrs \\ %{}) do
    User.passwordless_registration_changeset(user, attrs, validate_email: false)
  end

  ## Settings

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user email.

  ## Examples

      iex> change_user_email(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_email(user, attrs \\ %{}) do
    User.email_changeset(user, attrs, validate_email: false)
  end

  @doc """
  Emulates that the email will change without actually changing
  it in the database.

  ## Examples

      iex> apply_user_email(user, "valid password", %{email: ...})
      {:ok, %User{}}

      iex> apply_user_email(user, "invalid password", %{email: ...})
      {:error, %Ecto.Changeset{}}

  """
  def apply_user_email(user, password, attrs) do
    user
    |> User.email_changeset(attrs)
    |> User.validate_current_password(password)
    |> Ecto.Changeset.apply_action(:update)
  end

  def update_user_phone_number(user, phone_number) do
    user
    |> User.phone_number_changeset(%{"phone_number" => phone_number})
    |> reset_phone_confirmation_on_change()
    |> Repo.update()
  end

  def welcome_update(%User{} = user, attrs) do
    user
    |> User.welcome_changeset(attrs)
    |> Repo.update()
  end

  ## Email about questions: the member's choices

  # The frequencies that send email. "none" is the stored default and
  # means no email at all, so it is never a frequency to list members for.
  @sendable_email_frequencies ["daily", "weekly", "biweekly"]

  @doc """
  Updates the member's three email choices (owner ruling 2026-12-06,
  review/emailDigestDesign-2026-12-06.md, part 1).

  The attributes are `email_frequency` (none, daily, weekly, biweekly),
  `email_open_question_lists` (activity, closing_date, both) and
  `email_include_ended_questions` (true or false). An attribute that is
  absent keeps its stored value; a value outside its allowed set is
  refused with its changeset and nothing is written. The write goes
  through the member's row, so a stale caller struct cannot put a choice
  back that a later save replaced.
  """
  @spec update_email_choices(User.t(), map()) ::
          {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def update_email_choices(%User{} = user, attrs) do
    Repo.transaction(fn ->
      current_user = locked_user!(user.id)

      case Repo.update(User.email_choices_changeset(current_user, attrs)) do
        {:ok, updated} -> updated
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
    |> case do
      {:ok, updated} -> {:ok, updated}
      {:error, changeset} -> {:error, changeset}
    end
  end

  @doc """
  Lists the members whose email frequency is the given one, oldest
  account first.

  The frequency must be one that sends email: daily, weekly or biweekly.
  Any other value raises `ArgumentError`, and so does `\"none\"`: that is
  the default for every member who has never chosen, so listing them
  would hand the caller the members who asked for no email.
  """
  @spec list_members_with_email_frequency(String.t()) :: [User.t()]
  def list_members_with_email_frequency(frequency)
      when frequency in @sendable_email_frequencies do
    Repo.all(from u in User, where: u.email_frequency == ^frequency, order_by: [asc: u.id])
  end

  def list_members_with_email_frequency(frequency) do
    raise ArgumentError,
          "unknown email frequency #{inspect(frequency)}; expected one of " <>
            Enum.map_join(@sendable_email_frequencies, ", ", &inspect/1)
  end

  @doc """
  Records on the member's row that the email about questions was sent
  at the given moment (design of record, part 3). The sending run calls
  it only after a successful send; a failed send leaves the previous
  value in place so the next run writes to the member again.
  """
  @spec mark_questions_email_sent(User.t(), DateTime.t()) ::
          {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def mark_questions_email_sent(%User{} = user, %DateTime{} = sent_at) do
    user
    |> Ecto.Changeset.change(questions_email_sent_at: DateTime.truncate(sent_at, :second))
    |> Repo.update()
  end

  def dismiss_newsletter_subscription_prompt(%User{} = user) do
    dismiss_account_completion_prompt(user, :newsletter_subscription_prompt_dismissed_at)
  end

  defp dismiss_account_completion_prompt(%User{} = user, field) do
    dismissed_at = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    user
    |> User.account_completion_prompt_changeset(%{field => dismissed_at})
    |> Repo.update()
  end

  ## Session

  @doc """
  Generates a session token.
  """
  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  @doc """
  Generates a login token that can be exchanged for a session later.
  """
  def generate_live_login_token(%User{} = user) do
    {token, user_token} = UserToken.build_live_login_token(user)
    Repo.insert!(user_token)
    token
  end

  @doc """
  Consumes a live login token and returns the associated user.
  """
  def consume_live_login_token(token) do
    with {:ok, query} <- UserToken.verify_live_login_token_query(token),
         {token_record, %User{} = user} <- Repo.one(query) do
      Repo.delete!(token_record)
      {:ok, user}
    else
      _ -> :error
    end
  end

  @doc """
  Gets the user with the given signed token.
  """
  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)

    Repo.one(query)
    |> Repo.preload(:author)
  end

  @doc """
  Deletes the signed token with the given context.
  """
  def delete_user_session_token(token) do
    Repo.delete_all(UserToken.token_and_context_query(token, "session"))
    :ok
  end

  ## Confirmation

  @doc """
  Sets the email on an unconfirmed account so the member can confirm it.

  An OIDC self-registration is created without an email, and the six-digit
  confirmation code can only be delivered once one is present. This is the
  write behind the account-completion surface; it refuses an account that is
  already confirmed and leaves the role to the confirmation-time membership
  gate (`confirm_user_with_code/2`).
  """
  def set_registration_email(%User{} = user, email) do
    if user.email_confirmed_at do
      {:error, :already_confirmed}
    else
      user
      |> User.email_changeset(%{email: email})
      |> Repo.update()
    end
  end

  @doc ~S"""
  Delivers a six-digit confirmation code to the given user.

  ## Examples

      iex> deliver_user_confirmation_instructions(user, &url(~p"/users/confirm/#{&1}"))
      {:ok, %{to: ..., body: ...}}

      iex> deliver_user_confirmation_instructions(confirmed_user, &url(~p"/users/confirm/#{&1}"))
      {:error, :already_confirmed}

  """
  # R-16 fix (2026-11-15): exactly one live confirmation token per
  # user — the delete of any prior code and the insert of the new one
  # are a single atomic unit, so overlapping code requests cannot
  # leave two live codes behind.
  #
  # Lane B request-path race (adversarial review 2026-11-15): the
  # transaction alone does NOT serialize two concurrent code REQUESTS —
  # under READ COMMITTED both transactions take their delete snapshot
  # before the other's insert commits, so both insert and TWO live codes
  # remain (there is no (user_id, context) unique constraint to stop
  # it), breaking the documented invalidation contract and multiplying
  # the guess budget per code. Fixed with a per-user transactional
  # advisory lock taken as the FIRST statement of the transaction (the
  # same pattern as Delegations' deleguee lock). CHOSEN over a partial
  # unique index on (user_id) WHERE context = 'confirm': the index
  # would surface the race as a 23505 raised out of insert! — a 500 on
  # the member's account-completion path — unless separately handled;
  # the lock keeps the serial-replacement contract with no migration.
  # Namespaced 89_232, distinct from Delegations' 89_231; the two-int
  # form cannot alias Oban's single-bigint locks (all < 2^32).
  @confirmation_request_lock_namespace 89_232

  def deliver_user_confirmation_instructions(%User{} = user, confirmation_url_fun)
      when is_function(confirmation_url_fun, 1) do
    case request_confirmation_code(user, nil, confirmation_url_fun) do
      {:ok, %{email: delivered_email}} -> {:ok, delivered_email}
      other -> other
    end
  end

  @doc """
  Sets the member's address (when `email` differs from the stored one) and
  issues a fresh six-digit confirmation code, in ONE transaction that holds
  the member's row lock for the whole change.

  This is the request path behind the account-completion page. Writing the
  address and the code together, under the same lock, is what keeps the
  address the code was mailed to equal to the address stored on the row:
  two overlapping requests serialize, and the last one writes both the
  address and the only live code. The confirm path refuses a code whose
  token records any other destination address.

  Returns the account as written together with the delivered email, so the
  caller reports the address that was actually used rather than its
  pre-transaction struct. A confirmed account is refused with
  `{:error, :already_confirmed}`; an invalid address is refused with its
  changeset and leaves both the stored address and the live code untouched.
  """
  @spec request_confirmation_code(User.t(), String.t() | nil, (String.t() -> String.t())) ::
          {:ok, %{user: User.t(), email: term()}}
          | {:error, :already_confirmed | Ecto.Changeset.t() | term()}
  def request_confirmation_code(%User{} = user, email, confirmation_url_fun)
      when is_function(confirmation_url_fun, 1) do
    _ = confirmation_url_fun
    email = email || user.email

    cond do
      user.email_confirmed_at ->
        {:error, :already_confirmed}

      is_nil(email) ->
        # No address on file and none submitted: the form re-renders with
        # the changeset rather than mailing a code to nobody.
        {:error, User.email_changeset(user, %{email: nil})}

      true ->
        issue_confirmation_code(user.id, email)
        |> case do
          {:ok, {current_user, code}} ->
            case UserNotifier.deliver_confirmation_instructions(current_user, code) do
              {:ok, delivered_email} -> {:ok, %{user: current_user, email: delivered_email}}
              other -> other
            end

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp issue_confirmation_code(user_id, email) do
    Repo.transaction(fn ->
      lock_confirmation_request!(user_id)
      current_user = locked_user!(user_id)

      cond do
        current_user.email_confirmed_at ->
          Repo.rollback(:already_confirmed)

        true ->
          with {:ok, current_user} <- put_confirmation_address(current_user, email) do
            Repo.delete_all(UserToken.user_and_contexts_query(current_user, ["confirm"]))

            {code, user_token} = UserToken.build_confirmation_code(current_user)
            Repo.insert!(user_token)
            {current_user, code}
          else
            {:error, changeset} -> Repo.rollback({:registration_email, changeset})
          end
      end
    end)
    |> case do
      {:error, {:registration_email, changeset}} -> {:error, changeset}
      other -> other
    end
  end

  # The advisory lock every code REQUEST takes first, keyed by the member
  # (see @confirmation_request_lock_namespace). The registration request
  # path and the change-of-address request path share it, so two requests
  # of either kind for one member serialize on the member's row.
  defp lock_confirmation_request!(user_id) do
    {:ok, _lock} =
      Repo.query("SELECT pg_advisory_xact_lock($1, $2)", [
        @confirmation_request_lock_namespace,
        user_id
      ])

    :ok
  end

  # The address and the code are written in the same transaction, so a
  # mismatch can only mean an older code: comparing here is what refuses it.
  defp put_confirmation_address(%User{} = user, nil), do: {:ok, user}

  defp put_confirmation_address(%User{} = user, email) do
    if same_address?(user.email, email) do
      {:ok, user}
    else
      user
      |> User.email_changeset(%{email: email})
      |> Repo.update()
    end
  end

  defp same_address?(left, right) when is_binary(left) and is_binary(right) do
    String.downcase(String.trim(left)) == String.downcase(String.trim(right))
  end

  defp same_address?(_left, _right), do: false

  @doc """
  Confirms a user using a six-digit verification code.
  """
  def confirm_user_with_code(%User{} = user, code) when is_binary(code) do
    if user.email_confirmed_at do
      {:error, :already_confirmed}
    else
      do_confirm_user_with_code(user, code)
    end
  end

  # P1 fix (2026-11-08): the six-digit confirmation code is only
  # brute-forceable for a bounded number of guesses. Every wrong code
  # increments the token's failed_attempts counter, and the fifth failure
  # deletes the token so the member must request a fresh code.
  @max_confirmation_code_attempts 5

  # R-16 fix (2026-11-15): the fetch, comparison, increment and the cap
  # deletion run in ONE transaction with the token rows locked FOR
  # UPDATE, so concurrent confirms serialize on the lock instead of each
  # observing pre-increment state and exceeding the cap. The
  # attempt-counting failures COMMIT (the increment must persist); only a
  # changeset failure rolls the transaction back. The success path
  # confirms the email and deletes every confirmation token in the same
  # transaction.
  #
  # Confirmation-address race (2026-12-05): the member row is locked FIRST
  # and its current address is the one compared with `token.sent_to`. A
  # code is only accepted for the address it was mailed to, so a code
  # issued to an address the member has since replaced cannot confirm the
  # new one. The request path takes the same row lock before writing the
  # address and the code, so both paths lock the user row and then the
  # token rows, in that order.
  # The code's stored form is a slow salted derivation (see
  # `UserToken.confirmation_code_matches?/2`), which a hash lookup cannot
  # find, so the rows are selected by user and context under the lock and
  # each stored value is checked against the submitted code in constant time.
  defp do_confirm_user_with_code(user, code) do
    Repo.transaction(fn ->
      current_user = locked_user!(user.id)

      if current_user.email_confirmed_at do
        Repo.rollback(:already_confirmed)
      else
        current_user.id
        |> locked_confirmation_tokens()
        |> confirm_with_locked_tokens(current_user, code)
      end
    end)
    |> case do
      {:ok, {:ok, confirmed_user}} ->
        confirmed_user = maybe_apply_membership_gate(confirmed_user)
        _ = Pnyx.PendingActions.process_staged(confirmed_user)
        {:ok, confirmed_user}

      {:ok, {:error, reason}} ->
        {:error, reason}

      {:error, :already_confirmed} ->
        {:error, :already_confirmed}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp confirm_with_locked_tokens([], _user, _code), do: {:error, :invalid_code}

  defp confirm_with_locked_tokens(tokens, user, code) do
    case Enum.find(tokens, &UserToken.confirmation_code_matches?(&1.token, code)) do
      nil ->
        register_failed_confirmation_attempt(List.first(tokens))

      token ->
        cond do
          confirmation_code_expired?(token) ->
            # An expired matching code is not a guess against the cap.
            {:error, :expired}

          not same_address?(token.sent_to, user.email) ->
            # The address this code was mailed to is no longer the member's
            # address, so the code cannot confirm the current one. It counts
            # against the token's attempt budget like any other wrong code.
            register_failed_confirmation_attempt(token)

          true ->
            case Repo.update(User.email_confirm_changeset(user)) do
              {:ok, confirmed_user} ->
                Repo.delete_all(UserToken.user_and_contexts_query(user, ["confirm"]))
                {:ok, confirmed_user}

              {:error, changeset} ->
                Repo.rollback(changeset)
            end
        end
    end
  end

  # A wrong code counts against the delivered code's token. At the cap the
  # token is deleted, so a leaked or brute-forced code dies instead of
  # being guessable indefinitely (rate limits alone do not bound this:
  # the account endpoint throttles frequency, not total guesses per code).
  # The row is locked FOR UPDATE by the caller, so `token.failed_attempts`
  # is the accurate pre-increment value.
  defp register_failed_confirmation_attempt(%UserToken{id: token_id} = token) do
    from(t in UserToken, where: t.id == ^token_id)
    |> Repo.update_all(inc: [failed_attempts: 1])

    if token.failed_attempts + 1 >= @max_confirmation_code_attempts do
      Repo.delete_all(from(t in UserToken, where: t.id == ^token_id))
      {:error, :code_invalidated}
    else
      {:error, :invalid_code}
    end
  end

  defp confirmation_code_expired?(%UserToken{inserted_at: inserted_at}) do
    max_age_seconds = UserToken.confirm_validity_in_days() * 86_400
    NaiveDateTime.diff(NaiveDateTime.utc_now(), inserted_at, :second) >= max_age_seconds
  end

  ## Changing the email address of a confirmed account (design of record,
  ## part 4)

  # The member's live confirmation codes, oldest first, locked FOR UPDATE.
  # Called after the member row is locked, so both confirm paths lock the
  # rows in the same order: the member first, then the codes.
  defp locked_confirmation_tokens(user_id) do
    from(token in UserToken,
      where: token.user_id == ^user_id and token.context == "confirm",
      order_by: [asc: token.id],
      lock: "FOR UPDATE"
    )
    |> Repo.all()
  end

  # Fixed windows for the change of address, shaped like the ones the
  # account-completion endpoints use (AccountCompletionController: a code
  # request 5 per account per window, a confirm 10 per account per
  # window), with the shared per-IP bucket replaced by a per-address one:
  # an address can be mailed at most 5 codes per window, whoever asks.
  @email_change_code_window 3_600
  @email_change_code_account_limit 5
  @email_change_code_address_limit 5
  @email_change_confirm_window 15 * 60
  @email_change_confirm_account_limit 10

  @doc """
  Issues the six-digit code that confirms a change of email address for
  an account whose email is already confirmed (design of record, part 4).

  The code is mailed to the NEW address and recorded against it, through
  the same machinery as the sign-in code: one live code per member (a
  request replaces any earlier one), the attempt counter and the expiry.
  Nothing else is written: the stored address, the confirmed state and
  the role are untouched until `confirm_email_change/2`.

  An account whose email is not confirmed is refused with
  `{:error, :not_confirmed}` (its address is set through
  `request_confirmation_code/3` instead). The new address is validated
  as a change of address: it must be a well-formed address, differ from
  the stored one, and not be the address of another account; a refused
  address comes back with its changeset and nothing is written and
  nothing is mailed. The request is rate limited per account and per new
  address; a request outside the limits is refused with
  `{:error, :rate_limited}` before any of the above runs.

  Returns the member, the address the code was mailed to (the
  normalised form) and the delivered email.
  """
  @spec request_email_change(User.t(), String.t()) ::
          {:ok, %{user: User.t(), pending_email: String.t(), email: term()}}
          | {:error, :not_confirmed | :rate_limited | Ecto.Changeset.t() | term()}
  def request_email_change(%User{} = user, new_email) when is_binary(new_email) do
    buckets = [
      {:email_change_code_address, new_email, @email_change_code_address_limit,
       @email_change_code_window},
      {:email_change_code_account, user.id, @email_change_code_account_limit,
       @email_change_code_window}
    ]

    if within_limits?(buckets) do
      case issue_email_change_code(user.id, new_email) do
        {:ok, {current_user, pending_email, code}} ->
          case UserNotifier.deliver_email_change_code(pending_email, code) do
            {:ok, delivered_email} ->
              {:ok, %{user: current_user, pending_email: pending_email, email: delivered_email}}

            other ->
              other
          end

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:error, :rate_limited}
    end
  end

  # Same shape as `issue_confirmation_code/2`: the request lock first,
  # then the member row, then the codes. A confirmed account never holds
  # a sign-in code (the request path refuses one, and confirming deletes
  # them all), so a live `confirm` code on a confirmed account IS the
  # pending change: the row records the new address in `sent_to`.
  defp issue_email_change_code(user_id, new_email) do
    Repo.transaction(fn ->
      lock_confirmation_request!(user_id)
      current_user = locked_user!(user_id)

      if current_user.email_confirmed_at do
        case User.email_changeset(current_user, %{email: new_email}) do
          %Ecto.Changeset{valid?: true} = changeset ->
            pending_email = Ecto.Changeset.get_change(changeset, :email)

            Repo.delete_all(UserToken.user_and_contexts_query(current_user, ["confirm"]))

            {code, user_token} = UserToken.build_confirmation_code(current_user, pending_email)
            Repo.insert!(user_token)

            {current_user, pending_email, code}

          %Ecto.Changeset{} = changeset ->
            Repo.rollback({:email_change, changeset})
        end
      else
        Repo.rollback(:not_confirmed)
      end
    end)
    |> case do
      {:error, {:email_change, changeset}} -> {:error, changeset}
      other -> other
    end
  end

  @doc """
  The address a pending change of email address is waiting for, or `nil`
  when the confirmed member has none.

  A code for a change of address is live for one day; this is the address
  it was mailed to, so the profile page can ask for the code again after a
  reload.
  """
  @spec pending_email_change_address(User.t() | nil) :: String.t() | nil
  def pending_email_change_address(%User{id: user_id, email_confirmed_at: at})
      when is_integer(user_id) and not is_nil(at) do
    Repo.one(
      from token in UserToken,
        where: token.user_id == ^user_id and token.context == "confirm",
        select: token.sent_to,
        order_by: [desc: token.id],
        limit: 1
    )
  end

  def pending_email_change_address(_user), do: nil

  @doc """
  Applies a change of email address when the six-digit code is right.

  The new address is the one the code was mailed to
  (`request_email_change/2`); the code alone decides, so a code mailed to
  one address can never install another. The code is held to the same
  protections as the sign-in code: a wrong code counts against the
  token, the fifth wrong code deletes it (`{:error, :code_invalidated}`),
  an expired code is refused with `{:error, :expired}`, and a request
  outside the per-account limit comes back `{:error, :rate_limited}`.
  The old address stays in place after a wrong code; the confirmed state
  never changes, so the member is never locked out and the role is not
  re-graded.
  """
  @spec confirm_email_change(User.t(), String.t()) ::
          {:ok, User.t()}
          | {:error,
             :not_confirmed
             | :rate_limited
             | :invalid_code
             | :code_invalidated
             | :expired
             | Ecto.Changeset.t()}
  def confirm_email_change(%User{} = user, code) when is_binary(code) do
    buckets = [
      {:email_change_confirm_account, user.id, @email_change_confirm_account_limit,
       @email_change_confirm_window}
    ]

    if within_limits?(buckets) do
      do_confirm_email_change(user, code)
    else
      {:error, :rate_limited}
    end
  end

  defp do_confirm_email_change(%User{} = user, code) do
    Repo.transaction(fn ->
      current_user = locked_user!(user.id)

      if current_user.email_confirmed_at do
        user.id
        |> locked_confirmation_tokens()
        |> confirm_email_change_with_locked_tokens(current_user, code)
      else
        Repo.rollback(:not_confirmed)
      end
    end)
    |> case do
      {:ok, {:ok, updated_user}} -> {:ok, updated_user}
      {:ok, {:error, reason}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp confirm_email_change_with_locked_tokens([], _user, _code), do: {:error, :invalid_code}

  defp confirm_email_change_with_locked_tokens(tokens, user, code) do
    case Enum.find(tokens, &UserToken.confirmation_code_matches?(&1.token, code)) do
      nil ->
        register_failed_confirmation_attempt(List.first(tokens))

      token ->
        if confirmation_code_expired?(token) do
          # An expired matching code is not a guess against the cap.
          {:error, :expired}
        else
          case Repo.update(User.email_changeset(user, %{email: token.sent_to})) do
            {:ok, updated_user} ->
              Repo.delete_all(UserToken.user_and_contexts_query(user, ["confirm"]))
              {:ok, updated_user}

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
        end
    end
  end

  # The two-bucket pre-flight of the controllers (E-1 mirror, house
  # pattern: UserSessionController, AccountCompletionController): every
  # bucket is read first and consumed only when all of them have room,
  # so a refusal at one leaves the other counters untouched. The shared
  # bucket (the address) is ordered first for the same reason the
  # per-IP bucket is there.
  defp within_limits?(buckets) do
    Enum.all?(buckets, &bucket_has_room?/1) and
      Enum.all?(buckets, fn {scope, key, limit, window_seconds} ->
        RateLimiter.allowed?(scope, key, limit, window_seconds)
      end)
  end

  # The read-only half of the limiter's fixed window, mirroring
  # `RateLimiter.check/4`'s bucket arithmetic: one row per
  # (scope, hashed key, window bucket), and a request may proceed while
  # the stored count is below the limit. The hash and bucket start must
  # stay in step with `check/4`; if they drift the pre-flight reads an
  # empty bucket and the consume in `within_limits?/1` still enforces the
  # cap.
  defp bucket_has_room?({scope, key, limit, window_seconds}) do
    bucket_start =
      DateTime.utc_now()
      |> DateTime.truncate(:second)
      |> DateTime.to_unix()
      |> div(window_seconds)
      |> Kernel.*(window_seconds)
      |> DateTime.from_unix!()
      |> DateTime.to_naive()

    RateLimit
    |> Repo.get_by(
      scope: to_string(scope),
      key_hash: :crypto.hash(:sha256, RateLimiter.normalize_identity(key)),
      bucket_start: bucket_start
    )
    |> case do
      nil -> true
      %RateLimit{count: count} -> count < limit
    end
  end

  # R-6 fix (2026-11-15): the row is re-read under the FOR UPDATE lock and
  # every write path below locks the same single row, so the caller's
  # struct is never trusted for the transition itself. The locked read is
  # shared by `update_role/2` (unchecked, for the operator mix task) and
  # `update_role_if_current/3` (state-machine transitions that refuse a
  # moved row — the approvals worklist and the confirmation-time
  # membership gate, lane B).
  defp locked_user!(user_id) do
    from(user in User, where: user.id == ^user_id, lock: "FOR UPDATE")
    |> Repo.one!()
  end

  def update_role(user, role) do
    Repo.transaction(fn ->
      current_user = locked_user!(user.id)

      if founding_operator_role_removal?(current_user, role) do
        Repo.rollback(:founding_operator)
      else
        if declared_operator_role_removal?(current_user, role) do
          Repo.rollback(:declared_operator)
        else
          case Repo.update(User.role_changeset(current_user, %{role: role})) do
            {:ok, updated_user} ->
              session_tokens = invalidate_sessions_if_role_changed(current_user, updated_user)

              {updated_user, session_tokens}

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
        end
      end
    end)
    |> case do
      {:ok, {updated_user, session_tokens}} ->
        broadcast_session_disconnects(session_tokens)
        {:ok, updated_user}

      {:error, :founding_operator} ->
        {:error, :founding_operator}

      {:error, :declared_operator} ->
        {:error, :declared_operator}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  # Owner ruling 2026-12-05: a founding operator can never lose the
  # operator role. The guard sits on the writer that every role change
  # goes through — the Operators page, the command-line task, and any
  # future caller — not only on the surface that happens to call it. The
  # decision is made on the row re-read under `FOR UPDATE`, by iD, so a
  # stale struct cannot slip past it.
  defp founding_operator_role_removal?(%User{role: "admin"} = user, role) when role != "admin" do
    founding_operator?(user)
  end

  defp founding_operator_role_removal?(_user, _role), do: false

  # A person still named in OPERATOR_OIDC_IDS becomes an operator again at
  # their next sign-in, so removing the stored role here would last only
  # until then. The removal is refused with its own reason; the durable
  # order is the deployment entry first, then the page.
  defp declared_operator_role_removal?(%User{role: "admin"} = user, role) when role != "admin" do
    case sign_in_identity(user) do
      nil -> false
      identity -> declared_operator_identity?(identity, operator_oidc_ids())
    end
  end

  defp declared_operator_role_removal?(_user, _role), do: false

  @doc """
  Like `update_role/2`, but the transition happens only when the row
  re-read under the FOR UPDATE lock still carries `expected_role`.

  This closes the wrong-state race (R-6): a caller holding a stale struct
  that passed an outer `waiting_list` pattern-match can no longer
  transition a row a concurrent decision already moved — the recheck is
  made on the LOCKED row, so at most one decision lands per account.
  """
  @spec update_role_if_current(User.t(), String.t(), String.t()) ::
          {:ok, User.t()}
          | {:error, :not_current | :founding_operator}
          | {:error, Ecto.Changeset.t()}
  def update_role_if_current(%User{id: user_id}, role, expected_role) do
    Repo.transaction(fn ->
      current_user = locked_user!(user_id)

      cond do
        current_user.role != expected_role ->
          Repo.rollback(:not_current)

        founding_operator_role_removal?(current_user, role) ->
          Repo.rollback(:founding_operator)

        true ->
          case Repo.update(User.role_changeset(current_user, %{role: role})) do
            {:ok, updated_user} ->
              session_tokens = invalidate_sessions_if_role_changed(current_user, updated_user)

              {updated_user, session_tokens}

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
      end
    end)
    |> case do
      {:ok, {updated_user, session_tokens}} ->
        broadcast_session_disconnects(session_tokens)
        {:ok, updated_user}

      {:error, :not_current} ->
        {:error, :not_current}

      {:error, :founding_operator} ->
        {:error, :founding_operator}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp broadcast_session_disconnects(session_tokens) do
    Enum.each(session_tokens, fn token ->
      PnyxWeb.Endpoint.broadcast(
        "users_sessions:#{Base.url_encode64(token)}",
        "disconnect",
        %{}
      )
    end)
  end

  defp invalidate_sessions_if_role_changed(%{role: role}, %{role: role}), do: []

  defp invalidate_sessions_if_role_changed(_current_user, updated_user) do
    tokens =
      from(token in UserToken,
        where: token.user_id == ^updated_user.id and token.context == "session",
        select: token.token
      )
      |> Repo.all()

    Repo.delete_all(
      from(token in UserToken,
        where: token.user_id == ^updated_user.id and token.context == "session"
      )
    )

    if Permissions.blocked?(updated_user) do
      Repo.delete_all(from(api_key in ApiKey, where: api_key.user_id == ^updated_user.id))
    end

    tokens
  end

  def admin?(%User{role: "admin"}), do: true
  def admin?(_), do: false

  @doc """
  Lists every operator account, oldest first, with the author preloaded.

  The operator page reads this; the role itself is the stored `"admin"`
  value.
  """
  @spec list_operators() :: [User.t()]
  def list_operators do
    User
    |> where([u], u.role == "admin")
    |> order_by([u], asc: u.id)
    |> preload(:author)
    |> Repo.all()
  end

  @doc """
  Finds the accounts an operator can promote, by name, email or ORCID iD.

  Only approved members (`"user"`) are returned: an existing operator is
  already on the page, a blocked or spam account must never be promoted
  into the role, and a waiting-list account has not passed the approval
  gate, so it is not offered. A blank query returns nothing rather than
  the whole table.
  """
  @spec search_members(String.t() | nil) :: [User.t()]
  def search_members(query) when is_binary(query) do
    query = String.trim(query)

    if query == "" do
      []
    else
      pattern = "%" <> query <> "%"

      from(u in User,
        join: a in assoc(u, :author),
        where: u.role == "user",
        where:
          ilike(a.name, ^pattern) or ilike(u.email, ^pattern) or
            ilike(u.orcid_id, ^pattern),
        order_by: [asc: u.id],
        limit: 25,
        preload: [author: a]
      )
      |> Repo.all()
    end
  end

  def search_members(_), do: []

  @doc """
  Promotes a member to operator.

  The acting user is required and must be an operator; anyone else gets
  `{:error, :forbidden}` and nothing is written. The target is re-read
  from the table, so a stale caller struct cannot promote an account
  another decision has since blocked or moved. The write goes through
  `update_role/2`, which revokes the target's live sessions when the
  role changes. An operator cannot be promoted (already one); a
  blocked, spam or otherwise ineligible account is refused with
  `{:error, :role_not_eligible}`; and an account still on the waiting
  list is refused with `{:error, :waiting_list}` (owner ruling: the
  waiting list is the approval gate, and a later removal would leave the
  person a full member without ever passing it).
  """
  @spec promote_operator(User.t() | nil, User.t() | nil) ::
          {:ok, User.t()}
          | {:error,
             :forbidden
             | :not_found
             | :already_operator
             | :waiting_list
             | :role_not_eligible
             | Ecto.Changeset.t()}
  def promote_operator(%User{} = actor, target) do
    cond do
      not acting_operator?(actor) -> {:error, :forbidden}
      is_nil(target) -> {:error, :not_found}
      true -> promote_member(actor, target)
    end
  end

  def promote_operator(_actor, _target), do: {:error, :forbidden}

  defp promote_member(actor, %User{id: target_id}) do
    case get_user(target_id) do
      nil ->
        {:error, :not_found}

      %User{role: "admin"} ->
        {:error, :already_operator}

      %User{role: "waiting_list"} ->
        {:error, :waiting_list}

      %User{role: "user"} = target ->
        with {:ok, promoted} <- update_role(target, "admin") do
          log_role_change(actor, promoted, "granted")
          {:ok, promoted}
        end

      %User{} ->
        {:error, :role_not_eligible}
    end
  end

  @doc """
  Removes the operator role from an account, back to plain `"user"`.

  The acting user must be an operator, the target must exist and currently
  hold the role, and an operator cannot remove their own role — that would
  let the last operator lock everyone out. A founding operator — one whose
  provider-plus-identifier entry was in the deployment list at the
  instance's first production start — cannot be removed at all: the call
  returns `{:error, :founding_operator}` and the stored role stays `"admin"`
  (owner ruling 2026-12-05). An operator whose sign-in identity is still
  named in `OPERATOR_OIDC_IDS` is refused with `{:error, :declared_operator}`:
  the next sign-in would grant the role again, so the deployment entry has
  to be removed first. The write goes through `update_role/2`, which
  enforces the same rules, so the target's live sessions stop working at
  once for an allowed removal.
  """
  @spec demote_operator(User.t() | nil, User.t() | nil) ::
          {:ok, User.t()}
          | {:error,
             :forbidden
             | :not_found
             | :self_demotion
             | :founding_operator
             | :declared_operator
             | :not_operator
             | Ecto.Changeset.t()}
  def demote_operator(%User{} = actor, %User{id: target_id}) do
    cond do
      not acting_operator?(actor) -> {:error, :forbidden}
      target_id == actor.id -> {:error, :self_demotion}
      true -> demote_operator_account(actor, target_id)
    end
  end

  def demote_operator(%User{} = actor, nil) do
    if acting_operator?(actor), do: {:error, :not_found}, else: {:error, :forbidden}
  end

  def demote_operator(_actor, _target), do: {:error, :forbidden}

  # The acting operator's authority is read from the stored row, not from
  # the caller's struct: an account demoted since it loaded the page (or a
  # session token minted before a role change) must not write another role.
  defp acting_operator?(%User{id: actor_id}) do
    case get_user(actor_id) do
      %User{role: "admin"} -> true
      _other -> false
    end
  end

  defp acting_operator?(_actor), do: false

  defp demote_operator_account(actor, target_id) do
    case get_user(target_id) do
      nil ->
        {:error, :not_found}

      %User{role: "admin"} = target ->
        if founding_operator?(target) do
          {:error, :founding_operator}
        else
          with {:ok, demoted} <- update_role(target, "user") do
            log_role_change(actor, demoted, "revoked")
            {:ok, demoted}
          end
        end

      %User{} ->
        {:error, :not_operator}
    end
  end

  # Every operator-role change is written to the application log with the
  # acting operator and the account it applies to.
  defp log_role_change(%User{id: actor_id}, %User{id: target_id}, change) do
    Logger.info("Operator role #{change} for account #{target_id} by operator #{actor_id}")
  end

  def in_waiting_list?(%User{role: "waiting_list"}), do: true
  def in_waiting_list?(_), do: false

  @doc """
  Lists the accounts on the approval worklist (role `waiting_list`),
  oldest registration first, with the author preloaded for display.
  """
  @spec list_waiting_list_users() :: [User.t()]
  def list_waiting_list_users do
    User
    |> where([u], u.role == "waiting_list")
    |> order_by([u], asc: u.inserted_at, asc: u.id)
    |> preload(:author)
    |> Repo.all()
  end

  @doc """
  Number of accounts on the approval worklist.

  The WHERE clause is the one `list_waiting_list_users/0` uses, so the
  number on the Admin page and the rows on the worklist page can never
  disagree.
  """
  @spec count_waiting_list_users() :: non_neg_integer()
  def count_waiting_list_users do
    User
    |> where([u], u.role == "waiting_list")
    |> select([u], count(u.id))
    |> Repo.one()
  end

  @doc """
  Lists what the Membership page shows (owner instruction 2026-12-08):
  every account except a blocked one, the accounts waiting for approval
  first, then the members, each group in alphabetical order.

  Within a group the order follows the display name where the account has
  one, otherwise the email address, compared without regard to letter
  case; the id breaks a tie. Operators are members and are listed with
  them. Blocked accounts are left out: a deny is final.

  One query loads the rows with the author preloaded, and the order is
  applied in memory, so the page reads the accounts once for the whole
  list. The waiting group is the one `list_waiting_list_users/0` lists,
  and `count_waiting_list_users/0` counts it.
  """
  @spec list_membership_accounts() :: [User.t()]
  def list_membership_accounts do
    User
    |> where([u], u.role != "blocked")
    |> preload(:author)
    |> Repo.all()
    |> Enum.sort_by(&membership_order_key/1)
  end

  # {group, sort text, id}: group 0 is waiting for approval, group 1 is
  # every other listed account. The sort text is the display name when the
  # account has one, otherwise the email address, downcased so the order
  # ignores letter case. The id keeps the order total.
  defp membership_order_key(%User{} = user) do
    group = if user.role == "waiting_list", do: 0, else: 1
    {group, String.downcase(display_name(user) || user.email || ""), user.id}
  end

  @doc """
  The name to show an operator for an account: the author's name captured
  at sign-up. Absent when none was captured, when the author is not
  loaded, or when the stored value is the placeholder written at
  registration, which is not a name to show.

  The Membership page and the operator email both read this one rule, so
  the name in the email is the name on the page.
  """
  @spec display_name(User.t()) :: String.t() | nil
  def display_name(%User{author: %{name: name}}) when is_binary(name) do
    case String.trim(name) do
      "" -> nil
      "Member" -> nil
      trimmed -> trimmed
    end
  end

  def display_name(_user), do: nil

  @doc """
  Approves a waiting-list account: promotes `waiting_list -> user`.

  Refuses anything that is not on the waiting list, so the worklist can
  never be used to re-grade an existing member or the operator. The
  refusal is enforced on the row re-read under the FOR UPDATE lock
  (`update_role_if_current/3`), not on the caller's struct, so a
  concurrent decision that moved the row first makes this a no-op (R-6).
  Approved by the caller (the admin worklist enforces the operator check
  at the handler). The role change invalidates the member's live sessions.
  """
  @spec approve_waiting_list_user(User.t()) ::
          {:ok, User.t()} | {:error, :not_waiting_list} | {:error, Ecto.Changeset.t()}
  def approve_waiting_list_user(%User{} = user) do
    case update_role_if_current(user, "user", "waiting_list") do
      {:error, :not_current} -> {:error, :not_waiting_list}
      other -> other
    end
  end

  # §7.1 (owner ruling 2026-10-13): deny = `blocked`, irreversible. The member
  # cannot re-enter even if their later ORCID email matches the domain gate
  # (the auth controllers refuse blocked accounts at login, and the wall logs
  # them out). Nothing re-queues: a deny is a decision, not a pause. The
  # waiting-list recheck runs under the row lock like approve's (R-6), so a
  # concurrent approve cannot be overruled into terminal blocked.
  def deny_waiting_list_user(%User{} = user) do
    case update_role_if_current(user, "blocked", "waiting_list") do
      {:error, :not_current} -> {:error, :not_waiting_list}
      other -> other
    end
  end

  # Registered-members denominator for the participation indicators
  # (sub-quorum line). Excludes every role that cannot participate:
  # the operator configures and does not vote; spam/blocked are out of
  # the room; waiting_list has not been admitted yet.
  def count do
    from(u in User,
      where: u.role in ["user", "moderator"]
    )
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Confirms a user's email.

  ## Examples

      iex> confirm_user_email(user)
      {:ok, %User{}}

      iex> confirm_user_email(invalid_user)
      {:error, %Ecto.Changeset{}}

  """
  def confirm_user_email(%User{} = user) do
    changeset = User.email_confirm_changeset(user)

    case Repo.update(changeset) do
      {:ok, confirmed_user} ->
        confirmed_user = maybe_apply_membership_gate(confirmed_user)
        _ = Pnyx.PendingActions.process_staged(confirmed_user)
        {:ok, confirmed_user}

      {:error, _changeset} = error ->
        error
    end
  end

  # Membership gate (owner ruling): signup is self-service through
  # verified external credentials, and the deciding fact is WHERE the
  # member's confirmed email lives. An OIDC-linked user whose confirmed
  # email matches their provider's allowlist earns the "user" role;
  # everything else lands in "waiting_list" for review. Only applies on
  # the first confirmation; admin-granted roles are not overruled
  # because the gate only ever grades a row that is still
  # "waiting_list" (see below).
  #
  # Lane B (adversarial review 2026-11-15): the gate's role write is a
  # state-expectation write (`update_role_if_current`, the R-6
  # pattern), and the writable set is narrowed from
  # ["user", "waiting_list"] to ONLY "waiting_list". Two holes closed:
  # (1) a confirm racing an operator deny used to pass the guard on the
  # stale struct's waiting_list and clobber the just-committed
  # "blocked" back to "user" — the locked-row recheck now refuses; (2)
  # an operator-approved member (role "user") whose email confirmed
  # off-allowlist was silently demoted back to "waiting_list", undoing
  # the approval — role "user" is now outside the gate's writable set,
  # so an operator decision is never overwritten in either direction.
  defp maybe_apply_membership_gate(%User{provider: provider_name, email_confirmed_at: at} = user)
       when is_binary(provider_name) and not is_nil(at) do
    import Ecto.Query, only: [from: 2]

    previous_role = user.role
    provider = Repo.one(from p in Pnyx.Oidc.Provider, where: p.name == ^provider_name)
    granted_role = Pnyx.Oidc.membership_role(provider, user.email)

    cond do
      granted_role == previous_role ->
        user

      # The gate only ever grades a waiting-list account on its first
      # confirmation. The write is conditional on the row re-read under
      # the FOR UPDATE lock still being "waiting_list", so a concurrent
      # operator decision (a deny to "blocked") makes the gate refuse
      # instead of reversing it.
      previous_role == "waiting_list" ->
        case update_role_if_current(user, granted_role, "waiting_list") do
          {:ok, updated} -> updated
          _ -> user
        end

      true ->
        user
    end
  end

  defp maybe_apply_membership_gate(user), do: user

  @doc """
  Confirms a user's phone number.

  ## Examples

      iex> confirm_user_phone(user)
      {:ok, %User{}}

      iex> confirm_user_phone(invalid_user)
      {:error, %Ecto.Changeset{}}

  """
  def confirm_user_phone(%User{} = user) do
    country = Countries.get_country_by_phone_number(user.phone_number)

    Ecto.Multi.new()
    |> Ecto.Multi.update(:user, User.phone_number_confirm_changeset(user))
    |> maybe_update_phone_verified_author_country(user, country)
    |> Repo.transaction()
    |> case do
      {:ok, %{user: user}} -> {:ok, user}
      {:error, _operation, changeset, _changes} -> {:error, changeset}
    end
  end

  ## API keys

  def list_api_keys_for_user(nil), do: []

  def list_api_keys_for_user(%User{id: user_id}) do
    ApiKey
    |> where(user_id: ^user_id)
    |> order_by(desc: :inserted_at)
    |> Repo.all()
  end

  def change_api_key(attrs \\ %{}) do
    ApiKey.creation_changeset(%ApiKey{}, attrs)
  end

  def create_api_key_for_user(nil, _attrs), do: {:error, :unauthorized}

  def create_api_key_for_user(%User{} = user, attrs) do
    token = generate_api_key()
    attrs = Map.put(attrs, "token", token)

    user
    |> Ecto.build_assoc(:api_keys)
    |> ApiKey.creation_changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, api_key} -> {:ok, %{api_key | token: token}}
      error -> error
    end
  end

  @doc "Revokes an API key only when it belongs to the requesting user."
  def revoke_api_key_for_user(nil, _api_key_id), do: {:error, :unauthorized}

  def revoke_api_key_for_user(%User{id: user_id}, api_key_id) when is_integer(api_key_id) do
    from(api_key in ApiKey, where: api_key.id == ^api_key_id and api_key.user_id == ^user_id)
    |> Repo.delete_all()
    |> case do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  def revoke_api_key_for_user(%User{}, _api_key_id), do: {:error, :not_found}

  @doc """
  Fetches the user that owns the provided API key token.

  Returns `{:ok, user}` when the token exists or an error tuple otherwise.
  """
  @spec get_user_by_api_key(String.t() | nil, Keyword.t()) ::
          {:ok, User.t()} | {:error, :missing_api_key | :invalid_api_key | :insufficient_scope}
  def get_user_by_api_key(token, opts \\ [])
  def get_user_by_api_key(nil, _opts), do: {:error, :missing_api_key}
  def get_user_by_api_key("", _opts), do: {:error, :missing_api_key}

  def get_user_by_api_key(token, opts) when is_binary(token) do
    cleaned_token = String.trim(token)

    if cleaned_token == "" do
      {:error, :missing_api_key}
    else
      token_hash = ApiKey.hash_token(cleaned_token)

      query =
        from api_key in ApiKey,
          where: api_key.token_hash == ^token_hash,
          preload: [:user]

      case Repo.one(query) do
        %ApiKey{user: %User{} = user} = api_key ->
          cond do
            Permissions.blocked?(user) ->
              {:error, :invalid_api_key}

            !api_key_scope_allows?(api_key.scope, opts[:required_scope]) ->
              {:error, :insufficient_scope}

            true ->
              {:ok, user}
          end

        _ ->
          {:error, :invalid_api_key}
      end
    end
  end

  defp api_key_scope_allows?(_scope, nil), do: true
  defp api_key_scope_allows?(:write, _required_scope), do: true

  defp api_key_scope_allows?(:read, required_scope) when required_scope in [:read, "read"],
    do: true

  defp api_key_scope_allows?(_scope, _required_scope), do: false

  defp generate_api_key do
    32
    |> :crypto.strong_rand_bytes()
    |> Base.url_encode64(padding: false)
  end

  defp reset_phone_confirmation_on_change(changeset) do
    case Ecto.Changeset.get_change(changeset, :phone_number) do
      nil -> changeset
      _phone_number -> Ecto.Changeset.put_change(changeset, :phone_number_confirmed_at, nil)
    end
  end

  defp maybe_update_phone_verified_author_country(multi, %User{} = user, country) do
    if phone_number_present?(user.phone_number) && user.author_id do
      Ecto.Multi.run(multi, :author, fn repo, _changes ->
        case repo.get(Author, user.author_id) do
          nil ->
            {:ok, nil}

          %Author{} = author ->
            attrs = %{country_id: country && country.id, location: nil}

            author
            |> Author.changeset(attrs)
            |> repo.update()
        end
      end)
    else
      multi
    end
  end

  defp phone_number_present?(phone_number) when is_binary(phone_number) do
    String.trim(phone_number) != ""
  end

  defp phone_number_present?(_), do: false

  def sign_up_complete?(user) do
    # All users need to have email, X users and newer users must confirm it
    has_email?(user) && (first_users?(user) || confirmed?(user))
  end

  # User must have an email set
  defp has_email?(%User{email: nil}), do: false
  defp has_email?(%User{email: ""}), do: false
  defp has_email?(_), do: true

  # The first users with passwords are not required to confirm email or phone for now
  # X users (no password) must still confirm their email
  defp first_users?(%User{id: id, hashed_password: hashed_password})
       when id <= 45 and not is_nil(hashed_password),
       do: true

  defp first_users?(_), do: false

  # All others need to have email and confirm it (phone verification is optional)
  defp confirmed?(%User{email: nil}), do: false
  defp confirmed?(%User{email_confirmed_at: nil}), do: false
  defp confirmed?(_), do: true
end
