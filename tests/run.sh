#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

nvim --clean --headless --cmd "set runtimepath^=." "+lua require('crystal-nvim').setup({ lint = false, format = false, treesitter = false, definitions = false })" +qa || exit 1

failed=()
for spec in tests/*_spec.lua; do
  nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedFile $spec" "$@" || failed+=("$spec")
done

if (( ${#failed[@]} > 0 )); then
  echo "Failed specs: ${failed[*]}" >&2
  exit 1
fi
