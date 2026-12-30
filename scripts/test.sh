#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build.sh
BLOOD_NO_VERDICT_CACHE=1 .toolchain/blood test

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
expect_status() {
    local expected=$1 actual=0
    shift
    build/btk "$@" >"$tmp/out" 2>"$tmp/err" || actual=$?
    if [[ $actual != "$expected" ]]; then
        echo "Expected exit $expected, got $actual" >&2
        cat "$tmp/err" >&2
        exit 1
    fi
}

# Only the fixture explicitly invokes a shell. All variable data is positional.
expect_status 42 sh -c '
    echo once >>"$1"
    printf "out\000put"
    printf "error\n" >&2
    exit 42
' fixture "$tmp/count"
echo once | cmp - "$tmp/count"
printf 'out\000put' | cmp - "$tmp/out"
printf 'error\n' | cmp - "$tmp/err"
echo 'PASS exactly once, separate binary stdout and stderr, exit 42'

literal='two words; echo INJECTED $(echo surprise) *'
expect_status 0 printf '<%s>\n' "$literal" '' -flag $'line\nbreak' $'\xff'
printf '<%s>\n' "$literal" '' -flag $'line\nbreak' $'\xff' | cmp - "$tmp/out"
[[ ! -s $tmp/err ]]
echo 'PASS literal argv including empty and non-UTF-8 arguments, exit 0'

expect_status 143 sh -c 'kill -TERM $$'
expect_status 2
[[ -s $tmp/err && ! -s $tmp/out ]]
expect_status 127 "$tmp/missing"
[[ -s $tmp/err && ! -s $tmp/out ]]
echo 'PASS SIGTERM, usage and missing executable'
