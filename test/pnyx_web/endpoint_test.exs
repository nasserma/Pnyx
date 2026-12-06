defmodule PnyxWeb.EndpointTest do
  use ExUnit.Case, async: true

  test "uses the Bandit web server adapter" do
    endpoint_config = Application.fetch_env!(:pnyx, PnyxWeb.Endpoint)

    assert endpoint_config[:adapter] == Bandit.PhoenixAdapter
  end
end
