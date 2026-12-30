#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build.sh
BLOOD_NO_VERDICT_CACHE=1 .toolchain/blood test

tmp=$(mktemp -d)
trap 'chmod -R u+rwx "$tmp" 2>/dev/null || true; rm -rf "$tmp"' EXIT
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
echo 'PASS git -C filtering, -c color passthrough, non-UTF-8 diff fallback, and bare ls fallback'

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

# --- M2 black-box CLI suites ---
mkdir -p "$tmp/m2/sub" "$tmp/m2/nl" "$tmp/m2_find" "$tmp/m2_perm/locked" "$tmp/m2_large/pkg"
printf 'alpha\nmatch here\nomega\n' >"$tmp/m2/a.txt"
printf 'needle one\nother\nneedle two\n' >"$tmp/m2/sub/café_日本語.txt"
printf 'needle lead\nneedle lead 2\n' >"$tmp/m2/sub/ lead.txt"
printf 'needle dash\nneedle dash 2\n' >"$tmp/m2/sub/-dash.txt"
printf 'needle space\nneedle space 2\n' >"$tmp/m2/sub/old file.txt"
ln -s "old file.txt" "$tmp/m2/sub/link space"
printf 'hi\n' >"$tmp/m2/nl/line1"$'\n'"line2.txt"

# 1. Stdin preservation for both grep and rg (implicit stdin, explicit `-` after `--`, `-e`, `-f -`, `--file=-`, exit 1).
stdin_payload=$'alpha\nmatch here\nomega\n'
for tool in grep rg; do
    rc=0
    printf '%s' "$stdin_payload" | build/btk "$tool" match >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]]
    printf 'match here\n' | cmp - "$tmp/out"

    rc=0
    printf '%s' "$stdin_payload" | build/btk "$tool" -n match >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]]
    printf '2:match here\n' | cmp - "$tmp/out"

    rc=0
    printf '%s' "$stdin_payload" | build/btk "$tool" -n -- match - >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]]
    printf '2:match here\n' | cmp - "$tmp/out"

    rc=0
    printf '%s' "$stdin_payload" | build/btk "$tool" -n -e match >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]]
    printf '2:match here\n' | cmp - "$tmp/out"

    rc=0
    printf 'match\n' | build/btk "$tool" -f - "$tmp/m2/a.txt" >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]]
    printf 'match here\n' | cmp - "$tmp/out"

    rc=0
    printf 'match\n' | build/btk "$tool" --file=- "$tmp/m2/a.txt" >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]]
    printf 'match here\n' | cmp - "$tmp/out"

    rc=0
    printf '%s' "$stdin_payload" | build/btk "$tool" NO_SUCH_TOKEN >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 1 && ! -s "$tmp/out" && ! -s "$tmp/err" ]]
done
echo 'PASS M2 piped stdin preserved for grep and rg (implicit, -- -, -e, -f -, --file=-, exit 1)'

# 2. find side-effect actions (-exec, -delete) and binary -print0 pass through safely.
: >"$tmp/m2_find/killme.txt"
: >"$tmp/m2_find/delme.txt"
: >"$tmp/m2_find/keep.txt"
expect_status 0 find "$tmp/m2_find" -name 'killme.txt' -exec rm {} +
[[ ! -e "$tmp/m2_find/killme.txt" && -e "$tmp/m2_find/keep.txt" ]]
expect_status 0 find "$tmp/m2_find" -name 'delme.txt' -delete
[[ ! -e "$tmp/m2_find/delme.txt" && -e "$tmp/m2_find/keep.txt" ]]
find "$tmp/m2_find" -maxdepth 1 -print0 >"$tmp/raw_print0"
expect_status 0 find "$tmp/m2_find" -maxdepth 1 -print0
cmp -s "$tmp/raw_print0" "$tmp/out"
echo 'PASS M2 find -exec, -delete, and -print0 passthrough'

# 3. grep/rg exit 1 (no match) and permission-denied stderr preservation across ls, find, grep, rg.
expect_status 1 grep -rn 'NO_SUCH_TOKEN_XYZ' "$tmp/m2/sub"
[[ ! -s "$tmp/out" && ! -s "$tmp/err" ]]
expect_status 1 rg -n 'NO_SUCH_TOKEN_XYZ' "$tmp/m2/sub"
[[ ! -s "$tmp/out" && ! -s "$tmp/err" ]]

chmod 000 "$tmp/m2_perm/locked"
for spec in "ls -l $tmp/m2_perm/locked" "find $tmp/m2_perm" "grep -rn needle $tmp/m2_perm" "rg -n needle $tmp/m2_perm"; do
    # shellcheck disable=SC2086
    raw_rc=0; $spec >"$tmp/raw_p.out" 2>"$tmp/raw_p.err" || raw_rc=$?
    # shellcheck disable=SC2086
    btk_rc=0; build/btk $spec >"$tmp/btk_p.out" 2>"$tmp/btk_p.err" || btk_rc=$?
    [[ "$raw_rc" -ne 0 && "$btk_rc" -eq "$raw_rc" && -s "$tmp/btk_p.err" ]]
    cmp -s "$tmp/raw_p.out" "$tmp/btk_p.out"
    cmp -s "$tmp/raw_p.err" "$tmp/btk_p.err"
done
echo 'PASS M2 no-match exit 1 and permission-denied exit/stderr preservation'

# 4. Unusual filenames (spaces, leading space, leading dash, Unicode, embedded newline fallback) and large outputs.
expect_status 0 ls -la "$tmp/m2/sub"
grep -qF '  lead.txt' "$tmp/out"
grep -qF -- '-dash.txt' "$tmp/out"
grep -qF 'café_日本語.txt' "$tmp/out"
grep -qF 'link space -> old file.txt' "$tmp/out"

ls -l "$tmp/m2/nl" >"$tmp/raw_nl_ls"
expect_status 0 ls -l "$tmp/m2/nl"
cmp -s "$tmp/raw_nl_ls" "$tmp/out"

find "$tmp/m2/nl" >"$tmp/raw_nl_find"
expect_status 0 find "$tmp/m2/nl"
cmp -s "$tmp/raw_nl_find" "$tmp/out"

for i in $(seq 1 150); do
    printf 'needle row %s a\nneedle row %s b\n' "$i" "$i" >"$tmp/m2_large/pkg/item_${i}.txt"
done
ls -l "$tmp/m2_large/pkg" >"$tmp/raw_l_ls"
expect_status 0 ls -l "$tmp/m2_large/pkg"
[[ "$(wc -c <"$tmp/out")" -lt "$(wc -c <"$tmp/raw_l_ls")" ]]
grep -qF 'item_1.txt' "$tmp/out" && grep -qF 'item_150.txt' "$tmp/out"

find "$tmp/m2_large" -type f >"$tmp/raw_l_find"
expect_status 0 find "$tmp/m2_large" -type f
[[ "$(wc -c <"$tmp/out")" -lt "$(wc -c <"$tmp/raw_l_find")" ]]
grep -qF 'item_1.txt' "$tmp/out" && grep -qF 'item_150.txt' "$tmp/out"

grep -rn needle "$tmp/m2_large" >"$tmp/raw_l_grep"
expect_status 0 grep -rn needle "$tmp/m2_large"
[[ "$(wc -c <"$tmp/out")" -lt "$(wc -c <"$tmp/raw_l_grep")" ]]
grep -qF 'needle row 1 a' "$tmp/out" && grep -qF 'needle row 150 b' "$tmp/out"

rg -n needle "$tmp/m2_large" >"$tmp/raw_l_rg"
expect_status 0 rg -n needle "$tmp/m2_large"
[[ "$(wc -c <"$tmp/out")" -lt "$(wc -c <"$tmp/raw_l_rg")" ]]
grep -qF 'needle row 1 a' "$tmp/out" && grep -qF 'needle row 150 b' "$tmp/out"
echo 'PASS M2 unusual filenames, embedded-newline fail-closed, and large-output compression'

tests/differential/run_conformance.sh
