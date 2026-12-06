defmodule PnyxWeb.UserConfirmationController do
  use PnyxWeb, :controller

  # Legacy token-confirmation door (Stage 9 retired the token flow in
  # favor of six-digit codes). With /sign_up retired (owner ruling
  # 2026-10-04) the notice redirects to the login page; the OIDC flow
  # confirms accounts at the provider and never lands here for new
  # signups.
  def confirm(conn, _params) do
    conn
    |> put_flash(
      :info,
      "Accounts are confirmed through their login provider. If you were asked to confirm an email, contact the instance operator."
    )
    |> redirect(to: ~p"/log_in")
  end
end