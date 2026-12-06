defmodule Pnyx.Repo do
  use Ecto.Repo,
    otp_app: :pnyx,
    adapter: Ecto.Adapters.Postgres
end
