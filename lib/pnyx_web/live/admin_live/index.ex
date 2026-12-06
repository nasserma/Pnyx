defmodule PnyxWeb.AdminLive.Index do
  @moduledoc """
  The Admin page (owner ruling 2026-12-06).

  One Admin item in the header and the footer leads here. The page lists the
  four administration sections in a fixed order, each with a one-line
  description and a link to its page: Question Approvals, Uncategorized,
  Membership Approvals and Operators.

  A count appears beside a section heading only when the page that owns the
  section already has a count query in its context module. The uncategorized
  section reuses `HallsStatements.count_statements_by_main_hall/1`, the same
  query its worklist page shows. The waiting-question queue and the
  membership waiting list have no count query of their own, so their
  sections show no number and this page adds none.

  Operator-only: the route runs through `:require_admin_user`, and
  `UserAuth.required_live_access/1` pins the connected socket to `:admin`.
  """

  use PnyxWeb, :live_view

  alias Pnyx.Halls
  alias Pnyx.HallsStatements

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Admin")
     |> assign(
       :uncategorized_count,
       HallsStatements.count_statements_by_main_hall(Halls.uncategorized_hall())
     )}
  end
end
