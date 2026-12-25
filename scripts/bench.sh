#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source scripts/env.sh

nvim --headless --noplugin -u tests/minimal_init.lua -l bench/definitions.lua
if [[ -n "${CRYSTAL_NVIM_BENCH_ROOT:-}" ]]; then
  nvim --headless --noplugin -u tests/minimal_init.lua -l bench/prewarm.lua
fi
