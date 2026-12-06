defmodule PnyxWeb.OidcAuthControllerTest do
  use PnyxWeb.ConnCase

  import Pnyx.AccountsFixtures
  import Mock
  import ExUnit.CaptureLog

  alias Pnyx.Accounts
  alias Pnyx.Oidc

  defp discovery_response do
    %Req.Response{
      status: 200,
      body: %{
        "authorization_endpoint" => "https://sso.example.com/auth",
        "token_endpoint" => "https://sso.example.com/token",
        "userinfo_endpoint" => "https://sso.example.com/userinfo"
      }
    }
  end

  defp create_provider!(name, secret_env) do
    {:ok, provider} =
      Oidc.create_provider(%{
        name: name,
        issuer: "https://sso.example.com",
        client_id: "cid",
        client_secret_env: secret_env,
        scopes: ["openid"],
        enabled: true
      })

    provider
  end

  # Declares operators exactly as the server's environment file would.
  defp declare_operators!(value) do
    previous = System.get_env("OPERATOR_OIDC_IDS")
    System.put_env("OPERATOR_OIDC_IDS", value)

    on_exit(fn ->
      if previous do
        System.put_env("OPERATOR_OIDC_IDS", previous)
      else
        System.delete_env("OPERATOR_OIDC_IDS")
      end
    end)
  end

  defp token_endpoints do
    {:ok,
     %{
       authorize: "https://sso.example.com/auth",
       token: "https://sso.example.com/token",
       userinfo: "https://sso.example.com/userinfo"
     }}
  end

  # Runs the generic callback for a standard provider whose token exchange
  # yields the given subject.
  defp generic_callback(conn, provider_name, subject) do
    with_mocks([
      {Oidc, [:passthrough], [endpoints: fn _provider -> token_endpoints() end]},
      {Pnyx.Oidc.Profile, [:passthrough],
       [
         exchange: fn _provider, _params ->
           {:ok, %{subject: subject, name: "SSO Person", extras: %{}}}
         end
       ]}
    ]) do
      conn
      |> init_test_session(%{"oidc_oauth_state_#{provider_name}" => "valid_state"})
      |> get("/auth/oidc/#{provider_name}/callback", %{
        "code" => "auth_code",
        "state" => "valid_state"
      })
    end
  end

  describe "GET /auth/oidc/:provider" do
    test "unknown provider redirects to log_in", %{conn: conn} do
      conn = get(conn, "/auth/oidc/no-such-idp")

      assert conn.status == 302
      assert get_resp_header(conn, "location") |> List.first() =~ "/log_in"
    end

    test "a configured provider with a secret redirects to the authorize endpoint", %{conn: conn} do
      create_provider!("testidp", "TESTIDP_SECRET")
      System.put_env("TESTIDP_SECRET", "shhh")
      on_exit(fn -> System.delete_env("TESTIDP_SECRET") end)

      with_mock(Oidc, [:passthrough],
        endpoints: fn _provider ->
          {:ok,
           %{
             authorize: "https://sso.example.com/auth",
             token: "https://sso.example.com/token",
             userinfo: "https://sso.example.com/userinfo"
           }}
        end
      ) do
        conn = get(conn, "/auth/oidc/testidp?return_to=/explore")

        assert conn.status == 302
        location = get_resp_header(conn, "location") |> List.first()
        assert location =~ "https://sso.example.com/auth"
        assert location =~ "client_id=cid"
        assert location =~ "scope=openid"
        assert conn.private[:plug_session]["oauth_return_to"] == "/explore"
        assert conn.private[:plug_session]["oidc_oauth_state_testidp"]
      end
    end

    test "the authorize redirect carries the seeded redirect URI and scopes", %{conn: conn} do
      previous_client = Application.get_env(:pnyx, :orcid_client_id)

      previous =
        Map.new(
          ~w(OIDC_PROVIDERS ORCID_CALLBACK_URL ORCID_SCOPES ORCID_CLIENT_SECRET),
          &{&1, System.get_env(&1)}
        )

      on_exit(fn ->
        Enum.each(previous, fn
          {name, nil} -> System.delete_env(name)
          {name, value} -> System.put_env(name, value)
        end)

        if previous_client do
          Application.put_env(:pnyx, :orcid_client_id, previous_client)
        else
          Application.delete_env(:pnyx, :orcid_client_id)
        end
      end)

      Application.put_env(:pnyx, :orcid_client_id, "cid")
      System.delete_env("OIDC_PROVIDERS")
      System.put_env("ORCID_CALLBACK_URL", "https://pnyx.example.test/auth/orcid/callback")
      System.put_env("ORCID_SCOPES", "openid /authenticate")
      System.put_env("ORCID_CLIENT_SECRET", "shhh")

      Oidc.ensure_seeded()

      with_mock(Oidc, [:passthrough],
        endpoints: fn _provider ->
          {:ok,
           %{
             authorize: "https://orcid.org/oauth/authorize",
             token: "https://orcid.org/oauth/token",
             userinfo: nil
           }}
        end
      ) do
        conn = get(conn, "/auth/oidc/orcid")

        assert conn.status == 302

        query =
          conn
          |> get_resp_header("location")
          |> List.first()
          |> URI.parse()
          |> Map.fetch!(:query)
          |> URI.decode_query()

        assert query["redirect_uri"] == "https://pnyx.example.test/auth/orcid/callback"
        assert query["scope"] == "openid /authenticate"
      end
    end

    test "a provider with no configured secret fails closed", %{conn: conn} do
      create_provider!("secretless", "UNSET_SECRET_VAR")

      capture_log(fn ->
        conn = get(conn, "/auth/oidc/secretless")

        assert conn.status == 302
        assert get_resp_header(conn, "location") |> List.first() =~ "/log_in"
        refute conn.private[:plug_session]["oidc_oauth_state_secretless"]
      end)
    end
  end

  describe "GET /auth/oidc/:provider/callback" do
    test "a forged state is rejected and processed no further", %{conn: conn} do
      create_provider!("forgedidp", "FORGED_SECRET")

      capture_log(fn ->
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_forgedidp" => "real-state"})
          |> get("/auth/oidc/forgedidp/callback?code=x&state=forged-state")

        assert conn.status == 302
        assert get_resp_header(conn, "location") |> List.first() =~ "/log_in"
        assert conn.private[:plug_session]["oidc_oauth_state_forgedidp"] == nil
      end)
    end

    test "an error param fails closed", %{conn: conn} do
      create_provider!("erridp", "ERR_SECRET")

      conn = get(conn, "/auth/oidc/erridp/callback?error=access_denied&state=whatever")

      assert conn.status == 302
      assert get_resp_header(conn, "location") |> List.first() =~ "/log_in"
    end
  end

  describe "GET /auth/oidc/:provider/callback — declared operators" do
    setup do
      create_provider!("sso", "SSO_SECRET")
      System.put_env("SSO_SECRET", "shhh")
      on_exit(fn -> System.delete_env("SSO_SECRET") end)
      :ok
    end

    test "a matching provider and subject signs in as an operator", %{conn: conn} do
      declare_operators!("sso, abc123")

      conn = generic_callback(conn, "sso", "abc123")

      assert redirected_to(conn) == ~p"/"
      assert user = Accounts.get_user_by_provider_subject("sso", "abc123")
      assert user.role == "admin"
      assert Accounts.admin?(user)

      token = conn.private[:plug_session]["user_token"]
      assert Accounts.get_user_by_session_token(token).role == "admin"
    end

    test "a different subject under the same provider is not bound", %{conn: conn} do
      declare_operators!("sso, abc123")

      conn = generic_callback(conn, "sso", "abc124")

      assert redirected_to(conn) == ~p"/"
      assert user = Accounts.get_user_by_provider_subject("sso", "abc124")
      assert user.role == "waiting_list"
      refute Accounts.admin?(user)
    end

    test "the same subject under another provider is not bound", %{conn: conn} do
      declare_operators!("another-provider, abc123")

      conn = generic_callback(conn, "sso", "abc123")

      assert redirected_to(conn) == ~p"/"
      assert user = Accounts.get_user_by_provider_subject("sso", "abc123")
      assert user.role == "waiting_list"
      refute Accounts.admin?(user)
    end

    test "an existing member is bound at their next sign-in", %{conn: _conn} do
      # First sign-in: no declaration yet, so the new account stays a member.
      _first = generic_callback(build_conn(), "sso", "abc123")
      assert Accounts.get_user_by_provider_subject("sso", "abc123").role == "waiting_list"

      declare_operators!("sso, abc123")

      second = generic_callback(build_conn(), "sso", "abc123")
      assert redirected_to(second) == ~p"/"

      token = second.private[:plug_session]["user_token"]
      assert Accounts.get_user_by_session_token(token).role == "admin"
    end
  end
end
