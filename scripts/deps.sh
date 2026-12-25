#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
deps_dir="${DEPS_DIR:-$root/.tests}"
parser_dir="$deps_dir/site/parser"
rev="$(tr -d '[:space:]' < "$root/scripts/tree-sitter-crystal.rev")"
plenary_url="${PLENARY_URL:-https://github.com/nvim-lua/plenary.nvim.git}"
parser_url="${TREE_SITTER_CRYSTAL_URL:-https://github.com/crystal-lang-tools/tree-sitter-crystal.git}"

install_plenary() {
  local target="$deps_dir/plenary.nvim"
  if [[ -d "$target/lua/plenary" ]]; then
    return
  fi
  echo "Cloning plenary.nvim into $target"
  rm -rf "$target"
  git clone --quiet --depth 1 "$plenary_url" "$target"
}

compile_parser() {
  local source="$1" output="$2"
  local files=("$source/src/parser.c")
  local file
  for file in scanner.c unicode.c; do
    if [[ -f "$source/src/$file" ]]; then
      files+=("$source/src/$file")
    fi
  done
  case "$(uname -s)" in
    Darwin) "${CC:-cc}" -dynamiclib -O2 -I "$source/src" -o "$output" "${files[@]}" ;;
    *) "${CC:-gcc}" -shared -fPIC -O2 -I "$source/src" -o "$output" "${files[@]}" ;;
  esac
}

install_parser() {
  local stamp="$parser_dir/tree-sitter-crystal.rev"
  if [[ -f "$parser_dir/crystal.so" && -f "$stamp" && "$(cat "$stamp")" == "$rev" ]]; then
    return
  fi
  echo "Building tree-sitter-crystal $rev into $parser_dir"
  local source="$deps_dir/tree-sitter-crystal"
  rm -rf "$source"
  git init --quiet "$source"
  git -C "$source" remote add origin "$parser_url"
  git -C "$source" fetch --quiet --depth 1 origin "$rev"
  git -C "$source" checkout --quiet --detach FETCH_HEAD
  mkdir -p "$parser_dir"
  compile_parser "$source" "$parser_dir/crystal.so.tmp"
  mv "$parser_dir/crystal.so.tmp" "$parser_dir/crystal.so"
  echo "$rev" > "$stamp"
}

mkdir -p "$deps_dir"
install_plenary
install_parser
