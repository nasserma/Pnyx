defmodule Pnyx.MailerTLS do
  @moduledoc """
  TLS options for the SMTP relay connection.

  Swoosh's SMTP adapter forwards `tls_options` (STARTTLS upgrade) and
  `sockopts` (implicit TLS) unchanged to `:gen_smtp_client`, which hands
  them to `:ssl.connect/3`. Left unset, `gen_smtp` uses its own default: a
  `versions` list and nothing else. On OTP 28 that list is rejected by
  `:ssl` before any bytes are exchanged:

      {:error, {:options, incompatible, [{:verify, :verify_peer}, {:cacerts, :undefined}]}}

  `gen_smtp` folds every handshake failure into `:tls_failed`, so an
  operator sees only
  `{:retries_exceeded, {:temporary_failure, host, :tls_failed}}` while an
  `openssl s_client -starttls smtp` probe against the same relay passes.
  Reproduced against the production relay from the deploy image
  (erts 16.2, ssl 11.5) on 2026-12-05; the explicit set built here
  completed the handshake under peer verification in the same image.

  The trust anchor is `CAStore`, the bundle the release already configures
  for the database connection, so one store backs both. The relay hostname
  is sent as SNI and is what the certificate is checked against. TLS 1.2
  and 1.3 only: `gen_smtp`'s default list still names TLS 1.0 and 1.1.
  """

  @versions [:"tlsv1.2", :"tlsv1.3"]
  @max_cert_chain_depth 99

  @doc """
  Options for the connection to `relay` (the `SMTP_HOST` value).

  Every entry can be overridden through `opts`. `verify: :verify_none`
  relaxes certificate verification only and is wired to
  `SMTP_TLS_VERIFY=false` in runtime.exs, mirroring
  `DATABASE_SSL_VERIFY=false`. Tests substitute their own
  `:server_name_indication` and trust anchors.
  """
  @spec relay_options(String.t() | nil, keyword()) :: keyword()
  def relay_options(relay, opts \\ []) do
    verify = Keyword.get(opts, :verify, :verify_peer)

    [
      versions: @versions,
      verify: verify,
      cacertfile: CAStore.file_path(),
      depth: @max_cert_chain_depth,
      customize_hostname_check: [
        match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
      ]
    ]
    |> put_server_name_indication(relay)
    |> Keyword.merge(opts)
  end

  defp put_server_name_indication(options, relay) do
    case Keyword.get(options, :server_name_indication, sni(relay)) do
      nil -> options
      value -> Keyword.put(options, :server_name_indication, value)
    end
  end

  defp sni(relay) when is_binary(relay) and relay != "", do: String.to_charlist(relay)
  defp sni(_relay), do: nil
end
