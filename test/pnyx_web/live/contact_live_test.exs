defmodule PnyxWeb.ContactLiveTest do
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions

  describe "contact page" do
    test "mounts for an anonymous visitor (informational door, R-20)", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/contact")

      assert html =~ "Contact us"
      assert html =~ "Name"
      assert html =~ "Email"
    end

    test "renders the form and prefills report details", %{conn: conn} do
      conn = log_in_as_user(conn)
      {:ok, _view, html} =
        live(conn, ~p"/contact?#{%{body: "http://example.com/c/42"}}")

      assert html =~ "Contact us"
      assert html =~ "Name"
      assert html =~ "Email"
      assert html =~ "Your website or social media link (optional)"
      assert html =~ "Message"
      assert html =~ "http://example.com/c/42"
    end

    test "prefills a subject and message from URL parameters", %{conn: conn} do
      conn = log_in_as_user(conn)
      {:ok, view, _html} =
        live(
          conn,
          ~p"/contact?#{%{subject: "Hello there", body: "I'd like to try it."}}"
        )

      assert has_element?(
               view,
               "#contact_subject[value='Hello there']"
             )

      assert has_element?(view, "#contact_body", "I'd like to try it.")
    end

    test "prefills the signed-in user's name and email", %{conn: conn} do
      user =
        Pnyx.AccountsFixtures.user_fixture()
        |> Pnyx.Repo.preload(:author)

      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/contact")

      # Value attributes are HTML-escaped: a Faker name containing an
      # apostrophe renders as O&#39;Keefe.
      escaped_name = Phoenix.HTML.html_escape(user.author.name) |> Phoenix.HTML.safe_to_string()
      escaped_name = String.replace(escaped_name, "&amp;", "&")
      assert html =~ escaped_name
      assert html =~ user.email
    end

    test "renders Turnstile when a site key is configured", %{conn: conn} do
      conn = log_in_as_user(conn)
      previous_site_key = Application.get_env(:pnyx, :turnstile_site_key)
      Application.put_env(:pnyx, :turnstile_site_key, "test-site-key")

      on_exit(fn ->
        if previous_site_key do
          Application.put_env(:pnyx, :turnstile_site_key, previous_site_key)
        else
          Application.delete_env(:pnyx, :turnstile_site_key)
        end
      end)

      {:ok, _view, html} = live(conn, ~p"/contact")

      assert html =~ ~s(id="turnstile-widget")
      assert html =~ ~s(data-sitekey="test-site-key")
      assert html =~ ~s(phx-hook="Turnstile")
    end

    test "validates required fields", %{conn: conn} do
      conn = log_in_as_user(conn)
      {:ok, view, _html} = live(conn, ~p"/contact")

      html =
        view
        |> form("#contact-form", contact: %{name: "", email: "", body: ""})
        |> render_submit()

      assert html =~ "can&#39;t be blank"
      refute_email_sent()
    end

    test "delivers a valid message", %{conn: conn} do
      conn = log_in_as_user(conn)
      previous = Application.get_env(:pnyx, :contact_email)
      Application.put_env(:pnyx, :contact_email, "inbox@example.org")

      on_exit(fn ->
        if is_nil(previous) do
          Application.delete_env(:pnyx, :contact_email)
        else
          Application.put_env(:pnyx, :contact_email, previous)
        end
      end)

      {:ok, view, _html} = live(conn, ~p"/contact")

      html =
        view
        |> form("#contact-form",
          contact: %{
            name: "Ada Lovelace",
            email: "ada@example.com",
            website: "https://example.com/ada",
            subject: "Partnership question",
            body: "Can you help?"
          }
        )
        |> render_submit()

      assert html =~ "Your message has been sent."

      assert_email_sent(
        to: "inbox@example.org",
        from: {"Pnyx", "inbox@example.org"},
        reply_to: "ada@example.com",
        subject: "Partnership question",
        text_body: ~r/Name: Ada Lovelace.*https:\/\/example.com\/ada.*Can you help\?/s
      )
    end

    test "shows the unconfigured notice and refuses to send when no inbox is configured",
         %{conn: conn} do
      previous = Application.get_env(:pnyx, :contact_email)
      Application.delete_env(:pnyx, :contact_email)

      on_exit(fn ->
        if is_nil(previous) do
          Application.delete_env(:pnyx, :contact_email)
        else
          Application.put_env(:pnyx, :contact_email, previous)
        end
      end)

      conn = log_in_as_user(conn)
      {:ok, view, html} = live(conn, ~p"/contact")

      assert html =~ "The contact form is not connected on this instance."
      assert html =~ "Ask an instance administrator for a direct contact address."

      html =
        view
        |> form("#contact-form",
          contact: %{
            name: "Ada Lovelace",
            email: "ada@example.com",
            body: "Can you help?"
          }
        )
        |> render_submit()

      assert html =~ "your message was not sent"
      refute html =~ "Your message has been sent."
      refute_email_sent()
    end

    test "the unconfigured notice offers the configured legal contact address", %{conn: conn} do
      previous_contact = Application.get_env(:pnyx, :contact_email)
      previous_legal = Application.get_env(:pnyx, :legal_contact)
      Application.delete_env(:pnyx, :contact_email)
      Application.put_env(:pnyx, :legal_contact, "ops@example.org")

      on_exit(fn ->
        if is_nil(previous_contact) do
          Application.delete_env(:pnyx, :contact_email)
        else
          Application.put_env(:pnyx, :contact_email, previous_contact)
        end

        if is_nil(previous_legal) do
          Application.delete_env(:pnyx, :legal_contact)
        else
          Application.put_env(:pnyx, :legal_contact, previous_legal)
        end
      end)

      conn = log_in_as_user(conn)
      {:ok, _view, html} = live(conn, ~p"/contact")

      assert html =~ "The contact form is not connected on this instance."
      assert html =~ ~s(href="mailto:ops@example.org")
    end

    test "Contact refuses delivery when unconfigured and reports configured when set" do
      previous = Application.get_env(:pnyx, :contact_email)
      Application.delete_env(:pnyx, :contact_email)

      on_exit(fn ->
        if is_nil(previous) do
          Application.delete_env(:pnyx, :contact_email)
        else
          Application.put_env(:pnyx, :contact_email, previous)
        end
      end)

      refute Pnyx.Contact.configured?()
      assert Pnyx.Contact.contact_email() == nil

      # R-22 (2026-11-15): pin the unconfigured Contact.sender_address/0
      # fallback — the From: header of NON-contact mail (confirmation
      # codes) falls back to the non-routable placeholder, never nil. The
      # pin was dropped in 19efecc1; this restores it.
      assert Pnyx.Contact.sender_address() == "noreply@localhost"

      contact = %Pnyx.Contact{
        name: "Ada Lovelace",
        email: "ada@example.com",
        body: "Can you help?"
      }

      assert {:error, :unconfigured} = Pnyx.Contact.deliver(contact)
      refute_email_sent()

      Application.put_env(:pnyx, :contact_email, "inbox@example.org")

      assert Pnyx.Contact.configured?()
      assert Pnyx.Contact.contact_email() == "inbox@example.org"
      assert Pnyx.Contact.sender_address() == "inbox@example.org"
    end
  end

  # Lane A P1-1 (adversarial review 2026-11-15): /contact is an anonymous
  # door and its delivery path had no rate limiter; with Turnstile
  # unconfigured it was an open relay to the operator inbox. These arms
  # pin both limiter buckets (5 per 3600-second window per address,
  # 60 per 3600-second window globally) and the consume-on-proceed
  # shape: a refused submission burns neither bucket. The arms are
  # anonymous (no login) — that is exactly the door P1-1 opened. Buckets
  # are read/filled through the limiter's public API, matching the key
  # shape the LiveView derives from the socket's peer data.
  describe "contact rate limiting (lane A P1-1)" do
    setup do
      previous = Application.get_env(:pnyx, :contact_email)
      Application.put_env(:pnyx, :contact_email, "inbox@example.org")

      on_exit(fn ->
        if is_nil(previous) do
          Application.delete_env(:pnyx, :contact_email)
        else
          Application.put_env(:pnyx, :contact_email, previous)
        end
      end)

      :ok
    end

    # The test adapter's peer data ignores conn.remote_ip (Plug's test
    # adapter serves a fixed {127,0,0,1} from its adapter payload), so
    # the address is injected through the connect_info LiveViewTest
    # itself reads first (conn.private[:live_view_connect_info]) — the
    # same map shape the endpoint's connect_info produces in production.
    defp with_ip(conn, ip) do
      Plug.Conn.put_private(
        conn,
        :live_view_connect_info,
        %{peer_data: %{address: ip, port: 0, ssl_cert: nil}, x_headers: []}
      )
    end

    defp submit_valid(view) do
      view
      |> form("#contact-form",
        contact: %{name: "Ada Lovelace", email: "ada@example.com", body: "Can you help?"}
      )
      |> render_submit()
    end

    test "a per-IP refusal burns neither bucket (consume-on-proceed)", %{conn: conn} do
      conn = conn |> with_ip({203, 0, 113, 9})
      {:ok, view, _html} = live(conn, ~p"/contact")

      # The address bucket is filled through the limiter's own public API.
      for _ <- 1..5 do
        assert Pnyx.RateLimiter.allowed?(:contact_ip, "203.0.113.9", 5, 3_600)
      end

      html = submit_valid(view)

      assert html =~ "Too many messages have been sent"
      refute html =~ "Your message has been sent."
      refute_email_sent()

      # The refusal consumed neither bucket: every global slot survived.
      for _ <- 1..60 do
        assert Pnyx.RateLimiter.allowed?(:contact_global, :global, 60, 3_600)
      end

      refute Pnyx.RateLimiter.allowed?(:contact_global, :global, 60, 3_600)
    end

    test "the per-IP arm is per address, not a shared budget", %{conn: conn} do
      conn = conn |> with_ip({203, 0, 113, 9})
      {:ok, view, _html} = live(conn, ~p"/contact")

      for _ <- 1..5 do
        assert Pnyx.RateLimiter.allowed?(:contact_ip, "203.0.113.9", 5, 3_600)
      end

      assert submit_valid(view) =~ "Too many messages have been sent"

      # A different address is not blocked by the first address's cap.
      {:ok, other_view, _html} = live(conn |> with_ip({198, 51, 100, 77}), ~p"/contact")

      assert submit_valid(other_view) =~ "Your message has been sent."
      assert_email_sent(to: "inbox@example.org")
    end

    test "a delivered submission consumes one slot in each bucket", %{conn: conn} do
      conn = conn |> with_ip({203, 0, 113, 10})
      {:ok, view, _html} = live(conn, ~p"/contact")

      assert submit_valid(view) =~ "Your message has been sent."
      assert_email_sent(to: "inbox@example.org")

      # One slot consumed in the address bucket: four remain.
      for _ <- 1..4 do
        assert Pnyx.RateLimiter.allowed?(:contact_ip, "203.0.113.10", 5, 3_600)
      end

      refute Pnyx.RateLimiter.allowed?(:contact_ip, "203.0.113.10", 5, 3_600)

      # One slot consumed in the global bucket: fifty-nine remain.
      for _ <- 1..59 do
        assert Pnyx.RateLimiter.allowed?(:contact_global, :global, 60, 3_600)
      end

      refute Pnyx.RateLimiter.allowed?(:contact_global, :global, 60, 3_600)
    end

    test "a CAPTCHA-failed submission burns neither bucket", %{conn: conn} do
      previous_secret = Application.get_env(:pnyx, :turnstile_secret_key)
      previous_enabled = Application.get_env(:pnyx, :turnstile_enabled)
      # config/test.exs disables Turnstile explicitly; the explicit flag
      # overrides the secret's presence, so both are set here.
      Application.put_env(:pnyx, :turnstile_secret_key, "test-secret")
      Application.put_env(:pnyx, :turnstile_enabled, true)

      on_exit(fn ->
        if is_nil(previous_secret) do
          Application.delete_env(:pnyx, :turnstile_secret_key)
        else
          Application.put_env(:pnyx, :turnstile_secret_key, previous_secret)
        end

        if is_nil(previous_enabled) do
          Application.delete_env(:pnyx, :turnstile_enabled)
        else
          Application.put_env(:pnyx, :turnstile_enabled, previous_enabled)
        end
      end)

      conn = conn |> with_ip({203, 0, 113, 11})
      {:ok, view, _html} = live(conn, ~p"/contact")

      # No cf-turnstile-response token and a secret configured: the
      # verification fails before the buckets are consumed.
      assert submit_valid(view) =~ "CAPTCHA verification failed"
      refute_email_sent()

      for _ <- 1..5 do
        assert Pnyx.RateLimiter.allowed?(:contact_ip, "203.0.113.11", 5, 3_600)
      end

      refute Pnyx.RateLimiter.allowed?(:contact_ip, "203.0.113.11", 5, 3_600)
    end
  end
end
