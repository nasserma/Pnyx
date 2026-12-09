defmodule PnyxWeb.WebAppManifestTest do
  @moduledoc """
  The installable web app surface: the manifest, the icons it points at
  and the page head tags that make a phone offer "add to home screen".
  All of it is public static content, so these checks need no login.
  """
  use PnyxWeb.ConnCase, async: true

  alias Pnyx.Oidc.Provider
  alias Pnyx.Repo

  @theme_colour "#4f46e5"
  @background_colour "#ffffff"

  describe "GET /manifest.webmanifest" do
    test "is served with the manifest content type", %{conn: conn} do
      conn = get(conn, ~p"/manifest.webmanifest")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") == ["application/manifest+json"]
    end

    test "declares a standalone app scoped to the site root", %{conn: conn} do
      manifest = manifest(conn)

      assert manifest["name"] == "Pnyx"
      assert manifest["short_name"] == "Pnyx"
      assert manifest["start_url"] == "/"
      assert manifest["scope"] == "/"
      assert manifest["display"] == "standalone"
      assert manifest["theme_color"] == @theme_colour
      assert manifest["background_color"] == @background_colour
    end

    test "lists no sign-in hosts when no provider is enabled", %{conn: conn} do
      assert manifest(conn)["auth_hosts"] == []
    end

    test "lists the hosts of the enabled sign-in providers, and only those", %{conn: conn} do
      insert_provider(name: "orcid", issuer: "https://orcid.org", enabled: true)
      insert_provider(name: "second", issuer: "https://id.example.org", enabled: true)
      insert_provider(name: "disabled", issuer: "https://off.example.org", enabled: false)

      assert manifest(conn)["auth_hosts"] == ["id.example.org", "orcid.org"]
    end

    test "skips a provider whose issuer carries no host, without failing the manifest", %{conn: conn} do
      # The changeset refuses an issuer that is not a bare origin, so this
      # row cannot come from the operator surface; it covers rows written
      # before that guard, read straight through the schema.
      {:ok, _} =
        Repo.insert(%Provider{
          name: "legacy",
          issuer: "not an address",
          client_id: "APP-TEST"
        })

      insert_provider(name: "orcid", issuer: "https://orcid.org", enabled: true)

      assert manifest(conn)["auth_hosts"] == ["orcid.org"]
    end

    test "points at a 192 and a 512 png icon, each usable any way and maskable", %{conn: conn} do
      icons = manifest(conn)["icons"]

      # The maskable icons carry the artwork at 80% of the square, so a
      # launcher that crops to a circle or a rounded shape cuts background
      # only, never the mark itself.
      for {size, src} <- [
            {"192x192", "/images/icon-192.png"},
            {"512x512", "/images/icon-512.png"},
            {"192x192", "/images/icon-192-maskable.png"},
            {"512x512", "/images/icon-512-maskable.png"}
          ] do
        assert Enum.any?(icons, fn icon ->
                 icon["src"] == src and icon["sizes"] == size and icon["type"] == "image/png" and
                   icon["purpose"] in ["any", "maskable"]
               end),
               "expected a #{size} icon at #{src}"
      end

      assert Enum.count(icons, &(&1["purpose"] == "maskable")) == 2
      assert Enum.count(icons, &(&1["purpose"] == "any")) == 2

      for path <- ["/images/icon-192-maskable.png", "/images/icon-512-maskable.png"] do
        conn = get(conn, path)

        assert conn.status == 200
        assert get_resp_header(conn, "content-type") == ["image/png"]
      end
    end
  end

  describe "app icons" do
    for {size, path} <- [{192, "/images/icon-192.png"}, {512, "/images/icon-512.png"}] do
      test "#{size}x#{size} icon is served as image/png", %{conn: conn} do
        conn = get(conn, unquote(path))

        assert conn.status == 200
        assert get_resp_header(conn, "content-type") == ["image/png"]
        assert byte_size(conn.resp_body) > 0
      end
    end
  end

  describe "page head" do
    test "links the manifest and carries the theme colour", %{conn: conn} do
      html = conn |> get(~p"/about") |> html_response(200)

      assert html =~ ~s(<link rel="manifest" href="/manifest.webmanifest">)

      assert html =~
               ~s(<meta name="theme-color" content="#{@theme_colour}">)
    end
  end

  defp manifest(conn) do
    conn
    |> get(~p"/manifest.webmanifest")
    |> Map.fetch!(:resp_body)
    |> Jason.decode!()
  end

  defp insert_provider(attrs) do
    {:ok, provider} =
      Pnyx.Oidc.create_provider(
        Map.merge(
          %{name: "test-provider", issuer: "https://id.example.org", client_id: "APP-TEST"},
          Map.new(attrs)
        )
      )

    provider
  end
end
