#!/usr/bin/env bash
set -u
cd "$(dirname "$0")/.."
REPO_ROOT="$PWD"
export LC_ALL=C
unset RIPGREP_CONFIG_PATH GREP_OPTIONS TIME_STYLE QUOTING_STYLE CLICOLOR_FORCE

repr_file() {
    python3 -c 'import sys; data = open(sys.argv[1], "rb").read(); print(repr(data[:400]))' "$1"
}

echo "=== DARWIN ENV & TOOL PROBE ==="
echo "uname: $(uname -a)"
echo "bash: $(bash --version | head -n 1)"
echo "git: $(git --version)"
echo "grep: $(grep --version 2>&1 | head -n 2 | tr '\n' ' ')"
echo "rg: $(rg --version | head -n 1)"
echo "awk: $(awk --version 2>&1 | head -n 1 || true)"
echo "TMPDIR: [${TMPDIR:-UNSET}]"

tmp=$(mktemp -d)
trap 'chmod -R u+rwx "$tmp" 2>/dev/null || true; rm -rf "$tmp"' EXIT
echo "mktemp -d: [$tmp]"

LS_HAS_LONG_SORT=0
if ls --sort=size "$tmp" >/dev/null 2>&1; then LS_HAS_LONG_SORT=1; fi
GREP_HAS_DEREF_REC=0
printf 'probe\n' >"$tmp/grep_cap.txt"
if grep --dereference-recursive -q probe "$tmp/grep_cap.txt" >/dev/null 2>&1; then GREP_HAS_DEREF_REC=1; fi
rm -f "$tmp/grep_cap.txt"
echo "LS_HAS_LONG_SORT=$LS_HAS_LONG_SORT GREP_HAS_DEREF_REC=$GREP_HAS_DEREF_REC"

echo "=== PROBE 1: grep & rg stdin / fd / -R / -r ==="
mkdir -p "$tmp/p1/dir_stdin" "$tmp/p1/dir_reg"
printf 'alpha\nmatch here\nomega\n' >"$tmp/p1/a.txt"
ln -s /dev/stdin "$tmp/p1/dir_stdin/in"
ln -s "$tmp/p1/a.txt" "$tmp/p1/dir_reg/link_a"
printf 'match real\n' >"$tmp/p1/dir_reg/real.txt"

probe_pipe() {
    local label="$1" input="$2"
    shift 2
    local rc=0
    printf '%s' "$input" | "$@" >"$tmp/p.out" 2>"$tmp/p.err" || rc=$?
    echo "PROBE [$label] rc=$rc out=$(repr_file "$tmp/p.out") err=$(repr_file "$tmp/p.err")"
}

stdin_payload=$'alpha\nmatch here\nomega\n'
for tool in grep rg; do
    probe_pipe "$tool implicit" "$stdin_payload" "$tool" match
    probe_pipe "btk $tool implicit" "$stdin_payload" build/btk "$tool" match
    probe_pipe "$tool -n -- match -" "$stdin_payload" "$tool" -n -- match -
    probe_pipe "btk $tool -n -- match -" "$stdin_payload" build/btk "$tool" -n -- match -
    probe_pipe "$tool -f -" $'match\n' "$tool" -f - "$tmp/p1/a.txt"
    probe_pipe "btk $tool -f -" $'match\n' build/btk "$tool" -f - "$tmp/p1/a.txt"
    probe_pipe "$tool --file=-" $'match\n' "$tool" --file=- "$tmp/p1/a.txt"
    probe_pipe "btk $tool --file=-" $'match\n' build/btk "$tool" --file=- "$tmp/p1/a.txt"
    for ap in /dev/stdin /dev/fd/0; do
        probe_pipe "$tool -nH $ap" "$stdin_payload" "$tool" -nH match "$ap"
        probe_pipe "btk $tool -nH $ap" "$stdin_payload" build/btk "$tool" -nH match "$ap"
    done
done

probe_pipe "grep -Rn dir_stdin" $'needle\n' grep -Rn needle "$tmp/p1/dir_stdin"
probe_pipe "btk grep -Rn dir_stdin" $'needle\n' build/btk grep -Rn needle "$tmp/p1/dir_stdin"
probe_pipe "grep -rn dir_stdin" $'needle\n' grep -rn needle "$tmp/p1/dir_stdin"
probe_pipe "btk grep -rn dir_stdin" $'needle\n' build/btk grep -rn needle "$tmp/p1/dir_stdin"
probe_pipe "grep -rn dir_reg" "" grep -rn match "$tmp/p1/dir_reg"
probe_pipe "grep -Rn dir_reg" "" grep -Rn match "$tmp/p1/dir_reg"
probe_pipe "grep -rn -O dir_reg" "" grep -rn -O match "$tmp/p1/dir_reg"
probe_pipe "grep -rn -p dir_reg" "" grep -rn -p match "$tmp/p1/dir_reg"
probe_pipe "grep -rn -S dir_reg" "" grep -rn -S match "$tmp/p1/dir_reg"

echo "=== PROBE 2: ls / find / perm denied / fd3 ==="
mkdir -p "$tmp/p2/sub" "$tmp/p2/empty" "$tmp/p2/nl" "$tmp/p2/perm/locked"
printf 'needle one\n' >"$tmp/p2/sub/café_日本語.txt"
printf 'needle lead\n' >"$tmp/p2/sub/ lead.txt"
printf 'needle dash\n' >"$tmp/p2/sub/-dash.txt"
printf 'needle space\n' >"$tmp/p2/sub/old file.txt"
ln -s "old file.txt" "$tmp/p2/sub/link space"
printf 'hi\n' >"$tmp/p2/nl/line1"$'\n'"line2.txt"
printf 'needle vis\n' >"$tmp/p2/perm/visible.txt"
chmod 000 "$tmp/p2/perm/locked"

probe_cmd() {
    local label="$1"
    shift
    local rc=0
    "$@" >"$tmp/p.out" 2>"$tmp/p.err" || rc=$?
    echo "PROBE [$label] rc=$rc out=$(repr_file "$tmp/p.out") err=$(repr_file "$tmp/p.err")"
}

probe_cmd "ls -la sub" ls -la "$tmp/p2/sub"
probe_cmd "btk ls -la sub" build/btk ls -la "$tmp/p2/sub"
probe_cmd "ls -lh sub" ls -lh "$tmp/p2/sub"
probe_cmd "btk ls -lh sub" build/btk ls -lh "$tmp/p2/sub"
probe_cmd "ls -l empty" ls -l "$tmp/p2/empty"
probe_cmd "ls -l nl" ls -l "$tmp/p2/nl"
probe_cmd "btk ls -l nl" build/btk ls -l "$tmp/p2/nl"
probe_cmd "ls -l locked" ls -l "$tmp/p2/perm/locked"
probe_cmd "find perm" find "$tmp/p2/perm"
probe_cmd "grep -rn perm (with match)" grep -rn needle "$tmp/p2/perm"
probe_cmd "grep -rn perm (no match)" grep -rn NOMATCH "$tmp/p2/perm"
probe_cmd "rg -n perm (with match)" rg -n needle "$tmp/p2/perm"
probe_cmd "rg -n perm (no match)" rg -n NOMATCH "$tmp/p2/perm"

printf '/dev/fd/3:1:hit one\n/dev/fd/3:2:hit two\n' >"$tmp/p2/fd3.txt"
rc=0; rg hit /dev/fd/3 3<"$tmp/p2/fd3.txt" >"$tmp/p.out" 2>"$tmp/p.err" || rc=$?
echo "PROBE [rg fd3] rc=$rc out=$(repr_file "$tmp/p.out") err=$(repr_file "$tmp/p.err")"
rc=0; build/btk rg hit /dev/fd/3 3<"$tmp/p2/fd3.txt" >"$tmp/p.out" 2>"$tmp/p.err" || rc=$?
echo "PROBE [btk rg fd3] rc=$rc out=$(repr_file "$tmp/p.out") err=$(repr_file "$tmp/p.err")"

echo "=== PROBE 3: Run scripts/test.sh sections independently with line trace ==="
python3 - "$REPO_ROOT" "$tmp" <<'PY'
import re, subprocess, sys
from pathlib import Path

repo = Path(sys.argv[1])
tmp = Path(sys.argv[2])
lines = (repo / "scripts/test.sh").read_text(encoding="utf-8").splitlines(True)

# Strip our 4-line Darwin diag hook and build/unit tests
out_lines = []
i = 0
while i < len(lines):
    ln = lines[i]
    if 'scripts/diag_macos.sh' in ln or 'BTK_MACOS_DIAG' in ln:
        # skip the if block
        while i < len(lines) and lines[i].strip() != 'fi':
            i += 1
        i += 1
        continue
    if ln.strip() in ('scripts/build.sh', 'BLOOD_NO_VERDICT_CACHE=1 .toolchain/blood test'):
        i += 1
        continue
    if ln.strip() == 'cd "$(dirname "$0")/.."':
        out_lines.append(f'cd "{repo}"\n')
        i += 1
        continue
    out_lines.append(ln)
    i += 1

full_src = "".join(out_lines)
# Run stock test.sh (up to first failure) with ERR trap
traced = full_src.replace(
    'set -euo pipefail\n',
    'set -euo pipefail\nset -E\ntrap \'echo "STOCK_ERR line=$LINENO rc=$? cmd=$BASH_COMMAND" >&2\' ERR\n',
    1,
)
p1 = tmp / "stock_traced.sh"
p1.write_text(traced, encoding="utf-8")
r1 = subprocess.run(["bash", str(p1)], cwd=str(repo), check=False)
print(f"--- stock_traced.sh exited {r1.returncode} ---", flush=True)

# Now also run sections 1b..4 individually (skipping section 1 if it failed)
m_setup = full_src.find("# --- M2 black-box CLI suites ---")
m_sec1 = full_src.find("# 1. Stdin preservation")
m_sec1b = full_src.find("# 1b. Host env guards")
m_sec1c = full_src.find("# 1c. Colon-containing paths")
m_sec1d = full_src.find("# 1d. Memory-budget regression")
m_sec2 = full_src.find("# 2. find side-effect actions")
m_sec3 = full_src.find("# 3. grep/rg exit 1")
m_sec4 = full_src.find("# 4. Unusual filenames")
m_conf = full_src.find("tests/differential/run_conformance.sh")

preamble = full_src[:m_setup]
m2_setup = full_src[m_setup:m_sec1]
# Remove M1 tests from preamble so sections run fast: keep up to expect_status() definition
m_m1_start = preamble.find("# Only the fixture explicitly invokes a shell.")
preamble_fast = preamble[:m_m1_start] + "\n" + m2_setup

sections = [
    ("sec1b_env_sort", full_src[m_sec1b:m_sec1c]),
    ("sec1c_colon_forged_fd3", full_src[m_sec1c:m_sec1d]),
    ("sec1d_mem_budget", full_src[m_sec1d:m_sec2]),
    ("sec2_find_actions", full_src[m_sec2:m_sec3]),
    ("sec3_nomatch_perm", full_src[m_sec3:m_sec4]),
    ("sec4_unusual_large", full_src[m_sec4:m_conf]),
]

for name, body in sections:
    script = preamble_fast.replace(
        'set -euo pipefail\n',
        f'set -euo pipefail\nset -E\ntrap \'echo "SEC_ERR [{name}] line=$LINENO rc=$? cmd=$BASH_COMMAND" >&2\' ERR\n',
        1,
    ) + "\n" + body
    sp = tmp / f"{name}.sh"
    sp.write_text(script, encoding="utf-8")
    res = subprocess.run(["bash", str(sp)], cwd=str(repo), check=False)
    print(f"--- section {name} exited {res.returncode} ---", flush=True)
PY

echo "=== PROBE 4: Run tests/differential/run_conformance.sh ==="
tests/differential/run_conformance.sh || echo "run_conformance.sh exited $?"

echo "=== PROBE 5: Run bench.py --self-test ==="
PYTHONDONTWRITEBYTECODE=1 python3 scripts/bench.py --self-test || echo "bench.py --self-test exited $?"

echo "=== PROBE 6: Run scripts/package_release.sh ==="
scripts/package_release.sh --out-dir "$tmp/pkg_out" || echo "package_release.sh exited $?"

echo "=== DARWIN DIAGNOSTIC COMPLETE ==="
