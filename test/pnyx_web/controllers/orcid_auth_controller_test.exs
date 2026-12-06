defmodule PnyxWeb.OrcidAuthControllerTest do
  use PnyxWeb.ConnCase, async: false

  import Mock
  import ExUnit.CaptureLog

  alias Pnyx.Accounts
  alias Pnyx.Orcid.OrcidAPI
  alias Pnyx.Orcid.OrcidProfile
  alias Pnyx.Oidc

  @orcid_id "0000-0002-1825-0097"
  @declared_operator_orcid "0000-0002-0000-0000"
  @other_orcid "0000-0002-0000-0001"

  @institution_employments [
    %{
      "role-title" => "Professor",
      "department-name" => "Chemical Engineering",
      "start-date" => %{"year" => "2015"},
      "end-date" => nil,
      "organization" => %{
        "name" => "Example University",
        "city" => "Example City",
        "country" => "CA"
      }
    }
  ]

  @non_institution_employments [
    %{
      "role-title" => "Professor",
      "start-date" => %{"year" => "1990"},
      "end-date" => nil,
      "organization" => %{
        "name" => "Wesleyan University",
        "city" => "Middletown",
        "country" => "US"
      }
    }
  ]

  # The legacy routes forward to the generic OIDC flow for the seeded
  # "orcid" provider; roles are decided by the provider's email-domain
  # allowlist at email-confirmation time (Stage 9.3), with the
  # institution affiliation recorded in OrcidProfile (advisory only).

  defp seed_orcid_provider!(domains \\ ["campus.example"]) do
    Pnyx.Repo.delete_all(Oidc.Provider)

    {:ok, _} =
      Oidc.create_provider(%{
        name: "orcid",
        issuer: "https://orcid.org",
        client_id: "test_client_id",
        client_secret_env: "ORCID_CLIENT_SECRET",
        scopes: ["/read-limited"],
        provider_type: :orcid,
        email_domains: domains
      })

    System.put_env("ORCID_CLIENT_SECRET", "test_secret")
    on_exit(fn -> System.delete_env("ORCID_CLIENT_SECRET") end)
  end

  defp endpoints_ok do
    {:ok,
     %{
       authorize: "https://orcid.org/oauth/authorize",
       token: "https://orcid.org/oauth/token",
       userinfo: nil
     }}
  end

  # Declares operators exactly as the server's environment file would, and
  # restores the previous value when the test ends.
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

  describe "GET /auth/orcid" do
    test "redirects to the ORCID authorize endpoint when configured", %{conn: conn} do
      seed_orcid_provider!()

      with_mock(Oidc, [:passthrough], endpoints: fn _provider -> endpoints_ok() end) do
        conn = get(conn, ~p"/auth/orcid")

        assert redirected_to(conn) =~ "https://orcid.org/oauth/authorize"
        assert redirected_to(conn) =~ "scope=%2Fread-limited"
      end
    end

    test "fails closed when no provider is configured", %{conn: conn} do
      Pnyx.Repo.delete_all(Oidc.Provider)

      conn = conn |> get(~p"/auth/orcid") |> fetch_flash()

      assert redirected_to(conn) == ~p"/log_in"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Authentication failed. Please try again."
    end
  end

  describe "GET /auth/orcid/callback" do
    test "registers an institution-affiliated ORCID user pending email confirmation", %{conn: conn} do
      seed_orcid_provider!()

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok, %{orcid_id: @orcid_id, name: "Josiah Carberry", access_token: "token"}}
           end,
           fetch_employments: fn _token, _orcid -> {:ok, @institution_employments} end
         ]}
      ]) do
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})
          |> fetch_flash()

        assert redirected_to(conn) == ~p"/"
        assert user = Accounts.get_user_by_orcid_id(@orcid_id)
        assert user.signup_method == "oidc:orcid"
        assert user.role == "waiting_list"
        assert user.author.orcid_id == @orcid_id

        assert profile = Pnyx.Repo.get_by(OrcidProfile, orcid_id: @orcid_id)
        assert [%{"organization" => %{"name" => "Example University"}}] = profile.employments
      end
    end

    # End to end over the wire: the callback runs the real OrcidAPI client
    # against Req.Test stubs, so the token response shape (name as a plain
    # string) and the public-record address are both exercised before the
    # name reaches the author row.
    test "stores the name and public employments ORCID returns at sign-up", %{conn: conn} do
      seed_orcid_provider!()

      saved_config = [
        {:pnyx, :orcid_base_url, Application.fetch_env(:pnyx, :orcid_base_url)},
        {:pnyx, :orcid_api_base_url, Application.fetch_env(:pnyx, :orcid_api_base_url)},
        {:pnyx, :oidc_req_options, Application.fetch_env(:pnyx, :oidc_req_options)}
      ]

      Application.put_env(:pnyx, :orcid_base_url, "https://orcid.test")
      Application.put_env(:pnyx, :orcid_api_base_url, "https://pub.orcid.test")
      Application.put_env(:pnyx, :oidc_req_options, plug: {Req.Test, __MODULE__})

      on_exit(fn ->
        Enum.each(saved_config, fn
          {app, key, {:ok, value}} -> Application.put_env(app, key, value)
          {app, key, :error} -> Application.delete_env(app, key)
        end)
      end)

      Req.Test.stub(__MODULE__, fn conn ->
        case {conn.host, conn.request_path} do
          {"orcid.test", "/oauth/token"} ->
            Req.Test.json(conn, %{
              "orcid" => @orcid_id,
              "name" => "Josiah Carberry",
              "access_token" => "tok-abc"
            })

          {"pub.orcid.test", path} ->
            assert path == "/v3.0/#{@orcid_id}/employments"
            assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer tok-abc"]

            Req.Test.json(conn, %{
              "affiliation-group" => [
                %{
                  "summaries" => [
                    %{
                      "employment-summary" => %{
                        "role-title" => "Professor",
                        "start-date" => %{"year" => %{"value" => "2015"}},
                        "end-date" => nil,
                        "organization" => %{
                          "name" => "Example University",
                          "address" => %{"city" => "Example City", "country" => "CA"}
                        }
                      }
                    }
                  ]
                }
              ]
            })
        end
      end)

      with_mock(Oidc, [:passthrough], endpoints: fn _provider -> endpoints_ok() end) do
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})
          |> fetch_flash()

        assert redirected_to(conn) == ~p"/"
      end

      user = Accounts.get_user_by_orcid_id(@orcid_id)
      assert user.role == "waiting_list"
      assert user.author.name == "Josiah Carberry"
      assert user.author.orcid_id == @orcid_id

      assert profile = Pnyx.Repo.get_by(OrcidProfile, orcid_id: @orcid_id)

      assert [%{"organization" => %{"name" => "Example University"}}] =
               profile.employments
    end

    test "a later sign-in never overwrites the member's own name", %{conn: conn} do
      seed_orcid_provider!()
      existing = orcid_user_fixture()
      assert Accounts.get_user_by_orcid_id(@orcid_id).author.name == "Existing Person"
      assert existing.role == "waiting_list"

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok, %{orcid_id: @orcid_id, name: "A Different Name", access_token: "token"}}
           end,
           fetch_employments: fn _token, _orcid -> {:ok, @institution_employments} end
         ]}
      ]) do
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})
          |> fetch_flash()

        assert redirected_to(conn) == ~p"/"

        assert Accounts.get_user_by_orcid_id(@orcid_id).author.name == "Existing Person"
      end
    end

    test "confirmation with an allowlisted email promotes the ORCID user", %{conn: conn} do
      seed_orcid_provider!(["campus.example"])

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok, %{orcid_id: @orcid_id, name: "Josiah Carberry", access_token: "token"}}
           end,
           fetch_employments: fn _token, _orcid -> {:ok, @institution_employments} end
         ]}
      ]) do
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})

        user = Accounts.get_user_by_orcid_id(@orcid_id)

        {:ok, user} =
          user
          |> Ecto.Changeset.change(email: "member@campus.example")
          |> Pnyx.Repo.update()

        {:ok, confirmed} = Accounts.confirm_user_email(user)
        assert confirmed.role == "user"
      end
    end

    test "confirmation with a non-allowlisted email keeps waiting_list", %{conn: conn} do
      seed_orcid_provider!(["campus.example"])

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok, %{orcid_id: @orcid_id, name: "Josiah Carberry", access_token: "token"}}
           end,
           fetch_employments: fn _token, _orcid -> {:ok, @non_institution_employments} end
         ]}
      ]) do
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})

        user = Accounts.get_user_by_orcid_id(@orcid_id)

        {:ok, user} =
          user
          |> Ecto.Changeset.change(email: "member@gmail.com")
          |> Pnyx.Repo.update()

        {:ok, confirmed} = Accounts.confirm_user_email(user)
        assert confirmed.role == "waiting_list"
      end
    end

    test "registers with an empty profile snapshot when the employments fetch fails", %{
      conn: conn
    } do
      seed_orcid_provider!()

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok, %{orcid_id: @orcid_id, name: "Josiah Carberry", access_token: "token"}}
           end,
           fetch_employments: fn _token, _orcid -> {:error, "record fetch failed"} end
         ]}
      ]) do
        capture_log(fn ->
          conn =
            conn
            |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
            |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})

          assert redirected_to(conn) == ~p"/"
          assert user = Accounts.get_user_by_orcid_id(@orcid_id)
          assert user.role == "waiting_list"

          assert profile = Pnyx.Repo.get_by(OrcidProfile, orcid_id: @orcid_id)
          assert profile.employments == []
        end)
      end
    end

    test "logs in an existing ORCID user (legacy orcid_id honoured)", %{conn: conn} do
      seed_orcid_provider!()

      existing = orcid_user_fixture()

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok, %{orcid_id: @orcid_id, name: "Josiah Carberry", access_token: "token"}}
           end,
           fetch_employments: fn _token, _orcid -> {:ok, @institution_employments} end
         ]}
      ]) do
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})
          |> fetch_flash()

        assert redirected_to(conn) == ~p"/"
        assert Accounts.get_user_by_orcid_id(@orcid_id).id == existing.id
      end
    end

    test "rejects a blocked ORCID user", %{conn: conn} do
      seed_orcid_provider!()

      existing = orcid_user_fixture()

      Pnyx.Repo.update!(Ecto.Changeset.change(existing, role: "blocked"))

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok, %{orcid_id: @orcid_id, name: "Josiah Carberry", access_token: "token"}}
           end,
           fetch_employments: fn _token, _orcid -> {:ok, @institution_employments} end
         ]}
      ]) do
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})
          |> fetch_flash()

        assert redirected_to(conn) == ~p"/log_in"
        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "blocked"
      end
    end

    test "rejects a state mismatch", %{conn: conn} do
      seed_orcid_provider!()

      capture_log(fn ->
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "expected"})
          |> get(~p"/auth/orcid/callback", %{"code" => "x", "state" => "wrong"})
          |> fetch_flash()

        assert redirected_to(conn) == ~p"/log_in"
        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Authentication failed"
      end)
    end

    test "redirects to login when token exchange fails", %{conn: conn} do
      seed_orcid_provider!()

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [exchange_code: fn _code, _id, _secret, _url -> {:error, "token exchange failed"} end]}
      ]) do
        capture_log(fn ->
          conn =
            conn
            |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
            |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})
            |> fetch_flash()

          assert redirected_to(conn) == ~p"/log_in"
        end)
      end
    end

    test "fails closed when the token exchange raises", %{conn: conn} do
      seed_orcid_provider!()

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             raise Protocol.UndefinedError,
               protocol: Enumerable,
               value: "client_id=x&client_secret=leak-me"
           end
         ]}
      ]) do
        log =
          capture_log(fn ->
            conn =
              conn
              |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
              |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})
              |> fetch_flash()

            assert redirected_to(conn) == ~p"/log_in"

            assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
                     "Authentication failed. Please try again."
          end)

        # The exception type and stacktrace are logged for diagnosis; the
        # message, which echoes the request parameters, is not.
        assert log =~ "Protocol.UndefinedError"
        refute log =~ "leak-me"
        refute log =~ "client_id="
      end
    end

    test "fails closed when OIDC discovery fails", %{conn: conn} do
      seed_orcid_provider!()

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> {:error, :discovery_failed} end]}
      ]) do
        capture_log(fn ->
          conn =
            conn
            |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
            |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})
            |> fetch_flash()

          assert redirected_to(conn) == ~p"/log_in"

          assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
                   "Authentication failed. Please try again."
        end)
      end
    end

    # Declared operators (owner ruling 2026-12-05): the deployment's
    # OPERATOR_OIDC_IDS list is what binds the operator role, at the sign-in
    # that creates the account and at every later sign-in.

    test "a declared ORCID iD signs in as an operator", %{conn: conn} do
      seed_orcid_provider!()
      declare_operators!("orcid, 0000000200000000")

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok,
              %{
                orcid_id: @declared_operator_orcid,
                name: "Declared Operator",
                access_token: "token"
              }}
           end,
           fetch_employments: fn _token, _orcid -> {:ok, @institution_employments} end
         ]}
      ]) do
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})

        assert redirected_to(conn) == ~p"/"
        assert user = Accounts.get_user_by_orcid_id(@declared_operator_orcid)
        assert user.role == "admin"
        assert Accounts.admin?(user)

        # The session this same request minted carries the operator role.
        token = conn.private[:plug_session]["user_token"]
        assert Accounts.get_user_by_session_token(token).role == "admin"
      end
    end

    test "an unlisted ORCID iD registers as a waiting-list member", %{conn: conn} do
      seed_orcid_provider!()
      declare_operators!("orcid, #{@other_orcid}")

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok,
              %{orcid_id: @declared_operator_orcid, name: "Not Declared", access_token: "token"}}
           end,
           fetch_employments: fn _token, _orcid -> {:ok, @institution_employments} end
         ]}
      ]) do
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})

        assert redirected_to(conn) == ~p"/"
        assert user = Accounts.get_user_by_orcid_id(@declared_operator_orcid)
        assert user.role == "waiting_list"

        token = conn.private[:plug_session]["user_token"]
        assert Accounts.get_user_by_session_token(token).role == "waiting_list"
      end
    end

    test "an existing member is promoted at their next sign-in", %{conn: conn} do
      seed_orcid_provider!()

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok,
              %{orcid_id: @declared_operator_orcid, name: "Later Operator", access_token: "token"}}
           end,
           fetch_employments: fn _token, _orcid -> {:ok, @institution_employments} end
         ]}
      ]) do
        _first =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})

        assert Accounts.get_user_by_orcid_id(@declared_operator_orcid).role == "waiting_list"

        declare_operators!("orcid, #{@declared_operator_orcid}")

        conn =
          build_conn()
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})

        assert redirected_to(conn) == ~p"/"
        assert Accounts.get_user_by_orcid_id(@declared_operator_orcid).role == "admin"

        token = conn.private[:plug_session]["user_token"]
        assert Accounts.get_user_by_session_token(token).role == "admin"
      end
    end

    test "the same iD in another hyphenation or case still matches", %{conn: conn} do
      seed_orcid_provider!()

      assert {:ok, %{user: _user}} =
               Accounts.oidc_register_user(
                 %{"provider_subject" => "0000-0002-0000-000X"},
                 %{"name" => "Case Person"},
                 Oidc.get_provider_by_name("orcid"),
                 %{orcid_id: "0000-0002-0000-000X", employments: []}
               )

      declare_operators!("orcid, 000000020000000x")

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok, %{orcid_id: "0000-0002-0000-000X", name: "Case Person", access_token: "token"}}
           end,
           fetch_employments: fn _token, _orcid -> {:ok, @institution_employments} end
         ]}
      ]) do
        conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})

        assert redirected_to(conn) == ~p"/"
        assert Accounts.get_user_by_orcid_id("0000-0002-0000-000X").role == "admin"
      end
    end

    test "confirming the email of an operator-bound account leaves the role admin", %{conn: conn} do
      seed_orcid_provider!(["campus.example"])
      declare_operators!("orcid, #{@declared_operator_orcid}")

      with_mocks([
        {Oidc, [:passthrough], [endpoints: fn _provider -> endpoints_ok() end]},
        {OrcidAPI, [],
         [
           exchange_code: fn _code, _id, _secret, _url ->
             {:ok,
              %{
                orcid_id: @declared_operator_orcid,
                name: "Confirming Operator",
                access_token: "token"
              }}
           end,
           fetch_employments: fn _token, _orcid -> {:ok, @institution_employments} end
         ]}
      ]) do
        _conn =
          conn
          |> init_test_session(%{"oidc_oauth_state_orcid" => "valid_state"})
          |> get(~p"/auth/orcid/callback", %{"code" => "auth_code", "state" => "valid_state"})

        user = Accounts.get_user_by_orcid_id(@declared_operator_orcid)
        assert user.role == "admin"

        {:ok, user} =
          user
          |> Ecto.Changeset.change(email: "operator@campus.example")
          |> Pnyx.Repo.update()

        {:ok, confirmed} = Accounts.confirm_user_email(user)
        assert confirmed.role == "admin"
        assert Accounts.get_user!(user.id).role == "admin"
      end
    end

    defp orcid_user_fixture do
      {:ok, %{user: user}} =
        Accounts.oidc_register_user(
          %{"provider_subject" => @orcid_id},
          %{"name" => "Existing Person"},
          Oidc.get_provider_by_name("orcid"),
          %{orcid_id: @orcid_id, employments: []}
        )

      user
    end
  end
end
