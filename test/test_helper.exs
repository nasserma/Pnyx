Application.put_env(:pnyx, :embeddings_implementation, Pnyx.Embeddings.Fake)

# Wave 1 alpha: :delegation_enabled defaults OFF in the package. The existing
# delegation suite exercises the ENABLED behavior, so the test env opts in
# here. Tests that cover the flag-off posture flip it off explicitly
# (DelegationDisabledTest).
Application.put_env(
  :pnyx,
  :feature_flags,
  Map.put(Application.get_env(:pnyx, :feature_flags, %{}), :delegation_enabled, true)
)

ExUnit.start()
Ecto.Adapters.SQL.Sandbox.mode(Pnyx.Repo, :manual)
