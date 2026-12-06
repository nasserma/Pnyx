defmodule Pnyx.LegalTest do
  use ExUnit.Case, async: false

  alias Pnyx.Legal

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

  test "unset values render neutral placeholders" do
    Enum.each([:legal_host, :legal_contact, :legal_jurisdiction], &Application.delete_env(:pnyx, &1))

    assert Legal.host() == "the operators"
    assert Legal.contact() == "the operators, through the instance administrator"
    assert Legal.jurisdiction() =~ "applicable at the instance's place of operation"
  end

  test "configured values are used verbatim" do
    Application.put_env(:pnyx, :legal_host, "Example Organization")
    Application.put_env(:pnyx, :legal_jurisdiction, "Ontario, Canada")

    assert Legal.host() == "Example Organization"
    assert Legal.jurisdiction() == "Ontario, Canada"
  end

  test "empty strings fall back, not render" do
    Application.put_env(:pnyx, :legal_host, "")

    assert Legal.host() == "the operators"
  end

  test "contact_configured? tracks a real address, and empty/unset are not configured" do
    Enum.each([:legal_contact], &Application.delete_env(:pnyx, &1))
    assert Legal.contact_configured?() == false

    Application.put_env(:pnyx, :legal_contact, "")
    assert Legal.contact_configured?() == false

    Application.put_env(:pnyx, :legal_contact, "admin@example.org")
    assert Legal.contact_configured?() == true
    assert Legal.contact() == "admin@example.org"
  end

  test "retention phrases" do
    assert Legal.log_retention_phrase() == nil
    assert Legal.backup_retention_phrase() == nil

    Application.put_env(:pnyx, :legal_log_retention_days, 14)
    Application.put_env(:pnyx, :legal_backup_retention_days, 1)

    assert Legal.log_retention_phrase() == "14 days"
    assert Legal.backup_retention_phrase() == "1 day"
  end

  test "non-positive or non-integer retention values are ignored" do
    Application.put_env(:pnyx, :legal_log_retention_days, 0)
    Application.put_env(:pnyx, :legal_backup_retention_days, "30")

    assert Legal.log_retention_phrase() == nil
    assert Legal.backup_retention_phrase() == nil
  end
end