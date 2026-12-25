#!/usr/bin/env bash
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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
  "$root/scripts/deps.sh" || exit 1
fi
