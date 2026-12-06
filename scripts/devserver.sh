#!/usr/bin/env bash
# Dev server boot wrapper: activate mise, cd to the tree, clear any stale
# partition var, then exec the server (the bind comes from config/dev.exs).
export PATH="$HOME/.local/share/mise/shims:$PATH"
cd "$(dirname "$0")/.." || exit 1
unset MIX_TEST_PARTITION
exec mix phx.server
