defmodule PnyxWeb.LegalPagesTest do
  use PnyxWeb.ConnCase, async: false

  setup do
    keys = [
      :legal_host,
      :legal_contact,
      :legal_jurisdiction,
      :legal_log_retention_days,
      :legal_backup_retention_days
    ]

    on_exit(fn ->
      Enum.each(keys, &Application.delete_env(:pnyx, &1))
    end)

    :ok
  end

  test "GET /terms with no configuration renders neutral placeholders", %{conn: conn} do
    conn = get(conn, "/terms")
    body = html_response(conn, 200)
    assert body =~ "the operators"
    assert body =~ "applicable at the instance&#39;s place of operation"
    refute body =~ "pnyx.local"

    # Operator-mediated removal (owner decision 2026-11-15): no self-service
    # deletion surface exists — members request removal from the instance
    # administrator (docs/membershipGuide.md "Your profile").
    assert body =~ "Account removal is operator-mediated"
    assert body =~ "no self-service deletion surface"
  end

  test "GET /terms renders configured values", %{conn: conn} do
    Application.put_env(:pnyx, :legal_host, "Test Assembly")
    Application.put_env(:pnyx, :legal_contact, "ops@test.example")
    Application.put_env(:pnyx, :legal_jurisdiction, "Ontario, Canada")

    body = html_response(get(conn, "/terms"), 200)
    assert body =~ "Test Assembly"
    assert body =~ "Ontario, Canada"
    refute body =~ "This platform (the operators,"
  end

  test "GET /privacy-policy with no configuration is non-committal", %{conn: conn} do
    body = html_response(get(conn, "/privacy-policy"), 200)
    assert body =~ "the operators"
    refute body =~ "Fly.io"

    # Same operator-mediated removal pin as the terms page.
    assert body =~ "Account removal is"
    assert body =~ "request account removal from the instance administrator"

    # Lane A L-1 (adversarial review 2026-11-15): the retention promise used
    # to claim account removal hard-deletes "your delegation links" — no
    # code path does that (delegations reference authors, not users, and
    # no account-deletion code exists at all). The copy now states what
    # operator-mediated removal actually touches (the account record) and
    # says explicitly that delegation links survive it.
    assert body =~ "deleting your account record"
    assert body =~ "does not by itself delete your delegation links"
    refute body =~ "including your delegation links"
  end

  test "GET /privacy-policy renders configured retention windows", %{conn: conn} do
    Application.put_env(:pnyx, :legal_log_retention_days, 14)
    Application.put_env(:pnyx, :legal_backup_retention_days, 30)

    body = html_response(get(conn, "/privacy-policy"), 200)
    assert body =~ "14 days"
    assert body =~ "30 days"
  end
end
