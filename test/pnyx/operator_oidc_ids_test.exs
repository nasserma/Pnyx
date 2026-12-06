defmodule Pnyx.OperatorOidcIdsTest do
  @moduledoc """
  Operators are declared at deployment by `OPERATOR_OIDC_IDS`, one or more
  `provider, identifier` entries separated by semicolons (owner ruling
  2026-12-05, revised): a person becomes an operator at sign-in when the
  account's sign-in provider and its identifier at that provider match an
  entry, and every named provider must be configured and enabled.

  These tests cover the parser, the start-up check and the binding
  itself; the sign-in journeys through the ORCID and generic OIDC
  callbacks live in the controller tests.
  """
  # Not async: the check reads the process-wide system environment.
  use Pnyx.DataCase, async: false

  import Pnyx.AccountsFixtures
  import ExUnit.CaptureLog

  alias Pnyx.Accounts
  alias Pnyx.Accounts.User
  alias Pnyx.Oidc

  @orcid "0000-0002-0000-0000"
  @other_orcid "0000-0002-0000-0001"

  defp enable_provider!(name, attrs \\ %{}) do
    {:ok, provider} =
      Oidc.create_provider(
        Map.merge(
          %{
            name: name,
            issuer: "https://#{name}.example.com",
            client_id: "client-#{name}",
            client_secret_env: "#{String.upcase(name)}_SECRET",
            scopes: ["openid"],
            enabled: true
          },
          attrs
        )
      )

    provider
  end

  defp user_with_identity!(provider, subject, attrs \\ %{}) do
    user = user_fixture(attrs)

    Repo.update!(Ecto.Changeset.change(user, provider: provider, provider_subject: subject))
  end

  defp user_with_orcid!(orcid_id, attrs \\ %{}) do
    user = user_fixture(attrs)

    Repo.update!(Ecto.Changeset.change(user, orcid_id: orcid_id))
  end

  describe "parse_operator_oidc_ids/1" do
    test "an absent setting declares no operators" do
      assert Accounts.parse_operator_oidc_ids(nil) == []
    end

    test "a blank setting declares no operators" do
      assert Accounts.parse_operator_oidc_ids("") == []
      assert Accounts.parse_operator_oidc_ids("   ") == []
      assert Accounts.parse_operator_oidc_ids(" ; ; ") == []
    end

    test "one entry parses into its provider and identifier" do
      assert Accounts.parse_operator_oidc_ids("orcid, #{@orcid}") == [{"orcid", @orcid}]
    end

    test "several entries are separated by semicolons" do
      assert Accounts.parse_operator_oidc_ids("orcid, #{@orcid} ; another-provider, abc123") == [
               {"orcid", @orcid},
               {"another-provider", "abc123"}
             ]
    end

    test "spaces around the provider and the identifier are ignored" do
      assert Accounts.parse_operator_oidc_ids(
               "  orcid ,  #{@orcid}  ;   another-provider , abc123  "
             ) == [{"orcid", @orcid}, {"another-provider", "abc123"}]
    end

    test "empty entries between semicolons are ignored" do
      assert Accounts.parse_operator_oidc_ids(" ;; orcid, #{@orcid} ; ;") ==
               [{"orcid", @orcid}]
    end

    test "a provider name in either case is returned in lower case" do
      assert Accounts.parse_operator_oidc_ids("ORCID, #{@orcid}") == [{"orcid", @orcid}]

      assert Accounts.parse_operator_oidc_ids("SSO-Server, abc123") ==
               [{"sso-server", "abc123"}]
    end

    test "an ORCID iD without hyphens or with a lower-case x is normalised" do
      assert Accounts.parse_operator_oidc_ids("orcid, 0000000200000000") ==
               [{"orcid", @orcid}]

      assert Accounts.parse_operator_oidc_ids("orcid, 0000-0002-0000-000x") ==
               [{"orcid", "0000-0002-0000-000X"}]
    end

    test "a non-orcid identifier is kept exactly as written" do
      assert Accounts.parse_operator_oidc_ids("sso-server, AbC-123_x") ==
               [{"sso-server", "AbC-123_x"}]
    end

    test "an entry without a comma is malformed" do
      error =
        assert_raise RuntimeError, fn ->
          Accounts.parse_operator_oidc_ids("orcid #{@orcid}")
        end

      assert error.message =~ "OPERATOR_OIDC_IDS"
      assert error.message =~ "malformed"
      assert error.message =~ "orcid #{@orcid}"
    end

    test "an entry with more than one comma is malformed" do
      assert_raise RuntimeError, ~r/malformed/, fn ->
        Accounts.parse_operator_oidc_ids("orcid, #{@orcid}, extra")
      end
    end

    test "an empty identifier is malformed" do
      assert_raise RuntimeError, ~r/malformed/, fn ->
        Accounts.parse_operator_oidc_ids("orcid,")
      end
    end

    test "a non-orcid identifier containing whitespace is malformed" do
      assert_raise RuntimeError, ~r/malformed/, fn ->
        Accounts.parse_operator_oidc_ids("sso, abc 123")
      end
    end

    test "a provider name that is not a lower-case slug is malformed" do
      assert_raise RuntimeError, ~r/malformed/, fn ->
        Accounts.parse_operator_oidc_ids("bad provider, abc123")
      end

      assert_raise RuntimeError, ~r/malformed/, fn ->
        Accounts.parse_operator_oidc_ids("bad_provider, abc123")
      end
    end

    test "a bad ORCID iD under the orcid provider is refused" do
      error =
        assert_raise RuntimeError, fn ->
          Accounts.parse_operator_oidc_ids("orcid, not-an-orcid")
        end

      assert error.message =~ "OPERATOR_OIDC_IDS"
      assert error.message =~ "invalid ORCID iD"
      assert error.message =~ "\"orcid, not-an-orcid\""
    end

    test "the same text is a valid identifier for a non-orcid provider" do
      assert Accounts.parse_operator_oidc_ids("another-provider, not-an-orcid") ==
               [{"another-provider", "not-an-orcid"}]
    end
  end

  describe "verify_operator_oidc_ids!/3 (start-up check)" do
    test "production without the setting refuses to start" do
      error =
        assert_raise RuntimeError, fn ->
          Accounts.verify_operator_oidc_ids!(nil, :prod)
        end

      assert error.message =~ "OPERATOR_OIDC_IDS is empty"
    end

    test "production with a blank setting refuses to start" do
      assert_raise RuntimeError, ~r/OPERATOR_OIDC_IDS is empty/, fn ->
        Accounts.verify_operator_oidc_ids!(" ;  ", :prod)
      end
    end

    test "a declared list of a configured, enabled provider starts" do
      enable_provider!("orcid")

      assert Accounts.verify_operator_oidc_ids!("orcid, #{@orcid}", :prod) == :ok
    end

    test "development and test start without the setting" do
      assert Accounts.verify_operator_oidc_ids!(nil, :dev) == :ok
      assert Accounts.verify_operator_oidc_ids!("", :test) == :ok
    end

    test "a malformed entry refuses the start, naming the entry" do
      error =
        assert_raise RuntimeError, fn ->
          Accounts.verify_operator_oidc_ids!("orcid, bogus", :prod)
        end

      assert error.message =~ "bogus"
      assert error.message =~ "OPERATOR_OIDC_IDS"
    end

    test "a provider that is not configured refuses the start and is named" do
      enable_provider!("orcid")

      error =
        assert_raise RuntimeError, fn ->
          Accounts.verify_operator_oidc_ids!("orcid, #{@orcid} ; sso, abc123", :prod)
        end

      assert error.message =~ "\"sso\""
      assert error.message =~ "not configured and enabled"
      assert error.message =~ "Configured and enabled providers: orcid"
    end

    test "a configured but disabled provider refuses the start and is named" do
      enable_provider!("sso", %{enabled: false})

      error =
        assert_raise RuntimeError, fn ->
          Accounts.verify_operator_oidc_ids!("sso, abc123", :prod)
        end

      assert error.message =~ "\"sso\""
      assert error.message =~ "not configured and enabled"
    end

    test "it starts when every named provider is configured and enabled" do
      enable_provider!("orcid")
      enable_provider!("another-provider")

      assert Accounts.verify_operator_oidc_ids!(
               "orcid, #{@orcid} ; another-provider, abc123",
               :prod
             ) == :ok
    end

    test "the enabled provider names may be passed directly" do
      assert Accounts.verify_operator_oidc_ids!("sso, abc123", :prod, ["SSO"]) == :ok

      assert_raise RuntimeError, ~r/"sso"/, fn ->
        Accounts.verify_operator_oidc_ids!("sso, abc123", :prod, ["orcid"])
      end
    end
  end

  describe "sign_in_identity/1" do
    test "a generic OIDC account reports its stored provider and subject" do
      user = user_with_identity!("sso", "abc123")

      assert Accounts.sign_in_identity(user) == {"sso", "abc123"}
    end

    test "a legacy ORCID account reports the orcid provider and its iD" do
      user = user_with_orcid!("000000020000000x")

      assert Accounts.sign_in_identity(user) == {"orcid", "0000-0002-0000-000X"}
    end

    test "an account with neither reports nil" do
      assert Accounts.sign_in_identity(user_fixture()) == nil
      assert Accounts.sign_in_identity(nil) == nil
    end
  end

  describe "bind_declared_operator_role/2" do
    test "a matching provider and identifier makes a member an operator" do
      user = user_with_identity!("sso", "abc123")

      assert {:ok, bound} =
               Accounts.bind_declared_operator_role(user, [{"sso", "abc123"}])

      assert bound.role == "admin"
      assert Accounts.get_user!(user.id).role == "admin"
    end

    test "the provider must match even when the identifier does" do
      user = user_with_identity!("sso", "abc123")

      assert {:ok, unchanged} =
               Accounts.bind_declared_operator_role(user, [{"another-provider", "abc123"}])

      assert unchanged.role == "user"
      assert Accounts.get_user!(user.id).role == "user"
    end

    test "the identifier must match even when the provider does" do
      user = user_with_identity!("sso", "abc123")

      assert {:ok, unchanged} =
               Accounts.bind_declared_operator_role(user, [{"sso", "abc124"}])

      assert unchanged.role == "user"
      assert Accounts.get_user!(user.id).role == "user"
    end

    test "a legacy ORCID account is bound by orcid plus its iD" do
      user = user_with_orcid!(@orcid)

      assert {:ok, bound} =
               Accounts.bind_declared_operator_role(user, [{"orcid", @orcid}])

      assert bound.role == "admin"
    end

    test "an ORCID identifier matches across hyphenation and case" do
      user = user_with_orcid!("0000-0002-0000-000X")

      assert {:ok, bound} =
               Accounts.bind_declared_operator_role(user, [{"orcid", "000000020000000x"}])

      assert bound.role == "admin"
    end

    test "a non-orcid identifier is case-sensitive" do
      user = user_with_identity!("sso", "AbC123")

      assert {:ok, unchanged} =
               Accounts.bind_declared_operator_role(user, [{"sso", "abc123"}])

      assert unchanged.role == "user"
    end

    test "a blocked or spam account's skipped declared identity is logged with a truncated identifier" do
      previous_level = Logger.level()
      Logger.configure(level: :warning)
      on_exit(fn -> Logger.configure(level: previous_level) end)

      user = user_with_identity!("sso", "subject-identifier-123")
      {:ok, blocked} = Accounts.update_role(user, "blocked")

      log =
        capture_log(fn ->
          assert {:ok, unchanged} =
                   Accounts.bind_declared_operator_role(blocked, [
                     {"sso", "subject-identifier-123"}
                   ])

          assert unchanged.role == "blocked"
        end)

      assert log =~ "Declared operator identity sso, subj…"
      assert log =~ "not applied"
      assert log =~ "account #{blocked.id} is blocked"
      refute log =~ "subject-identifier-123"
    end

    test "an account with no sign-in identity is left alone" do
      user = user_fixture()

      assert {:ok, unchanged} =
               Accounts.bind_declared_operator_role(user, [{"sso", "abc123"}])

      assert unchanged.role == user.role
    end

    test "an account that is already an operator is left as it is" do
      user = admin_fixture()
      token = Accounts.generate_user_session_token(user)

      assert {:ok, unchanged} =
               Accounts.bind_declared_operator_role(user, [{"sso", "abc123"}])

      assert unchanged.role == "admin"

      # Untouched also means no session invalidation.
      assert Accounts.get_user_by_session_token(token).id == user.id
    end

    test "a blocked account is not promoted by a declared entry" do
      user = user_with_identity!("sso", "abc123")
      {:ok, blocked} = Accounts.update_role(user, "blocked")

      assert {:ok, unchanged} =
               Accounts.bind_declared_operator_role(blocked, [{"sso", "abc123"}])

      assert unchanged.role == "blocked"
      assert Accounts.get_user!(user.id).role == "blocked"
    end

    test "a spam account is not promoted by a declared entry" do
      user = user_with_identity!("sso", "abc123")
      {:ok, spam} = Accounts.update_role(user, "spam")

      assert {:ok, unchanged} =
               Accounts.bind_declared_operator_role(spam, [{"sso", "abc123"}])

      assert unchanged.role == "spam"
    end

    test "removing the entry does not remove the role" do
      user = user_with_identity!("sso", "abc123")

      assert {:ok, bound} =
               Accounts.bind_declared_operator_role(user, [{"sso", "abc123"}])

      assert bound.role == "admin"

      assert {:ok, still_admin} = Accounts.bind_declared_operator_role(bound, [])
      assert still_admin.role == "admin"
      assert Accounts.get_user!(user.id).role == "admin"
    end

    test "the environment setting is read when no list is passed" do
      previous = System.get_env("OPERATOR_OIDC_IDS")
      System.put_env("OPERATOR_OIDC_IDS", "sso, abc123")

      on_exit(fn ->
        if previous,
          do: System.put_env("OPERATOR_OIDC_IDS", previous),
          else: System.delete_env("OPERATOR_OIDC_IDS")
      end)

      user = user_with_identity!("sso", "abc123")
      assert {:ok, bound} = Accounts.bind_declared_operator_role(user)
      assert bound.role == "admin"
    end
  end

  describe "role changes and sessions" do
    test "a promotion invalidates the member's existing sessions" do
      user = user_with_identity!("sso", "abc123")
      token = Accounts.generate_user_session_token(user)

      assert {:ok, bound} =
               Accounts.bind_declared_operator_role(user, [{"sso", "abc123"}])

      assert %User{role: "admin"} = bound
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "founding operators (recorded once at the first production start)" do
    test "a production start writes provider-plus-identifier entries once" do
      entries = [{"orcid", @orcid}, {"sso", "abc123"}]

      assert {:ok, :recorded} = Accounts.record_founding_operators(entries, :prod)
      assert Accounts.list_founding_operator_identities() == entries

      # The list has changed since: nothing is added, nothing is removed.
      assert {:ok, :already_recorded} =
               Accounts.record_founding_operators(
                 [{"sso", "zzz999"}, {"orcid", @other_orcid}],
                 :prod
               )

      assert Accounts.list_founding_operator_identities() == entries
    end

    test "the first production start logs how many identities it recorded" do
      previous_level = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: previous_level) end)

      log =
        capture_log(fn ->
          assert {:ok, :recorded} =
                   Accounts.record_founding_operators(
                     [{"sso", "subject-a"}, {"sso", "subject-b"}],
                     :prod
                   )
        end)

      assert log =~ "Recorded 2 founding operator identities at the first production start"
    end

    test "the orcid identifier is stored in canonical form" do
      assert {:ok, :recorded} =
               Accounts.record_founding_operators(
                 [{"orcid", "000000020000000x"}],
                 :prod
               )

      assert Accounts.list_founding_operator_identities() ==
               [{"orcid", "0000-0002-0000-000X"}]
    end

    test "a development or test start writes nothing" do
      assert {:ok, :skipped} = Accounts.record_founding_operators([{"orcid", @orcid}], :dev)

      assert {:ok, :skipped} = Accounts.record_founding_operators([{"orcid", @orcid}], :test)

      assert Accounts.list_founding_operator_identities() == []
      refute Accounts.founding_operators_recorded?()
    end

    test "an empty list at a production start writes nothing" do
      assert {:ok, :skipped} = Accounts.record_founding_operators([], :prod)
      assert Accounts.list_founding_operator_identities() == []
    end

    test "the set is keyed by provider and identifier, so no account is needed" do
      assert {:ok, :recorded} =
               Accounts.record_founding_operators([{"sso", "abc123"}], :prod)

      matching = user_with_identity!("sso", "abc123")
      other_provider = user_with_identity!("another-provider", "abc123")
      other_subject = user_with_identity!("sso", "abc124")

      assert Accounts.founding_operator?(matching)
      refute Accounts.founding_operator?(other_provider)
      refute Accounts.founding_operator?(other_subject)

      assert Accounts.founding_operator?({"sso", "abc123"})
      refute Accounts.founding_operator?({"orcid", "abc123"})
      refute Accounts.founding_operator?(nil)
    end

    test "a founding ORCID operator is recognised across hyphenation and case" do
      assert {:ok, :recorded} =
               Accounts.record_founding_operators([{"orcid", @orcid}], :prod)

      user = user_with_orcid!("0000000200000000")

      assert Accounts.founding_operator?(user)
    end

    test "a founding operator cannot be removed and keeps the stored role" do
      operator = admin_fixture()

      operator =
        Repo.update!(Ecto.Changeset.change(operator, provider: "sso", provider_subject: "abc123"))

      assert {:ok, :recorded} =
               Accounts.record_founding_operators([{"sso", "abc123"}], :prod)

      actor = admin_fixture()

      assert {:error, :founding_operator} = Accounts.demote_operator(actor, operator)
      assert Accounts.get_user!(operator.id).role == "admin"
    end

    test "the raw role writer refuses to lower a founding operator too" do
      operator = admin_fixture()

      operator =
        Repo.update!(Ecto.Changeset.change(operator, provider: "sso", provider_subject: "abc123"))

      assert {:ok, :recorded} =
               Accounts.record_founding_operators([{"sso", "abc123"}], :prod)

      assert {:error, :founding_operator} = Accounts.update_role(operator, "user")
      assert {:error, :founding_operator} = Accounts.update_role(operator, "blocked")
      assert Accounts.get_user!(operator.id).role == "admin"
    end

    test "the same identifier at a different provider is not a founding operator" do
      operator = admin_fixture()

      operator =
        Repo.update!(
          Ecto.Changeset.change(operator,
            provider: "another-provider",
            provider_subject: "abc123"
          )
        )

      assert {:ok, :recorded} =
               Accounts.record_founding_operators([{"sso", "abc123"}], :prod)

      actor = admin_fixture()

      assert {:ok, demoted} = Accounts.demote_operator(actor, operator)
      assert demoted.role == "user"
    end

    test "a declared operator cannot be removed while the entry is in the deployment setting" do
      previous = System.get_env("OPERATOR_OIDC_IDS")
      System.put_env("OPERATOR_OIDC_IDS", "sso, abc123")

      on_exit(fn ->
        if previous,
          do: System.put_env("OPERATOR_OIDC_IDS", previous),
          else: System.delete_env("OPERATOR_OIDC_IDS")
      end)

      operator = user_with_identity!("sso", "abc123")
      {:ok, operator} = Accounts.promote_operator(admin_fixture(), operator)
      actor = admin_fixture()

      assert {:error, :declared_operator} = Accounts.demote_operator(actor, operator)
      assert Accounts.get_user!(operator.id).role == "admin"

      # The raw writer refuses too: the next sign-in would restore the role,
      # so no removal path may pretend the change is durable.
      assert {:error, :declared_operator} = Accounts.update_role(operator, "user")
      assert Accounts.get_user!(operator.id).role == "admin"
    end

    test "an operator added after the founding set can be removed" do
      assert {:ok, :recorded} =
               Accounts.record_founding_operators([{"sso", "abc123"}], :prod)

      actor = admin_fixture()
      later = user_fixture()
      {:ok, later} = Accounts.promote_operator(actor, later)

      assert {:ok, demoted} = Accounts.demote_operator(actor, later)
      assert demoted.role == "user"
      assert Accounts.get_user!(later.id).role == "user"
    end
  end
end
