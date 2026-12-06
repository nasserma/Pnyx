defmodule Pnyx.TurnstileTest do
  use ExUnit.Case, async: false

  alias Pnyx.Turnstile

  setup do
    previous_secret = Application.get_env(:pnyx, :turnstile_secret_key)
    previous_enabled = Application.get_env(:pnyx, :turnstile_enabled)

    on_exit(fn ->
      restore(:turnstile_secret_key, previous_secret)
      restore(:turnstile_enabled, previous_enabled)
    end)

    :ok
  end

  defp restore(key, nil), do: Application.delete_env(:pnyx, key)
  defp restore(key, value), do: Application.put_env(:pnyx, key, value)

  defp put_secret(value) do
    case value do
      nil -> Application.delete_env(:pnyx, :turnstile_secret_key)
      key -> Application.put_env(:pnyx, :turnstile_secret_key, key)
    end
  end

  defp put_enabled(value) do
    case value do
      nil -> Application.delete_env(:pnyx, :turnstile_enabled)
      flag -> Application.put_env(:pnyx, :turnstile_enabled, flag)
    end
  end

  test "verification is skipped when no secret key is configured" do
    put_secret(nil)
    put_enabled(nil)

    assert Turnstile.verify(nil) == {:ok, %{}}
    assert Turnstile.verify("any-token") == {:ok, %{}}
  end

  test "verification is active when a secret key is configured" do
    put_secret("test-secret-key")
    put_enabled(nil)

    # A missing token short-circuits before any network call, proving the
    # enabled path is taken rather than the "skip" path.
    assert Turnstile.verify(nil) == {:error, "missing-input-response"}
    assert Turnstile.verify("") == {:error, "missing-input-response"}
  end

  test "an explicit turnstile_enabled=false keeps verification off even with a key" do
    put_secret("test-secret-key")
    put_enabled(false)

    assert Turnstile.verify(nil) == {:ok, %{}}
  end
end
