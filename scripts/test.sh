#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
unset RIPGREP_CONFIG_PATH GREP_OPTIONS TIME_STYLE QUOTING_STYLE CLICOLOR_FORCE
scripts/build.sh
BLOOD_NO_VERDICT_CACHE=1 .toolchain/blood test

HOST_OS="$(uname -s)"

fail_line() {
    echo "FAIL: scripts/test.sh:$1" >&2
    exit 1
}

byte_size() {
    wc -c <"$1" | tr -d '[:space:]'
}

run_with_mem_limit() {
    if [[ "$HOST_OS" == "Linux" ]]; then
        (ulimit -v 262144; "$@")
    else
        # macOS dyld shared cache requires >2 GiB virtual address space, so RLIMIT_AS cannot be
        # capped to 256 MiB there; the identical 60k-line / >9 MiB budget-fallback checks still run.
        "$@"
    fi
}

tmp=$(mktemp -d)
trap 'chmod -R u+rwx "$tmp" 2>/dev/null || true; rm -rf "$tmp"' EXIT
export XDG_DATA_HOME="$tmp/xdg_data"
export XDG_CONFIG_HOME="$tmp/xdg_config"
unset BTK_NO_STATS BTK_NO_REWRITE

# Probe actual tool flag capabilities rather than grepping version banners
# (macOS BSD grep prints "BSD grep, GNU compatible" yet lacks --dereference-recursive).
LS_HAS_LONG_SORT=0
if ls --sort=size "$tmp" >/dev/null 2>&1; then
    LS_HAS_LONG_SORT=1
fi
GREP_HAS_DEREF_REC=0
printf 'probe\n' >"$tmp/grep_cap.txt"
if grep --dereference-recursive -q probe "$tmp/grep_cap.txt" >/dev/null 2>&1; then
    GREP_HAS_DEREF_REC=1
fi
rm -f "$tmp/grep_cap.txt"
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
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 bypass
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 test
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 127 "$tmp/missing"
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 127 test "$tmp/missing"
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
echo 'PASS SIGTERM, usage, bare bypass/test, and missing executable'

expect_status 0 --help
grep -q "BTK" "$tmp/out"
[[ ! -s $tmp/err ]]
expect_status 0 -h
grep -q "BTK" "$tmp/out"
[[ ! -s $tmp/err ]]
expect_status 0 --version
grep -q "^btk " "$tmp/out"
[[ ! -s $tmp/err ]]
expect_status 0 -V
grep -q "^btk " "$tmp/out"
[[ ! -s $tmp/err ]]
expect_status 0 bypass printf '%s\n' '--help'
printf -- '--help\n' | cmp - "$tmp/out"
[[ ! -s $tmp/err ]]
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
[[ "$raw_rc" -eq 0 && "$btk_rc" -eq "$raw_rc" ]] || fail_line "$LINENO"
cmp -s "$tmp/raw_stdin_eq.out" "$tmp/btk_stdin_eq.out"
cmp -s "$tmp/raw_stdin_eq.err" "$tmp/btk_stdin_eq.err"

raw_rc=0
git -C / diff -- - "$PWD/README.md" </dev/null >"$tmp/raw_stdin_diff.out" 2>"$tmp/raw_stdin_diff.err" || raw_rc=$?
btk_rc=0
build/btk git -C / diff -- - "$PWD/README.md" </dev/null >"$tmp/btk_stdin_diff.out" 2>"$tmp/btk_stdin_diff.err" || btk_rc=$?
[[ "$raw_rc" -eq 1 && "$btk_rc" -eq "$raw_rc" ]] || fail_line "$LINENO"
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
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
    printf 'match here\n' | cmp - "$tmp/out"

    rc=0
    printf '%s' "$stdin_payload" | build/btk "$tool" -n match >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
    printf '2:match here\n' | cmp - "$tmp/out"

    rc=0
    printf '%s' "$stdin_payload" | build/btk "$tool" -n -- match - >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
    printf '2:match here\n' | cmp - "$tmp/out"

    rc=0
    printf '%s' "$stdin_payload" | build/btk "$tool" -n -e match >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
    printf '2:match here\n' | cmp - "$tmp/out"

    rc=0
    printf 'match\n' | build/btk "$tool" -f - "$tmp/m2/a.txt" >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
    printf 'match here\n' | cmp - "$tmp/out"

    rc=0
    printf 'match\n' | build/btk "$tool" --file=- "$tmp/m2/a.txt" >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
    printf 'match here\n' | cmp - "$tmp/out"

    rc=0
    printf '%s' "$stdin_payload" | build/btk "$tool" NO_SUCH_TOKEN >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 1 && ! -s "$tmp/out" && ! -s "$tmp/err" ]] || fail_line "$LINENO"

    # Explicit stdin / fd aliases must never lose stdin.
    alias_paths=(/dev/stdin /dev/fd/0)
    if [[ "$HOST_OS" == "Linux" ]]; then
        alias_paths+=(/proc/self/fd/0)
    fi
    for alias_path in "${alias_paths[@]}"; do
        raw_rc=0
        printf '%s' "$stdin_payload" | "$tool" -nH match "$alias_path" >"$tmp/raw_alias.out" 2>"$tmp/raw_alias.err" || raw_rc=$?
        btk_rc=0
        printf '%s' "$stdin_payload" | build/btk "$tool" -nH match "$alias_path" >"$tmp/btk_alias.out" 2>"$tmp/btk_alias.err" || btk_rc=$?
        [[ "$raw_rc" -eq 0 && "$btk_rc" -eq "$raw_rc" && ! -s "$tmp/btk_alias.err" ]] || fail_line "$LINENO"
        cmp -s "$tmp/raw_alias.out" "$tmp/btk_alias.out"
    done
done

# grep -R / --dereference-recursive must always route to passthrough.
# On GNU grep (`GREP_HAS_DEREF_REC=1`), `-R` and `--dereference-recursive` follow symlinks to
# `/dev/stdin` inside a directory and read piped stdin (exit 0). On macOS BSD grep 2.6.0-FreeBSD
# (`GREP_HAS_DEREF_REC=0`), `-R` is a synonym for `-r` and does not follow symlinks (exit 1,
# empty stdout/stderr); assert exact platform behavior and BTK passthrough parity in both cases.
mkdir -p "$tmp/m2_grep_R" "$tmp/m2_grep_R_pt"
ln -s /dev/stdin "$tmp/m2_grep_R/in"
printf 'needle 1\nneedle 2\n' >"$tmp/m2_grep_R_pt/two.txt"
grep_r_flags=(-Rn)
if [[ "$GREP_HAS_DEREF_REC" -eq 1 ]]; then
    grep_r_flags+=(--dereference-recursive)
fi
for rflag in "${grep_r_flags[@]}"; do
    raw_rc=0
    if [[ "$rflag" == "-Rn" ]]; then
        printf 'needle\n' | grep -Rn needle "$tmp/m2_grep_R" >"$tmp/raw_gR.out" 2>"$tmp/raw_gR.err" || raw_rc=$?
        btk_rc=0
        printf 'needle\n' | build/btk grep -Rn needle "$tmp/m2_grep_R" >"$tmp/btk_gR.out" 2>"$tmp/btk_gR.err" || btk_rc=$?
    else
        printf 'needle\n' | grep --dereference-recursive -n needle "$tmp/m2_grep_R" >"$tmp/raw_gR.out" 2>"$tmp/raw_gR.err" || raw_rc=$?
        btk_rc=0
        printf 'needle\n' | build/btk grep --dereference-recursive -n needle "$tmp/m2_grep_R" >"$tmp/btk_gR.out" 2>"$tmp/btk_gR.err" || btk_rc=$?
    fi
    if [[ "$GREP_HAS_DEREF_REC" -eq 1 ]]; then
        [[ "$raw_rc" -eq 0 && "$btk_rc" -eq 0 && ! -s "$tmp/raw_gR.err" && ! -s "$tmp/btk_gR.err" ]] || fail_line "$LINENO"
        cmp -s "$tmp/raw_gR.out" "$tmp/btk_gR.out"
        cmp -s "$tmp/raw_gR.err" "$tmp/btk_gR.err"
        grep -qF "$tmp/m2_grep_R/in:1:needle" "$tmp/btk_gR.out"
    else
        [[ "$raw_rc" -eq 1 && "$btk_rc" -eq "$raw_rc" && ! -s "$tmp/raw_gR.out" && ! -s "$tmp/raw_gR.err" ]] || fail_line "$LINENO"
        cmp -s "$tmp/raw_gR.out" "$tmp/btk_gR.out"
        cmp -s "$tmp/raw_gR.err" "$tmp/btk_gR.err"
    fi
done
# Verify `grep -Rn` stays on strict ungrouped passthrough on a multi-match regular file on all hosts.
raw_rc=0
grep -Rn needle "$tmp/m2_grep_R_pt" >"$tmp/raw_gR_pt.out" 2>"$tmp/raw_gR_pt.err" || raw_rc=$?
btk_rc=0
build/btk grep -Rn needle "$tmp/m2_grep_R_pt" >"$tmp/btk_gR_pt.out" 2>"$tmp/btk_gR_pt.err" || btk_rc=$?
[[ "$raw_rc" -eq 0 && "$btk_rc" -eq 0 && ! -s "$tmp/raw_gR_pt.err" && ! -s "$tmp/btk_gR_pt.err" ]] || fail_line "$LINENO"
cmp -s "$tmp/raw_gR_pt.out" "$tmp/btk_gR_pt.out"
grep -qF "$tmp/m2_grep_R_pt/two.txt:2:needle 2" "$tmp/btk_gR_pt.out"
echo 'PASS M2 piped stdin preserved for grep and rg (implicit, -- -, -e, -f -, --file=-, stdin/fd aliases, grep -R, exit 1)'

# 1b. Host env guards (RIPGREP_CONFIG_PATH, GREP_OPTIONS, TIME_STYLE, QUOTING_STYLE) and ls -l1/-1l conflict.
printf -- '--vimgrep\n' >"$tmp/rg_vimgrep.conf"
RIPGREP_CONFIG_PATH="$tmp/rg_vimgrep.conf" rg -n needle "$tmp/m2/sub" | sort >"$tmp/raw_rg_vim"
RIPGREP_CONFIG_PATH="$tmp/rg_vimgrep.conf" build/btk rg -n needle "$tmp/m2/sub" | sort >"$tmp/btk_rg_vim"
cmp -s "$tmp/raw_rg_vim" "$tmp/btk_rg_vim"

printf -- '--file=-\n' >"$tmp/rg_file_stdin.conf"
raw_rc=0
printf 'needle\n' | RIPGREP_CONFIG_PATH="$tmp/rg_file_stdin.conf" rg -n "$tmp/m2/sub" "$tmp/m2/a.txt" >"$tmp/raw_rg_cfg_in" 2>"$tmp/raw_rg_cfg_err" || raw_rc=$?
btk_rc=0
printf 'needle\n' | RIPGREP_CONFIG_PATH="$tmp/rg_file_stdin.conf" build/btk rg -n "$tmp/m2/sub" "$tmp/m2/a.txt" >"$tmp/btk_rg_cfg_in" 2>"$tmp/btk_rg_cfg_err" || btk_rc=$?
[[ "$raw_rc" -eq 0 && "$btk_rc" -eq 0 ]] || fail_line "$LINENO"
diff -u <(sort "$tmp/raw_rg_cfg_in") <(sort "$tmp/btk_rg_cfg_in") >/dev/null

raw_rc=0
GREP_OPTIONS="--count" grep -rn needle "$tmp/m2/sub" >"$tmp/raw_grep_opt.out" 2>"$tmp/raw_grep_opt.err" || raw_rc=$?
btk_rc=0
GREP_OPTIONS="--count" build/btk grep -rn needle "$tmp/m2/sub" >"$tmp/btk_grep_opt.out" 2>"$tmp/btk_grep_opt.err" || btk_rc=$?
[[ "$btk_rc" -eq "$raw_rc" ]]
cmp -s "$tmp/raw_grep_opt.out" "$tmp/btk_grep_opt.out"
cmp -s "$tmp/raw_grep_opt.err" "$tmp/btk_grep_opt.err"

TIME_STYLE='+%b %e %H:%M UTC' ls -l "$tmp/m2/sub" >"$tmp/raw_ls_ts"
TIME_STYLE='+%b %e %H:%M UTC' build/btk ls -l "$tmp/m2/sub" >"$tmp/btk_ls_ts"
cmp -s "$tmp/raw_ls_ts" "$tmp/btk_ls_ts"

QUOTING_STYLE=shell-escape ls -l "$tmp/m2/sub" >"$tmp/raw_ls_qs"
QUOTING_STYLE=shell-escape build/btk ls -l "$tmp/m2/sub" >"$tmp/btk_ls_qs"
cmp -s "$tmp/raw_ls_qs" "$tmp/btk_ls_qs"

CLICOLOR_FORCE=1 ls -l "$tmp/m2/sub" >"$tmp/raw_ls_cf"
CLICOLOR_FORCE=1 build/btk ls -l "$tmp/m2/sub" >"$tmp/btk_ls_cf"
cmp -s "$tmp/raw_ls_cf" "$tmp/btk_ls_cf"

for conflict_flags in -l1 -1l; do
    ls "$conflict_flags" "$tmp/m2/sub" >"$tmp/raw_ls_conf"
    expect_status 0 ls "$conflict_flags" "$tmp/m2/sub"
    cmp -s "$tmp/raw_ls_conf" "$tmp/out"
done

# Non-default ls sort flags (-S, -t, -lS, -lt, and GNU --sort=*) must preserve exact sort order via passthrough.
mkdir -p "$tmp/m2_sort/dir_alpha" "$tmp/m2_sort/dir_beta"
printf 'small\n' >"$tmp/m2_sort/dir_alpha/small.txt"
printf '012345678901234567890123456789\n' >"$tmp/m2_sort/dir_alpha/big.txt"
printf '0123456789012345\n' >"$tmp/m2_sort/dir_beta/medium.txt"
touch -t 202601010000 "$tmp/m2_sort/dir_alpha/small.txt"
touch -t 202601020000 "$tmp/m2_sort/dir_beta/medium.txt"
touch -t 202601030000 "$tmp/m2_sort/dir_alpha/big.txt"
sort_flags=(-S -t -lS -lt)
if [[ "$LS_HAS_LONG_SORT" -eq 1 ]]; then
    sort_flags+=(--sort=size --sort=time)
fi
for sort_flag in "${sort_flags[@]}"; do
    ls "$sort_flag" "$tmp/m2_sort/dir_alpha/small.txt" "$tmp/m2_sort/dir_alpha/big.txt" "$tmp/m2_sort/dir_beta/medium.txt" >"$tmp/raw_ls_sort"
    expect_status 0 ls "$sort_flag" "$tmp/m2_sort/dir_alpha/small.txt" "$tmp/m2_sort/dir_alpha/big.txt" "$tmp/m2_sort/dir_beta/medium.txt"
    cmp -s "$tmp/raw_ls_sort" "$tmp/out"
done
echo 'PASS M2 env guards (RIPGREP_CONFIG_PATH, GREP_OPTIONS, TIME_STYLE, QUOTING_STYLE, CLICOLOR_FORCE), ls -l1/-1l, and ls -S/-t passthrough'

# 1c. Colon-containing paths (e.g. 7:1/read_ahead_kb, single-match c:1:d.txt) and single-file / fd content preservation.
mkdir -p "$tmp/m2_colon/7:1" "$tmp/m2_colon/7:2" "$tmp/m2_single"
printf '128\n' >"$tmp/m2_colon/7:1/read_ahead_kb"
printf '128\n' >"$tmp/m2_colon/7:2/read_ahead_kb"
printf '128\n128\n' >"$tmp/m2_colon/a.txt"
printf '128\n' >"$tmp/m2_colon/c:1:d.txt"
printf '128\n' >"$tmp/m2_colon/report:7"
printf '128\n' >"$tmp/m2_colon/report:7:old copy.txt"

rg -g read_ahead_kb . "$tmp/m2_colon" | sort >"$tmp/raw_colon_no_n"
build/btk rg -g read_ahead_kb . "$tmp/m2_colon" | sort >"$tmp/btk_colon_no_n"
cmp -s "$tmp/raw_colon_no_n" "$tmp/btk_colon_no_n"

rg -n -g read_ahead_kb . "$tmp/m2_colon" | sort >"$tmp/raw_colon_n"
build/btk rg -n -g read_ahead_kb . "$tmp/m2_colon" | sort >"$tmp/btk_colon_n"
cmp -s "$tmp/raw_colon_n" "$tmp/btk_colon_n"

rg -n 128 "$tmp/m2_colon" | sort >"$tmp/raw_colon_mix"
build/btk rg -n 128 "$tmp/m2_colon" | sort >"$tmp/btk_colon_mix"
cmp -s "$tmp/raw_colon_mix" "$tmp/btk_colon_mix"

grep -rn 128 "$tmp/m2_colon" >"$tmp/raw_colon_grep"
expect_status 0 grep -rn 128 "$tmp/m2_colon"
cmp -s "$tmp/raw_colon_grep" "$tmp/out"

# Adversarial unique newline-forged records in `find` and `ls -l` must pass through verbatim via host `lstat`.
mkdir -p "$tmp/m2_forged_find/long_directory/bucket"$'\n'"."
printf 'x\n' >"$tmp/m2_forged_find/long_directory/bucket"$'\n'"./a"
printf 'y\n' >"$tmp/m2_forged_find/long_directory/real1.txt"
printf 'z\n' >"$tmp/m2_forged_find/long_directory/real2.txt"
printf 'w\n' >"$tmp/m2_forged_find/long_directory/real3.txt"
btk_bin="$PWD/build/btk"
(cd "$tmp/m2_forged_find" && find . -type f) >"$tmp/raw_forged_find"
(cd "$tmp/m2_forged_find" && "$btk_bin" find . -type f) >"$tmp/btk_forged_find"
cmp -s "$tmp/raw_forged_find" "$tmp/btk_forged_find"

# Newline-forged `$'.\n.'` under `src/filters/` fails closed via `.` child basename check.
mkdir -p "$tmp/m2_forged_dot/src/filters"
printf 'x\n' >"$tmp/m2_forged_dot/src/filters/."$'\n'"."
printf 'a\n' >"$tmp/m2_forged_dot/src/filters/a.txt"
printf 'b\n' >"$tmp/m2_forged_dot/src/filters/b.txt"
printf 'c\n' >"$tmp/m2_forged_dot/src/filters/c.txt"
(cd "$tmp/m2_forged_dot" && find . -type f) >"$tmp/raw_forged_dot"
(cd "$tmp/m2_forged_dot" && "$btk_bin" find . -type f) >"$tmp/btk_forged_dot"
cmp -s "$tmp/raw_forged_dot" "$tmp/btk_forged_dot"

# Newline-safe traversal (`find -print0`) passes through byte-exact even on a 3-fragment newline path
# whose split fragments all resolve to existing paths.
mkdir -p \
    "$tmp/m2_forged_tri/folder/a" \
    "$tmp/m2_forged_tri/folder/b" \
    "$tmp/m2_forged_tri/folder/c" \
    "$tmp/m2_forged_tri/folder/a"$'\n'"./folder/b"$'\n'"./folder"
printf 'x\n' >"$tmp/m2_forged_tri/folder/a"$'\n'"./folder/b"$'\n'"./folder/c"
(cd "$tmp/m2_forged_tri" && find . -type f -print0) >"$tmp/raw_forged_tri_p0"
(cd "$tmp/m2_forged_tri" && "$btk_bin" find . -type f -print0) >"$tmp/btk_forged_tri_p0"
cmp -s "$tmp/raw_forged_tri_p0" "$tmp/btk_forged_tri_p0"

# Regression: small `find` output under a massive parent directory (e.g. `/nix/store`) must NOT
# scan the parent directory or OOM under `ulimit -v 8192` on Linux.
if [[ -d /nix/store ]]; then
    nix_p1="$(dirname "$(dirname "$(command -v find)")")"
    nix_p2="$(dirname "$(dirname "$(command -v rg)")")"
    if [[ "$nix_p1" == /nix/store/* && "$nix_p2" == /nix/store/* ]]; then
        if [[ "$HOST_OS" == "Linux" ]]; then
            (ulimit -v 8192; find "$nix_p1" "$nix_p2" -maxdepth 0 >"$tmp/raw_nix_find" 2>"$tmp/raw_nix_find.err")
            (ulimit -v 8192; build/btk find "$nix_p1" "$nix_p2" -maxdepth 0 >"$tmp/btk_nix_find" 2>"$tmp/btk_nix_find.err")
        else
            find "$nix_p1" "$nix_p2" -maxdepth 0 >"$tmp/raw_nix_find" 2>"$tmp/raw_nix_find.err"
            build/btk find "$nix_p1" "$nix_p2" -maxdepth 0 >"$tmp/btk_nix_find" 2>"$tmp/btk_nix_find.err"
        fi
        [[ ! -s "$tmp/raw_nix_find.err" && ! -s "$tmp/btk_nix_find.err" ]] || fail_line "$LINENO"
        grep -qF "$(basename "$nix_p1")" "$tmp/btk_nix_find"
        grep -qF "$(basename "$nix_p2")" "$tmp/btk_nix_find"
        [[ "$(byte_size "$tmp/btk_nix_find")" -lt "$(byte_size "$tmp/raw_nix_find")" ]]
    fi
fi

mkdir -p "$tmp/m2_forged_ls"
printf 'ok\n' >"$tmp/m2_forged_ls/alpha.txt"
printf 'ok\n' >"$tmp/m2_forged_ls/real.txt"$'\n'"-rw-r--r-- 1 developer users 0 Dec 30 11:48 fake.txt"
ls -l "$tmp/m2_forged_ls" >"$tmp/raw_forged_ls"
expect_status 0 ls -l "$tmp/m2_forged_ls"
cmp -s "$tmp/raw_forged_ls" "$tmp/out"

printf '%s:1:hit one\n%s:2:hit two\n' "$tmp/m2_single/f.txt" "$tmp/m2_single/f.txt" >"$tmp/m2_single/f.txt"
rg -n hit "$tmp/m2_single/f.txt" >"$tmp/raw_sf_rg"
expect_status 0 rg -n hit "$tmp/m2_single/f.txt"
cmp -s "$tmp/raw_sf_rg" "$tmp/out"

grep -rn hit "$tmp/m2_single/f.txt" >"$tmp/raw_sf_grep"
expect_status 0 grep -rn hit "$tmp/m2_single/f.txt"
cmp -s "$tmp/raw_sf_grep" "$tmp/out"

printf '/dev/fd/3:1:hit one\n/dev/fd/3:2:hit two\n' >"$tmp/m2_single/fd3.txt"
rg hit /dev/fd/3 3<"$tmp/m2_single/fd3.txt" >"$tmp/raw_fd3_rg"
build/btk rg hit /dev/fd/3 3<"$tmp/m2_single/fd3.txt" >"$tmp/btk_fd3_rg"
cmp -s "$tmp/raw_fd3_rg" "$tmp/btk_fd3_rg"
rg -n hit /dev/fd/3 3<"$tmp/m2_single/fd3.txt" >"$tmp/raw_fd3_rgn"
build/btk rg -n hit /dev/fd/3 3<"$tmp/m2_single/fd3.txt" >"$tmp/btk_fd3_rgn"
cmp -s "$tmp/raw_fd3_rgn" "$tmp/btk_fd3_rgn"
echo 'PASS M2 colon-containing paths, single-file content, and /dev/fd/3 preservation'

# 1d. Memory-budget regression (>50k lines & >8 MiB; enforced under `ulimit -v 262144` on Linux).
mkdir -p "$tmp/m2_mem"
awk 'BEGIN { for (i = 1; i <= 60000; i++) printf "needle line %d\n", i }' >"$tmp/m2_mem/many.txt"
grep -nH needle "$tmp/m2_mem/many.txt" >"$tmp/raw_mem_grep"
run_with_mem_limit build/btk grep -nH needle "$tmp/m2_mem/many.txt" >"$tmp/btk_mem_grep" 2>"$tmp/btk_mem_grep.err"
[[ ! -s "$tmp/btk_mem_grep.err" ]]
cmp -s "$tmp/raw_mem_grep" "$tmp/btk_mem_grep"

rg -nH needle "$tmp/m2_mem/many.txt" >"$tmp/raw_mem_rg"
run_with_mem_limit build/btk rg -nH needle "$tmp/m2_mem/many.txt" >"$tmp/btk_mem_rg" 2>"$tmp/btk_mem_rg.err"
[[ ! -s "$tmp/btk_mem_rg.err" ]]
cmp -s "$tmp/raw_mem_rg" "$tmp/btk_mem_rg"

awk 'BEGIN { pad = sprintf("%0950d", 0); for (i = 1; i <= 9500; i++) printf "needle %d %s\n", i, pad }' >"$tmp/m2_mem/wide.txt"
rg -nH needle "$tmp/m2_mem/wide.txt" >"$tmp/raw_mem_wide"
run_with_mem_limit build/btk rg -nH needle "$tmp/m2_mem/wide.txt" >"$tmp/btk_mem_wide" 2>"$tmp/btk_mem_wide.err"
[[ ! -s "$tmp/btk_mem_wide.err" ]]
cmp -s "$tmp/raw_mem_wide" "$tmp/btk_mem_wide"
if [[ "$HOST_OS" == "Linux" ]]; then
    echo 'PASS M2 memory budget fallback under ulimit -v 262144 (60,000 lines & >9 MiB, exit 0, exact bytes)'
else
    echo 'PASS M2 memory budget fallback (60,000 lines & >9 MiB, exit 0, exact bytes; ulimit -v skipped on non-Linux)'
fi

# 2. find side-effect actions (-exec, -delete) and binary -print0 pass through safely.
: >"$tmp/m2_find/killme.txt"
: >"$tmp/m2_find/delme.txt"
: >"$tmp/m2_find/keep.txt"
expect_status 0 find "$tmp/m2_find" -name 'killme.txt' -exec rm {} +
[[ ! -e "$tmp/m2_find/killme.txt" && -e "$tmp/m2_find/keep.txt" ]] || fail_line "$LINENO"
expect_status 0 find "$tmp/m2_find" -name 'delme.txt' -delete
[[ ! -e "$tmp/m2_find/delme.txt" && -e "$tmp/m2_find/keep.txt" ]] || fail_line "$LINENO"
find "$tmp/m2_find" -maxdepth 1 -print0 >"$tmp/raw_print0"
expect_status 0 find "$tmp/m2_find" -maxdepth 1 -print0
cmp -s "$tmp/raw_print0" "$tmp/out"
echo 'PASS M2 find -exec, -delete, and -print0 passthrough'

# 3. grep/rg exit 1 (no match) and permission-denied stderr preservation across ls, find, grep, rg.
expect_status 1 grep -rn 'NO_SUCH_TOKEN_XYZ' "$tmp/m2/sub"
[[ ! -s "$tmp/out" && ! -s "$tmp/err" ]] || fail_line "$LINENO"
expect_status 1 rg -n 'NO_SUCH_TOKEN_XYZ' "$tmp/m2/sub"
[[ ! -s "$tmp/out" && ! -s "$tmp/err" ]] || fail_line "$LINENO"

chmod 000 "$tmp/m2_perm/locked"
for spec in "ls -l $tmp/m2_perm/locked" "find $tmp/m2_perm" "grep -rn needle $tmp/m2_perm" "rg -n needle $tmp/m2_perm"; do
    # shellcheck disable=SC2086
    raw_rc=0; $spec >"$tmp/raw_p.out" 2>"$tmp/raw_p.err" || raw_rc=$?
    # shellcheck disable=SC2086
    btk_rc=0; build/btk $spec >"$tmp/btk_p.out" 2>"$tmp/btk_p.err" || btk_rc=$?
    [[ "$raw_rc" -ne 0 && "$btk_rc" -eq "$raw_rc" && -s "$tmp/btk_p.err" ]] || fail_line "$LINENO"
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
[[ "$(byte_size "$tmp/out")" -lt "$(byte_size "$tmp/raw_l_ls")" ]]
grep -qF 'item_1.txt' "$tmp/out"
grep -qF 'item_150.txt' "$tmp/out"

find "$tmp/m2_large" -type f >"$tmp/raw_l_find"
expect_status 0 find "$tmp/m2_large" -type f
[[ "$(byte_size "$tmp/out")" -lt "$(byte_size "$tmp/raw_l_find")" ]]
grep -qF 'item_1.txt' "$tmp/out"
grep -qF 'item_150.txt' "$tmp/out"

grep -rn needle "$tmp/m2_large" >"$tmp/raw_l_grep"
expect_status 0 grep -rn needle "$tmp/m2_large"
[[ "$(byte_size "$tmp/out")" -lt "$(byte_size "$tmp/raw_l_grep")" ]]
grep -qF 'needle row 1 a' "$tmp/out"
grep -qF 'needle row 150 b' "$tmp/out"

rg -n needle "$tmp/m2_large" >"$tmp/raw_l_rg"
expect_status 0 rg -n needle "$tmp/m2_large"
[[ "$(byte_size "$tmp/out")" -lt "$(byte_size "$tmp/raw_l_rg")" ]]
grep -qF 'needle row 1 a' "$tmp/out"
grep -qF 'needle row 150 b' "$tmp/out"
echo 'PASS M2 unusual filenames, embedded-newline fail-closed, and large-output compression'

# --- Next command batch black-box CLI suites: git show, git grep, expanded rg/grep, btk test ---
mkdir -p "$tmp/batch_repo/src" "$tmp/batch_exp/.git" "$tmp/batch_exp/sub"
git -C "$tmp/batch_repo" init -q -b main
git -C "$tmp/batch_repo" config user.name "Batch Tester"
git -C "$tmp/batch_repo" config user.email "batch@example.com"
printf 'context line 01 with enough text\ncontext line 02 with enough text\ncontext line 03 adjacent\nline 4\ncontext line 05 adjacent\ncontext line 06 with enough text\ncontext line 07 with enough text\n' >"$tmp/batch_repo/src/a.txt"
printf 'needle alpha\nother\nneedle beta\n' >"$tmp/batch_repo/src/search.txt"
printf 'needle gamma\nneedle delta\n' >"$tmp/batch_repo/src/other.txt"
git -C "$tmp/batch_repo" add src/a.txt src/search.txt src/other.txt
git -C "$tmp/batch_repo" commit -q -m "Base commit"
printf 'context line 01 with enough text\ncontext line 02 with enough text\ncontext line 03 adjacent\nline 4 modified\ncontext line 05 adjacent\ncontext line 06 with enough text\ncontext line 07 with enough text\n' >"$tmp/batch_repo/src/a.txt"
git -C "$tmp/batch_repo" commit -q -am $'Update alpha line 4\n\nExtra context body line 1\nExtra context body line 2'

# 1. git show: commit compression, blob/flag passthrough, merge diff --cc passthrough, error exit 128.
git -C "$tmp/batch_repo" show HEAD >"$tmp/raw_show"
expect_status 0 git -C "$tmp/batch_repo" show HEAD
[[ "$(byte_size "$tmp/out")" -lt "$(byte_size "$tmp/raw_show")" ]] || fail_line "$LINENO"
grep -qF 'Update alpha line 4 (+2 body lines)' "$tmp/out" || fail_line "$LINENO"
grep -qF '=== src/a.txt' "$tmp/out" || fail_line "$LINENO"
grep -qF -- '-line 4' "$tmp/out" || fail_line "$LINENO"
grep -qF '+line 4 modified' "$tmp/out" || fail_line "$LINENO"
grep -qF '  ... (2 unchanged)' "$tmp/out" || fail_line "$LINENO"

git -C "$tmp/batch_repo" show HEAD:src/a.txt >"$tmp/raw_show_blob"
expect_status 0 git -C "$tmp/batch_repo" show HEAD:src/a.txt
cmp -s "$tmp/raw_show_blob" "$tmp/out" || fail_line "$LINENO"

# Regression: a committed blob containing valid commit+diff text MUST pass through verbatim via `HEAD:<file>`.
cp "$tmp/raw_show" "$tmp/batch_repo/src/saved_commit.txt"
git -C "$tmp/batch_repo" add src/saved_commit.txt
git -C "$tmp/batch_repo" commit -q -m "Add commit-shaped blob fixture"
git -C "$tmp/batch_repo" show HEAD:src/saved_commit.txt >"$tmp/raw_show_commit_blob"
expect_status 0 git -C "$tmp/batch_repo" show HEAD:src/saved_commit.txt
cmp -s "$tmp/raw_show_commit_blob" "$tmp/out" || fail_line "$LINENO"

for sflag in --stat --name-only --format=%H; do
    git -C "$tmp/batch_repo" show "$sflag" HEAD >"$tmp/raw_show_flag"
    expect_status 0 git -C "$tmp/batch_repo" show "$sflag" HEAD
    cmp -s "$tmp/raw_show_flag" "$tmp/out" || fail_line "$LINENO"
done

# Create a resolved conflict merge commit whose `git show` emits `diff --cc`.
git -C "$tmp/batch_repo" checkout -q -b side HEAD~2
printf 'line 1\nline 2\nline 3\nline 4 side\nline 5\nline 6\nline 7\n' >"$tmp/batch_repo/src/a.txt"
git -C "$tmp/batch_repo" commit -q -am "Side edit"
git -C "$tmp/batch_repo" checkout -q main
git -C "$tmp/batch_repo" merge side >/dev/null 2>&1 || true
printf 'line 1\nline 2\nline 3\nline 4 merged\nline 5\nline 6\nline 7\n' >"$tmp/batch_repo/src/a.txt"
git -C "$tmp/batch_repo" add src/a.txt
git -C "$tmp/batch_repo" commit -q -m "Merge side"
git -C "$tmp/batch_repo" show HEAD >"$tmp/raw_show_merge"
grep -q '^diff --cc ' "$tmp/raw_show_merge" || fail_line "$LINENO"
expect_status 0 git -C "$tmp/batch_repo" show HEAD
cmp -s "$tmp/raw_show_merge" "$tmp/out" || fail_line "$LINENO"

expect_status 128 git -C "$tmp/batch_repo" show nonexistent-ref
[[ ! -s "$tmp/out" && -s "$tmp/err" ]] || fail_line "$LINENO"
echo 'PASS git show compression, blob/stat/merge-cc passthrough, and exit 128'

# 2. git grep: multi-file, single-file prefix preservation, rev-prefix passthrough, exit 1.
git -C "$tmp/batch_repo" grep -n needle >"$tmp/raw_gg_multi"
expect_status 0 git -C "$tmp/batch_repo" grep -n needle
[[ "$(byte_size "$tmp/out")" -lt "$(byte_size "$tmp/raw_gg_multi")" ]] || fail_line "$LINENO"
grep -qxF 'src/search.txt:' "$tmp/out" || fail_line "$LINENO"
grep -qxF '  1:needle alpha' "$tmp/out" || fail_line "$LINENO"
grep -qxF '  3:needle beta' "$tmp/out" || fail_line "$LINENO"

git -C "$tmp/batch_repo" grep -n needle src/search.txt >"$tmp/raw_gg_single"
grep -q '^src/search.txt:1:needle alpha$' "$tmp/raw_gg_single" || fail_line "$LINENO"
expect_status 0 git -C "$tmp/batch_repo" grep -n needle src/search.txt
[[ "$(byte_size "$tmp/out")" -lt "$(byte_size "$tmp/raw_gg_single")" ]] || fail_line "$LINENO"
grep -qxF 'src/search.txt:' "$tmp/out" || fail_line "$LINENO"

git -C "$tmp/batch_repo" grep -n needle HEAD >"$tmp/raw_gg_rev"
expect_status 0 git -C "$tmp/batch_repo" grep -n needle HEAD
cmp -s "$tmp/raw_gg_rev" "$tmp/out" || fail_line "$LINENO"

for ggflag in -nh -nc; do
    git -C "$tmp/batch_repo" grep "$ggflag" needle >"$tmp/raw_gg_flag"
    expect_status 0 git -C "$tmp/batch_repo" grep "$ggflag" needle
    cmp -s "$tmp/raw_gg_flag" "$tmp/out" || fail_line "$LINENO"
done

expect_status 1 git -C "$tmp/batch_repo" grep -n NO_SUCH_TOKEN_XYZ
[[ ! -s "$tmp/out" && ! -s "$tmp/err" ]] || fail_line "$LINENO"
echo 'PASS git grep multi/single-file compression, rev/flag passthrough, and exit 1'

# 3. Expanded rg and grep allowlists (--hidden/-g/--max-depth/-T and --exclude-dir/--include/-I).
printf 'needle hidden 1\nneedle hidden 2\n' >"$tmp/batch_exp/.hidden.txt"
printf 'needle git 1\nneedle git 2\n' >"$tmp/batch_exp/.git/ignored.txt"
printf 'needle sub 1\nneedle sub 2\n' >"$tmp/batch_exp/sub/keep.txt"
printf 'needle md 1\nneedle md 2\n' >"$tmp/batch_exp/sub/skip.md"

rg -n --hidden -g '*.txt' --max-depth=2 needle "$tmp/batch_exp" | sort >"$tmp/raw_rg_exp"
expect_status 0 rg -n --hidden -g '*.txt' --max-depth=2 needle "$tmp/batch_exp"
[[ "$(byte_size "$tmp/out")" -lt "$(byte_size "$tmp/raw_rg_exp")" ]] || fail_line "$LINENO"
grep -qF '.hidden.txt:' "$tmp/out" || fail_line "$LINENO"
! grep -qF 'skip.md' "$tmp/out" || fail_line "$LINENO"

grep -rn --exclude-dir=.git --include='*.txt' -I needle "$tmp/batch_exp" >"$tmp/raw_grep_exp"
expect_status 0 grep -rn --exclude-dir=.git --include='*.txt' -I needle "$tmp/batch_exp"
[[ "$(byte_size "$tmp/out")" -lt "$(byte_size "$tmp/raw_grep_exp")" ]] || fail_line "$LINENO"
! grep -qF '.git/ignored.txt' "$tmp/out" || fail_line "$LINENO"
! grep -qF 'skip.md' "$tmp/out" || fail_line "$LINENO"
grep -qF 'keep.txt:' "$tmp/out" || fail_line "$LINENO"
echo 'PASS expanded rg (--hidden/-g/--max-depth) and grep (--exclude-dir/--include/-I) allowlists'

# 4. btk test <cmd...>: passing/failing compression, stderr + exit code preservation, fallback, exactly-once.
expect_status 0 test sh -c '
    echo once >>"$1"
    printf "running 4 tests\n"
    printf "test a::one ... ok\n"
    printf "test a::two ... ok\n"
    printf "test a::three ... ok\n"
    printf "test a::four ... ok\n"
    printf "test result: ok. 4 passed; 0 failed\n"
' fixture "$tmp/test_once_cnt"
echo once | cmp - "$tmp/test_once_cnt" || fail_line "$LINENO"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
! grep -qF 'test a::one ... ok' "$tmp/out" || fail_line "$LINENO"
grep -qF 'test result: ok. 4 passed; 0 failed' "$tmp/out" || fail_line "$LINENO"
grep -qxF '[btk test: omitted 4 passing test lines]' "$tmp/out" || fail_line "$LINENO"

expect_status 101 test sh -c '
    printf "running 4 tests\n"
    printf "test a::one ... ok\n"
    printf "test a::two ... ok\n"
    printf "test a::three ... ok\n"
    printf "test a::broken ... FAILED\n"
    printf "assertion failed: left == right\n"
    printf "error: test failed\n" >&2
    exit 101
'
! grep -qF 'test a::one ... ok' "$tmp/out" || fail_line "$LINENO"
grep -qF 'test a::broken ... FAILED' "$tmp/out" || fail_line "$LINENO"
grep -qF 'assertion failed: left == right' "$tmp/out" || fail_line "$LINENO"
grep -qxF '[btk test: omitted 3 passing test lines]' "$tmp/out" || fail_line "$LINENO"
printf 'error: test failed\n' | cmp - "$tmp/err" || fail_line "$LINENO"

# Unrecognized output and ANSI colored output fall back verbatim.
expect_status 0 test printf 'custom line 1\ncustom line 2\n'
printf 'custom line 1\ncustom line 2\n' | cmp - "$tmp/out" || fail_line "$LINENO"

expect_status 0 test printf '\033[32mtest a::one ... ok\033[0m\n\033[32mtest a::two ... ok\033[0m\n'
printf '\033[32mtest a::one ... ok\033[0m\n\033[32mtest a::two ... ok\033[0m\n' | cmp - "$tmp/out" || fail_line "$LINENO"
echo 'PASS btk test compression (exit 0 & 101), stderr/exit preservation, fallbacks, and exactly-once'

# --- btk rewrite, btk hook, and btk init black-box CLI suites ---
expect_status 2 rewrite
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 rewrite "git status" extra
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 rewrite --help extra
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 hook
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 hook unknown
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 hook --unknown
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 hook claude extra
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 hook --help extra
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 init --unknown-flag
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 init --help --unknown-flag
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 init --agent --help
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"
expect_status 2 init --agent bogus
[[ -s $tmp/err && ! -s $tmp/out ]] || fail_line "$LINENO"

# Subcommand --help / -h checks: stdout usage, empty stderr, exit 0, no stats/config/child side effects.
help_data="$tmp/help_data"
help_cfg="$tmp/help_cfg"
help_home="$tmp/help_home"
help_proj="$tmp/help_proj"
mkdir -p "$help_data" "$help_cfg" "$help_home" "$help_proj"

for hflag in --help -h; do
    rc=0
    (cd "$help_proj" && HOME="$help_home" XDG_DATA_HOME="$help_data" XDG_CONFIG_HOME="$help_cfg" "$btk_bin" "$hflag") </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
    grep -qF "BTK" "$tmp/out" || fail_line "$LINENO"

    for sub in init hook rewrite bypass test stats; do
        rc=0
        (cd "$help_proj" && HOME="$help_home" XDG_DATA_HOME="$help_data" XDG_CONFIG_HOME="$help_cfg" "$btk_bin" "$sub" "$hflag") </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
        [[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
        grep -qF "usage: btk $sub" "$tmp/out" || fail_line "$LINENO"
    done
done

# Showing help must not write stats or create/modify config files.
[[ ! -e "$help_data/btk/stats.jsonl" ]] || fail_line "$LINENO"
[[ ! -e "$help_proj/.claude" && ! -e "$help_proj/.codex" && ! -e "$help_proj/.agents" ]] || fail_line "$LINENO"
[[ ! -e "$help_home/.claude" && ! -e "$help_home/.codex" && ! -e "$help_home/.gemini" ]] || fail_line "$LINENO"

# `btk stats --reset --help` must print help and NOT delete existing stats.
mkdir -p "$help_data/btk"
printf '{"v":1,"ts":"2026-12-31T00:00:00Z","filter":"git-status","shape":"git status","outcome":"filtered","raw_bytes":100,"emitted_bytes":50,"raw_tokens":25,"emitted_tokens":13,"exit":0,"duration_ms":1}\n' \
    >"$help_data/btk/stats.jsonl"
rc=0
XDG_DATA_HOME="$help_data" XDG_CONFIG_HOME="$help_cfg" "$btk_bin" stats --reset --help >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -qF "usage: btk stats" "$tmp/out" || fail_line "$LINENO"
[[ -f "$help_data/btk/stats.jsonl" ]] || fail_line "$LINENO"

# Wrapped commands must receive --help / -h unchanged (never swallowed as BTK help).
git --help </dev/null >"$tmp/raw_git_help.out" 2>"$tmp/raw_git_help.err"
expect_status 0 git --help
cmp -s "$tmp/raw_git_help.out" "$tmp/out" || fail_line "$LINENO"
cmp -s "$tmp/raw_git_help.err" "$tmp/err" || fail_line "$LINENO"
expect_status 0 bypass git --help
cmp -s "$tmp/raw_git_help.out" "$tmp/out" || fail_line "$LINENO"
cmp -s "$tmp/raw_git_help.err" "$tmp/err" || fail_line "$LINENO"

ls -h "$tmp/repo" >"$tmp/raw_ls_h.out" 2>"$tmp/raw_ls_h.err"
expect_status 0 ls -h "$tmp/repo"
cmp -s "$tmp/raw_ls_h.out" "$tmp/out" || fail_line "$LINENO"
cmp -s "$tmp/raw_ls_h.err" "$tmp/err" || fail_line "$LINENO"
expect_status 0 test ls -h "$tmp/repo"
cmp -s "$tmp/raw_ls_h.out" "$tmp/out" || fail_line "$LINENO"
cmp -s "$tmp/raw_ls_h.err" "$tmp/err" || fail_line "$LINENO"
expect_status 0 test printf '%s\n' '-h'
printf -- '-h\n' | cmp - "$tmp/out" || fail_line "$LINENO"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"

# `btk rewrite` keeps verbatim inputs containing --help / -h intact.
expect_status 0 rewrite 'git --help'
printf 'git --help\n' | cmp - "$tmp/out" || fail_line "$LINENO"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
expect_status 0 rewrite 'ls -h'
printf 'btk ls -h\n' | cmp - "$tmp/out" || fail_line "$LINENO"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
echo 'PASS subcommand --help/-h (stdout, exit 0, no side effects) and wrapped command passthrough'

# 1. btk rewrite positive cases and fail-closed eval regressions.
expect_status 0 rewrite 'git status'
printf 'btk git status\n' | cmp - "$tmp/out" || fail_line "$LINENO"
[[ ! -s $tmp/err ]] || fail_line "$LINENO"

expect_status 0 rewrite 'rg -n "foo|bar" src'
printf 'btk rg -n "foo|bar" src\n' | cmp - "$tmp/out" || fail_line "$LINENO"

expect_status 0 rewrite "find src -type f -name '*.blood'"
printf "btk find src -type f -name '*.blood'\n" | cmp - "$tmp/out" || fail_line "$LINENO"

for unchanged_cmd in \
    "find tests -type f -name '*.test.js' | wc -l" \
    "grep -rn 'combineFlagAndOptionalValue' lib | wc -l" \
    "ls -la | wc -l" \
    "awk 'END {print NR}' < <(find tests -type f -name '*.test.js')" \
    "CLICOLOR_FORCE=1 ls -l" \
    "git diff > out.patch" \
    "btk git status" \
    'git status "' \
    'find . $ACTION' \
    'rg -n "$PAT" src' \
    'ls -la *.txt' \
    'find . -name *.js'
do
    expect_status 0 rewrite "$unchanged_cmd"
    printf '%s\n' "$unchanged_cmd" | cmp - "$tmp/out" || fail_line "$LINENO"
    [[ ! -s $tmp/err ]] || fail_line "$LINENO"
done
echo 'PASS btk rewrite positive rewrites, quoted pipes, and fail-closed regressions'

# 2. btk hook claude / codex / antigravity.
rc=0
printf '{"tool_name":"Bash","tool_input":{"command":"git status","description":"status"}}\n' \
    | build/btk hook claude >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","updatedInput":{"command":"btk git status","description":"status"}}}\n' \
    | cmp - "$tmp/out" || fail_line "$LINENO"

rc=0
printf '{"tool_name":"Bash","tool_input":{"command":"find tests -type f -name '\''*.test.js'\'' | wc -l"}}\n' \
    | build/btk hook claude >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/out" && ! -s "$tmp/err" ]] || fail_line "$LINENO"

rc=0
printf '{not valid json' | build/btk hook claude >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/out" && ! -s "$tmp/err" ]] || fail_line "$LINENO"

rc=0
printf '{"tool_name":"Bash","tool_input":{"command":"git diff --cached","timeout":5000}}\n' \
    | build/btk hook codex >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","updatedInput":{"command":"btk git diff --cached"}}}\n' \
    | cmp - "$tmp/out" || fail_line "$LINENO"

rc=0
printf '{"toolCall":{"name":"run_command","args":{"command":"git status"}}}\n' \
    | build/btk hook antigravity >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf '{"overwrite":{"command":"btk git status"}}\n' | cmp - "$tmp/out" || fail_line "$LINENO"

rc=0
printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"ls -la"}}}\n' \
    | build/btk hook antigravity >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf '{"overwrite":{"CommandLine":"btk ls -la"}}\n' | cmp - "$tmp/out" || fail_line "$LINENO"

rc=0
printf '{"toolCall":{"name":"run_command","args":{"command":"ls -la | wc -l"}}}\n' \
    | build/btk hook antigravity >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf '{}\n' | cmp - "$tmp/out" || fail_line "$LINENO"

rc=0
printf '{broken' | build/btk hook antigravity >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf '{}\n' | cmp - "$tmp/out" || fail_line "$LINENO"
echo 'PASS btk hook claude, codex, and antigravity (rewrite, passthrough, invalid JSON fail-closed)'

# 3. btk init in isolated scratch HOME & project directory.
init_proj="$tmp/init_proj"
init_home="$tmp/init_home"
init_fake_bin="$tmp/init_fake_bin"
mkdir -p "$init_proj" "$init_home" "$init_fake_bin"

# Guided default when nothing detected (empty PATH, no agent dirs).
rc=0
(cd "$init_proj" && HOME="$init_home" PATH="" "$btk_bin" init) >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -qF 'btk init --agent claude' "$tmp/out" || fail_line "$LINENO"

# Dry-run creates nothing.
rc=0
(cd "$init_proj" && HOME="$init_home" "$btk_bin" init --agent claude --dry-run) >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -e "$init_proj/.claude" ]] || fail_line "$LINENO"

# Install + idempotency + custom settings preservation + backup + uninstall.
mkdir -p "$init_proj/.claude"
printf '{\n  "customKey": 123,\n  "hooks": {\n    "PreToolUse": [\n      {"matcher": "Read", "hooks": [{"type": "command", "command": "echo keep"}]}\n    ]\n  }\n}\n' \
    >"$init_proj/.claude/settings.json"
chmod 0644 "$init_proj/.claude/settings.json"
(cd "$init_proj" && HOME="$init_home" "$btk_bin" init --agent claude) >"$tmp/out" 2>"$tmp/err"
grep -qF '"btk hook claude"' "$init_proj/.claude/settings.json" || fail_line "$LINENO"
grep -qF '"customKey": 123' "$init_proj/.claude/settings.json" || fail_line "$LINENO"
grep -qF '"echo keep"' "$init_proj/.claude/settings.json" || fail_line "$LINENO"
[[ "$(find "$init_proj/.claude" -maxdepth 1 -name 'settings.json.btk-backup.*' | wc -l | tr -d ' ')" -eq 1 ]] || fail_line "$LINENO"
# Verify config mode preserved (0644) and backup created with 0600.
if [[ "$HOST_OS" == "Linux" ]]; then
    [[ "$(stat -c '%a' "$init_proj/.claude/settings.json")" == "644" ]] || fail_line "$LINENO"
    [[ "$(stat -c '%a' "$init_proj/.claude"/settings.json.btk-backup.*)" == "600" ]] || fail_line "$LINENO"
fi

(cd "$init_proj" && HOME="$init_home" "$btk_bin" init --agent claude) >"$tmp/out" 2>"$tmp/err"
grep -qF 'already configured' "$tmp/out" || fail_line "$LINENO"
[[ "$(find "$init_proj/.claude" -maxdepth 1 -name 'settings.json.btk-backup.*' | wc -l | tr -d ' ')" -eq 1 ]] || fail_line "$LINENO"

(cd "$init_proj" && HOME="$init_home" "$btk_bin" init --agent claude --uninstall) >"$tmp/out" 2>"$tmp/err"
! grep -qF 'btk hook claude' "$init_proj/.claude/settings.json" || fail_line "$LINENO"
grep -qF '"customKey": 123' "$init_proj/.claude/settings.json" || fail_line "$LINENO"
grep -qF '"echo keep"' "$init_proj/.claude/settings.json" || fail_line "$LINENO"
[[ "$(find "$init_proj/.claude" -maxdepth 1 -name 'settings.json.btk-backup.*' | wc -l | tr -d ' ')" -eq 2 ]] || fail_line "$LINENO"

# Global install for codex (with CODEX_HOME) and antigravity.
(cd "$init_proj" && HOME="$init_home" CODEX_HOME="$init_home/my-codex" "$btk_bin" init --agent=codex -g) >"$tmp/out" 2>"$tmp/err"
grep -qF '"btk hook codex"' "$init_home/my-codex/hooks.json" || fail_line "$LINENO"
grep -qF '/hooks' "$tmp/out" || fail_line "$LINENO"

(cd "$init_proj" && HOME="$init_home" "$btk_bin" init --agent=antigravity --global) >"$tmp/out" 2>"$tmp/err"
grep -qF '"btk hook antigravity"' "$init_home/.gemini/config/hooks.json" || fail_line "$LINENO"

# Invalid JSON refusal leaves file untouched and exits 1.
printf '{broken json' >"$init_proj/.codex_bad"
mkdir -p "$init_proj/.codex"
cp "$init_proj/.codex_bad" "$init_proj/.codex/hooks.json"
rc=0
(cd "$init_proj" && HOME="$init_home" "$btk_bin" init --agent codex) >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 1 && -s "$tmp/err" ]] || fail_line "$LINENO"
cmp -s "$init_proj/.codex_bad" "$init_proj/.codex/hooks.json" || fail_line "$LINENO"

# PATH auto-detection finds fake executable `claude`.
printf '#!/bin/sh\nexit 0\n' >"$init_fake_bin/claude"
chmod +x "$init_fake_bin/claude"
init_path_proj="$tmp/init_path_proj"
mkdir -p "$init_path_proj"
(cd "$init_path_proj" && HOME="$init_home" PATH="$init_fake_bin" "$btk_bin" init --dry-run) >"$tmp/out" 2>"$tmp/err"
grep -qF 'Detected agents: claude (PATH: claude)' "$tmp/out" || fail_line "$LINENO"

# Symlinked config directory and symlinked config file are refused without touching external target.
init_ext="$tmp/init_ext"
mkdir -p "$init_ext"
printf '{"external":true}\n' >"$init_ext/settings.json"
init_sym_dir="$tmp/init_sym_dir"
init_sym_file="$tmp/init_sym_file"
mkdir -p "$init_sym_dir" "$init_sym_file/.claude"
ln -s "$init_ext" "$init_sym_dir/.claude"
ln -s "$init_ext/settings.json" "$init_sym_file/.claude/settings.json"
rc=0
(cd "$init_sym_dir" && HOME="$init_home" "$btk_bin" init --agent claude) >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 1 && -s "$tmp/err" ]] || fail_line "$LINENO"
printf '{"external":true}\n' | cmp - "$init_ext/settings.json" || fail_line "$LINENO"
rc=0
(cd "$init_sym_file" && HOME="$init_home" "$btk_bin" init --agent claude) >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 1 && -s "$tmp/err" ]] || fail_line "$LINENO"
printf '{"external":true}\n' | cmp - "$init_ext/settings.json" || fail_line "$LINENO"
echo 'PASS btk init (guided default, dry-run, install, idempotency, backups, uninstall, global/CODEX_HOME, invalid JSON refusal, PATH detection, symlink refusal)'

# --- btk stats and BTK_NO_REWRITE=1 black-box CLI suite ---
file_mode() {
    if [[ "$HOST_OS" == "Linux" ]]; then
        stat -c '%a' "$1"
    else
        stat -f '%Lp' "$1"
    fi
}

stats_data="$tmp/stats_data"
stats_cfg="$tmp/stats_cfg"
mkdir -p "$stats_data" "$stats_cfg"

# 1. Usage errors (exit 2) for unknown flags, invalid --since, and conflicting --reset.
expect_status 2 stats --unknown-flag
[[ -s "$tmp/err" && ! -s "$tmp/out" ]] || fail_line "$LINENO"
expect_status 2 stats --help --unknown-flag
[[ -s "$tmp/err" && ! -s "$tmp/out" ]] || fail_line "$LINENO"
expect_status 2 stats --since --help
[[ -s "$tmp/err" && ! -s "$tmp/out" ]] || fail_line "$LINENO"
expect_status 2 stats extra-arg
[[ -s "$tmp/err" && ! -s "$tmp/out" ]] || fail_line "$LINENO"
expect_status 2 stats --since
[[ -s "$tmp/err" && ! -s "$tmp/out" ]] || fail_line "$LINENO"
expect_status 2 stats --since bogus
[[ -s "$tmp/err" && ! -s "$tmp/out" ]] || fail_line "$LINENO"
expect_status 2 stats --reset --json
[[ -s "$tmp/err" && ! -s "$tmp/out" ]] || fail_line "$LINENO"
expect_status 2 stats --reset --since 7d
[[ -s "$tmp/err" && ! -s "$tmp/out" ]] || fail_line "$LINENO"

# 2. Empty history returns friendly message and valid JSON with exit 0.
rc=0
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" stats >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -qF 'No BTK stats recorded yet.' "$tmp/out" || fail_line "$LINENO"

rc=0
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" stats --json >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -qF '"empty": true' "$tmp/out" || fail_line "$LINENO"
grep -qF '"invocations": 0' "$tmp/out" || fail_line "$LINENO"

# 3. Non-recorded commands (rewrite, hook, init, stats, --help, --version) must NOT create stats files.
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" --help >/dev/null
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" --version >/dev/null
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" rewrite "git status" >/dev/null
printf '{"tool_name":"Bash","tool_input":{"command":"git status"}}\n' \
    | XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" hook claude >/dev/null
(cd "$init_proj" && HOME="$init_home" XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" init --agent claude --dry-run >/dev/null)
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" stats >/dev/null
[[ ! -e "$stats_data/btk/stats.jsonl" ]] || fail_line "$LINENO"

# 4. Recorded runs preserve exact stdout, stderr, exit codes (including failing commands), permissions, and privacy.
stats_repo="$tmp/stats_repo"
mkdir -p "$stats_repo"
git -C "$stats_repo" init -q -b main
git -C "$stats_repo" config user.name "Test"
git -C "$stats_repo" config user.email "test@example.com"
printf 'one\n' >"$stats_repo/a.txt"
git -C "$stats_repo" add a.txt
git -C "$stats_repo" commit -q -m "Initial"
printf 'untracked\n' >"$stats_repo/secret_filename_xyz.txt"

rc=0
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" git -C "$stats_repo" status >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
if ! grep -qF 'branch: main' "$tmp/out"; then
    echo "Unexpected btk git status output:" >&2
    cat "$tmp/out" >&2
    fail_line "$LINENO"
fi

rc=0
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" bypass printf 'bypass-ok\n' >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf 'bypass-ok\n' | cmp - "$tmp/out" || fail_line "$LINENO"

rc=0
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" sh -c 'printf "fail-out\n"; printf "fail-err\n" >&2; exit 42' >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 42 ]] || fail_line "$LINENO"
printf 'fail-out\n' | cmp - "$tmp/out" || fail_line "$LINENO"
printf 'fail-err\n' | cmp - "$tmp/err" || fail_line "$LINENO"

rc=0
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" rg -n "SECRET_TOKEN_99999" "$stats_repo" >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 1 && ! -s "$tmp/out" && ! -s "$tmp/err" ]] || fail_line "$LINENO"

# Verify 0700 dir, 0600 file, 4 records, and zero secrets/paths in stats.jsonl.
[[ -f "$stats_data/btk/stats.jsonl" ]] || fail_line "$LINENO"
[[ "$(file_mode "$stats_data/btk")" == "700" ]] || fail_line "$LINENO"
[[ "$(file_mode "$stats_data/btk/stats.jsonl")" == "600" ]] || fail_line "$LINENO"
[[ "$(wc -l <"$stats_data/btk/stats.jsonl" | tr -d '[:space:]')" -eq 4 ]] || fail_line "$LINENO"
! grep -qF 'SECRET_TOKEN_99999' "$stats_data/btk/stats.jsonl" || fail_line "$LINENO"
! grep -qF "$stats_repo" "$stats_data/btk/stats.jsonl" || fail_line "$LINENO"
! grep -qF 'fail-out' "$stats_data/btk/stats.jsonl" || fail_line "$LINENO"

# Human summary, --json, and --since filtering.
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" stats >"$tmp/out" 2>"$tmp/err"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -qF 'Invocations:' "$tmp/out" || fail_line "$LINENO"
grep -qF 'Fallback/passthrough:' "$tmp/out" || fail_line "$LINENO"
grep -qF 'git-status' "$tmp/out" || fail_line "$LINENO"
grep -qF 'bypass' "$tmp/out" || fail_line "$LINENO"
grep -qF 'passthrough' "$tmp/out" || fail_line "$LINENO"

XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" stats --since 24h --json >"$tmp/stats.json" 2>"$tmp/err"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -qF '"invocations": 4' "$tmp/stats.json" || fail_line "$LINENO"
if command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["invocations"] == 4, d
assert d["filtered"] == 1, d
assert d["fallback"] == 1, d
assert d["passthrough"] == 2, d
assert d["bytes_saved"] > 0, d
assert d["bytes_expanded"] == 0, d
' "$tmp/stats.json" || fail_line "$LINENO"
fi

# Future --since yields empty history exit 0.
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" stats --since 2099-01-01 >"$tmp/out" 2>"$tmp/err"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -qF 'No BTK stats recorded since 2099-01-01.' "$tmp/out" || fail_line "$LINENO"

# 5. Opt-out via BTK_NO_STATS=1, config `stats = false`, invalid config, and unwritable dir (silent failure).
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" BTK_NO_STATS=1 "$btk_bin" printf 'no-stats\n' >"$tmp/out" 2>"$tmp/err"
[[ "$(wc -l <"$stats_data/btk/stats.jsonl" | tr -d '[:space:]')" -eq 4 ]] || fail_line "$LINENO"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"

mkdir -p "$stats_cfg/btk"
printf '# disable stats\nstats = false\n' >"$stats_cfg/btk/config"
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" printf 'cfg-off\n' >"$tmp/out" 2>"$tmp/err"
[[ "$(wc -l <"$stats_data/btk/stats.jsonl" | tr -d '[:space:]')" -eq 4 ]] || fail_line "$LINENO"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"

printf 'totally invalid config syntax\n' >"$stats_cfg/btk/config"
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" printf 'cfg-bad\n' >"$tmp/out" 2>"$tmp/err"
printf 'cfg-bad\n' | cmp - "$tmp/out" || fail_line "$LINENO"
[[ "$(wc -l <"$stats_data/btk/stats.jsonl" | tr -d '[:space:]')" -eq 4 ]] || fail_line "$LINENO"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
rm -f "$stats_cfg/btk/config"

# Unwritable stats directory never breaks command output or exit code.
ro_data="$tmp/stats_ro"
mkdir -p "$ro_data/btk"
chmod 0500 "$ro_data/btk"
rc=0
XDG_DATA_HOME="$ro_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" git -C "$stats_repo" status >"$tmp/out" 2>"$tmp/err" || rc=$?
chmod 0700 "$ro_data/btk"
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -qF 'branch: main' "$tmp/out" || fail_line "$LINENO"

# 6. Symlink refusal on recording and --reset.
sym_ext="$tmp/stats_sym_ext"
mkdir -p "$sym_ext"
printf 'PROTECTED\n' >"$sym_ext/target.txt"
sym_data_dir="$tmp/stats_sym_dir"
sym_data_file="$tmp/stats_sym_file"
mkdir -p "$sym_data_dir" "$sym_data_file/btk"
ln -s "$sym_ext" "$sym_data_dir/btk"
ln -s "$sym_ext/target.txt" "$sym_data_file/btk/stats.jsonl"

XDG_DATA_HOME="$sym_data_dir" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" printf 'sym1\n' >"$tmp/out" 2>"$tmp/err"
[[ ! -s "$tmp/err" && ! -e "$sym_ext/stats.jsonl" ]] || fail_line "$LINENO"
XDG_DATA_HOME="$sym_data_file" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" printf 'sym2\n' >"$tmp/out" 2>"$tmp/err"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf 'PROTECTED\n' | cmp - "$sym_ext/target.txt" || fail_line "$LINENO"

rc=0
XDG_DATA_HOME="$sym_data_file" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" stats --reset >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 1 && -s "$tmp/err" ]] || fail_line "$LINENO"
printf 'PROTECTED\n' | cmp - "$sym_ext/target.txt" || fail_line "$LINENO"

# 7. Concurrent writers produce 20 valid non-interleaved JSONL records.
conc_data="$tmp/stats_conc"
mkdir -p "$conc_data"
pids=()
for idx in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    XDG_DATA_HOME="$conc_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" git -C "$stats_repo" status >/dev/null &
    pids+=($!)
done
for pid in "${pids[@]}"; do
    wait "$pid" || fail_line "$LINENO"
done
[[ "$(wc -l <"$conc_data/btk/stats.jsonl" | tr -d '[:space:]')" -eq 20 ]] || fail_line "$LINENO"
XDG_DATA_HOME="$conc_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" stats --json >"$tmp/conc.json" 2>"$tmp/err"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -qF '"invocations": 20' "$tmp/conc.json" || fail_line "$LINENO"
grep -qF '"corrupt_lines_skipped": 0' "$tmp/conc.json" || fail_line "$LINENO"

# 8. Invariant 12: synthetic expanded record reports expansion separately and never negative savings.
exp_data="$tmp/stats_exp"
mkdir -p "$exp_data/btk"
printf '{"v":1,"ts":"2026-12-31T00:00:00Z","filter":"git-status","shape":"git status","outcome":"filtered","raw_bytes":100,"emitted_bytes":140,"raw_tokens":25,"emitted_tokens":35,"exit":0,"duration_ms":2}\n' \
    >"$exp_data/btk/stats.jsonl"
XDG_DATA_HOME="$exp_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" stats --json >"$tmp/exp.json" 2>"$tmp/err"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -qF '"bytes_saved": 0' "$tmp/exp.json" || fail_line "$LINENO"
grep -qF '"bytes_expanded": 40' "$tmp/exp.json" || fail_line "$LINENO"
grep -qF '"tokens_saved": 0' "$tmp/exp.json" || fail_line "$LINENO"
grep -qF '"tokens_expanded": 10' "$tmp/exp.json" || fail_line "$LINENO"
XDG_DATA_HOME="$exp_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" stats >"$tmp/out" 2>"$tmp/err"
grep -qF 'expanded 40, +40.0%' "$tmp/out" || fail_line "$LINENO"
! grep -qF -- '-40' "$tmp/out" || fail_line "$LINENO"

# 9. --reset deletes only stats.jsonl and stats.jsonl.1, leaving unrelated files intact.
printf '{"v":1,"ts":"2026-12-30T00:00:00Z","filter":"ls","shape":"ls -la","outcome":"filtered","raw_bytes":200,"emitted_bytes":100,"raw_tokens":50,"emitted_tokens":25,"exit":0,"duration_ms":1}\n' \
    >"$stats_data/btk/stats.jsonl.1"
printf 'KEEP_ME\n' >"$stats_data/btk/unrelated.txt"
XDG_DATA_HOME="$stats_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" stats --reset >"$tmp/out" 2>"$tmp/err"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -qF 'stats.jsonl' "$tmp/out" || fail_line "$LINENO"
grep -qF 'stats.jsonl.1' "$tmp/out" || fail_line "$LINENO"
[[ ! -e "$stats_data/btk/stats.jsonl" && ! -e "$stats_data/btk/stats.jsonl.1" ]] || fail_line "$LINENO"
printf 'KEEP_ME\n' | cmp - "$stats_data/btk/unrelated.txt" || fail_line "$LINENO"

# 10. BTK_NO_REWRITE=1 bypasses btk rewrite and btk hook, without disabling btk <cmd> filtering.
rc=0
BTK_NO_REWRITE=1 "$btk_bin" rewrite "git status" >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf 'git status\n' | cmp - "$tmp/out" || fail_line "$LINENO"

rc=0
printf '{"tool_name":"Bash","tool_input":{"command":"git status"}}\n' \
    | BTK_NO_REWRITE=1 "$btk_bin" hook claude >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/out" && ! -s "$tmp/err" ]] || fail_line "$LINENO"

rc=0
printf '{"tool_name":"Bash","tool_input":{"command":"git diff"}}\n' \
    | BTK_NO_REWRITE=1 "$btk_bin" hook codex >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/out" && ! -s "$tmp/err" ]] || fail_line "$LINENO"

rc=0
printf '{"toolCall":{"name":"run_command","args":{"command":"git status"}}}\n' \
    | BTK_NO_REWRITE=1 "$btk_bin" hook antigravity >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf '{}\n' | cmp - "$tmp/out" || fail_line "$LINENO"

# Filtering itself remains active when BTK_NO_REWRITE=1.
rc=0
BTK_NO_REWRITE=1 BTK_NO_STATS=1 "$btk_bin" git -C "$stats_repo" status >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 && ! -s "$tmp/err" ]] || fail_line "$LINENO"
grep -q '^branch: main$' "$tmp/out" || fail_line "$LINENO"

# 11. Privacy regression: unknown short/value flags (-I, -S) and unknown long flags never leak into stats.jsonl.
priv_data="$tmp/stats_priv"
mkdir -p "$priv_data"
XDG_DATA_HOME="$priv_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" ls -I --privatecanary "$stats_repo" >/dev/null 2>&1 || true
XDG_DATA_HOME="$priv_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" git -C "$stats_repo" log -S --privatecanary >/dev/null 2>&1 || true
XDG_DATA_HOME="$priv_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" git -C "$stats_repo" status --privatecanary >/dev/null 2>&1 || true
[[ -f "$priv_data/btk/stats.jsonl" ]] || fail_line "$LINENO"
! grep -qF 'privatecanary' "$priv_data/btk/stats.jsonl" || fail_line "$LINENO"

# 12. SIGXFSZ regression (`ulimit -f 0`): recording failure must NEVER kill btk or change exit code.
# Capture via pipe (command substitution) so stdout/stderr are pipes (not subject to RLIMIT_FSIZE),
# while BTK's regular stats.jsonl write hits RLIMIT_FSIZE=0 and must survive SIGXFSZ cleanly.
xfsz_data="$tmp/stats_xfsz"
mkdir -p "$xfsz_data"
rc=0
xfsz_out="$( (ulimit -f 0; XDG_DATA_HOME="$xfsz_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" sh -c 'echo hello; exit 17') 2>&1 )" || rc=$?
[[ "$rc" -eq 17 ]] || fail_line "$LINENO"
[[ "$xfsz_out" == "hello" ]] || fail_line "$LINENO"

rc=0
xfsz_ls="$( (ulimit -f 0; XDG_DATA_HOME="$xfsz_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" ls -la "$stats_repo") 2>&1 )" || rc=$?
[[ "$rc" -eq 0 ]] || fail_line "$LINENO"
printf '%s\n' "$xfsz_ls" | grep -qF 'a.txt' || fail_line "$LINENO"

# 13. Bounded growth regression: 5 MiB active file + symlinked stats.jsonl.1 stops recording instead of growing past 5 MiB.
bound_data="$tmp/stats_bound"
mkdir -p "$bound_data/btk"
bound_victim="$tmp/stats_bound_victim.txt"
printf 'VICTIM\n' >"$bound_victim"
dd if=/dev/zero bs=1048576 count=5 of="$bound_data/btk/stats.jsonl" 2>/dev/null
ln -s "$bound_victim" "$bound_data/btk/stats.jsonl.1"
before_bound_sz="$(byte_size "$bound_data/btk/stats.jsonl")"
[[ "$before_bound_sz" -eq 5242880 ]] || fail_line "$LINENO"
for _i in 1 2 3; do
    XDG_DATA_HOME="$bound_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" printf 'bounded\n' >"$tmp/out" 2>"$tmp/err"
    printf 'bounded\n' | cmp - "$tmp/out" || fail_line "$LINENO"
    [[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
done
after_bound_sz="$(byte_size "$bound_data/btk/stats.jsonl")"
[[ "$after_bound_sz" -eq "$before_bound_sz" ]] || fail_line "$LINENO"
printf 'VICTIM\n' | cmp - "$bound_victim" || fail_line "$LINENO"

# 14. Relative XDG_DATA_HOME regression: `XDG_DATA_HOME=. btk stats --reset` must NOT delete ./btk/stats.jsonl.
rel_proj="$tmp/rel_proj"
rel_home="$tmp/rel_home"
mkdir -p "$rel_proj/btk" "$rel_home"
printf 'PROJECT_DATA\n' >"$rel_proj/btk/stats.jsonl"
(cd "$rel_proj" && HOME="$rel_home" XDG_DATA_HOME=. "$btk_bin" stats --reset) >"$tmp/out" 2>"$tmp/err"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf 'PROJECT_DATA\n' | cmp - "$rel_proj/btk/stats.jsonl" || fail_line "$LINENO"
(cd "$rel_proj" && env -u HOME XDG_DATA_HOME=. "$btk_bin" stats --reset) >"$tmp/out" 2>"$tmp/err"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"
printf 'PROJECT_DATA\n' | cmp - "$rel_proj/btk/stats.jsonl" || fail_line "$LINENO"
(cd "$rel_proj" && HOME="$rel_home" XDG_DATA_HOME=. "$btk_bin" printf 'rel-ok\n') >"$tmp/out" 2>"$tmp/err"
printf 'PROJECT_DATA\n' | cmp - "$rel_proj/btk/stats.jsonl" || fail_line "$LINENO"
[[ -f "$rel_home/.local/share/btk/stats.jsonl" ]] || fail_line "$LINENO"

# 15. FIFO / non-regular stats.jsonl & stats.lock regression: must NEVER hang or alter exit code.
run_with_timeout_2s() {
    if command -v timeout >/dev/null 2>&1; then
        timeout 2 "$@"
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c '
import subprocess, sys
try:
    p = subprocess.run(sys.argv[1:], timeout=2.0)
    sys.exit(p.returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)
' "$@"
    else
        "$@"
    fi
}

fifo_data="$tmp/stats_fifo"
mkdir -p "$fifo_data/btk"
mkfifo "$fifo_data/btk/stats.jsonl"
rc=0
(XDG_DATA_HOME="$fifo_data" XDG_CONFIG_HOME="$stats_cfg" run_with_timeout_2s "$btk_bin" sh -c 'echo hello; exit 17') >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 17 ]] || fail_line "$LINENO"
printf 'hello\n' | cmp - "$tmp/out" || fail_line "$LINENO"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"

fifo_lock_data="$tmp/stats_fifo_lock"
mkdir -p "$fifo_lock_data/btk"
mkfifo "$fifo_lock_data/btk/stats.lock"
rc=0
(XDG_DATA_HOME="$fifo_lock_data" XDG_CONFIG_HOME="$stats_cfg" run_with_timeout_2s "$btk_bin" sh -c 'echo lockfifo; exit 19') >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 19 ]] || fail_line "$LINENO"
printf 'lockfifo\n' | cmp - "$tmp/out" || fail_line "$LINENO"
[[ ! -s "$tmp/err" && ! -e "$fifo_lock_data/btk/stats.jsonl" ]] || fail_line "$LINENO"

dir_as_file_data="$tmp/stats_dir_as_file"
mkdir -p "$dir_as_file_data/btk/stats.jsonl"
rc=0
(XDG_DATA_HOME="$dir_as_file_data" XDG_CONFIG_HOME="$stats_cfg" run_with_timeout_2s "$btk_bin" sh -c 'echo dirfile; exit 23') >"$tmp/out" 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 23 ]] || fail_line "$LINENO"
printf 'dirfile\n' | cmp - "$tmp/out" || fail_line "$LINENO"
[[ ! -s "$tmp/err" ]] || fail_line "$LINENO"

# 16. Concurrent 20-writer rotation bound regression: with 200 bytes remaining before 5 MiB and a
# symlinked stats.jsonl.1, synchronized concurrent writers must NEVER push stats.jsonl past 5 MiB.
conc_bound_data="$tmp/stats_conc_bound"
mkdir -p "$conc_bound_data/btk"
conc_victim="$tmp/stats_conc_victim.txt"
printf 'CONC_VICTIM\n' >"$conc_victim"
dd if=/dev/zero bs=1024 count=5119 of="$conc_bound_data/btk/stats.jsonl" 2>/dev/null
dd if=/dev/zero bs=1 count=824 >>"$conc_bound_data/btk/stats.jsonl" 2>/dev/null
# Exact size: 5119*1024 + 824 = 5,242,680 bytes (200 bytes remaining before 5,242,880).
[[ "$(byte_size "$conc_bound_data/btk/stats.jsonl")" -eq 5242680 ]] || fail_line "$LINENO"
ln -s "$conc_victim" "$conc_bound_data/btk/stats.jsonl.1"
cb_pids=()
for idx in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    XDG_DATA_HOME="$conc_bound_data" XDG_CONFIG_HOME="$stats_cfg" "$btk_bin" printf 'cb\n' >/dev/null 2>"$tmp/cb_err_$idx" &
    cb_pids+=($!)
done
for pid in "${cb_pids[@]}"; do
    wait "$pid" || fail_line "$LINENO"
done
final_conc_sz="$(byte_size "$conc_bound_data/btk/stats.jsonl")"
[[ "$final_conc_sz" -le 5242880 ]] || fail_line "$LINENO"
printf 'CONC_VICTIM\n' | cmp - "$conc_victim" || fail_line "$LINENO"

echo 'PASS btk stats (recording, 0700/0600, opt-out, config, symlinks, concurrency, --since, --json, expansion, --reset, privacy allowlists, SIGXFSZ, bounded rotation, relative XDG, FIFO non-blocking, concurrent 5MiB bound) and BTK_NO_REWRITE=1'

tests/differential/run_conformance.sh

if command -v python3 >/dev/null 2>&1; then
    PYTHONDONTWRITEBYTECODE=1 python3 scripts/bench.py --self-test
fi
