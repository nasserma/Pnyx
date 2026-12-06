defmodule PnyxWeb.OidcAuthController do
  @moduledoc """
  Generic OIDC/OAuth2 sign-in for every configured provider.

  State/CSRF, pending-actions staging, return_to, token exchange, and
  the login-or-register branching are shared; provider-specific profile
  capture lives in `Pnyx.Oidc.Profile` implementations per
  provider_type. Membership is gated by the provider's email-domain
  allowlist at email-confirmation time (see `Pnyx.Oidc`).
  """

  use PnyxWeb, :controller

  require Logger

  alias Pnyx.Accounts
  alias Pnyx.Oidc
  alias Pnyx.Oidc.Profile
  alias PnyxWeb.ReturnTo
  alias PnyxWeb.UserAuth

  def request(conn, %{"provider" => provider_name} = params) do
    provider = Oidc.get_enabled_provider_by_name(provider_name)

    cond do
      is_nil(provider) ->
        denied(conn)

      is_nil(Oidc.client_secret(provider)) ->
        Logger.warning("OIDC provider #{provider.name} has no client secret configured")
        denied(conn)

      true ->
        state = generate_state()
        {:ok, endpoints} = Oidc.endpoints(provider)

        authorize_query =
          URI.encode_query(%{
            "client_id" => provider.client_id,
            "response_type" => "code",
            "scope" => Enum.join(provider.scopes, " "),
            "redirect_uri" => Oidc.redirect_uri(provider),
            "state" => state
          })

        conn
        |> put_session(oidc_state_key(provider), state)
        |> maybe_store_pending_actions(params["pending_actions"])
        |> maybe_store_return_to(request_return_to(conn, params))
        |> redirect(external: "#{endpoints.authorize}?#{authorize_query}")
    end
  end

  def callback(conn, %{"provider" => provider_name} = params) do
    provider = Oidc.get_enabled_provider_by_name(provider_name)

    if is_nil(provider) do
      denied(conn)
    else
      verify_state_and_exchange(conn, provider, params)
    end
  end

  defp verify_state_and_exchange(conn, provider, params) do
    key = oidc_state_key(provider)
    stored_state = get_session(conn, key)
    conn = delete_session(conn, key)

    cond do
      params["error"] ->
        denied(conn)

      is_nil(stored_state) or params["state"] != stored_state ->
        Logger.warning("OIDC state mismatch for #{provider.name}")
        denied(conn)

      is_nil(params["code"]) ->
        denied(conn)

      true ->
        exchange(conn, provider, params["code"])
    end
  end

  defp exchange(conn, provider, code) do
    case Oidc.endpoints(provider) do
      {:ok, endpoints} ->
        secret = Oidc.client_secret(provider)

        case safe_exchange(provider, code, endpoints, secret) do
          {:ok, profile} ->
            handle_profile(conn, provider, profile)

          {:error, reason} ->
            Logger.error("OIDC exchange failed for #{provider.name}: #{inspect(reason)}")
            denied(conn)
        end

      {:error, reason} ->
        Logger.error("OIDC discovery failed for #{provider.name}: #{inspect(reason)}")
        denied(conn)
    end
  end

  # Only the token exchange itself is rescued: a provider/client mismatch or
  # network-layer bug must not surface as a 500 on the public callback route.
  defp safe_exchange(provider, code, endpoints, secret) do
    Profile.exchange(provider, %{
      token_endpoint: endpoints.token,
      code: code,
      client_id: provider.client_id,
      client_secret: secret,
      redirect_uri: Oidc.redirect_uri(provider)
    })
  rescue
    e ->
      # An exception message can echo the request it was building (the form
      # carries the client secret and the code), so only the exception type
      # and the stacktrace are logged.
      Logger.error(
        "OIDC token exchange raised for #{provider.name}: " <>
          "(#{inspect(e.__struct__)}) " <> Exception.format_stacktrace(__STACKTRACE__)
      )

      {:error, :exchange_raised}
  end

  defp handle_profile(conn, provider, profile) do
    profile = Profile.capture_extras(provider, profile)

    # Login-or-register: match on the generic identity first; for the
    # seeded orcid provider also honour the legacy orcid_id column, so
    # accounts created before the Stage 9 migration log in rather than
    # duplicate.
    existing_user =
      Accounts.get_user_by_provider_subject(provider.name, profile.subject) ||
        legacy_user_lookup(provider, profile.subject)

    case existing_user do
      %Accounts.User{} = user ->
        login_existing_user(conn, user)

      nil ->
        register_new_user(conn, provider, profile)
    end
  end

  defp login_existing_user(conn, user) do
    if Accounts.Permissions.blocked?(user) do
      conn
      |> put_flash(:error, "Your account is blocked.")
      |> redirect(to: ~p"/log_in")
    else
      # A declared operator is bound at sign-in too, so an existing member
      # whose iD is on the deployment's list becomes an operator at their
      # next sign-in. The role decision lives in the context.
      case Accounts.bind_declared_operator_role(user) do
        {:ok, user} -> log_in_bound_user(conn, user)
        {:error, _changeset} -> binding_failed(conn, user)
      end
    end
  end

  defp log_in_bound_user(conn, user) do
    conn
    |> put_flash(:info, "Logged in successfully.")
    |> UserAuth.log_in_user(user)
  end

  defp binding_failed(conn, user) do
    Logger.error("Declared operator binding failed for account #{user.id}")
    denied(conn)
  end

  defp register_new_user(conn, provider, profile) do
    user_attrs = %{
      "email" => nil,
      "provider" => provider.name,
      "provider_subject" => profile.subject
    }

    author_attrs = %{
      "name" => author_name(profile.name),
      "orcid_id" => Map.get(profile.extras || %{}, :orcid_id)
    }

    case Accounts.oidc_register_user(user_attrs, author_attrs, provider, profile.extras) do
      {:ok, %{user: user}} ->
        # No confirmed email yet: the member completes signup by adding
        # and confirming an email; the confirmation-time domain gate
        # decides "user" or "waiting_list". Unconfirmed members cannot
        # act (the browser pipeline routes them to signup completion).
        conn
        |> put_flash(
          :info,
          "Welcome! Add and confirm your organizational email to complete registration."
        )
        |> UserAuth.log_in_user(user)

      {:error, _step, reason, _} ->
        Logger.warning("OIDC registration failed for #{provider.name}: #{inspect(reason)}")
        denied(conn)
    end
  end

  defp legacy_user_lookup(%{provider_type: :orcid}, subject),
    do: Accounts.get_user_by_orcid_id(subject)

  defp legacy_user_lookup(_provider, _subject), do: nil

  # The name ORCID returns with the sign-in (a plain string in the token
  # response) becomes the new author's name. This runs only when the
  # account is created: an existing member's sign-in never touches their
  # author, so a name they set themselves is never overwritten.
  defp author_name(name) when is_binary(name) do
    case String.trim(name) do
      "" -> "Member"
      trimmed -> trimmed
    end
  end

  defp author_name(_name), do: "Member"

  defp denied(conn) do
    conn
    |> put_flash(:error, "Authentication failed. Please try again.")
    |> redirect(to: ~p"/log_in")
  end

  defp oidc_state_key(provider), do: :"oidc_oauth_state_#{provider.name}"

  defp generate_state, do: :crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)

  defp maybe_store_pending_actions(conn, nil), do: conn

  defp maybe_store_pending_actions(conn, pending_actions) do
    put_session(conn, :oauth_pending_actions, pending_actions)
  end

  defp maybe_store_return_to(conn, return_to) do
    case ReturnTo.sanitize(return_to) do
      nil -> conn
      path -> put_session(conn, :oauth_return_to, path)
    end
  end

  defp request_return_to(conn, params) do
    [
      params["return_to"],
      referrer_return_to(conn),
      get_session(conn, :user_return_to),
      get_session(conn, :registration_return_to)
    ]
    |> Enum.find_value(&ReturnTo.sanitize/1)
  end

  defp referrer_return_to(conn) do
    conn
    |> get_req_header("referer")
    |> List.first()
    |> ReturnTo.from_same_origin_url(conn.host)
  end
end
