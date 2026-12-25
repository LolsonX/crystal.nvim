#!/usr/bin/env bash
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"
INIT_FILE="$SCRIPT_DIR/minimal_init.lua"
if [[ -n "${DEPS_DIR:-}" ]]; then
  INIT_FILE="$SCRIPT_DIR/ci_init.lua"
fi

nvim --clean --headless --cmd "set runtimepath^=$PLUGIN_DIR" "+lua require('crystal-nvim').setup({ lint = false, format = false, treesitter = false, definitions = false })" +qa || exit 1

failed=()
for spec in setup platform health definitions ameba endwise; do
  if ! nvim --headless -u "$INIT_FILE" -c "PlenaryBustedFile $SCRIPT_DIR/${spec}_spec.lua" "$@"; then
    failed+=("${spec}_spec.lua")
  fi
done

if (( ${#failed[@]} > 0 )); then
  echo "Failed specs: ${failed[*]}" >&2
  exit 1
fi
