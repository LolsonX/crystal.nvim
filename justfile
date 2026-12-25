default:
    @just --list

deps:
    scripts/deps.sh

test *specs:
    tests/run.sh {{specs}}

lint:
    stylua --check .
    selene .

fmt:
    stylua .

bench files="200":
    CRYSTAL_NVIM_BENCH_FILES={{files}} scripts/bench.sh

check: lint test

helptags:
    @if [ -d doc ]; then nvim --headless --clean -c 'helptags doc' -c q; else echo "No doc/ directory"; fi
