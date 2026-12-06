defmodule PnyxWeb.OrcidAuthController do
  @moduledoc """
  Legacy ORCID routes (/auth/orcid, /auth/orcid/callback) forward to the
  generic OIDC flow for the configured "orcid" provider (Stage 9.2).
  Old bookmarks and email links keep working; the membership gate and
  profile extras live in the generic path.

  Transition note: the generic flow decides roles at EMAIL CONFIRMATION
  time via the provider's email-domain allowlist, replacing the old
  employments-based pre-assignment. For the seeded orcid provider the
  waiting_list semantics are preserved (the ORCID employments snapshot
  is recorded in OrcidProfile; the provider's email-domain allowlist is
  what promotes).
  """

  use PnyxWeb, :controller

  def request(conn, params), do: delegate_to(:request, conn, params)

  def callback(conn, params), do: delegate_to(:callback, conn, params)

  defp delegate_to(action, conn, params) do
    conn = %{conn | path_params: Map.put(conn.path_params, "provider", "orcid")}
    apply(PnyxWeb.OidcAuthController, action, [conn, Map.put(params, "provider", "orcid")])
  end
end
