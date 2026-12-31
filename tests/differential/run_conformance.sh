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
trap 'chmod -R u+rwx "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT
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

# Per-command summary buckets (indexed arrays for Bash 3.2 compatibility on macOS).
CMD_GROUPS=("git-status" "git-diff" "git-log" "git-show" "git-grep" "ls" "find" "grep" "rg" "test" "meta")
GRP_RAW_PASS=(0 0 0 0 0 0 0 0 0 0 0)
GRP_RAW_FAIL=(0 0 0 0 0 0 0 0 0 0 0)
GRP_RTK_PASS=(0 0 0 0 0 0 0 0 0 0 0)
GRP_RTK_FAIL=(0 0 0 0 0 0 0 0 0 0 0)
GRP_RTK_UNSUP=(0 0 0 0 0 0 0 0 0 0 0)
GRP_RTK_BLOCKED=(0 0 0 0 0 0 0 0 0 0 0)
GRP_BTK_PASS=(0 0 0 0 0 0 0 0 0 0 0)
GRP_BTK_FAIL=(0 0 0 0 0 0 0 0 0 0 0)

group_index() {
    case "$1" in
        git-status) echo 0 ;;
        git-diff)   echo 1 ;;
        git-log)    echo 2 ;;
        git-show)   echo 3 ;;
        git-grep)   echo 4 ;;
        ls)         echo 5 ;;
        find)       echo 6 ;;
        grep)       echo 7 ;;
        rg)         echo 8 ;;
        test)       echo 9 ;;
        meta)       echo 10 ;;
        *)
            echo "Unknown command group: $1" >&2
            exit 1
            ;;
    esac
}

record_status() {
    local grp="$1" impl="$2" st="$3"
    local idx
    idx="$(group_index "$grp")"
    case "$impl:$st" in
        raw:PASS)        RAW_PASS=$((RAW_PASS + 1));       GRP_RAW_PASS[$idx]=$((GRP_RAW_PASS[$idx] + 1)) ;;
        raw:FAIL)        RAW_FAIL=$((RAW_FAIL + 1));       GRP_RAW_FAIL[$idx]=$((GRP_RAW_FAIL[$idx] + 1)) ;;
        rtk:PASS)        RTK_PASS=$((RTK_PASS + 1));       GRP_RTK_PASS[$idx]=$((GRP_RTK_PASS[$idx] + 1)) ;;
        rtk:FAIL)        RTK_FAIL=$((RTK_FAIL + 1));       GRP_RTK_FAIL[$idx]=$((GRP_RTK_FAIL[$idx] + 1)) ;;
        rtk:UNSUPPORTED) RTK_UNSUP=$((RTK_UNSUP + 1));     GRP_RTK_UNSUP[$idx]=$((GRP_RTK_UNSUP[$idx] + 1)) ;;
        rtk:BLOCKED)     RTK_BLOCKED=$((RTK_BLOCKED + 1)); GRP_RTK_BLOCKED[$idx]=$((GRP_RTK_BLOCKED[$idx] + 1)) ;;
        btk:PASS)        BTK_PASS=$((BTK_PASS + 1));       GRP_BTK_PASS[$idx]=$((GRP_BTK_PASS[$idx] + 1)) ;;
        btk:FAIL)        BTK_FAIL=$((BTK_FAIL + 1));       GRP_BTK_FAIL[$idx]=$((GRP_BTK_FAIL[$idx] + 1)) ;;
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
    echo "=== BTK M1+M2 3-Way Differential Conformance ==="
    echo "raw: $(git --version); $(rg --version | head -n 1)"
    echo "rtk-oss (Apache-2.0): $RTK_VERSION"
    echo "btk: $("$BTK" --version)"
    printf "%-24s %-8s %-12s %-8s %s\n" "CASE" "RAW" "RTK-OSS" "BTK" "BYTES (raw -> btk)"
    printf "%-24s %-8s %-12s %-8s %s\n" "------------------------" "--------" "------------" "--------" "------------------"
}

# Runs one differential case in a fresh isolated directory created by `$setup_fn`.
# `$check_fn <impl> <dir> <rc> <out> <err> <raw_out> <raw_err>` returns 0 (PASS) or 1 (FAIL).
# If `$rtk_mode` is "UNSUPPORTED" or "BYPASS", RTK is reported UNSUPPORTED without invocation.
run_case() {
    local grp="$1" id="$2" setup_fn="$3" check_fn="$4" rtk_mode="$5"
    shift 5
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
    record_status "$grp" raw "$raw_st"

    local rtk_st="BLOCKED"
    if [[ "$rtk_mode" == "UNSUPPORTED" || "$rtk_mode" == "BYPASS" || "$rtk_mode" == "TEST" ]]; then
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
    record_status "$grp" rtk "$rtk_st"

    local btk_cmd=("$BTK" "$@")
    if [[ "$rtk_mode" == "BYPASS" ]]; then
        btk_cmd=("$BTK" bypass "$@")
    elif [[ "$rtk_mode" == "TEST" ]]; then
        btk_cmd=("$BTK" test "$@")
    fi
    run_capture "$repo" "$case_dir/btk.out" "$case_dir/btk.err" "$case_dir/btk.rc" "${btk_cmd[@]}"
    local btk_rc btk_st="FAIL"
    btk_rc="$(cat "$case_dir/btk.rc")"
    if "$check_fn" btk "$repo" "$btk_rc" "$case_dir/btk.out" "$case_dir/btk.err" "$case_dir/raw.out" "$case_dir/raw.err"; then
        btk_st="PASS"
    fi
    record_status "$grp" btk "$btk_st"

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

# --- M1 Git semantic fact checkers ---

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

# --- M2 lossless reconstruction & semantic fact checkers ---

# Extracts `<kind>\t<size>\t<exact_name>` from raw GNU `ls -l` output (preserving size and
# exact leading/trailing filename spaces). Exits non-zero on any unrecognized row.
extract_raw_ls_entries() {
    awk '
        /^total / { next }
        /^[-dlps][-rwxstST+.]*[ ]+[0-9]+[ ]+[^ ]+[ ]+[^ ]+[ ]+[^ ]+[ ]+(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[ ]+[0-9]+[ ]+([0-9][0-9]:[0-9][0-9]|[0-9][0-9][0-9][0-9]) / {
            kind = substr($0, 1, 1)
            size = $5
            line = $0
            sub(/^[-dlps][-rwxstST+.]*[ ]+[0-9]+[ ]+[^ ]+[ ]+[^ ]+[ ]+[^ ]+[ ]+(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[ ]+[0-9]+[ ]+([0-9][0-9]:[0-9][0-9]|[0-9][0-9][0-9][0-9]) /, "", line)
            printf "%s\t%s\t%s\n", kind, size, line
            next
        }
        { exit 2 }
    ' "$1"
}

# Extracts `<kind>\t<size>\t<exact_name>` from BTK compressed `ls -l` output (preserving size
# and exact leading/trailing filename spaces). Exits non-zero on any unrecognized row.
extract_btk_ls_entries() {
    awk '
        /^[-dlps] [^ ]+ / {
            kind = substr($0, 1, 1)
            rest = substr($0, 3)
            sp = index(rest, " ")
            if (sp <= 1) exit 2
            size = substr(rest, 1, sp - 1)
            name = substr(rest, sp + 1)
            if (length(name) == 0) exit 2
            printf "%s\t%s\t%s\n", kind, size, name
            next
        }
        { exit 2 }
    ' "$1"
}

# Reconstructs BTK directory-grouped `find` output back into flat full paths.
# Exits non-zero on any malformed or dangling header/entry.
reconstruct_btk_find() {
    awk '
        BEGIN { prefix = ""; prefix_count = 0 }
        /^  / {
            if (prefix == "") exit 2
            print prefix substr($0, 3)
            prefix_count++
            next
        }
        /\/:$/ {
            if (prefix != "" && prefix_count == 0) exit 2
            prefix = substr($0, 1, length($0) - 1)
            prefix_count = 0
            next
        }
        {
            if (prefix != "" && prefix_count == 0) exit 2
            prefix = ""
            prefix_count = 0
            print $0
        }
        END {
            if (prefix != "" && prefix_count == 0) exit 2
        }
    ' "$1"
}

# Extracts unambiguous tab-delimited `<path>\t<line>\t<text>` records from raw line-numbered
# search output (`path:line:text`). Rejects any malformed line or ambiguous secondary
# `:<positive-digits>:` boundary (e.g. `./report:7:1:hit` or `./report:7:old copy.txt:1:hit`)
# with non-zero exit code 2.
extract_raw_search_records() {
    awk '
        {
            c1 = index($0, ":")
            if (c1 <= 1) exit 2
            path = substr($0, 1, c1 - 1)
            rest = substr($0, c1 + 1)
            c2 = index(rest, ":")
            if (c2 <= 1) exit 2
            lno = substr(rest, 1, c2 - 1)
            if (lno !~ /^[1-9][0-9]*$/) exit 2
            txt = substr(rest, c2 + 1)
            if (txt ~ /^[1-9][0-9]*:/ || txt ~ /:[1-9][0-9]*:/) exit 2
            printf "%s\t%s\t%s\n", path, lno, txt
        }
    ' "$1"
}

# Extracts unambiguous tab-delimited `<path>\t<line>\t<text>` records from BTK grouped search
# output (`path:\n  line:text`) WITHOUT re-joining with `:`. Exits non-zero on malformed lines
# or headers with zero matches.
extract_btk_search_records() {
    awk '
        BEGIN { header = ""; matches = 0 }
        /^  / {
            if (header == "") exit 2
            body = substr($0, 3)
            c = index(body, ":")
            if (c <= 1) exit 2
            lno = substr(body, 1, c - 1)
            if (lno !~ /^[1-9][0-9]*$/) exit 2
            txt = substr(body, c + 1)
            printf "%s\t%s\t%s\n", header, lno, txt
            matches++
            next
        }
        /:$/ {
            if (header != "" && matches == 0) exit 2
            header = substr($0, 1, length($0) - 1)
            if (length(header) == 0) exit 2
            matches = 0
            next
        }
        { exit 2 }
        END {
            if (header == "" || matches == 0) exit 2
        }
    ' "$1"
}

# Explicit-status temp-file comparators (never hide AWK exit codes inside `<(...)`).
compare_sorted_lines() {
    local a="$1" b="$2"
    local sa sb
    sa="$(mktemp "$WORK/cmp.XXXXXX")"
    sb="$(mktemp "$WORK/cmp.XXXXXX")"
    sort "$a" >"$sa" || return 1
    sort "$b" >"$sb" || return 1
    cmp -s "$sa" "$sb"
}

compare_ls_records() {
    local raw_file="$1" btk_file="$2"
    local r_rec b_rec r_s b_s
    r_rec="$(mktemp "$WORK/ls_raw.XXXXXX")"
    b_rec="$(mktemp "$WORK/ls_btk.XXXXXX")"
    r_s="$(mktemp "$WORK/ls_raw_s.XXXXXX")"
    b_s="$(mktemp "$WORK/ls_btk_s.XXXXXX")"
    extract_raw_ls_entries "$raw_file" >"$r_rec" || return 1
    extract_btk_ls_entries "$btk_file" >"$b_rec" || return 1
    sort "$r_rec" >"$r_s" || return 1
    sort "$b_rec" >"$b_s" || return 1
    cmp -s "$r_s" "$b_s"
}

compare_find_records() {
    local raw_file="$1" btk_file="$2"
    local b_rec r_s b_s
    b_rec="$(mktemp "$WORK/find_btk.XXXXXX")"
    r_s="$(mktemp "$WORK/find_raw_s.XXXXXX")"
    b_s="$(mktemp "$WORK/find_btk_s.XXXXXX")"
    reconstruct_btk_find "$btk_file" >"$b_rec" || return 1
    sort "$raw_file" >"$r_s" || return 1
    sort "$b_rec" >"$b_s" || return 1
    cmp -s "$r_s" "$b_s"
}

compare_search_records() {
    local raw_file="$1" btk_file="$2"
    local r_rec b_rec r_s b_s
    r_rec="$(mktemp "$WORK/srch_raw.XXXXXX")"
    b_rec="$(mktemp "$WORK/srch_btk.XXXXXX")"
    r_s="$(mktemp "$WORK/srch_raw_s.XXXXXX")"
    b_s="$(mktemp "$WORK/srch_btk_s.XXXXXX")"
    extract_raw_search_records "$raw_file" >"$r_rec" || return 1
    extract_btk_search_records "$btk_file" >"$b_rec" || return 1
    sort "$r_rec" >"$r_s" || return 1
    sort "$b_rec" >"$b_s" || return 1
    cmp -s "$r_s" "$b_s"
}

check_ls_long() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_ls_records "$raw_out" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    elif [[ "$impl" == "raw" ]]; then
        local entries
        entries="$(extract_raw_ls_entries "$out")" || return 1
        grep -qE $'^-\t[^\t]+\ta\.txt$' <<<"$entries" || return 1
        grep -qE $'^-\t[^\t]+\textra\.txt$' <<<"$entries" || return 1
        grep -qE $'^-\t[^\t]+\thelper\.txt$' <<<"$entries" || return 1
        grep -qE $'^l\t[^\t]+\tlink_a -> a\.txt$' <<<"$entries" || return 1
        grep -qE $'^d\t[^\t]+\tsub$' <<<"$entries" || return 1
    else
        # rtk-oss strips `.` and `..` and formats dirs with trailing `/`.
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 5 ]] || return 1
        grep -qE '(^|[[:space:]])a\.txt([[:space:]]|$)' "$out" || return 1
        grep -qE '(^|[[:space:]])extra\.txt([[:space:]]|$)' "$out" || return 1
        grep -qE '(^|[[:space:]])helper\.txt([[:space:]]|$)' "$out" || return 1
        grep -qF "link_a -> a.txt" "$out" || return 1
        grep -qE '(^|[[:space:]])sub/?([[:space:]]|$)' "$out" || return 1
    fi
}

check_ls_empty() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_out" "$out" || return 1
    fi
}

check_ls_unusual() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_ls_records "$raw_out" "$out" || return 1
        # Verify leading space of ` lead.txt` sits strictly after `<kind> <size> `, not indentation.
        grep -qE '^- [0-9]+  lead\.txt$' "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    elif [[ "$impl" == "raw" ]]; then
        local entries
        entries="$(extract_raw_ls_entries "$out")" || return 1
        [[ "$(wc -l <<<"$entries" | tr -d ' ')" -eq 7 ]] || return 1
        grep -qE $'^-\t[0-9]+\t lead\.txt$' <<<"$entries" || return 1
        grep -qE $'^-\t[0-9]+\t-dash\.txt$' <<<"$entries" || return 1
        grep -qE $'^-\t[0-9]+\told file\.txt$' <<<"$entries" || return 1
        grep -qE $'^-\t[0-9]+\tcafé_日本語\.txt$' <<<"$entries" || return 1
        grep -qE $'^l\t[0-9]+\tlink space -> old file\.txt$' <<<"$entries" || return 1
    else
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 5 ]] || return 1
        grep -qF "old file.txt" "$out" || return 1
        grep -qF -- "-dash.txt" "$out" || return 1
        grep -qF "café_日本語.txt" "$out" || return 1
        grep -qF "link space -> old file.txt" "$out" || return 1
        grep -qF "lead.txt" "$out" || return 1
    fi
}

check_ls_large() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_ls_records "$raw_out" "$out" || return 1
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 30 ]] || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    elif [[ "$impl" == "raw" ]]; then
        local entries
        entries="$(extract_raw_ls_entries "$out")" || return 1
        [[ "$(wc -l <<<"$entries" | tr -d ' ')" -eq 30 ]] || return 1
    else
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 30 ]] || return 1
        grep -qF "file_1.txt" "$out" || return 1
        grep -qF "file_30.txt" "$out" || return 1
    fi
}

check_ls_inode() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -qE '^[[:space:]]*[0-9]+[[:space:]]+' "$out" || return 1
    grep -qE '[[:space:]]a\.txt$' "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_out" "$out" || return 1
    fi
}

check_ls_denied() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6" raw_err="$7"
    [[ "$rc" -ne 0 && -s "$err" ]] || return 1
    grep -qi "permission denied" "$err" || return 1
    if [[ "$(uname -s)" == "Darwin" ]]; then
        # BSD `ls -l` prints `total 0\n` to stdout even when opendir() fails with EACCES.
        [[ ! -s "$out" ]] || printf 'total 0\n' | cmp -s - "$out" || return 1
    else
        [[ ! -s "$out" ]] || return 1
    fi
    if [[ "$impl" == "btk" ]]; then
        local raw_rc
        raw_rc="$(cat "$(dirname "$raw_out")/raw.rc")"
        [[ "$rc" -eq "$raw_rc" ]] || return 1
        cmp -s "$raw_out" "$out" || return 1
        cmp -s "$raw_err" "$err" || return 1
    fi
}

check_find_tree() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_find_records "$raw_out" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    elif [[ "$impl" == "raw" ]]; then
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 10 ]] || return 1
        grep -qxF "./src/a.txt" "$out" || return 1
        grep -qxF "./src/sub/b.txt" "$out" || return 1
        grep -qxF "./src/helper.txt" "$out" || return 1
        grep -qxF "./src/extra.txt" "$out" || return 1
        grep -qxF "./docs/readme.md" "$out" || return 1
    else
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 6 ]] || return 1
        grep -qF "src/a.txt" "$out" || return 1
        grep -qF "src/sub/b.txt" "$out" || return 1
        grep -qF "src/helper.txt" "$out" || return 1
        grep -qF "src/extra.txt" "$out" || return 1
        grep -qF "docs/readme.md" "$out" || return 1
    fi
}

check_find_type_f() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_find_records "$raw_out" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    elif [[ "$impl" == "raw" ]]; then
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 4 ]] || return 1
        grep -qxF "./src/a.txt" "$out" || return 1
        grep -qxF "./src/sub/b.txt" "$out" || return 1
        grep -qxF "./src/helper.txt" "$out" || return 1
        grep -qxF "./src/extra.txt" "$out" || return 1
        ! grep -qF "readme.md" "$out" || return 1
    else
        # rtk-oss groups `find` entries on horizontal directory lines (`src/ a.txt extra.txt helper.txt`).
        grep -qF "a.txt" "$out" || return 1
        grep -qF "b.txt" "$out" || return 1
        grep -qF "helper.txt" "$out" || return 1
        grep -qF "extra.txt" "$out" || return 1
        ! grep -qF "readme.md" "$out" || return 1
    fi
}

check_find_empty() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "raw" || "$impl" == "btk" ]]; then
        [[ ! -s "$out" ]] || return 1
        cmp -s "$raw_out" "$out" || return 1
    else
        [[ -z "$(tr -d '[:space:]' <"$out")" ]] || return 1
    fi
}

check_find_unusual() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_find_records "$raw_out" "$out" || return 1
        # Verify 2-space indent + 1-space leading filename = 3 leading spaces on ` lead.txt`.
        grep -qxF "   lead.txt" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    elif [[ "$impl" == "raw" ]]; then
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 7 ]] || return 1
        grep -qxF "./sub/ lead.txt" "$out" || return 1
        grep -qxF "./sub/-dash.txt" "$out" || return 1
        grep -qxF "./sub/old file.txt" "$out" || return 1
        grep -qxF "./sub/café_日本語.txt" "$out" || return 1
        grep -qxF "./sub/link space" "$out" || return 1
    else
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 5 ]] || return 1
        grep -qF "old file.txt" "$out" || return 1
        grep -qF -- "-dash.txt" "$out" || return 1
        grep -qF "café_日本語.txt" "$out" || return 1
        grep -qF "lead.txt" "$out" || return 1
    fi
}

check_find_large() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_find_records "$raw_out" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    else
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 120 ]] || return 1
        grep -qF "src/alpha/file_1.txt" "$out" || return 1
        grep -qF "src/delta/file_30.txt" "$out" || return 1
    fi
}

check_find_print0() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    cmp -s "$raw_out" "$out" || return 1
}

check_find_denied() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6" raw_err="$7"
    [[ "$rc" -eq 1 && -s "$err" ]] || return 1
    grep -qi "permission denied" "$err" || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_out" "$out" || return 1
        cmp -s "$raw_err" "$err" || return 1
    fi
}

check_search_matches() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_search_records "$raw_out" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    else
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 6 ]] || return 1
        compare_sorted_lines "$raw_out" "$out" || return 1
    fi
}

check_rg_no_line_num() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    [[ "$(wc -l <"$out" | tr -d ' ')" -eq 6 ]] || return 1
    compare_sorted_lines "$raw_out" "$out" || return 1
}

check_rg_colon_path() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    [[ "$(wc -l <"$out" | tr -d ' ')" -eq 2 ]] || return 1
    compare_sorted_lines "$raw_out" "$out" || return 1
}

check_search_nomatch() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 1 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "raw" || "$impl" == "btk" ]]; then
        [[ ! -s "$out" ]] || return 1
        cmp -s "$raw_out" "$out" || return 1
    else
        [[ -z "$(tr -d '[:space:]' <"$out")" ]] || return 1
    fi
}

check_search_unusual() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_search_records "$raw_out" "$out" || return 1
        grep -qxF "./sub/ lead.txt:" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    else
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 8 ]] || return 1
        compare_sorted_lines "$raw_out" "$out" || return 1
    fi
}

check_search_large() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_search_records "$raw_out" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    else
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 240 ]] || return 1
        compare_sorted_lines "$raw_out" "$out" || return 1
    fi
}

check_grep_count() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -qF "a.txt:2" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_out" "$out" || return 1
    fi
}

check_rg_json() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -qF '"type":"match"' "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        # `rg --json` embeds per-run nanosecond timings and can traverse files across threads,
        # so normalize elapsed timings and sort NDJSON records via explicit temp files.
        local rn bn
        rn="$(mktemp "$WORK/rg_json_raw.XXXXXX")"
        bn="$(mktemp "$WORK/rg_json_btk.XXXXXX")"
        sed -E 's/"nanos":[0-9]+/"nanos":0/g; s/"human":"[0-9.]+s"/"human":"0s"/g' "$raw_out" | sort >"$rn" || return 1
        sed -E 's/"nanos":[0-9]+/"nanos":0/g; s/"human":"[0-9.]+s"/"human":"0s"/g' "$out" | sort >"$bn" || return 1
        cmp -s "$rn" "$bn" || return 1
    fi
}

check_search_denied() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6" raw_err="$7"
    [[ "$rc" -eq 2 && -s "$err" ]] || return 1
    grep -qi "permission denied" "$err" || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_out" "$out" || return 1
        cmp -s "$raw_err" "$err" || return 1
    fi
}

# --- Next batch checkers: git show, git grep, expanded rg/grep, btk test ---

check_show_commit() {
    local impl="$1" repo="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    local sha
    sha="$(git -C "$repo" rev-parse --short=7 HEAD)"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -q "$sha" "$out" || return 1
    grep -q "Update alpha line 4" "$out" || return 1
    grep -q "alpha.txt" "$out" || return 1
    grep -q -- "-line 4" "$out" || return 1
    grep -q -- "+line 4 changed" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        grep -qF "(+2 body lines)" "$out" || return 1
        grep -qF "  ... (2 unchanged)" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_exact_passthrough() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6" raw_err="$7"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        cmp -s "$raw_out" "$out" || return 1
        cmp -s "$raw_err" "$err" || return 1
    fi
}

check_git_grep_single() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_search_records "$raw_out" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    else
        [[ "$(wc -l <"$out" | tr -d ' ')" -eq 2 ]] || return 1
        grep -q '^src/a.txt:1:alpha needle$' "$out" || return 1
    fi
}

check_grep_expanded() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    ! grep -qF "ignored/skip.txt" "$out" || return 1
    ! grep -qF "note.md" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_search_records "$raw_out" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    else
        grep -qF "keep.txt" "$out" || return 1
    fi
}

check_rg_expanded() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -qF ".hidden.txt" "$out" || return 1
    ! grep -qF "note.md" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        compare_search_records "$raw_out" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    else
        compare_sorted_lines "$raw_out" "$out" || return 1
    fi
}

check_test_cargo_pass() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 0 && ! -s "$err" ]] || return 1
    grep -qF "test result: ok. 4 passed; 0 failed" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        ! grep -qF "test mod::one ... ok" "$out" || return 1
        grep -qxF "[btk test: omitted 4 passing test lines]" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_test_pytest_fail() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6" raw_err="$7"
    [[ "$rc" -eq 1 ]] || return 1
    grep -qF "tests/test_app.py::test_bad FAILED" "$out" || return 1
    grep -qF "1 failed, 3 passed" "$out" || return 1
    grep -qF "pytest stderr notice" "$err" || return 1
    if [[ "$impl" == "btk" ]]; then
        ! grep -qF "test_one PASSED" "$out" || return 1
        grep -qxF "[btk test: omitted 3 passing test lines]" "$out" || return 1
        cmp -s "$raw_err" "$err" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_test_go_fail() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 1 && ! -s "$err" ]] || return 1
    grep -qF -- "--- FAIL: TestBad (0.00s)" "$out" || return 1
    grep -qF "ok  	example.com/other	0.002s" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        ! grep -qF -- "--- PASS: TestOne (0.00s)" "$out" || return 1
        grep -qxF "[btk test: omitted 3 passing test lines]" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

check_test_tap_fail() {
    local impl="$1" _dir="$2" rc="$3" out="$4" err="$5" raw_out="$6"
    [[ "$rc" -eq 1 && ! -s "$err" ]] || return 1
    grep -qF "not ok 4 - divides by zero" "$out" || return 1
    grep -qF "# fail 1" "$out" || return 1
    if [[ "$impl" == "btk" ]]; then
        ! grep -qF "ok 1 - adds positive integers" "$out" || return 1
        grep -qxF "[btk test: omitted 3 passing test lines]" "$out" || return 1
        [[ "$(byte_size "$out")" -lt "$(byte_size "$raw_out")" ]] || return 1
    fi
}

# Exactly-once execution verification for M1 Git filtered path (status, diff, log).
run_exactly_once_git_case() {
    local id="git-exactly-once"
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

    record_status meta raw "$raw_st"
    record_status meta rtk "$rtk_st"
    record_status meta btk "$btk_st"
    printf "%-24s %-8s %-12s %-8s %s\n" "$id" "$raw_st" "$rtk_st" "$btk_st" "btk=$btk_counts rtk=$rtk_counts"
}

# Exactly-once execution verification for M2 filtered path (ls, find, grep, rg).
run_exactly_once_m2_case() {
    local id="m2-exactly-once"
    local case_dir="$WORK/$id"
    local dir="$case_dir/repo"
    local spy_dir="$case_dir/spy"
    mkdir -p "$case_dir" "$spy_dir"
    fixture_m2_tree "$dir"

    local tool real_bin
    for tool in ls find grep rg; do
        real_bin="$(command -v "$tool")"
        cat >"$spy_dir/$tool" <<EOF
#!/usr/bin/env bash
echo 1 >>"\$BTK_SPY_LOG"
exec "$real_bin" "\$@"
EOF
        chmod +x "$spy_dir/$tool"
    done

    local raw_st="PASS" btk_st="PASS" rtk_st="UNSUPPORTED"
    local btk_counts=""
    local spec
    for spec in "ls -la src" "find ." "grep -rn needle ." "rg -n needle ."; do
        read -r -a parts <<<"$spec"
        tool="${parts[0]}"
        local rest=("${parts[@]:1}")

        : >"$case_dir/raw_${tool}.cnt"
        (cd "$dir" && BTK_SPY_LOG="$case_dir/raw_${tool}.cnt" "$spy_dir/$tool" "${rest[@]}" >/dev/null 2>&1) || raw_st="FAIL"
        [[ "$(wc -l <"$case_dir/raw_${tool}.cnt" | tr -d ' ')" -eq 1 ]] || raw_st="FAIL"

        : >"$case_dir/btk_${tool}.cnt"
        (cd "$dir" && BTK_SPY_LOG="$case_dir/btk_${tool}.cnt" "$BTK" "$spy_dir/$tool" "${rest[@]}" >"$case_dir/btk_${tool}.out" 2>"$case_dir/btk_${tool}.err") || btk_st="FAIL"
        local btk_n
        btk_n="$(wc -l <"$case_dir/btk_${tool}.cnt" | tr -d ' ')"
        btk_counts="${btk_counts:+${btk_counts}/}${btk_n}"
        [[ "$btk_n" -eq 1 && ! -s "$case_dir/btk_${tool}.err" ]] || btk_st="FAIL"
    done

    record_status meta raw "$raw_st"
    record_status meta rtk "$rtk_st"
    record_status meta btk "$btk_st"
    printf "%-24s %-8s %-12s %-8s %s\n" "$id" "$raw_st" "$rtk_st" "$btk_st" "btk=$btk_counts"
}

# Negative self-tests verifying that conformance extractors reject altered ls sizes,
# misattributed `report:7` search paths, and malformed trailing search records.
run_checker_self_tests() {
    local sdir="$WORK/checker_selftest"
    mkdir -p "$sdir"

    # 1. Altered `ls` file size (`123` -> `0`) must fail `compare_ls_records`.
    printf 'total 8\n-rw-r--r-- 1 dev users 123 Dec 30 11:48 a.txt\n' >"$sdir/ls_raw"
    printf -- '- 0 a.txt\n' >"$sdir/ls_bad_size"
    if compare_ls_records "$sdir/ls_raw" "$sdir/ls_bad_size"; then
        echo "SELFTEST FAIL: altered ls size unexpectedly passed" >&2
        exit 1
    fi

    # 2. Misattributed `report:7` path (`./report:7:1:hit` vs `./report:\n  7:1:hit\n`) must fail
    #    both `extract_raw_search_records` and `compare_search_records` directly.
    printf './report:7:1:hit\n' >"$sdir/srch_colon_raw"
    printf './report:7:old copy.txt:1:hit\n' >"$sdir/srch_colon_space_raw"
    printf './report:\n  7:1:hit\n' >"$sdir/srch_misattr"
    if extract_raw_search_records "$sdir/srch_colon_raw" >"$sdir/srch_colon_raw_rec"; then
        echo "SELFTEST FAIL: extract_raw_search_records accepted ambiguous ./report:7:1:hit" >&2
        exit 1
    fi
    if extract_raw_search_records "$sdir/srch_colon_space_raw" >"$sdir/srch_colon_space_rec"; then
        echo "SELFTEST FAIL: extract_raw_search_records accepted ambiguous ./report:7:old copy.txt:1:hit" >&2
        exit 1
    fi
    if compare_search_records "$sdir/srch_colon_raw" "$sdir/srch_misattr"; then
        echo "SELFTEST FAIL: compare_search_records passed misattributed ./report:7:1:hit" >&2
        exit 1
    fi
    printf './report:7\t1\thit\n' >"$sdir/srch_true_rec"
    extract_btk_search_records "$sdir/srch_misattr" >"$sdir/srch_misattr_rec" || {
        echo "SELFTEST FAIL: extractor rejected syntactically valid search block" >&2
        exit 1
    }
    if cmp -s "$sdir/srch_true_rec" "$sdir/srch_misattr_rec"; then
        echo "SELFTEST FAIL: misattributed report:7 path unexpectedly matched true record" >&2
        exit 1
    fi

    # 3a. Malformed trailing search record (`garbage`) must fail extractor & comparator.
    printf './a.txt:1:hit\n' >"$sdir/srch_raw"
    printf './a.txt:\n  1:hit\ngarbage\n' >"$sdir/srch_trailing_bad"
    if extract_btk_search_records "$sdir/srch_trailing_bad" >"$sdir/srch_bad_out"; then
        echo "SELFTEST FAIL: malformed trailing search line unexpectedly passed extractor" >&2
        exit 1
    fi
    if compare_search_records "$sdir/srch_raw" "$sdir/srch_trailing_bad"; then
        echo "SELFTEST FAIL: malformed trailing search line unexpectedly passed comparator" >&2
        exit 1
    fi

    # 3b. Dangling trailing header with zero matches must fail extractor & comparator.
    printf './a.txt:\n  1:hit\n./b.txt:\n' >"$sdir/srch_dangling_hdr"
    if extract_btk_search_records "$sdir/srch_dangling_hdr" >"$sdir/srch_bad_out2"; then
        echo "SELFTEST FAIL: dangling search header unexpectedly passed extractor" >&2
        exit 1
    fi
    if compare_search_records "$sdir/srch_raw" "$sdir/srch_dangling_hdr"; then
        echo "SELFTEST FAIL: dangling search header unexpectedly passed comparator" >&2
        exit 1
    fi

    echo "PASS checker negative self-tests (altered ls size, misattributed report:7, malformed trailing search record)"
}

print_header
run_checker_self_tests

# M1: git status cases
run_case git-status "status-clean"     fixture_clean_repo         check_status_clean     RUN    git status
run_case git-status "status-dirty"     fixture_dirty_repo         check_status_dirty     RUN    git status
run_case git-status "status-detached"  fixture_detached_repo      check_status_detached  RUN    git status
run_case git-status "status-conflict"  fixture_conflict_repo      check_status_conflict  RUN    git status
run_case git-status "status-porcelain" fixture_dirty_repo         check_status_porcelain RUN    git status --porcelain
run_case git-status "status-non-repo"  fixture_non_repo           check_status_non_repo  RUN    git status

# M1: git diff cases
run_case git-diff   "diff-modified"    fixture_diff_modified_repo check_diff_modified    RUN    git diff
run_case git-diff   "diff-add-del"     fixture_diff_add_del_repo  check_diff_add_del     RUN    git diff HEAD
run_case git-diff   "diff-name-only"   fixture_diff_modified_repo check_diff_name_only   RUN    git diff --name-only
run_case git-diff   "diff-empty"       fixture_clean_repo         check_diff_empty       RUN    git diff
run_case git-diff   "diff-invalid-ref" fixture_clean_repo         check_diff_invalid_ref RUN    git diff nonexistent-ref

# M1: git log cases
run_case git-log    "log-multi"        fixture_log_repo           check_log_multi        RUN    git log
run_case git-log    "log-n2"           fixture_log_repo           check_log_n2           RUN    git log -n 2
run_case git-log    "log-oneline"      fixture_log_repo           check_log_oneline      RUN    git log --oneline
run_case git-log    "log-format"       fixture_log_repo           check_log_format       RUN    git log --format=%H
run_case git-log    "log-unborn"       fixture_unborn_repo        check_log_unborn       RUN    git log

# Next batch: git show cases
run_case git-show   "show-commit"      fixture_show_repo          check_show_commit      RUN    git show HEAD
run_case git-show   "show-blob"        fixture_show_repo          check_exact_passthrough UNSUPPORTED git show HEAD:alpha.txt
run_case git-show   "show-stat"        fixture_show_repo          check_exact_passthrough RUN    git show --stat HEAD
run_case git-show   "show-merge-cc"    fixture_show_merge_cc_repo check_exact_passthrough UNSUPPORTED git show HEAD
run_case git-show   "show-invalid-ref" fixture_clean_repo         check_diff_invalid_ref RUN    git show nonexistent-ref

# Next batch: git grep cases
run_case git-grep   "git-grep-multi"   fixture_git_grep_repo      check_search_matches   UNSUPPORTED git grep -n needle
run_case git-grep   "git-grep-single"  fixture_git_grep_repo      check_git_grep_single  UNSUPPORTED git grep -n needle src/a.txt
run_case git-grep   "git-grep-rev"     fixture_git_grep_repo      check_exact_passthrough UNSUPPORTED git grep -n needle HEAD
run_case git-grep   "git-grep-nomatch" fixture_git_grep_repo      check_search_nomatch   UNSUPPORTED git grep -n NO_MATCH_XYZ
run_case git-grep   "git-grep-count"   fixture_git_grep_repo      check_exact_passthrough UNSUPPORTED git grep -nc needle

# M2: ls cases
run_case ls         "ls-long"          fixture_m2_tree            check_ls_long          RUN    ls -la src
run_case ls         "ls-human"         fixture_m2_tree            check_ls_long          RUN    ls -lh src
run_case ls         "ls-empty"         fixture_m2_empty_dir       check_ls_empty         RUN    ls -l
run_case ls         "ls-unusual"       fixture_m2_unusual_dir     check_ls_unusual       RUN    ls -la sub
run_case ls         "ls-large"         fixture_m2_large_dir       check_ls_large         RUN    ls -l src/alpha
run_case ls         "ls-unsupported-i" fixture_m2_tree            check_ls_inode         RUN    ls -i src
run_case ls         "ls-error-denied"  fixture_m2_denied_dir      check_ls_denied        RUN    ls -l locked

# M2: find cases
run_case find       "find-tree"        fixture_m2_tree            check_find_tree        RUN    find .
run_case find       "find-type-f"      fixture_m2_tree            check_find_type_f      RUN    find . -type f -name '*.txt'
run_case find       "find-empty"       fixture_m2_tree            check_find_empty       RUN    find . -type f -name '*.none'
run_case find       "find-unusual"     fixture_m2_unusual_dir     check_find_unusual     RUN    find .
run_case find       "find-large"       fixture_m2_large_dir       check_find_large       RUN    find src -type f
run_case find       "find-print0"      fixture_m2_tree            check_find_print0      RUN    find . -maxdepth 1 -print0
run_case find       "find-error-denied" fixture_m2_denied_dir     check_find_denied      RUN    find .

# M2: grep cases
run_case grep       "grep-recursive"   fixture_m2_tree            check_search_matches   RUN    grep -rn needle .
run_case grep       "grep-exclude-dir" fixture_m2_expanded_dir    check_grep_expanded    UNSUPPORTED grep -rn --exclude-dir=ignored --include=*.txt -I needle .
run_case grep       "grep-nomatch"     fixture_m2_tree            check_search_nomatch   RUN    grep -rn NO_MATCH_XYZ .
run_case grep       "grep-unusual"     fixture_m2_unusual_dir     check_search_unusual   RUN    grep -rn needle .
run_case grep       "grep-large"       fixture_m2_large_dir       check_search_large     RUN    grep -rn needle src
run_case grep       "grep-count"       fixture_m2_tree            check_grep_count       RUN    grep -rc needle .
run_case grep       "grep-error-denied" fixture_m2_denied_dir     check_search_denied    RUN    grep -rn needle .

# M2: rg cases
run_case rg         "rg-line-num"      fixture_m2_tree            check_search_matches   RUN    rg -n needle .
run_case rg         "rg-hidden-glob"   fixture_m2_expanded_dir    check_rg_expanded      UNSUPPORTED rg -n --hidden -g *.txt --max-depth=3 needle .
run_case rg         "rg-no-line-num"   fixture_m2_tree            check_rg_no_line_num   RUN    rg needle .
run_case rg         "rg-colon-path"    fixture_m2_colon_dir       check_rg_colon_path    RUN    rg -n -g read_ahead_kb . .
run_case rg         "rg-nomatch"       fixture_m2_tree            check_search_nomatch   RUN    rg -n NO_MATCH_XYZ .
run_case rg         "rg-unusual"       fixture_m2_unusual_dir     check_search_unusual   RUN    rg -n needle .
run_case rg         "rg-large"         fixture_m2_large_dir       check_search_large     RUN    rg -n needle src
run_case rg         "rg-json"          fixture_m2_tree            check_rg_json          RUN    rg --json needle .
run_case rg         "rg-error-denied"  fixture_m2_denied_dir      check_search_denied    RUN    rg -n needle .

# Next batch: btk test cases
run_case test       "test-cargo-pass"  fixture_m2_empty_dir       check_test_cargo_pass  TEST   sh -c 'printf "running 4 tests\ntest mod::one ... ok\ntest mod::two ... ok\ntest mod::three ... ok\ntest mod::four ... ok\ntest result: ok. 4 passed; 0 failed\n"'
run_case test       "test-pytest-fail" fixture_m2_empty_dir       check_test_pytest_fail TEST   sh -c 'printf "tests/test_app.py::test_one PASSED [ 25%%]\ntests/test_app.py::test_two PASSED [ 50%%]\ntests/test_app.py::test_three PASSED [ 75%%]\ntests/test_app.py::test_bad FAILED [100%%]\n=== 1 failed, 3 passed in 0.1s ===\n"; printf "pytest stderr notice\n" >&2; exit 1'
run_case test       "test-go-fail"     fixture_m2_empty_dir       check_test_go_fail     TEST   sh -c 'printf "=== RUN   TestOne\n--- PASS: TestOne (0.00s)\n=== RUN   TestTwo\n--- PASS: TestTwo (0.00s)\n=== RUN   TestThree\n--- PASS: TestThree (0.00s)\n=== RUN   TestBad\n--- FAIL: TestBad (0.00s)\nFAIL\tok\nFAIL\texample.com/pkg\t0.010s\nok  \texample.com/other\t0.002s\n"; exit 1'
run_case test       "test-tap-fail"    fixture_m2_empty_dir       check_test_tap_fail    TEST   sh -c 'printf "TAP version 13\nok 1 - adds positive integers\nok 2 - subtracts positive integers\nok 3 - multiplies positive integers\nnot ok 4 - divides by zero\n1..4\n# tests 4\n# pass 3\n# fail 1\n"; exit 1'
run_case test       "test-unrecognized" fixture_m2_empty_dir      check_exact_passthrough TEST  sh -c 'printf "{\"passed\":4}\nplain line\n"'

# BTK rewrite / hook / init conformance cases (isolated temp dir; RTK-OSS has no equivalent).
run_rewrite_hook_init_cases() {
    local id="rewrite-hook-init"
    local cdir="$WORK/$id"
    local proj="$cdir/proj"
    local fake_home="$cdir/home"
    mkdir -p "$proj" "$fake_home"

    local btk_st="PASS"
    local out
    # 1. btk rewrite positive + eval regressions
    out="$("$BTK" rewrite 'git status')" || btk_st="FAIL"
    [[ "$out" == "btk git status" ]] || btk_st="FAIL"
    out="$("$BTK" rewrite 'rg -n "foo|bar" src')" || btk_st="FAIL"
    [[ "$out" == 'btk rg -n "foo|bar" src' ]] || btk_st="FAIL"
    local eval_cmd="find tests -type f -name '*.test.js' | wc -l"
    out="$("$BTK" rewrite "$eval_cmd")" || btk_st="FAIL"
    [[ "$out" == "$eval_cmd" ]] || btk_st="FAIL"

    # 2. btk hook claude / codex / antigravity
    out="$(printf '{"tool_name":"Bash","tool_input":{"command":"git status","timeout":1000}}' | "$BTK" hook claude)" || btk_st="FAIL"
    [[ "$out" == '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","updatedInput":{"command":"btk git status","timeout":1000}}}' ]] || btk_st="FAIL"
    out="$(printf '{"tool_name":"Bash","tool_input":{"command":"git status"}}' | "$BTK" hook codex)" || btk_st="FAIL"
    [[ "$out" == '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","updatedInput":{"command":"btk git status"}}}' ]] || btk_st="FAIL"
    out="$(printf '{"toolCall":{"name":"run_command","args":{"command":"git status"}}}' | "$BTK" hook antigravity)" || btk_st="FAIL"
    [[ "$out" == '{"overwrite":{"command":"btk git status"}}' ]] || btk_st="FAIL"
    out="$(printf '{"toolCall":{"name":"run_command","args":{"command":"ls -la | wc -l"}}}' | "$BTK" hook antigravity)" || btk_st="FAIL"
    [[ "$out" == '{}' ]] || btk_st="FAIL"

    # 3. btk init install + idempotency + uninstall in isolated temp dir
    (cd "$proj" && HOME="$fake_home" "$BTK" init --agent claude >/dev/null) || btk_st="FAIL"
    grep -qF '"btk hook claude"' "$proj/.claude/settings.json" || btk_st="FAIL"
    (cd "$proj" && HOME="$fake_home" "$BTK" init --agent claude --uninstall >/dev/null) || btk_st="FAIL"
    ! grep -qF '"btk hook claude"' "$proj/.claude/settings.json" || btk_st="FAIL"

    record_status meta raw "PASS"
    record_status meta rtk "UNSUPPORTED"
    record_status meta btk "$btk_st"
    printf "%-24s %-8s %-12s %-8s %s\n" "$id" "PASS" "UNSUPPORTED" "$btk_st" "rewrite+hook+init"
}

# bypass & exactly-once cases
run_case meta       "bypass-git-status" fixture_dirty_repo        check_bypass_status    BYPASS git status
run_exactly_once_git_case
run_exactly_once_m2_case
run_rewrite_hook_init_cases

echo ""
echo "PER-COMMAND SUMMARY:"
printf "%-12s %-18s %-38s %-18s\n" "COMMAND" "RAW(P/F)" "RTK-OSS(P/F/U/B)" "BTK(P/F)"
idx=0
while [[ "$idx" -lt "${#CMD_GROUPS[@]}" ]]; do
    g="${CMD_GROUPS[$idx]}"
    printf "%-12s PASS=%-2s FAIL=%-2s    PASS=%-2s FAIL=%-2s UNSUP=%-2s BLOCKED=%-2s   PASS=%-2s FAIL=%-2s\n" \
        "$g" \
        "${GRP_RAW_PASS[$idx]}" "${GRP_RAW_FAIL[$idx]}" \
        "${GRP_RTK_PASS[$idx]}" "${GRP_RTK_FAIL[$idx]}" "${GRP_RTK_UNSUP[$idx]}" "${GRP_RTK_BLOCKED[$idx]}" \
        "${GRP_BTK_PASS[$idx]}" "${GRP_BTK_FAIL[$idx]}"
    idx=$((idx + 1))
done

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
