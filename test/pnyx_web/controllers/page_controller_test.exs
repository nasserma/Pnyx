defmodule PnyxWeb.PageControllerTest do
  use PnyxWeb.ConnCase, async: true

  test "GET / loads successfully", %{conn: conn} do
    conn = log_in_as_user(conn)
    conn = get(conn, ~p"/")

    html = html_response(conn, 200)
    assert html =~ "Pnyx"
    refute html =~ ~s(id="cookie-banner")
    refute html =~ "Cookie settings"
  end

  test "GET /privacy loads successfully", %{conn: conn} do
    conn = get(conn, ~p"/privacy-policy")
    html = html_response(conn, 200)
    assert html =~ "Privacy Policy"
    assert html =~ "No analytics, no tracking"
  end

  test "GET /terms loads successfully", %{conn: conn} do
    conn = get(conn, ~p"/terms")
    assert html_response(conn, 200) =~ "Terms of Use"
  end

  test "GET /about loads for an anonymous visitor", %{conn: conn} do
    # Informational door (owner decision 2026-11-15): /about is
    # allowlisted through the content wall; the anonymous nav link must
    # not bounce to /log_in.
    conn = get(conn, ~p"/about")

    html = html_response(conn, 200)

    assert html =~ "About Pnyx"
    assert html =~ "It makes preferences visible"
  end

  test "GET /faq loads for an anonymous visitor", %{conn: conn} do
    conn = get(conn, ~p"/faq")
    assert html_response(conn, 200) =~ "Frequently asked questions"
  end

  test "GET /contact loads for an anonymous visitor", %{conn: conn} do
    # The footer links here when no LEGAL_CONTACT address is configured,
    # so the page must not be a logged-out dead end (R-20).
    conn = get(conn, ~p"/contact")
    assert html_response(conn, 200) =~ "Contact us"
  end

  test "GET /about loads for a logged-in member", %{conn: conn} do
    conn = log_in_as_user(conn)
    conn = get(conn, ~p"/about")
    html = html_response(conn, 200)

    assert html =~ "About Pnyx"
    assert html =~ "It makes preferences visible"
    assert html =~ "Members can link public sources in their positions"
    assert html =~ ~s(href="/contact")
    assert html =~ "contact us"
  end

  test "GET /about keeps the licence-required derivation credit and drops all other Pnyx branding", %{conn: conn} do
    conn = log_in_as_user(conn)
    conn = get(conn, ~p"/about")
    html = html_response(conn, 200)

    # Exactly one licence acknowledgement: derivative credit to YouCongress.
    assert html =~ "Licence acknowledgement"
    assert html =~ "derived from the open-source"
    assert html =~ ~s(href="https://github.com/youcongress/youcongress")
    assert html =~ "Hector Perez Arenas"

    refute html =~ "Data layer"
    refute html =~ "Verifiable sources and claims"
    refute html =~ "open-source</a> instance for building source-grounded knowledge bases"
  end

  test "GET /about loads as a user", %{conn: conn} do
    conn = log_in_as_user(conn)
    conn = get(conn, ~p"/about")
    html = html_response(conn, 200)

    assert html =~ "About Pnyx"
    # Owner ruling 2026-12-06: one About section, then How it works. The
    # former "Participation layer" card and the "Why this matters" heading
    # are gone; its text is part of the About section.
    assert html =~ "What should we do?"
    refute html =~ "Participation layer"
    refute html =~ "Why this matters"
    assert html =~ "How it works"
    # The call to action is for signed-out visitors only.
    refute html =~ "Explore questions / Vote"
    refute html =~ "Get Started - Log In"
  end

  test "GET /about as a signed-out visitor keeps the sign-in call to action", %{conn: conn} do
    conn = get(conn, ~p"/about")
    html = html_response(conn, 200)

    assert html =~ "Get Started - Log In"
    refute html =~ "Explore questions / Vote"
  end

  test "GET /faq loads successfully", %{conn: conn} do
    conn = log_in_as_user(conn)
    conn = get(conn, ~p"/faq")
    assert html_response(conn, 200) =~ "Frequently asked questions"
  end

  test "GET /faq explains the inherited, read-only verification badge", %{conn: conn} do
    conn = log_in_as_user(conn)
    conn = get(conn, ~p"/faq")
    html = html_response(conn, 200)

    assert html =~ "AI Verified"
    assert html =~ "verification writing is disabled"
    assert html =~ "your account is the proof"
    refute html =~ "it is dormant"
  end

  test "GET /faq answers how to use Pnyx on a phone", %{conn: conn} do
    conn = log_in_as_user(conn)
    conn = get(conn, ~p"/faq")
    html = html_response(conn, 200)

    assert html =~ ~s(id="phone")
    assert html =~ "How do I use Pnyx on my phone?"
    assert html =~ "Add to Home screen"
    assert html =~ "Pnyx Participate"
  end
end

