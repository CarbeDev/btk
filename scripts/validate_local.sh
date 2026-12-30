#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

export LC_ALL=C
unset RIPGREP_CONFIG_PATH GREP_OPTIONS TIME_STYLE QUOTING_STYLE CLICOLOR_FORCE

ROOT="$(pwd)"
REPORT_PATH="${1:-$ROOT/build/local-validation-report.md}"
case "$REPORT_PATH" in
    /*) ;;
    *) REPORT_PATH="$ROOT/$REPORT_PATH" ;;
esac

mkdir -p "$(dirname "$REPORT_PATH")"
WORK="$(mktemp -d)"
trap 'chmod -R u+rwx "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT

byte_size() {
    wc -c <"$1" | tr -d '[:space:]'
}

first_line() {
    local out
    if out="$("$@" 2>&1)"; then
        printf '%s\n' "$out" | head -n 1
    else
        echo "unavailable"
    fi
}

# --- 1. Host & tool version collection ---
OS_NAME="$(uname -s)"
ARCH_NAME="$(uname -m)"
KERNEL_VER="$(uname -r)"
TIMESTAMP_UTC="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
GIT_HEAD="$(git rev-parse --short=12 HEAD 2>/dev/null || echo unknown)"
GIT_BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"

OS_PRETTY="$OS_NAME $KERNEL_VER"
CPU_MODEL="unknown"
CPU_CORES="unknown"
RAM_INFO="unknown"

if [[ "$OS_NAME" == "Linux" ]]; then
    if [[ -f /etc/os-release ]]; then
        OS_PRETTY="$(awk -F= '/^PRETTY_NAME=/ { gsub(/"/, "", $2); print $2; exit }' /etc/os-release)"
    fi
    if [[ -f /proc/cpuinfo ]]; then
        CPU_MODEL="$(awk -F': ' '/^model name/ { print $2; exit }' /proc/cpuinfo)"
        CPU_CORES="$(grep -c '^processor' /proc/cpuinfo || echo unknown)"
    fi
    if [[ -f /proc/meminfo ]]; then
        RAM_INFO="$(awk '/^MemTotal:/ { printf "%.2f GiB", $2 / (1024 * 1024); exit }' /proc/meminfo)"
    fi
elif [[ "$OS_NAME" == "Darwin" ]]; then
    OS_PRETTY="$(sw_vers -productName 2>/dev/null || echo macOS) $(sw_vers -productVersion 2>/dev/null || true) ($(sw_vers -buildVersion 2>/dev/null || true))"
    CPU_MODEL="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo Apple Silicon)"
    CPU_CORES="$(sysctl -n hw.ncpu 2>/dev/null || echo unknown)"
    mem_bytes="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
    if [[ "$mem_bytes" -gt 0 ]] 2>/dev/null; then
        RAM_INFO="$(awk -v b="$mem_bytes" 'BEGIN { printf "%.2f GiB", b / (1024 * 1024 * 1024) }')"
    fi
fi

BASH_VER="$(first_line bash --version)"
CLANG_VER="$(first_line clang --version)"
GIT_VER="$(first_line git --version)"
RG_VER="$(first_line rg --version)"
GREP_VER="$(first_line grep --version)"
LS_VER="$(first_line ls --version)"
if [[ "$LS_VER" == "unavailable" ]]; then
    LS_VER="BSD ls (no --version)"
fi
FIND_VER="$(first_line find --version)"
if [[ "$FIND_VER" == "unavailable" ]]; then
    FIND_VER="BSD find (no --version)"
fi
PY_VER="$(first_line python3 --version)"

OVERALL_RC=0

# --- 2. Build ---
BUILD_STATUS="PASS"
if scripts/build.sh >"$WORK/build.log" 2>&1; then
    BUILD_STATUS="PASS"
else
    BUILD_STATUS="FAIL"
    OVERALL_RC=1
fi

BLOOD_VER="unavailable"
if [[ -x "$ROOT/.toolchain/blood" ]]; then
    BLOOD_VER="$(first_line "$ROOT/.toolchain/blood" --version)"
fi
BTK_VER="unavailable"
BTK_BYTES="n/a"
if [[ -x "$ROOT/build/btk" ]]; then
    BTK_VER="$(first_line "$ROOT/build/btk" --version)"
    BTK_BYTES="$(byte_size "$ROOT/build/btk")"
fi

# --- 3. Full Test Suite (unit + black-box CLI + 3-way differential conformance) ---
TEST_STATUS="SKIPPED"
UNIT_LINE="not run"
CLI_PASS_COUNT="0"
CONF_SUMMARY_LINE="not run"
CONF_TABLE_FILE="$WORK/conf_table.txt"
: >"$CONF_TABLE_FILE"

if [[ "$BUILD_STATUS" == "PASS" ]]; then
    if scripts/test.sh >"$WORK/test.log" 2>&1; then
        TEST_STATUS="PASS"
    else
        TEST_STATUS="FAIL"
        OVERALL_RC=1
    fi
    UNIT_LINE="$(grep -E '^ok listed=' "$WORK/test.log" | tail -n 1 || echo "no unit summary found")"
    CLI_PASS_COUNT="$(grep -cE '^PASS ' "$WORK/test.log" || true)"
    CONF_SUMMARY_LINE="$(grep -E '^SUMMARY:' "$WORK/test.log" | tail -n 1 || echo "no conformance summary found")"
    awk '/^PER-COMMAND SUMMARY:/ { flag=1 } /^SUMMARY:/ { flag=0 } flag { print }' "$WORK/test.log" >"$CONF_TABLE_FILE" || true
fi

RTK_VER="BLOCKED"
RTK_BYTES="n/a"
if [[ -x "$ROOT/.toolchain/rtk-oss/rtk" ]]; then
    RTK_VER="$(RTK_TELEMETRY_DISABLED=1 first_line "$ROOT/.toolchain/rtk-oss/rtk" --version)"
    RTK_BYTES="$(byte_size "$ROOT/.toolchain/rtk-oss/rtk")"
fi

# --- 4. Live Host Filter Compression vs. Passthrough Probe ---
PROBE_STATUS="SKIPPED"
PROBE_TABLE_FILE="$WORK/probe_table.md"
: >"$PROBE_TABLE_FILE"

probe_case() {
    local label="$1" expect="$2" cwd="$3"
    shift 3
    local raw_out="$WORK/p_raw.out" raw_err="$WORK/p_raw.err"
    local btk_out="$WORK/p_btk.out" btk_err="$WORK/p_btk.err"
    local raw_rc=0 btk_rc=0

    (cd "$cwd" && "$@") >"$raw_out" 2>"$raw_err" || raw_rc=$?
    (cd "$cwd" && "$ROOT/build/btk" "$@") >"$btk_out" 2>"$btk_err" || btk_rc=$?

    local raw_b btk_b behavior status_txt
    raw_b="$(byte_size "$raw_out")"
    btk_b="$(byte_size "$btk_out")"

    if [[ "$btk_rc" -ne "$raw_rc" ]]; then
        behavior="EXIT MISMATCH (raw=$raw_rc, btk=$btk_rc)"
        status_txt="FAIL"
        PROBE_STATUS="FAIL"
        OVERALL_RC=1
    elif [[ "$expect" == "PASSTHROUGH_JSON" ]]; then
        sed -E 's/"nanos":[0-9]+/"nanos":0/g; s/"human":"[0-9.]+s"/"human":"0s"/g' "$raw_out" | sort >"$WORK/p_raw.norm"
        sed -E 's/"nanos":[0-9]+/"nanos":0/g; s/"human":"[0-9.]+s"/"human":"0s"/g' "$btk_out" | sort >"$WORK/p_btk.norm"
        if cmp -s "$WORK/p_raw.norm" "$WORK/p_btk.norm" && cmp -s "$raw_err" "$btk_err"; then
            behavior="PASSTHROUGH (NDJSON match)"
            status_txt="PASS"
        else
            behavior="PASSTHROUGH (NDJSON mismatch)"
            status_txt="FAIL (NDJSON differed)"
            PROBE_STATUS="FAIL"
            OVERALL_RC=1
        fi
    elif [[ "$btk_b" -lt "$raw_b" ]]; then
        local pct
        pct="$(awk -v r="$raw_b" -v b="$btk_b" 'BEGIN { if (r > 0) printf "%.1f%%", (1 - b/r) * 100; else print "0.0%" }')"
        behavior="COMPRESSED (-$pct)"
        if [[ "$expect" == "COMPRESS" ]]; then
            status_txt="PASS"
        else
            status_txt="FAIL (expected passthrough)"
            PROBE_STATUS="FAIL"
            OVERALL_RC=1
        fi
    else
        if cmp -s "$raw_out" "$btk_out" && cmp -s "$raw_err" "$btk_err"; then
            behavior="PASSTHROUGH (exact bytes)"
        else
            behavior="PASSTHROUGH (non-identical)"
        fi
        if [[ "$expect" == "PASSTHROUGH" ]]; then
            if [[ "$behavior" != "PASSTHROUGH (exact bytes)" ]]; then
                status_txt="FAIL (bytes differed)"
                PROBE_STATUS="FAIL"
                OVERALL_RC=1
            else
                status_txt="PASS"
            fi
        else
            status_txt="FAIL (expected compression)"
            PROBE_STATUS="FAIL"
            OVERALL_RC=1
        fi
    fi

    printf '| `%s` | %s | %s | %s | %s |\n' "$label" "$raw_b" "$btk_b" "$behavior" "$status_txt" >>"$PROBE_TABLE_FILE"
}

if [[ "$BUILD_STATUS" == "PASS" ]]; then
    PROBE_STATUS="PASS"
    PDIR="$WORK/probe"
    mkdir -p "$PDIR/repo/src/sub" "$PDIR/tree/src/alpha" "$PDIR/tree/src/beta" "$PDIR/lsdir"

    # Isolated git repo for status / diff / log probes
    (
        export HOME="$WORK/probe_home"
        export GIT_CONFIG_NOSYSTEM=1
        export GIT_CONFIG_GLOBAL=/dev/null
        export GIT_AUTHOR_NAME="Probe User"
        export GIT_AUTHOR_EMAIL="probe@example.com"
        export GIT_COMMITTER_NAME="Probe User"
        export GIT_COMMITTER_EMAIL="probe@example.com"
        mkdir -p "$HOME"
        git -C "$PDIR/repo" init -q -b main
        git -C "$PDIR/repo" config user.name "Probe User"
        git -C "$PDIR/repo" config user.email "probe@example.com"
        printf 'line 1\nline 2\nline 3\nline 4\nline 5\nline 6\nline 7\n' >"$PDIR/repo/src/app.blood"
        git -C "$PDIR/repo" add .
        for c in 1 2 3 4 5 6 7 8 9 10; do
            printf 'rev %s\n' "$c" >>"$PDIR/repo/src/history.txt"
            git -C "$PDIR/repo" add src/history.txt
            GIT_AUTHOR_DATE="2026-12-0${c}T10:00:00+00:00" GIT_COMMITTER_DATE="2026-12-0${c}T10:00:00+00:00" \
                git -C "$PDIR/repo" commit -q -m "commit #$c" 2>/dev/null || \
                GIT_AUTHOR_DATE="2026-12-10T10:00:00+00:00" GIT_COMMITTER_DATE="2026-12-10T10:00:00+00:00" \
                git -C "$PDIR/repo" commit -q -m "commit #$c"
        done
        printf 'line 1\nline 2\nline 3\nline 4 changed\nline 5\nline 6\nline 7\n' >"$PDIR/repo/src/app.blood"
        printf 'untracked\n' >"$PDIR/repo/src/new_file.blood"
    )

    # ls & search & find probe dirs
    for i in 1 2 3 4 5 6 7 8 9 10; do
        printf 'payload %s\n' "$i" >"$PDIR/lsdir/file_${i}.txt"
        printf 'alpha needle %s\nother\nbeta needle %s\n' "$i" "$i" >"$PDIR/tree/src/alpha/a_${i}.txt"
        printf 'gamma needle %s\ndelta needle %s\n' "$i" "$i" >"$PDIR/tree/src/beta/b_${i}.txt"
    done
    ln -s file_1.txt "$PDIR/lsdir/link_1"

    probe_case "git status"            COMPRESS         "$PDIR/repo"  git status
    probe_case "git diff"              COMPRESS         "$PDIR/repo"  git diff
    probe_case "git log -n 10"         COMPRESS         "$PDIR/repo"  git log -n 10
    probe_case "ls -la"                COMPRESS         "$PDIR/lsdir" ls -la
    probe_case "ls -lh"                COMPRESS         "$PDIR/lsdir" ls -lh
    probe_case "ls -lF"                COMPRESS         "$PDIR/lsdir" ls -lF
    probe_case "find . -type f"        COMPRESS         "$PDIR/tree"  find . -type f
    probe_case "grep -rn needle src"   COMPRESS         "$PDIR/tree"  grep -rn needle src
    probe_case "rg -n needle src"      COMPRESS         "$PDIR/tree"  rg -n needle src
    probe_case "git status --porcelain" PASSTHROUGH     "$PDIR/repo"  git status --porcelain
    probe_case "ls -i"                 PASSTHROUGH      "$PDIR/lsdir" ls -i
    probe_case "find . -maxdepth 1 -print0" PASSTHROUGH "$PDIR/tree"  find . -maxdepth 1 -print0
    probe_case "rg --json needle src"  PASSTHROUGH_JSON "$PDIR/tree"  rg --json needle src

    if [[ "$OS_NAME" == "Darwin" ]] && command -v xattr >/dev/null 2>&1; then
        mkdir -p "$PDIR/ls_xattr"
        printf 'xattr file\n' >"$PDIR/ls_xattr/tagged.txt"
        xattr -w com.btk.validation 1 "$PDIR/ls_xattr/tagged.txt"
        probe_case "ls -l (macOS @ xattr)" PASSTHROUGH "$PDIR/ls_xattr" ls -l
    fi
fi

# --- 5. Short Benchmark Pass ---
BENCH_STATUS="SKIPPED"
BENCH_MD="$WORK/bench.md"
: >"$BENCH_MD"

if [[ "$BUILD_STATUS" == "PASS" ]]; then
    if scripts/bench.sh --quick --markdown "$BENCH_MD" >"$WORK/bench.log" 2>&1; then
        BENCH_STATUS="PASS"
    else
        BENCH_STATUS="FAIL"
        OVERALL_RC=1
    fi
fi

# --- 6. Consolidate Markdown Report ---
OVERALL_LABEL="PASS"
if [[ "$OVERALL_RC" -ne 0 ]]; then
    OVERALL_LABEL="FAIL"
fi

{
    echo "# BTK Local Validation Report"
    echo ""
    echo "- **Overall status**: **$OVERALL_LABEL**"
    echo "- **Timestamp (UTC)**: \`$TIMESTAMP_UTC\`"
    echo "- **Git branch / commit**: \`$GIT_BRANCH\` @ \`$GIT_HEAD\`"
    echo "- **Host OS / Kernel / Arch**: $OS_PRETTY (\`$OS_NAME $KERNEL_VER $ARCH_NAME\`)"
    echo "- **CPU / RAM**: $CPU_MODEL ($CPU_CORES cores), $RAM_INFO"
    echo ""
    echo "## Tool Versions & Binary Sizes"
    echo ""
    echo "| Component | Version / Info |"
    echo "| --- | --- |"
    echo "| Blood compiler | \`$BLOOD_VER\` |"
    echo "| BTK | \`$BTK_VER\` (binary: $BTK_BYTES bytes) |"
    echo "| RTK reference (\`rtk-oss\`, Apache-2.0) | \`$RTK_VER\` (binary: $RTK_BYTES bytes) |"
    echo "| \`bash\` | \`$BASH_VER\` |"
    echo "| \`clang\` | \`$CLANG_VER\` |"
    echo "| \`git\` | \`$GIT_VER\` |"
    echo "| \`rg\` | \`$RG_VER\` |"
    echo "| \`grep\` | \`$GREP_VER\` |"
    echo "| \`ls\` | \`$LS_VER\` |"
    echo "| \`find\` | \`$FIND_VER\` |"
    echo "| \`python3\` | \`$PY_VER\` |"
    echo ""
    echo "## Stage Summary"
    echo ""
    echo "| Stage | Status | Details |"
    echo "| --- | --- | --- |"
    echo "| Build (\`scripts/build.sh\`) | **$BUILD_STATUS** | \`check\`, \`lint\`, \`build -o build/btk\` |"
    echo "| Test suite (\`scripts/test.sh\`) | **$TEST_STATUS** | Unit: \`$UNIT_LINE\`; CLI PASS lines: $CLI_PASS_COUNT |"
    echo "| 3-way Conformance | **$TEST_STATUS** | \`$CONF_SUMMARY_LINE\` |"
    echo "| Filter Compression / Passthrough Probe | **$PROBE_STATUS** | Measured live on this host (table below) |"
    echo "| Short Benchmark Pass (\`scripts/bench.sh --quick\`) | **$BENCH_STATUS** | Warm-up=1, Samples=5, randomized order |"
    echo ""
    if [[ -s "$CONF_TABLE_FILE" ]]; then
        echo "### Conformance Per-Command Summary"
        echo ""
        echo '```text'
        cat "$CONF_TABLE_FILE"
        echo "$CONF_SUMMARY_LINE"
        echo '```'
        echo ""
    fi
    echo "## Host Filter Compression vs. Passthrough Matrix"
    echo ""
    echo "| Command | Raw Bytes | BTK Bytes | Observed Behavior | Check |"
    echo "| --- | ---: | ---: | --- | --- |"
    cat "$PROBE_TABLE_FILE"
    echo ""
    echo "## Short Benchmark Pass"
    echo ""
    if [[ -s "$BENCH_MD" ]]; then
        cat "$BENCH_MD"
        echo ""
    else
        echo "_Benchmark output unavailable (see failure logs)._"
        echo ""
    fi
    echo "> **Disclaimer**: Output-token reduction measures command stdout size/token reduction only and is **not** equivalent to end-to-end API cost reduction."
    echo ""
    if [[ "$BUILD_STATUS" == "FAIL" ]]; then
        echo "## Build Failure Log"
        echo '```text'
        tail -n 80 "$WORK/build.log"
        echo '```'
    fi
    if [[ "$TEST_STATUS" == "FAIL" ]]; then
        echo "## Test Failure Log (tail)"
        echo '```text'
        tail -n 100 "$WORK/test.log"
        echo '```'
    fi
    if [[ "$BENCH_STATUS" == "FAIL" ]]; then
        echo "## Benchmark Failure Log"
        echo '```text'
        tail -n 80 "$WORK/bench.log"
        echo '```'
    fi
} >"$REPORT_PATH"

echo "=== BTK Local Validation Summary ($OVERALL_LABEL) ==="
echo "Host:        $OS_PRETTY ($ARCH_NAME)"
echo "Build:       $BUILD_STATUS ($BLOOD_VER -> $BTK_VER, $BTK_BYTES bytes)"
echo "Tests:       $TEST_STATUS ($UNIT_LINE)"
echo "Conformance: $CONF_SUMMARY_LINE"
echo "Host probe:  $PROBE_STATUS"
echo "Bench quick: $BENCH_STATUS"
echo "Report:      $REPORT_PATH"

exit "$OVERALL_RC"
