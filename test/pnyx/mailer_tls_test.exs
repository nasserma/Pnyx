defmodule Pnyx.MailerTLSTest do
  @moduledoc """
  Locks the TLS option set the production mailer hands to gen_smtp.

  The failure this guards against is invisible from gen_smtp's return value:
  on OTP 28 `:ssl` rejects an option list that verifies the peer without
  naming trust anchors, before the handshake starts, and gen_smtp reports
  every handshake failure as `:tls_failed`. The wire test therefore talks to
  `:ssl` directly with the same two option lists.
  """

  use ExUnit.Case, async: true

  alias Pnyx.MailerTLS

  # gen_smtp_client.hrl: ?DEFAULT_OPTIONS, tls_options entry (gen_smtp 1.3.0).
  @gen_smtp_default_tls_options [versions: [:tlsv1, :"tlsv1.1", :"tlsv1.2"]]
  @option_rejection {:error, {:options, :incompatible, [{:verify, :verify_peer}, {:cacerts, :undefined}]}}

  describe "relay_options/2" do
    test "verifies the relay against the bundled CA store" do
      options = MailerTLS.relay_options("mail.example.org")

      assert options[:verify] == :verify_peer
      assert File.regular?(options[:cacertfile])
      assert options[:server_name_indication] == ~c"mail.example.org"
      assert options[:versions] == [:"tlsv1.2", :"tlsv1.3"]
      assert options[:depth] == 99
    end

    test "omits SNI when no relay is configured" do
      refute MailerTLS.relay_options(nil)[:server_name_indication]
      refute MailerTLS.relay_options("")[:server_name_indication]
    end

    test "verify: :verify_none relaxes verification and keeps the rest" do
      options = MailerTLS.relay_options("mail.example.org", verify: :verify_none)

      assert options[:verify] == :verify_none
      assert options[:server_name_indication] == ~c"mail.example.org"
      assert options[:versions] == [:"tlsv1.2", :"tlsv1.3"]
    end

    test "an override replaces the builder's entry for the same key" do
      options = MailerTLS.relay_options("mail.example.org", server_name_indication: ~c"other.example.org")

      assert options[:server_name_indication] == ~c"other.example.org"
      assert Enum.count(options, fn {key, _} -> key == :server_name_indication end) == 1
    end
  end

  describe "the option set at :ssl" do
    @tag timeout: 10_000

    test ":ssl accepts the built options where it rejects gen_smtp's default list" do
      port = silent_listener!()

      # The built options pass :ssl's option validation and reach the wire:
      # the ClientHello goes out and the client waits for a peer that never
      # answers. Any result but an option rejection proves that.
      {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 1_000)
      options = MailerTLS.relay_options("localhost", server_name_indication: ~c"localhost")
      built_result = :ssl.connect(socket, [:binary | options], 500)

      refute match?({:error, {:options, _, _}}, built_result),
             "the built options were rejected: #{inspect(built_result)}"

      # gen_smtp's own default, for contrast. Whether :ssl rejects it is a
      # property of the OTP release (observed on 28), so the rejection is
      # asserted only where it occurs; on a release that tolerates the list
      # this half documents rather than fails.
      {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 1_000)
      default_result = :ssl.connect(socket, [:binary | @gen_smtp_default_tls_options], 500)

      case default_result do
        @option_rejection ->
          assert default_result == @option_rejection

        {:error, :timeout} ->
          :ok

        other ->
          flunk("unexpected result for gen_smtp's default options: #{inspect(other)}")
      end
    end
  end

  # Accepts connections and never writes a byte, so a TLS client sends its
  # ClientHello and waits. Bounded by the caller's connect timeout.
  defp silent_listener! do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false])
    {:ok, port} = :inet.port(listener)

    Task.start_link(fn -> accept_forever(listener) end)

    port
  end

  defp accept_forever(listener) do
    {:ok, socket} = :gen_tcp.accept(listener)

    # A separate process holds each accepted socket open until the client
    # closes it, so the next connection is still accepted.
    Task.start_link(fn -> :gen_tcp.recv(socket, 0, :infinity) end)

    accept_forever(listener)
  end
end
