defmodule PnyxWeb.AdminLive.Index do
  @moduledoc """
  The Admin page (owner ruling 2026-12-06).

  One Admin item in the header and the footer leads here. The page lists the
  four administration sections in a fixed order, each with a one-line
  description and a link to its page: Question Approvals, Uncategorized
  Questions, Membership and Operators.

  The first three sections are action queues, so each shows the number of
  items waiting on operator action (owner ruling 2026-12-08). The numbers
  come from `Pnyx.AdminQueues.counts/0`, which reads the count query that
  sits beside each queue's list query, so a section's number equals what
  its own worklist page lists. Operators is a settings surface, not a
  queue, and shows no number.

  Operator-only: the route runs through `:require_admin_user`, and
  `UserAuth.required_live_access/1` pins the connected socket to `:admin`.
  """

  use PnyxWeb, :live_view

  alias Pnyx.AdminQueues

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Admin")
     |> assign(:counts, AdminQueues.counts())}
  end
end
