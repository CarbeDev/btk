#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BTK="$ROOT/build/btk"
RTK="$ROOT/.toolchain/rtk-oss/rtk"

# shellcheck source=../fixtures/conformance_helpers.sh
source "$ROOT/tests/fixtures/conformance_helpers.sh"

if [[ ! -x "$BTK" ]]; then
    echo "FAIL: $BTK not found; run scripts/build.sh first" >&2
    exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fixture_git_env "$WORK"

RTK_AVAILABLE=0
RTK_VERSION="BLOCKED"
if "$ROOT/scripts/bootstrap_rtk_oss.sh" >"$WORK/rtk_bootstrap.log" 2>&1 && [[ -x "$RTK" ]]; then
    RTK_VERSION="$("$RTK" --version 2>/dev/null || echo "unknown")"
    RTK_AVAILABLE=1
else
    echo "NOTE: rtk-oss unavailable; RTK differential columns will be marked BLOCKED" >&2
    cat "$WORK/rtk_bootstrap.log" >&2 || true
fi

RAW_PASS=0 RAW_FAIL=0
RTK_PASS=0 RTK_FAIL=0 RTK_UNSUP=0 RTK_BLOCKED=0
BTK_PASS=0 BTK_FAIL=0

record_status() {
    local impl="$1" st="$2"
    case "$impl:$st" in
        raw:PASS) RAW_PASS=$((RAW_PASS + 1)) ;;
        raw:FAIL) RAW_FAIL=$((RAW_FAIL + 1)) ;;
        rtk:PASS) RTK_PASS=$((RTK_PASS + 1)) ;;
        rtk:FAIL) RTK_FAIL=$((RTK_FAIL + 1)) ;;
        rtk:UNSUPPORTED) RTK_UNSUP=$((RTK_UNSUP + 1)) ;;
        rtk:BLOCKED) RTK_BLOCKED=$((RTK_BLOCKED + 1)) ;;
        btk:PASS) BTK_PASS=$((BTK_PASS + 1)) ;;
        btk:FAIL) BTK_FAIL=$((BTK_FAIL + 1)) ;;
    esac
}

run_capture() {
    local cwd="$1" out_file="$2" err_file="$3" rc_file="$4"
    shift 4
    local rc=0
    (cd "$cwd" && "$@") >"$out_file" 2>"$err_file" || rc=$?
    printf '%s' "$rc" >"$rc_file"
}

byte_size() {
    wc -c <"$1" | tr -d ' '
}

print_header() {
    echo "=== BTK M1 3-Way Differential Conformance ==="
    echo "raw: $(git --version)"
    echo "rtk-oss (Apache-2.0): $RTK_VERSION"
    echo "btk: $("$BTK" --version)"
    printf "%-24s %-8s %-12s %-8s %s\n" "CASE" "RAW" "RTK-OSS" "BTK" "BYTES (raw -> btk)"
    printf "%-24s %-8s %-12s %-8s %s\n" "------------------------" "--------" "------------" "--------" "------------------"
}

# Runs one differential case in a fresh isolated repo created by `$setup_fn`.
# `$check_fn <impl> <repo> <rc> <out> <err> <raw_out> <raw_err>` returns 0 (PASS) or 1 (FAIL).
# If `$rtk_mode` is "UNSUPPORTED", RTK is reported UNSUPPORTED without invocation.
run_case() {
    local id="$1" setup_fn="$2" check_fn="$3" rtk_mode="$4"
    shift 4
    local case_dir="$WORK/$id"
    local repo="$case_dir/repo"
    mkdir -p "$case_dir"
    "$setup_fn" "$repo"

    run_capture "$repo" "$case_dir/raw.out" "$case_dir/raw.err" "$case_dir/raw.rc" "$@"
    local raw_rc raw_st="FAIL"
    raw_rc="$(cat "$case_dir/raw.rc")"
    if "$check_fn" raw "$repo" "$raw_rc" "$case_dir/raw.out" "$case_dir/raw.err" "$case_dir/raw.out" "$case_dir/raw.err"; then
        raw_st="PASS"
    fi
    record_status raw "$raw_st"

    local rtk_st="BLOCKED"
    if [[ "$rtk_mode" == "UNSUPPORTED" || "$rtk_mode" == "BYPASS" ]]; then
        rtk_st="UNSUPPORTED"
    elif [[ "$RTK_AVAILABLE" -eq 1 ]]; then
        run_capture "$repo" "$case_dir/rtk.out" "$case_dir/rtk.err" "$case_dir/rtk.rc" "$RTK" "$@"
        local rtk_rc
        rtk_rc="$(cat "$case_dir/rtk.rc")"
        if "$check_fn" rtk "$repo" "$rtk_rc" "$case_dir/rtk.out" "$case_dir/rtk.err" "$case_dir/raw.out" "$case_dir/raw.err"; then
            rtk_st="PASS"
        else
            rtk_st="FAIL"
        fi
    fi
    record_status rtk "$rtk_st"

    local btk_cmd=("$BTK" "$@")
    if [[ "$rtk_mode" == "BYPASS" ]]; then
        btk_cmd=("$BTK" bypass "$@")
    fi
    run_capture "$repo" "$case_dir/btk.out" "$case_dir/btk.err" "$case_dir/btk.rc" "${btk_cmd[@]}"
    local btk_rc btk_st="FAIL"
    btk_rc="$(cat "$case_dir/btk.rc")"
    if "$check_fn" btk "$repo" "$btk_rc" "$case_dir/btk.out" "$case_dir/btk.err" "$case_dir/raw.out" "$case_dir/raw.err"; then
        btk_st="PASS"
    fi
    record_status btk "$btk_st"

    local raw_sz btk_sz
    raw_sz="$(byte_size "$case_dir/raw.out")"
    btk_sz="$(byte_size "$case_dir/btk.out")"
    printf "%-24s %-8s %-12s %-8s %s -> %s\n" "$id" "$raw_st" "$rtk_st" "$btk_st" "$raw_sz" "$btk_sz"
    if [[ "$btk_st" == "FAIL" || "$raw_st" == "FAIL" ]]; then
        echo "  DETAIL [$id] raw_rc=$raw_rc btk_rc=$btk_rc" >&2
        echo "  RAW STDOUT:" >&2; sed 's/^/    /' "$case_dir/raw.out" >&2
        echo "  RAW STDERR:" >&2; sed 's/^/    /' "$case_dir/raw.err" >&2
        echo "  BTK STDOUT:" >&2; sed 's/^/    /' "$case_dir/btk.out" >&2
        echo "  BTK STDERR:" >&2; sed 's/^/    /' "$case_dir/btk.err" >&2
    fi
}

# --- Semantic fact checkers ---

check_status_clean() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -q "main" "$out" || return 1
    grep -qiE "clean|nothing to commit" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_status_dirty() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -q "main" "$out" || return 1
    grep -q "staged.txt" "$out" || return 1
    grep -q "alpha.txt" "$out" || return 1
    grep -q "untracked.txt" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_status_detached() {
    local impl="$1" repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    local sha
    sha="$(git -C "$repo" rev-parse --short=7 HEAD)"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -qi "detached" "$out" || return 1
    grep -q "$sha" "$out" || return 1
    grep -q "alpha.txt" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_status_conflict() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -q "main" "$out" || return 1
    # Assert conflict state independently of the neutral filename `shared.txt`.
    grep -qiE "unmerged|unresolved conflict|merge in progress|both modified|[[:space:]]*UU[[:space:]]" "$out" || return 1
    grep -q "shared.txt" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_status_porcelain() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -q " M alpha.txt" "$out" || return 1
    grep -q "A  staged.txt" "$out" || return 1
    grep -q "?? untracked.txt" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_out" "$out" || return 1
    fi
}

check_status_non_repo() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" _raw_out="$6" raw_err="$7"
    [[ "$rc" -eq 128 && ! -s "$out" && -s "$err" ]] || return 1
    grep -qi "not a git repository" "$err" || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_err" "$err" || return 1
    fi
}

check_diff_modified() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -q "alpha.txt" "$out" || return 1
    grep -q "@@" "$out" || return 1
    grep -q -- "-line 4" "$out" || return 1
    grep -q -- "+line 4 modified" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_diff_add_del() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -q "added.txt" "$out" || return 1
    grep -q "beta.txt" "$out" || return 1
    grep -q "alpha.txt" "$out" || return 1
    grep -q -- "+added line" "$out" || return 1
    grep -q -- "-beta original" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_diff_name_only() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -q "alpha.txt" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_out" "$out" || return 1
    fi
}

check_diff_empty() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "raw" || "$impl" == "btk" ]]; then
        [[ ! -s "$out" ]] || return 1
        cmp -s "$raw_out" "$out" || return 1
    else
        # Verify reference implementation also emits no diff content (empty or whitespace-only).
        [[ -z "$(tr -d '[:space:]' <"$out")" ]] || return 1
    fi
}

check_diff_invalid_ref() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" _raw_out="$6" raw_err="$7"
    [[ "$rc" -eq 128 && ! -s "$out" && -s "$err" ]] || return 1
    grep -q "nonexistent-ref" "$err" || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_err" "$err" || return 1
    fi
}

check_log_multi() {
    local impl="$1" repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    local s1 s2 s3
    s1="$(git -C "$repo" rev-parse --short=7 HEAD)"
    s2="$(git -C "$repo" rev-parse --short=7 HEAD~1)"
    s3="$(git -C "$repo" rev-parse --short=7 HEAD~2)"
    grep -q "$s1" "$out" && grep -q "$s2" "$out" && grep -q "$s3" "$out" || return 1
    grep -q "Fix beta edge case" "$out" || return 1
    grep -q "Add alpha feature" "$out" || return 1
    grep -q "Initial commit" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_log_n2() {
    local impl="$1" repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    local s1 s2
    s1="$(git -C "$repo" rev-parse --short=7 HEAD)"
    s2="$(git -C "$repo" rev-parse --short=7 HEAD~1)"
    grep -q "$s1" "$out" && grep -q "$s2" "$out" || return 1
    grep -q "Fix beta edge case" "$out" || return 1
    grep -q "Add alpha feature" "$out" || return 1
    ! grep -q "Initial commit" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_log_oneline() {
    local impl="$1" repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    local s1
    s1="$(git -C "$repo" rev-parse --short=7 HEAD)"
    grep -q "$s1" "$out" || return 1
    grep -q "Fix beta edge case" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_out" "$out" || return 1
    fi
}

check_log_format() {
    local impl="$1" repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    local full1
    full1="$(git -C "$repo" rev-parse HEAD)"
    grep -q "$full1" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_out" "$out" || return 1
    fi
}

check_log_unborn() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" _raw_out="$6" raw_err="$7"
    [[ "$rc" -eq 128 && ! -s "$out" && -s "$err" ]] || return 1
    grep -qi "does not have any commits yet" "$err" || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_err" "$err" || return 1
    fi
}

check_bypass_status() {
    local impl="$1" _repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_out" "$out" || return 1
    fi
}

# Exactly-once execution verification for filtered path (status, diff, log).
run_exactly_once_case() {
    local id="filtered-exactly-once"
    local case_dir="$WORK/$id"
    local repo="$case_dir/repo"
    local spy_dir="$case_dir/spy"
    mkdir -p "$case_dir" "$spy_dir"
    fixture_dirty_repo "$repo"

    local real_git
    real_git="$(command -v git)"
    cat >"$spy_dir/git" <<EOF
#!/usr/bin/env bash
echo 1 >>"\$BTK_SPY_LOG"
exec "$real_git" "\$@"
EOF
    chmod +x "$spy_dir/git"

    local raw_st="PASS" btk_st="PASS" rtk_st="BLOCKED"
    local btk_counts="" rtk_counts=""
    for sub in status diff log; do
        : >"$case_dir/raw_${sub}.cnt"
        (cd "$repo" && BTK_SPY_LOG="$case_dir/raw_${sub}.cnt" "$spy_dir/git" "$sub" >/dev/null 2>&1) || raw_st="FAIL"
        [[ "$(wc -l <"$case_dir/raw_${sub}.cnt" | tr -d ' ')" -eq 1 ]] || raw_st="FAIL"

        : >"$case_dir/btk_${sub}.cnt"
        (cd "$repo" && BTK_SPY_LOG="$case_dir/btk_${sub}.cnt" "$BTK" "$spy_dir/git" "$sub" >"$case_dir/btk_${sub}.out" 2>"$case_dir/btk_${sub}.err") || btk_st="FAIL"
        local btk_n
        btk_n="$(wc -l <"$case_dir/btk_${sub}.cnt" | tr -d ' ')"
        btk_counts="${btk_counts:+${btk_counts}/}${btk_n}"
        [[ "$btk_n" -eq 1 && ! -s "$case_dir/btk_${sub}.err" ]] || btk_st="FAIL"
    done

    if [[ "$RTK_AVAILABLE" -eq 1 ]]; then
        rtk_st="PASS"
        for sub in status diff log; do
            : >"$case_dir/rtk_${sub}.cnt"
            (cd "$repo" && PATH="$spy_dir:$PATH" BTK_SPY_LOG="$case_dir/rtk_${sub}.cnt" "$RTK" git "$sub" >/dev/null 2>&1) || rtk_st="FAIL"
            local rtk_n
            rtk_n="$(wc -l <"$case_dir/rtk_${sub}.cnt" | tr -d ' ')"
            rtk_counts="${rtk_counts:+${rtk_counts}/}${rtk_n}"
            [[ "$rtk_n" -eq 1 ]] || rtk_st="FAIL"
        done
    else
        rtk_counts="n/a"
    fi

    record_status raw "$raw_st"
    record_status rtk "$rtk_st"
    record_status btk "$btk_st"
    printf "%-24s %-8s %-12s %-8s %s\n" "$id" "$raw_st" "$rtk_st" "$btk_st" "btk=$btk_counts rtk=$rtk_counts"
}

print_header

# git status cases
run_case "status-clean"     fixture_clean_repo         check_status_clean     RUN         git status
run_case "status-dirty"     fixture_dirty_repo         check_status_dirty     RUN         git status
run_case "status-detached"  fixture_detached_repo      check_status_detached  RUN         git status
run_case "status-conflict"  fixture_conflict_repo      check_status_conflict  RUN         git status
run_case "status-porcelain" fixture_dirty_repo         check_status_porcelain RUN         git status --porcelain
run_case "status-non-repo"  fixture_non_repo           check_status_non_repo  RUN         git status

# git diff cases
run_case "diff-modified"    fixture_diff_modified_repo check_diff_modified    RUN         git diff
run_case "diff-add-del"     fixture_diff_add_del_repo  check_diff_add_del     RUN         git diff HEAD
run_case "diff-name-only"   fixture_diff_modified_repo check_diff_name_only   RUN         git diff --name-only
run_case "diff-empty"       fixture_clean_repo         check_diff_empty       RUN         git diff
run_case "diff-invalid-ref" fixture_clean_repo         check_diff_invalid_ref RUN         git diff nonexistent-ref

# git log cases
run_case "log-multi"        fixture_log_repo           check_log_multi        RUN         git log
run_case "log-n2"           fixture_log_repo           check_log_n2           RUN         git log -n 2
run_case "log-oneline"      fixture_log_repo           check_log_oneline      RUN         git log --oneline
run_case "log-format"       fixture_log_repo           check_log_format       RUN         git log --format=%H
run_case "log-unborn"       fixture_unborn_repo        check_log_unborn       RUN         git log

# bypass & exactly-once cases
run_case "bypass-git-status" fixture_dirty_repo        check_bypass_status    BYPASS      git status
run_exactly_once_case

echo ""
echo "SUMMARY: raw(PASS=$RAW_PASS FAIL=$RAW_FAIL) rtk-oss(PASS=$RTK_PASS FAIL=$RTK_FAIL UNSUPPORTED=$RTK_UNSUP BLOCKED=$RTK_BLOCKED) btk(PASS=$BTK_PASS FAIL=$BTK_FAIL)"

if [[ "$RAW_FAIL" -ne 0 || "$BTK_FAIL" -ne 0 ]]; then
    echo "FAIL BTK conformance (raw_fail=$RAW_FAIL btk_fail=$BTK_FAIL)" >&2
    exit 1
fi
if [[ "$RTK_BLOCKED" -ne 0 ]]; then
    echo "PASS BTK conformance (btk=PASS, raw=PASS; rtk-oss reference BLOCKED=$RTK_BLOCKED FAIL=$RTK_FAIL UNSUPPORTED=$RTK_UNSUP)"
elif [[ "$RTK_FAIL" -ne 0 ]]; then
    echo "PASS BTK conformance (btk=PASS, raw=PASS; rtk-oss reference discrepancies: FAIL=$RTK_FAIL UNSUPPORTED=$RTK_UNSUP)"
else
    echo "PASS 3-way differential conformance (raw=PASS, rtk-oss=PASS, btk=PASS; rtk-oss UNSUPPORTED=$RTK_UNSUP)"
fi
