#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
root="$PWD"

export DEPS_DIR="${DEPS_DIR:-$root/.tests}"
case "$DEPS_DIR" in
  /*) ;;
  *) DEPS_DIR="$root/$DEPS_DIR" ;;
esac
export XDG_CONFIG_HOME="$DEPS_DIR/xdg/config"
export XDG_DATA_HOME="$DEPS_DIR/xdg/data"
export XDG_STATE_HOME="$DEPS_DIR/xdg/state"
export XDG_CACHE_HOME="$DEPS_DIR/xdg/cache"
mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME"

if [[ -z "${SKIP_DEPS:-}" ]]; then
  scripts/deps.sh || exit 1
fi

specs=()
nvim_args=()
for arg in "$@"; do
  if [[ "$arg" == *_spec.lua ]]; then
    specs+=("$arg")
  else
    nvim_args+=("$arg")
  fi
done
if (( ${#specs[@]} == 0 )); then
  specs=(tests/*_spec.lua)
fi

failed=()
passed=()

if nvim --clean --headless --cmd "set runtimepath^=." "+lua require('crystal-nvim').setup({ lint = false, format = false, treesitter = false, definitions = false })" +qa; then
  passed+=("setup smoke test")
else
  failed+=("setup smoke test")
fi

for spec in "${specs[@]}"; do
  if [[ ! -f "$spec" ]]; then
    echo "Spec not found: $spec" >&2
    failed+=("$spec")
    continue
  fi
  if nvim --headless --noplugin -u tests/minimal_init.lua -c "lua require('plenary.busted').run(vim.fn.fnamemodify([[$spec]], ':p'))" ${nvim_args[@]+"${nvim_args[@]}"}; then
    passed+=("$spec")
  else
    failed+=("$spec")
  fi
done

echo
echo "Summary: ${#passed[@]} passed, ${#failed[@]} failed"
if (( ${#failed[@]} > 0 )); then
  printf '  failed: %s\n' "${failed[@]}" >&2
  exit 1
fi
