defmodule PnyxWeb.SettingsLiveTest do
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AccountsFixtures
  import Pnyx.CountriesFixtures

  alias Pnyx.{Accounts, Authors}
  alias Pnyx.Accounts.UserToken
  alias Pnyx.Repo

  defp create_user(_) do
    current_user =
      user_fixture(%{}, %{name: "Someone"})
      |> member_without_editable_text_fields()

    %{current_user: current_user}
  end

  # The settings page locks name and bio for members who signed up neither by
  # password nor by email (the OIDC door). The retired X fixture path produced
  # that shape; mark these fixture members as OIDC so the assertions still check
  # that profile text fields cannot be spoofed.
  defp member_without_editable_text_fields(user) do
    user
    |> Ecto.Changeset.change(signup_method: "oidc")
    |> Repo.update!()
  end

  describe "Settings" do
    setup [:create_user]

    test "Non-logged visitors can't load the page", %{conn: conn} do
      {:error,
       {:redirect, %{flash: %{"error" => "You must log in to access this page."}, to: "/log_in"}}} =
        live(conn, ~p"/settings")
    end

    test "Logged users can load the page", %{conn: conn, current_user: current_user} do
      conn = log_in_user(conn, current_user)
      {:ok, settings_live, html} = live(conn, ~p"/settings")
      assert html =~ "Settings"
      assert html =~ "Name: Someone"
      assert html =~ "Pnyx username"
      assert html =~ "author[username]"
      assert html =~ "Your profile URL will be /@your_username"
    end

    test "users can set a normalized Pnyx username", %{
      conn: conn,
      current_user: current_user
    } do
      conn = log_in_user(conn, current_user)
      {:ok, settings_live, _html} = live(conn, ~p"/settings")

      html =
        render_submit(settings_live, "save", %{
          "author" => %{"username" => "  My_Profile  "}
        })

      assert html =~ "Settings updated successfully"
      assert Authors.get_author!(current_user.author_id).username == "my_profile"
      assert has_element?(settings_live, "input[name='author[username]'][value='my_profile']")
    end

    test "Pnyx usernames must be unique", %{
      conn: conn,
      current_user: current_user
    } do
      _other_user = user_fixture(%{}, %{name: "Other", username: "already_taken"})

      conn = log_in_user(conn, current_user)
      {:ok, settings_live, _html} = live(conn, ~p"/settings")

      assert render_submit(settings_live, "save", %{
               "author" => %{"username" => "ALREADY_TAKEN"}
             }) =~ "has already been taken"

      assert Authors.get_author!(current_user.author_id).username == nil
    end

    test "Pnyx usernames must contain between five and fifteen characters", %{
      conn: conn,
      current_user: current_user
    } do
      conn = log_in_user(conn, current_user)
      {:ok, settings_live, _html} = live(conn, ~p"/settings")

      assert render_submit(settings_live, "save", %{
               "author" => %{"username" => "four"}
             }) =~ "should be at least 5 character(s)"

      assert render_submit(settings_live, "save", %{
               "author" => %{"username" => "abcdefghijklmnop"}
             }) =~ "should be at most 15 character(s)"

      assert Authors.get_author!(current_user.author_id).username == nil
    end

    test "users without a verified phone can select their country from a dropdown", %{
      conn: conn
    } do
      country = country_fixture(name: "Settings Dropdown Spain", phone_prefix: "+34")

      current_user =
        user_fixture(%{}, %{name: "Someone", twin_origin: false}, false)
        |> member_without_editable_text_fields()

      {:ok, current_user} = Accounts.confirm_user_email(current_user)

      conn = log_in_user(conn, current_user)
      {:ok, settings_live, html} = live(conn, ~p"/settings")

      assert html =~ "author[country_id]"
      assert html =~ "Settings Dropdown Spain"

      render_submit(settings_live, "save", %{
        "author" => %{
          "name" => "Spoofed Name",
          "bio" => "Spoofed bio",
          "country_id" => country.id,
          "twitter_username" => "spoofed_x",
          "google_id" => "spoofed_google",
          "public_figure" => "true",
          "twin_enabled" => "false",
          "verified" => "true"
        }
      })

      author = Authors.get_author!(current_user.author_id)
      assert author.name == "Someone"
      assert author.bio != "Spoofed bio"
      assert author.country_id == country.id
      refute author.twitter_username == "spoofed_x"
      refute author.google_id == "spoofed_google"
      refute author.public_figure
      assert author.twin_enabled
      refute author.verified
    end

    test "password users can update safe profile fields only", %{conn: conn} do
      country = country_fixture(name: "Settings Password User Spain", phone_prefix: "+34")

      {:ok, %{user: current_user}} =
        Accounts.register_user(
          %{
            "email" => "settings-password@example.com",
            "password" => "validpassword123"
          },
          %{
            "name" => "Password User",
            "bio" => "Old bio"
          }
        )

      {:ok, current_user} = Accounts.confirm_user_email(current_user)

      conn = log_in_user(conn, current_user)
      {:ok, settings_live, _html} = live(conn, ~p"/settings")

      render_submit(settings_live, "save", %{
        "author" => %{
          "name" => "Updated Password User",
          "bio" => "Updated bio",
          "country_id" => country.id,
          "twitter_id_str" => "12345",
          "twitter_username" => "spoofed_x",
          "google_id" => "spoofed_google",
          "profile_image_url" => "https://example.com/pic.jpg",
          "public_figure" => "true",
          "twin_enabled" => "false",
          "verified" => "true"
        }
      })

      author = Authors.get_author!(current_user.author_id)
      assert author.name == "Updated Password User"
      assert author.bio == "Updated bio"
      assert author.country_id == country.id
      assert author.twitter_id_str == nil
      assert author.twitter_username == nil
      assert author.google_id == nil
      assert author.profile_image_url == nil
      refute author.public_figure
      assert author.twin_enabled
      assert author.verified == nil
    end
  end
end
