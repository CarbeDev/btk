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
expect_status 2 bypass
[[ -s $tmp/err && ! -s $tmp/out ]]
expect_status 127 "$tmp/missing"
[[ -s $tmp/err && ! -s $tmp/out ]]
echo 'PASS SIGTERM, usage, bare bypass, and missing executable'

expect_status 0 --help
grep -q "BTK" "$tmp/out"
[[ ! -s $tmp/err ]]
expect_status 0 -h
grep -q "BTK" "$tmp/out"
expect_status 0 --version
grep -q "^btk " "$tmp/out"
[[ ! -s $tmp/err ]]
expect_status 0 -V
grep -q "^btk " "$tmp/out"
expect_status 0 bypass printf '%s\n' '--help'
printf -- '--help\n' | cmp - "$tmp/out"
echo 'PASS --help/-h, --version/-V, and bypass passthrough'

# Black-box checks for git global flags, non-UTF-8 diff fallback, and M2 command passthrough.
mkdir -p "$tmp/repo"
git -C "$tmp/repo" init -q -b main
git -C "$tmp/repo" config user.name "Test"
git -C "$tmp/repo" config user.email "test@example.com"
printf 'hello\n' >"$tmp/repo/raw.txt"
git -C "$tmp/repo" add raw.txt
git -C "$tmp/repo" commit -q -m "Init"
expect_status 0 git -C "$tmp/repo" status
grep -q '^branch: main$' "$tmp/out"
grep -q '^clean$' "$tmp/out"
[[ ! -s $tmp/err ]]

git -C "$tmp/repo" -c color.ui=always status >"$tmp/raw_color"
expect_status 0 git -C "$tmp/repo" -c color.ui=always status
cmp -s "$tmp/raw_color" "$tmp/out"

printf 'hello\xffworld\n' >"$tmp/repo/raw.txt"
git -C "$tmp/repo" diff >"$tmp/raw_nonutf8"
expect_status 0 git -C "$tmp/repo" diff
cmp -s "$tmp/raw_nonutf8" "$tmp/out"

ls "$tmp/repo" >"$tmp/raw_ls"
expect_status 0 ls "$tmp/repo"
cmp -s "$tmp/raw_ls" "$tmp/out"
echo 'PASS git -C filtering, -c color passthrough, non-UTF-8 diff fallback, and non-M1 passthrough'

# Regression: stdin-consuming `git diff -- - <file>` must preserve stdin, stdout, stderr, and exit status.
raw_rc=0
git -C / diff -- - "$PWD/README.md" <"$PWD/README.md" >"$tmp/raw_stdin_eq.out" 2>"$tmp/raw_stdin_eq.err" || raw_rc=$?
btk_rc=0
build/btk git -C / diff -- - "$PWD/README.md" <"$PWD/README.md" >"$tmp/btk_stdin_eq.out" 2>"$tmp/btk_stdin_eq.err" || btk_rc=$?
[[ "$raw_rc" -eq 0 && "$btk_rc" -eq "$raw_rc" ]]
cmp -s "$tmp/raw_stdin_eq.out" "$tmp/btk_stdin_eq.out"
cmp -s "$tmp/raw_stdin_eq.err" "$tmp/btk_stdin_eq.err"

raw_rc=0
git -C / diff -- - "$PWD/README.md" </dev/null >"$tmp/raw_stdin_diff.out" 2>"$tmp/raw_stdin_diff.err" || raw_rc=$?
btk_rc=0
build/btk git -C / diff -- - "$PWD/README.md" </dev/null >"$tmp/btk_stdin_diff.out" 2>"$tmp/btk_stdin_diff.err" || btk_rc=$?
[[ "$raw_rc" -eq 1 && "$btk_rc" -eq "$raw_rc" ]]
cmp -s "$tmp/raw_stdin_diff.out" "$tmp/btk_stdin_diff.out"
cmp -s "$tmp/raw_stdin_diff.err" "$tmp/btk_stdin_diff.err"
echo 'PASS stdin-consuming git diff -- - preserves stdin, streams, and exit code'

tests/differential/run_conformance.sh
