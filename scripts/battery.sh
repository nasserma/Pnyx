#!/usr/bin/env bash
# Battery wrapper (saved in-tree per dev-environment recipe): shims-PATH toolchain
# form, partition variable unset, compile gate then three seeds, logs on disk.
set -e
export PATH="$HOME/.local/share/mise/shims:$PATH"
cd "$(dirname "$0")/.." || exit 1
unset MIX_TEST_PARTITION
LOG="${PNYX_BATTERY_LOG_DIR:-$HOME/.hermes/profiles/dev/cache/scratch/pnyx-battery}"
mkdir -p "$LOG"
mix compile --warnings-as-errors > "$LOG/compile.log" 2>&1
echo "COMPILE_EXIT=$?"
mix test > "$LOG/test-default.log" 2>&1
echo "DEFAULT_EXIT=$?"
mix test --seed 0 > "$LOG/test-seed0.log" 2>&1
echo "SEED0_EXIT=$?"
mix test --seed 7777 > "$LOG/test-seed7777.log" 2>&1
echo "SEED7777_EXIT=$?"
echo ALL_DONE
