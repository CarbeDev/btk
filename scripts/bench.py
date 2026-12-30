#!/usr/bin/env python3
"""Reproducible BTK M3 benchmark harness.

Compares raw commands, `build/btk bypass` (passthrough overhead), `build/btk` (filtered),
and pinned Apache-2.0 `.toolchain/rtk-oss/rtk` (v1.4.0, commit 53db0fe8254ac6589b4c7f8ff8e4d00b880a3a56)
across all 7 M1+M2 commands (`git status`, `git diff`, `git log`, `ls`, `find`, `grep`, `rg`)
using deterministic fixtures generated inside an isolated temporary workspace.

Harness-only `tiktoken` (`o200k_base`) provides reference token counts; BTK itself has zero
Python or tiktoken runtime dependency.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import platform
import random
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable

RTK_PINNED_COMMIT = "53db0fe8254ac6589b4c7f8ff8e4d00b880a3a56"
TOKENIZER_ENCODING = "o200k_base"
EST_TOKEN_FORMULA = "ceil(chars / 4)"

try:
    import tiktoken  # type: ignore

    _TIKTOKEN_VERSION: str | None = getattr(tiktoken, "__version__", "unknown")
    _TIKTOKEN_ENC = tiktoken.get_encoding(TOKENIZER_ENCODING)
    _TIKTOKEN_ERROR: str | None = None
except Exception as exc:  # pragma: no cover - environment-dependent fallback
    tiktoken = None  # type: ignore
    _TIKTOKEN_VERSION = None
    _TIKTOKEN_ENC = None
    _TIKTOKEN_ERROR = str(exc)


def est_tokens(text: str) -> int:
    """Estimated token heuristic: ceil(chars / 4)."""
    if not text:
        return 0
    return (len(text) + 3) // 4


def ref_tokens(text: str) -> int | None:
    """Reference token count via tiktoken o200k_base (harness-only)."""
    if _TIKTOKEN_ENC is None:
        return None
    if not text:
        return 0
    return len(_TIKTOKEN_ENC.encode(text, disallowed_special=()))


def percentile_nearest_rank(values: list[float], pct: float) -> float:
    """Nearest-rank percentile on a non-empty list of floats."""
    ordered = sorted(values)
    rank = max(1, min(len(ordered), math.ceil((pct / 100.0) * len(ordered))))
    return ordered[rank - 1]


def format_savings(raw_val: int | None, out_val: int | None) -> str:
    """Format reduction percentage without ever claiming negative savings (Invariant 12)."""
    if raw_val is None or out_val is None:
        return "n/a"
    if raw_val == 0:
        return "0.0%" if out_val == 0 else "EXPANSION"
    if out_val > raw_val:
        exp = ((out_val / raw_val) - 1.0) * 100.0
        return f"EXPANSION +{exp:.1f}%"
    saved = (1.0 - (out_val / raw_val)) * 100.0
    return f"{saved:.1f}%"


def savings_pct_or_none(raw_val: int | None, out_val: int | None) -> float | None:
    """Return signed reduction fraction (negative means expansion) for structured JSON."""
    if raw_val is None or out_val is None or raw_val == 0:
        return None
    return round((1.0 - (out_val / raw_val)) * 100.0, 2)


def make_isolated_env(work_dir: Path) -> dict[str, str]:
    """Create a clean, deterministic environment isolated from host user config."""
    env = dict(os.environ)
    for var in (
        "RIPGREP_CONFIG_PATH",
        "GREP_OPTIONS",
        "TIME_STYLE",
        "QUOTING_STYLE",
        "CLICOLOR_FORCE",
        "GIT_DIR",
        "GIT_WORK_TREE",
        "GIT_INDEX_FILE",
    ):
        env.pop(var, None)

    for key, sub in (
        ("HOME", "home"),
        ("XDG_CONFIG_HOME", "xdg_config"),
        ("XDG_DATA_HOME", "xdg_data"),
        ("XDG_CACHE_HOME", "xdg_cache"),
        ("XDG_STATE_HOME", "xdg_state"),
    ):
        p = work_dir / sub
        p.mkdir(parents=True, exist_ok=True)
        env[key] = str(p)

    env["LC_ALL"] = "C"
    env["RTK_TELEMETRY_DISABLED"] = "1"
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_CEILING_DIRECTORIES"] = str(work_dir)
    env["GIT_AUTHOR_NAME"] = "Bench User"
    env["GIT_AUTHOR_EMAIL"] = "bench@example.com"
    env["GIT_COMMITTER_NAME"] = "Bench User"
    env["GIT_COMMITTER_EMAIL"] = "bench@example.com"
    return env


def run_cmd_simple(argv: list[str], cwd: Path | None = None, env: dict[str, str] | None = None) -> tuple[int, str, str]:
    """Run a helper command (fixture setup / metadata probe)."""
    proc = subprocess.run(
        argv,
        cwd=str(cwd) if cwd else None,
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        errors="replace",
        check=False,
    )
    return proc.returncode, proc.stdout, proc.stderr


def resolve_executable(cmd0: str, env: dict[str, str]) -> str:
    if "/" in cmd0:
        return cmd0
    found = shutil.which(cmd0, path=env.get("PATH"))
    if not found:
        raise FileNotFoundError(f"Executable not found on PATH: {cmd0}")
    return found


def find_external_time_bin() -> tuple[str | None, str | None]:
    """Locate an external `time` binary for uncontaminated per-child peak RSS measurement.

    Spawning directly from a Python process that has loaded `tiktoken` (~117 MiB RSS) causes
    Linux `wait4(2)` after `vfork`/`posix_spawn` to inherit the parent's `hiwater_rss`. Running
    the target command via a tiny external `time` binary avoids parent RSS contamination.
    Returns `(path, flavor)` where flavor is `'gnu'` or `'bsd'`, or `(None, None)`.
    """
    candidates: list[str] = []
    which_time = shutil.which("time")
    if which_time:
        candidates.append(which_time)
    if os.path.isfile("/usr/bin/time") and os.access("/usr/bin/time", os.X_OK):
        if "/usr/bin/time" not in candidates:
            candidates.append("/usr/bin/time")

    for cand in candidates:
        if sys.platform == "darwin":
            return cand, "bsd"
        rc, out, err = run_cmd_simple([cand, "--version"])
        if rc == 0 and "gnu" in (out + err).lower():
            return cand, "gnu"
        # Fallback probe for GNU-compatible `-f %M` (e.g. BusyBox/other Linux `time`)
        rc2, _, _ = run_cmd_simple([cand, "-f", "%M", "true"])
        if rc2 == 0:
            return cand, "gnu"
    return None, None


def measure_rss_kib_once(
    time_bin: str,
    time_flavor: str,
    argv: list[str],
    cwd: Path,
    env: dict[str, str],
    out_file: Path,
    err_file: Path,
    rss_file: Path,
) -> float | None:
    """Measure uncontaminated child peak RSS (KiB) via external `time` binary."""
    if time_flavor == "gnu":
        cmd = [time_bin, "-o", str(rss_file), "-f", "%M", *argv]
        with open(out_file, "wb") as fout, open(err_file, "wb") as ferr:
            subprocess.run(
                cmd,
                cwd=str(cwd),
                env=env,
                stdin=subprocess.DEVNULL,
                stdout=fout,
                stderr=ferr,
                check=False,
            )
        try:
            raw_txt = rss_file.read_text(encoding="utf-8").strip().splitlines()[-1].strip()
            return float(int(raw_txt))
        except (OSError, IndexError, ValueError):
            return None

    if time_flavor == "bsd":
        cmd = [time_bin, "-l", *argv]
        with open(out_file, "wb") as fout, open(err_file, "wb") as ferr:
            subprocess.run(
                cmd,
                cwd=str(cwd),
                env=env,
                stdin=subprocess.DEVNULL,
                stdout=fout,
                stderr=ferr,
                check=False,
            )
        try:
            err_txt = err_file.read_text(encoding="utf-8", errors="replace")
            m = re.search(r"^\s*(\d+)\s+maximum resident set size\b", err_txt, re.MULTILINE)
            if m:
                # macOS/BSD reports maximum resident set size in bytes -> normalize to KiB.
                return float(int(m.group(1))) / 1024.0
        except (OSError, ValueError):
            return None
    return None


@dataclass
class RunMeasurement:
    exit_code: int
    elapsed_ms: float
    stdout: bytes
    stderr: bytes


def measure_once(
    argv: list[str],
    cwd: Path,
    env: dict[str, str],
    out_file: Path,
    err_file: Path,
    capture_bytes: bool = False,
) -> RunMeasurement:
    """Spawn argv directly via posix_spawn and measure wall latency (zero wrapper overhead)."""
    exe = resolve_executable(argv[0], env)
    devnull_fd = os.open(os.devnull, os.O_RDONLY)
    out_fd = os.open(str(out_file), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    err_fd = os.open(str(err_file), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    orig_cwd = os.getcwd()
    try:
        os.chdir(str(cwd))
        file_actions = [
            (os.POSIX_SPAWN_DUP2, devnull_fd, 0),
            (os.POSIX_SPAWN_DUP2, out_fd, 1),
            (os.POSIX_SPAWN_DUP2, err_fd, 2),
        ]
        t0 = time.perf_counter_ns()
        pid = os.posix_spawn(exe, argv, env, file_actions=file_actions)
        _, status, _ = os.wait4(pid, 0)
        t1 = time.perf_counter_ns()
    finally:
        os.chdir(orig_cwd)
        os.close(devnull_fd)
        os.close(out_fd)
        os.close(err_fd)

    rc = os.waitstatus_to_exitcode(status)
    if rc < 0:
        rc = 128 + (-rc)

    stdout = out_file.read_bytes() if capture_bytes else b""
    stderr = err_file.read_bytes() if capture_bytes else b""
    return RunMeasurement(
        exit_code=rc,
        elapsed_ms=(t1 - t0) / 1_000_000.0,
        stdout=stdout,
        stderr=stderr,
    )


# ---------------------------------------------------------------------------
# Deterministic fixture builders (isolated temp workspace only)
# ---------------------------------------------------------------------------


def git_run(repo: Path, env: dict[str, str], *args: str, extra_env: dict[str, str] | None = None) -> str:
    run_env = env if extra_env is None else {**env, **extra_env}
    rc, out, err = run_cmd_simple(["git", *args], cwd=repo, env=run_env)
    if rc != 0:
        raise RuntimeError(f"git {' '.join(args)} failed (rc={rc}): {err}")
    return out


def init_git_repo(repo: Path, env: dict[str, str]) -> None:
    repo.mkdir(parents=True, exist_ok=True)
    git_run(repo, env, "init", "-q", "-b", "main")
    git_run(repo, env, "config", "user.name", "Bench User")
    git_run(repo, env, "config", "user.email", "bench@example.com")


def build_git_status_fixture(root: Path, env: dict[str, str]) -> dict[str, Any]:
    """Multi-directory Git repo with staged, modified, and untracked files."""
    repo = root / "git_status_repo"
    init_git_repo(repo, env)
    dirs = [
        "src/cli",
        "src/execution",
        "src/registry",
        "src/filters/git",
        "src/filters/system",
        "src/filters/search",
        "tests/unit",
        "docs",
    ]
    for d in dirs:
        (repo / d).mkdir(parents=True, exist_ok=True)

    tracked: list[str] = []
    for idx, d in enumerate(dirs):
        for j in range(1, 5):
            rel = f"{d}/mod_{idx}_{j}.blood" if d.startswith(("src", "tests")) else f"{d}/guide_{j}.md"
            (repo / rel).write_text(f"// fixture {rel}\nval = {idx * 10 + j}\n", encoding="utf-8")
            tracked.append(rel)

    git_run(repo, env, "add", ".")
    ts = "2026-12-01T10:00:00+00:00"
    git_run(
        repo,
        env,
        "commit",
        "-q",
        "-m",
        "Initial project snapshot",
        extra_env={"GIT_AUTHOR_DATE": ts, "GIT_COMMITTER_DATE": ts},
    )

    # 6 staged changes: 3 modified, 2 added, 1 deleted
    staged_mod = [tracked[0], tracked[5], tracked[12]]
    for rel in staged_mod:
        (repo / rel).write_text(f"// staged edit {rel}\nval = 999\n", encoding="utf-8")
        git_run(repo, env, "add", rel)

    staged_add = ["src/filters/git/status_helper.blood", "tests/unit/status_extra_tests.blood"]
    for rel in staged_add:
        (repo / rel).write_text(f"// newly staged {rel}\n", encoding="utf-8")
        git_run(repo, env, "add", rel)

    staged_del = [tracked[-1]]
    git_run(repo, env, "rm", "-q", staged_del[0])

    # 8 unstaged modified files across multiple subdirectories
    unstaged_mod = [tracked[1], tracked[4], tracked[8], tracked[10], tracked[15], tracked[18], tracked[21], tracked[25]]
    for rel in unstaged_mod:
        (repo / rel).write_text(f"// unstaged edit {rel}\nval = 42\n", encoding="utf-8")

    # 8 untracked files across subdirectories
    untracked = [
        "src/cli/draft_flags.blood",
        "src/filters/system/scratch_ls.blood",
        "src/filters/search/scratch_rg.blood",
        "tests/unit/wip_cases.blood",
        "docs/notes_m3.md",
        "docs/checklist.md",
        "scratch_plan.txt",
        "local_probe.log",
    ]
    for rel in untracked:
        (repo / rel).write_text(f"untracked content for {rel}\n", encoding="utf-8")

    expected_paths = staged_mod + staged_add + staged_del + unstaged_mod + untracked
    return {
        "cwd": repo,
        "argv": ["git", "status"],
        "description": "Multi-dir repo: 6 staged (3M/2A/1D), 8 unstaged modified, 8 untracked (22 changed paths)",
        "expected_paths": expected_paths,
    }


def make_realistic_source(module_idx: int, variant: str) -> str:
    lines: list[str] = [f"namespace btk.bench.mod_{module_idx}", ""]
    for fn_idx in range(1, 5):
        lines.append(f"/// Validates input block {fn_idx} for module {module_idx}.")
        lines.append(f"pub fn process_block_{fn_idx}(data: [u8], limit: u64) -> u64 {{")
        lines.append(f"    let acc: u64 = {fn_idx}u64")
        lines.append("    let checked: u64 = 0u64")
        lines.append("    for b in data {")
        if variant == "after" and fn_idx in (1, 3):
            lines.append("        if checked >= limit || b == 0u8 {")
            lines.append(f"            return acc + checked // DIFF_EDIT_M{module_idx}_F{fn_idx}")
            lines.append("        }")
            lines.append(f"        acc += (b as u64) + {fn_idx}u64")
        else:
            lines.append("        if checked >= limit {")
            lines.append("            return acc")
            lines.append("        }")
            lines.append("        acc += b as u64")
        lines.append("        checked += 1u64")
        lines.append("    }")
        lines.append("    if checked == 0u64 {")
        lines.append("        return 0u64")
        lines.append("    }")
        if variant == "after" and fn_idx == 4:
            lines.append(f"    // Added invariant assertion DIFF_TAIL_M{module_idx}")
            lines.append("    acc + 1u64")
        else:
            lines.append("    acc")
        lines.append("}")
        lines.append("")
    return "\n".join(lines) + "\n"


def build_git_diff_fixture(root: Path, env: dict[str, str]) -> dict[str, Any]:
    """Multi-file source diff with multiple hunks per file."""
    repo = root / "git_diff_repo"
    init_git_repo(repo, env)
    files = [
        "src/cli/dispatch.blood",
        "src/execution/capture.blood",
        "src/filters/git/status_parser.blood",
        "src/filters/system/ls_parser.blood",
        "src/filters/system/find_grouper.blood",
        "src/filters/search/line_grouper.blood",
    ]
    for idx, rel in enumerate(files, start=1):
        p = repo / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(make_realistic_source(idx, "before"), encoding="utf-8")

    git_run(repo, env, "add", ".")
    ts = "2026-12-05T10:00:00+00:00"
    git_run(
        repo,
        env,
        "commit",
        "-q",
        "-m",
        "Base implementation",
        extra_env={"GIT_AUTHOR_DATE": ts, "GIT_COMMITTER_DATE": ts},
    )

    markers: list[str] = []
    for idx, rel in enumerate(files, start=1):
        (repo / rel).write_text(make_realistic_source(idx, "after"), encoding="utf-8")
        markers.append(f"DIFF_EDIT_M{idx}_F1")
        markers.append(f"DIFF_EDIT_M{idx}_F3")
        markers.append(f"DIFF_TAIL_M{idx}")

    return {
        "cwd": repo,
        "argv": ["git", "diff"],
        "description": "6 modified source files, 3 hunks/file (18 hunks total, realistic code context)",
        "expected_files": files,
        "expected_markers": markers,
    }


def build_git_log_fixture(root: Path, env: dict[str, str]) -> dict[str, Any]:
    """40 deterministic commits benchmarked with fair bounded `git log -n 30`."""
    repo = root / "git_log_repo"
    init_git_repo(repo, env)
    authors = [
        ("Alice Chen", "alice@example.com"),
        ("Bob Patel", "bob@example.com"),
        ("Carol Reyes", "carol@example.com"),
        ("David Kim", "david@example.com"),
    ]
    areas = ["cli", "runner", "git-status", "git-diff", "git-log", "ls", "find", "grep", "rg", "docs"]
    src_file = repo / "src/history.blood"
    src_file.parent.mkdir(parents=True, exist_ok=True)

    commits_meta: list[dict[str, str]] = []
    for i in range(1, 41):
        author_name, author_email = authors[(i - 1) % len(authors)]
        area = areas[(i - 1) % len(areas)]
        day = 1 + ((i - 1) // 2)
        hour = 9 + ((i - 1) % 2) * 5
        ts = f"2026-11-{day:02d}T{hour:02d}:15:00+00:00"
        subject = f"feat({area}): deterministic milestone update #{i:02d}"
        msg = subject
        if i % 3 == 0:
            msg += (
                f"\n\nPreserve exact parser invariants for case #{i:02d}.\n"
                f"Verified against unit and differential regression tests."
            )
        src_file.write_text(f"// revision {i}\nconst REV: u64 = {i}u64\n", encoding="utf-8")
        git_run(repo, env, "add", "src/history.blood")
        git_run(
            repo,
            env,
            "commit",
            "-q",
            "-m",
            msg,
            extra_env={
                "GIT_AUTHOR_NAME": author_name,
                "GIT_AUTHOR_EMAIL": author_email,
                "GIT_COMMITTER_NAME": author_name,
                "GIT_COMMITTER_EMAIL": author_email,
                "GIT_AUTHOR_DATE": ts,
                "GIT_COMMITTER_DATE": ts,
            },
        )
        short_sha = git_run(repo, env, "rev-parse", "--short=7", "HEAD").strip()
        commits_meta.append({"sha": short_sha, "subject": subject})
        if i == 20:
            git_run(repo, env, "tag", "v0.1.0")
        elif i == 35:
            git_run(repo, env, "tag", "v0.2.0")

    # Last 30 commits (newest first) are expected for `git log -n 30`.
    expected_commits = list(reversed(commits_meta[-30:]))
    return {
        "cwd": repo,
        "argv": ["git", "log", "-n", "30"],
        "description": "40-commit repo with tags and multi-line bodies; fair bounded `git log -n 30`",
        "expected_commits": expected_commits,
    }


def build_ls_fixture(root: Path) -> dict[str, Any]:
    """Realistic 60-entry project directory listing (`ls -la`)."""
    ls_dir = root / "ls_dir"
    ls_dir.mkdir(parents=True, exist_ok=True)
    expected_entries: list[str] = []

    for i in range(1, 9):
        sub = f"pkg_dir_{i:02d}"
        (ls_dir / sub).mkdir()
        expected_entries.append(sub)

    exts = [".blood", ".sh", ".md", ".json", ".toml", ".txt"]
    for i in range(1, 49):
        ext = exts[(i - 1) % len(exts)]
        name = f"component_{i:02d}{ext}"
        payload = f"// file {name}\n" * (4 + (i * 7) % 60)
        (ls_dir / name).write_text(payload, encoding="utf-8")
        expected_entries.append(name)

    for i in range(1, 5):
        link_name = f"alias_{i:02d}.blood"
        target_name = f"component_{i:02d}.blood"
        os.symlink(target_name, ls_dir / link_name)
        expected_entries.append(link_name)

    return {
        "cwd": ls_dir,
        "argv": ["ls", "-la"],
        "description": "60 workspace entries (48 files, 8 subdirs, 4 symlinks) plus `.` and `..` (`ls -la`)",
        "expected_entries": expected_entries,
    }


def build_find_fixture(root: Path) -> dict[str, Any]:
    """Realistic 160-file nested source tree (`find . -type f`)."""
    tree = root / "find_tree"
    subdirs = [
        "src/cli",
        "src/execution",
        "src/registry",
        "src/filters/git",
        "src/filters/system",
        "src/filters/search",
        "src/util/text",
        "src/util/bytes",
        "tests/unit/git",
        "tests/unit/system",
        "tests/unit/search",
        "tests/differential",
        "tests/fixtures",
        "docs/design",
        "docs/guides",
        "scripts/helpers",
    ]
    expected_paths: list[str] = []
    for d in subdirs:
        p = tree / d
        p.mkdir(parents=True, exist_ok=True)
        for j in range(1, 11):
            ext = "md" if d.startswith("docs") else ("sh" if d.startswith("scripts") else "blood")
            fname = f"module_{j:02d}.{ext}"
            (p / fname).write_text(f"// {d}/{fname}\n", encoding="utf-8")
            expected_paths.append(f"./{d}/{fname}")

    return {
        "cwd": tree,
        "argv": ["find", ".", "-type", "f"],
        "description": "160 files across 16 nested directories (`find . -type f`)",
        "expected_paths": expected_paths,
    }


def build_search_fixture(root: Path) -> dict[str, Any]:
    """Shared 24-file source tree yielding 120 line-numbered matches for grep & rg."""
    tree = root / "search_tree"
    subdirs = [
        "src/cli",
        "src/execution",
        "src/registry",
        "src/filters/git",
        "src/filters/system",
        "src/filters/search",
    ]
    expected_match_ids: list[str] = []
    expected_files: list[str] = []
    match_seq = 0
    for d_idx, d in enumerate(subdirs, start=1):
        p = tree / d
        p.mkdir(parents=True, exist_ok=True)
        for f_idx in range(1, 5):
            rel = f"{d}/handler_{d_idx}_{f_idx}.blood"
            expected_files.append(rel)
            lines: list[str] = [f"namespace btk.bench.s_{d_idx}_{f_idx}", ""]
            for ln in range(1, 56):
                if ln in (6, 17, 28, 39, 50):
                    match_seq += 1
                    mid = f"MATCH_ID_{match_seq:03d}"
                    expected_match_ids.append(mid)
                    lines.append(f"    let budget_{ln} = FILTER_BUDGET_CHECK(buf, {ln}u64) // {mid}")
                else:
                    lines.append(f"    let local_step_{ln}: u64 = {ln}u64 + {f_idx}u64")
            (tree / rel).write_text("\n".join(lines) + "\n", encoding="utf-8")

    return {
        "cwd": tree,
        "description": "24 source files across 6 dirs, 120 matches of FILTER_BUDGET_CHECK (5/file)",
        "expected_files": expected_files,
        "expected_match_ids": expected_match_ids,
    }


# ---------------------------------------------------------------------------
# Integrity / truncation / discrepancy auditors
# ---------------------------------------------------------------------------


def reconstruct_btk_find(text: str) -> set[str] | None:
    paths: set[str] = set()
    prefix = ""
    for line in text.splitlines():
        if line.startswith("  "):
            if not prefix:
                return None
            paths.add(prefix + line[2:])
        elif line.endswith("/:"):
            prefix = line[:-1]
        else:
            prefix = ""
            paths.add(line)
    return paths


def reconstruct_btk_search(text: str) -> set[tuple[str, str, str]] | None:
    records: set[tuple[str, str, str]] = set()
    header = ""
    for line in text.splitlines():
        if line.startswith("  "):
            if not header or ":" not in line[2:]:
                return None
            lno, body = line[2:].split(":", 1)
            records.add((header, lno, body))
        elif line.endswith(":"):
            header = line[:-1]
        else:
            return None
    return records


def parse_raw_search(text: str) -> set[tuple[str, str, str]]:
    records: set[tuple[str, str, str]] = set()
    for line in text.splitlines():
        p, lno, body = line.split(":", 2)
        records.add((p, lno, body))
    return records


def audit_output(
    cmd_id: str,
    impl: str,
    fixture: dict[str, Any],
    raw_res: RunMeasurement,
    res: RunMeasurement,
) -> dict[str, Any]:
    """Audit exit code, stderr, data loss, and truncation for `btk` or `rtk-oss`."""
    flags: list[str] = []
    if res.exit_code != raw_res.exit_code:
        flags.append(f"exit_code_diff (raw={raw_res.exit_code}, {impl}={res.exit_code})")
    if bool(res.stderr) != bool(raw_res.stderr):
        flags.append(f"stderr_diff (raw={len(raw_res.stderr)}B, {impl}={len(res.stderr)}B)")

    raw_text = raw_res.stdout.decode("utf-8", errors="replace")
    out_text = res.stdout.decode("utf-8", errors="replace")

    if len(res.stdout) > len(raw_res.stdout):
        flags.append(f"expanded ({len(raw_res.stdout)}B -> {len(res.stdout)}B)")

    if cmd_id == "git status":
        missing = [p for p in fixture["expected_paths"] if p not in out_text]
        if missing:
            flags.append(f"dropped {len(missing)}/{len(fixture['expected_paths'])} changed paths")
        if "main" not in out_text:
            flags.append("missing branch name 'main'")

    elif cmd_id == "git diff":
        missing_files = [f for f in fixture["expected_files"] if f not in out_text]
        missing_markers = [m for m in fixture["expected_markers"] if m not in out_text]
        if missing_files:
            flags.append(f"dropped {len(missing_files)}/{len(fixture['expected_files'])} diff files")
        if missing_markers:
            flags.append(f"dropped {len(missing_markers)}/{len(fixture['expected_markers'])} changed hunks/markers")

    elif cmd_id == "git log":
        commits = fixture["expected_commits"]
        missing_shas = [c["sha"] for c in commits if c["sha"] not in out_text]
        missing_subjs = [c["subject"] for c in commits if c["subject"] not in out_text]
        if missing_shas:
            flags.append(f"dropped {len(missing_shas)}/{len(commits)} commits (SHAs missing)")
        elif missing_subjs:
            flags.append(f"altered/truncated {len(missing_subjs)}/{len(commits)} commit subjects")
        # Check whether commit refs/tags present in raw output were stripped
        for marker in ("v0.2.0", "v0.1.0"):
            if marker in raw_text and marker not in out_text:
                flags.append(f"drops ref/tag '{marker}'")
                break
        if impl != "btk" and re.search(r"\(\d+\s+(seconds?|minutes?|hours?|days?|weeks?|months?|years?)\s+ago\)", out_text):
            flags.append("replaces absolute dates with relative timestamps")

    elif cmd_id == "ls":
        entries = fixture["expected_entries"]
        missing = [e for e in entries if e not in out_text]
        if missing:
            flags.append(f"dropped {len(missing)}/{len(entries)} entries")
        # Check whether `.` and `..` from `ls -la` were dropped
        has_dot = any(re.search(r"(^|\s)\.$", ln) for ln in out_text.splitlines())
        has_dotdot = any(re.search(r"(^|\s)\.\.$", ln) for ln in out_text.splitlines())
        if not (has_dot and has_dotdot):
            flags.append("omits '.' and/or '..' entries from `ls -la`")
        if not any(" -> " in ln for ln in out_text.splitlines()):
            flags.append("drops symlink targets (' -> ')")

    elif cmd_id == "find":
        expected = set(fixture["expected_paths"])
        if impl == "btk":
            rec = reconstruct_btk_find(out_text)
            if rec != expected:
                missing_n = len(expected - (rec or set()))
                flags.append(f"lossy find reconstruction (missing {missing_n}/{len(expected)})")
        else:
            # rtk-oss uses compact directory grouping without `./` prefix; check each filename & subdir
            found_count = 0
            for full_p in expected:
                rel = full_p[2:] if full_p.startswith("./") else full_p
                base = os.path.basename(rel)
                parent = os.path.dirname(rel)
                if rel in out_text or (parent in out_text and base in out_text):
                    found_count += 1
            if found_count < len(expected):
                flags.append(f"truncated/dropped {len(expected) - found_count}/{len(expected)} files")

    elif cmd_id in ("grep", "rg"):
        expected_ids = fixture["expected_match_ids"]
        if impl == "btk":
            raw_rec = parse_raw_search(raw_text)
            btk_rec = reconstruct_btk_search(out_text)
            if btk_rec != raw_rec:
                flags.append("lossy search reconstruction vs raw")
        else:
            missing_ids = [mid for mid in expected_ids if mid not in out_text]
            if missing_ids:
                flags.append(f"truncated/dropped {len(missing_ids)}/{len(expected_ids)} match lines")
            missing_files = [f for f in fixture["expected_files"] if f not in out_text]
            if missing_files:
                flags.append(f"dropped {len(missing_files)}/{len(fixture['expected_files'])} matching files")

    # Detect explicit truncation ellipses or raw-history recall hooks emitted by compressors
    if impl != "btk" and re.search(r"(\.\.\.\s*\+?\d+|\btruncated\b|\bmore (files|lines|matches|entries|commits)\b)", out_text, re.I):
        if not any("truncat" in f or "dropped" in f for f in flags):
            flags.append("emits truncation marker")
    if impl != "btk" and "rtk recall " in out_text:
        flags.append("persists hidden output via `rtk recall`")
    if impl != "btk" and len(res.stdout) == len(raw_res.stdout) and cmd_id in ("grep", "rg"):
        flags.append("unfiltered passthrough (0.0% saved) for standard `-rn`/`-n` flags")

    return {
        "lossless": len(flags) == 0,
        "flags": flags,
    }


# ---------------------------------------------------------------------------
# Metadata collection
# ---------------------------------------------------------------------------


def first_line(argv: list[str], fallback: str = "unknown") -> str:
    try:
        rc, out, err = run_cmd_simple(argv)
        text = (out or err).strip()
        if rc == 0 and text:
            return text.splitlines()[0].strip()
    except OSError:
        pass
    return fallback


def detect_cpu_and_ram() -> dict[str, Any]:
    cpu = platform.processor() or "unknown"
    cores = os.cpu_count() or 0
    ram_gib: float | None = None
    os_pretty = f"{platform.system()} {platform.release()}"

    if sys.platform.startswith("linux"):
        try:
            with open("/proc/cpuinfo", encoding="utf-8") as fh:
                for line in fh:
                    if line.startswith("model name"):
                        cpu = line.split(":", 1)[1].strip()
                        break
        except OSError:
            pass
        try:
            with open("/proc/meminfo", encoding="utf-8") as fh:
                for line in fh:
                    if line.startswith("MemTotal:"):
                        kb = int(line.split()[1])
                        ram_gib = round(kb / (1024 * 1024), 2)
                        break
        except OSError:
            pass
        try:
            with open("/etc/os-release", encoding="utf-8") as fh:
                for line in fh:
                    if line.startswith("PRETTY_NAME="):
                        os_pretty = line.split("=", 1)[1].strip().strip('"')
                        break
        except OSError:
            pass
    elif sys.platform == "darwin":
        cpu = first_line(["sysctl", "-n", "machdep.cpu.brand_string"], fallback=cpu)
        mem_str = first_line(["sysctl", "-n", "hw.memsize"], fallback="")
        if mem_str.isdigit():
            ram_gib = round(int(mem_str) / (1024**3), 2)
        prod = first_line(["sw_vers", "-productName"], fallback="macOS")
        ver = first_line(["sw_vers", "-productVersion"], fallback="")
        build = first_line(["sw_vers", "-buildVersion"], fallback="")
        os_pretty = f"{prod} {ver} ({build})".strip()

    return {
        "os": platform.system(),
        "os_pretty": os_pretty,
        "kernel": platform.release(),
        "arch": platform.machine(),
        "cpu": cpu,
        "cores": cores,
        "ram_gib": ram_gib,
    }


def collect_metadata(root: Path, btk_path: Path, rtk_path: Path, warmup: int, samples: int, seed: int) -> dict[str, Any]:
    blood_bin = root / ".toolchain" / "blood"
    rtk_available = rtk_path.is_file() and os.access(rtk_path, os.X_OK)

    ls_ver = first_line(["ls", "--version"], fallback="BSD ls (no --version)")
    find_ver = first_line(["find", "--version"], fallback="BSD find (no --version)")
    grep_ver = first_line(["grep", "--version"], fallback="BSD grep")
    rg_ver = first_line(["rg", "--version"], fallback="missing")
    git_ver = first_line(["git", "--version"], fallback="missing")

    btk_size = btk_path.stat().st_size if btk_path.is_file() else None
    rtk_size = rtk_path.stat().st_size if rtk_available else None

    time_bin, time_flavor = find_external_time_bin()
    if time_bin and time_flavor == "gnu":
        rss_note = f"Dedicated external GNU time (`{time_bin} -f %M`, KiB -> MiB) avoiding Python/tiktoken fork RSS contamination; for wrappers reflects max(wrapper, child)."
    elif time_bin and time_flavor == "bsd":
        rss_note = f"Dedicated external BSD time (`{time_bin} -l`, bytes -> MiB) avoiding Python/tiktoken fork RSS contamination; for wrappers reflects max(wrapper, child)."
    else:
        rss_note = "UNAVAILABLE (no external `time` binary found on PATH)."

    return {
        "host": detect_cpu_and_ram(),
        "blood_version": first_line([str(blood_bin), "--version"], fallback="unknown"),
        "btk_version": first_line([str(btk_path), "--version"], fallback="unknown"),
        "rtk_available": rtk_available,
        "rtk_version": first_line([str(rtk_path), "--version"], fallback="BLOCKED") if rtk_available else "BLOCKED",
        "rtk_pinned_commit": RTK_PINNED_COMMIT,
        "commands": {
            "git": git_ver,
            "rg": rg_ver,
            "grep": grep_ver,
            "ls": ls_ver,
            "find": find_ver,
        },
        "binary_sizes_bytes": {
            "btk": btk_size,
            "rtk_oss": rtk_size,
        },
        "harness": {
            "python_version": platform.python_version(),
            "estimated_token_formula": EST_TOKEN_FORMULA,
            "reference_tokenizer": f"tiktoken {_TIKTOKEN_VERSION} ({TOKENIZER_ENCODING})" if _TIKTOKEN_VERSION else f"UNAVAILABLE ({_TIKTOKEN_ERROR})",
            "tiktoken_available": _TIKTOKEN_ENC is not None,
            "tiktoken_version": _TIKTOKEN_VERSION,
            "tiktoken_encoding": TOKENIZER_ENCODING,
            "warmup_runs": warmup,
            "sample_runs": samples,
            "order_seed": seed,
            "rss_method": time_flavor or "unavailable",
            "rss_unit_note": rss_note,
        },
    }


# ---------------------------------------------------------------------------
# Benchmark runner
# ---------------------------------------------------------------------------


@dataclass
class BenchCase:
    cmd_id: str
    cwd: Path
    argv: list[str]
    fixture: dict[str, Any]


def run_benchmark_suite(
    root: Path,
    btk_path: Path,
    rtk_path: Path,
    warmup: int,
    samples: int,
    seed: int,
) -> dict[str, Any]:
    meta = collect_metadata(root, btk_path, rtk_path, warmup, samples, seed)
    rtk_available = bool(meta["rtk_available"])
    rng = random.Random(seed)

    with tempfile.TemporaryDirectory(prefix="btk-bench-") as tmp_str:
        work = Path(tmp_str)
        env = make_isolated_env(work)

        # Build all deterministic fixtures inside temp workspace
        f_status = build_git_status_fixture(work, env)
        f_diff = build_git_diff_fixture(work, env)
        f_log = build_git_log_fixture(work, env)
        f_ls = build_ls_fixture(work)
        f_find = build_find_fixture(work)
        f_search = build_search_fixture(work)

        cases = [
            BenchCase("git status", f_status["cwd"], f_status["argv"], f_status),
            BenchCase("git diff", f_diff["cwd"], f_diff["argv"], f_diff),
            BenchCase("git log", f_log["cwd"], f_log["argv"], f_log),
            BenchCase("ls", f_ls["cwd"], f_ls["argv"], f_ls),
            BenchCase("find", f_find["cwd"], f_find["argv"], f_find),
            BenchCase(
                "grep",
                f_search["cwd"],
                ["grep", "-rn", "FILTER_BUDGET_CHECK", "src"],
                f_search,
            ),
            BenchCase(
                "rg",
                f_search["cwd"],
                ["rg", "-n", "FILTER_BUDGET_CHECK", "src"],
                f_search,
            ),
        ]

        out_file = work / "stdout.bin"
        err_file = work / "stderr.bin"
        rss_file = work / "rss.txt"
        time_bin, time_flavor = find_external_time_bin()
        rss_samples_count = min(5, max(3, samples))
        results: list[dict[str, Any]] = []

        for case in cases:
            tool_argvs: dict[str, list[str]] = {
                "raw": case.argv,
                "btk_bypass": [str(btk_path), "bypass", *case.argv],
                "btk": [str(btk_path), *case.argv],
            }
            if rtk_available:
                tool_argvs["rtk_oss"] = [str(rtk_path), *case.argv]

            tools = list(tool_argvs.keys())

            # Capture representative output once per tool for byte/token/integrity inspection
            captured: dict[str, RunMeasurement] = {}
            for tool in tools:
                captured[tool] = measure_once(
                    tool_argvs[tool], case.cwd, env, out_file, err_file, capture_bytes=True
                )

            # Warm-up runs (randomized interleaved order)
            for _ in range(warmup):
                order = list(tools)
                rng.shuffle(order)
                for tool in order:
                    measure_once(tool_argvs[tool], case.cwd, env, out_file, err_file, capture_bytes=False)

            # Measured latency samples (randomized interleaved order per iteration; zero wrapper overhead)
            latencies: dict[str, list[float]] = {t: [] for t in tools}
            for _ in range(samples):
                order = list(tools)
                rng.shuffle(order)
                for tool in order:
                    m = measure_once(tool_argvs[tool], case.cwd, env, out_file, err_file, capture_bytes=False)
                    latencies[tool].append(m.elapsed_ms)

            # Dedicated peak-RSS pass via external `time` (uncontaminated by Python/tiktoken RSS)
            rss_kib: dict[str, list[float]] = {t: [] for t in tools}
            if time_bin and time_flavor:
                for _ in range(rss_samples_count):
                    for tool in tools:
                        val = measure_rss_kib_once(
                            time_bin, time_flavor, tool_argvs[tool], case.cwd, env, out_file, err_file, rss_file
                        )
                        if val is not None:
                            rss_kib[tool].append(val)

            raw_cap = captured["raw"]
            raw_text = raw_cap.stdout.decode("utf-8", errors="replace")
            raw_bytes = len(raw_cap.stdout)
            raw_est = est_tokens(raw_text)
            raw_ref = ref_tokens(raw_text)
            raw_med_ms = statistics.median(latencies["raw"])

            tool_summaries: dict[str, Any] = {}
            for tool in tools:
                cap = captured[tool]
                txt = cap.stdout.decode("utf-8", errors="replace")
                out_bytes = len(cap.stdout)
                out_est = est_tokens(txt)
                out_ref = ref_tokens(txt)
                med_ms = statistics.median(latencies[tool])
                p95_ms = percentile_nearest_rank(latencies[tool], 95.0)
                med_rss_kib = statistics.median(rss_kib[tool]) if rss_kib[tool] else None
                max_rss_kib = max(rss_kib[tool]) if rss_kib[tool] else None

                audit = (
                    {"lossless": True, "flags": []}
                    if tool in ("raw", "btk_bypass")
                    else audit_output(case.cmd_id, tool, case.fixture, raw_cap, cap)
                )
                if tool == "btk_bypass":
                    bypass_flags: list[str] = []
                    if cap.exit_code != raw_cap.exit_code:
                        bypass_flags.append(f"exit_code_diff ({cap.exit_code} != {raw_cap.exit_code})")
                    if cap.stdout != raw_cap.stdout and case.cmd_id != "rg":
                        bypass_flags.append("stdout_diff")
                    elif case.cmd_id == "rg" and sorted(txt.splitlines()) != sorted(raw_text.splitlines()):
                        bypass_flags.append("stdout_diff")
                    if cap.stderr != raw_cap.stderr:
                        bypass_flags.append("stderr_diff")
                    audit = {"lossless": len(bypass_flags) == 0, "flags": bypass_flags}

                tool_summaries[tool] = {
                    "exit_code": cap.exit_code,
                    "bytes": out_bytes,
                    "byte_reduction_pct": savings_pct_or_none(raw_bytes, out_bytes),
                    "byte_reduction_display": format_savings(raw_bytes, out_bytes),
                    "est_tokens": out_est,
                    "est_token_reduction_pct": savings_pct_or_none(raw_est, out_est),
                    "est_token_reduction_display": format_savings(raw_est, out_est),
                    "ref_tokens": out_ref,
                    "ref_token_reduction_pct": savings_pct_or_none(raw_ref, out_ref),
                    "ref_token_reduction_display": format_savings(raw_ref, out_ref),
                    "latency_median_ms": round(med_ms, 3),
                    "latency_p95_ms": round(p95_ms, 3),
                    "latency_delta_vs_raw_ms": round(med_ms - raw_med_ms, 3),
                    "rss_median_kib": round(med_rss_kib, 1) if med_rss_kib is not None else None,
                    "rss_max_kib": round(max_rss_kib, 1) if max_rss_kib is not None else None,
                    "rss_median_mib": round(med_rss_kib / 1024.0, 2) if med_rss_kib is not None else None,
                    "rss_max_mib": round(max_rss_kib / 1024.0, 2) if max_rss_kib is not None else None,
                    "audit": audit,
                }

            btk_bypass_med = tool_summaries["btk_bypass"]["latency_median_ms"]
            btk_med = tool_summaries["btk"]["latency_median_ms"]
            tool_summaries["btk"]["latency_delta_vs_bypass_ms"] = round(btk_med - btk_bypass_med, 3)

            results.append(
                {
                    "command": case.cmd_id,
                    "argv": case.argv,
                    "fixture": case.fixture["description"],
                    "tools": tool_summaries,
                }
            )

    return {
        "metadata": meta,
        "results": results,
    }


# ---------------------------------------------------------------------------
# Rendering (Markdown & terminal table)
# ---------------------------------------------------------------------------


def fmt_mib(byte_count: int | None) -> str:
    if byte_count is None:
        return "BLOCKED"
    return f"{byte_count:,} B ({byte_count / (1024 * 1024):.2f} MiB)"


def render_markdown(report: dict[str, Any]) -> str:
    meta = report["metadata"]
    host = meta["host"]
    h = meta["harness"]
    sizes = meta["binary_sizes_bytes"]
    rows = report["results"]

    lines: list[str] = []
    lines.append("### Environment & Harness Configuration")
    lines.append("")
    lines.append(f"- **Host OS / Kernel**: {host['os_pretty']} (`{host['os']} {host['kernel']} {host['arch']}`)")
    lines.append(f"- **CPU / RAM**: {host['cpu']} ({host['cores']} vCPU/cores), {host['ram_gib']} GiB RAM")
    lines.append(f"- **Blood compiler**: `{meta['blood_version']}`")
    lines.append(f"- **BTK**: `{meta['btk_version']}` — binary size: **{fmt_mib(sizes['btk'])}**")
    lines.append(
        f"- **RTK reference (`rtk-oss`, Apache-2.0)**: `{meta['rtk_version']}` "
        f"(pinned commit `{meta['rtk_pinned_commit']}`, `RTK_TELEMETRY_DISABLED=1`, never runs `rtk init`) "
        f"— binary size: **{fmt_mib(sizes['rtk_oss'])}**"
    )
    cmds = meta["commands"]
    lines.append(
        f"- **Commands**: `git`: `{cmds['git']}` | `rg`: `{cmds['rg']}` | "
        f"`grep`: `{cmds['grep']}` | `ls`: `{cmds['ls']}` | `find`: `{cmds['find']}`"
    )
    lines.append(
        f"- **Sampling**: {h['warmup_runs']} warm-up runs + {h['sample_runs']} measured samples per command, "
        f"randomized tool order per iteration (`seed={h['order_seed']}`)"
    )
    lines.append(
        f"- **Token metrics**: Estimated heuristic `{h['estimated_token_formula']}`; "
        f"Reference tokenizer `{h['reference_tokenizer']}` (Python {h['python_version']}, harness-only — zero BTK runtime dependency)"
    )
    lines.append(f"- **Memory metric**: {h['rss_unit_note']}")
    lines.append("")

    # Table 1: Size & Token Compression
    lines.append("### Size & Token Compression (Bytes, Estimated Tokens, `tiktoken o200k_base`)")
    lines.append("")
    lines.append(
        "| Command | Raw Bytes | BTK Bytes (Saved) | RTK-OSS Bytes (Saved) | "
        "Raw Est Tok | BTK Est Tok (Saved) | RTK-OSS Est Tok (Saved) | "
        "Raw `o200k` | BTK `o200k` (Saved) | RTK-OSS `o200k` (Saved) |"
    )
    lines.append("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for r in rows:
        t = r["tools"]
        raw = t["raw"]
        btk = t["btk"]
        rtk = t.get("rtk_oss")
        rtk_b = f"{rtk['bytes']:,} ({rtk['byte_reduction_display']})" if rtk else "BLOCKED"
        rtk_e = f"{rtk['est_tokens']:,} ({rtk['est_token_reduction_display']})" if rtk else "BLOCKED"
        raw_ref_s = f"{raw['ref_tokens']:,}" if raw["ref_tokens"] is not None else "n/a"
        btk_ref_s = (
            f"{btk['ref_tokens']:,} ({btk['ref_token_reduction_display']})"
            if btk["ref_tokens"] is not None
            else "n/a"
        )
        rtk_ref_s = (
            f"{rtk['ref_tokens']:,} ({rtk['ref_token_reduction_display']})"
            if (rtk and rtk["ref_tokens"] is not None)
            else ("BLOCKED" if not rtk else "n/a")
        )
        lines.append(
            f"| `{r['command']}` | {raw['bytes']:,} | {btk['bytes']:,} ({btk['byte_reduction_display']}) | {rtk_b} | "
            f"{raw['est_tokens']:,} | {btk['est_tokens']:,} ({btk['est_token_reduction_display']}) | {rtk_e} | "
            f"{raw_ref_s} | {btk_ref_s} | {rtk_ref_s} |"
        )
    lines.append("")

    # Table 2: Latency & Peak Memory Breakdown
    lines.append("### Latency (Median / p95 ms), Overhead Breakdown & Peak RSS (MiB)")
    lines.append("")
    lines.append(
        "| Command | Raw med / p95 | `btk bypass` med / p95 (Δ vs raw) | "
        "`btk` med / p95 (Δ vs raw / Δ vs bypass) | `rtk-oss` med / p95 (Δ vs raw) | "
        "Peak RSS med (Raw / Bypass / BTK / RTK) |"
    )
    lines.append("| --- | ---: | ---: | ---: | ---: | ---: |")
    for r in rows:
        t = r["tools"]
        raw = t["raw"]
        byp = t["btk_bypass"]
        btk = t["btk"]
        rtk = t.get("rtk_oss")
        def _rss(d: dict[str, Any] | None) -> str:
            if not d or d.get("rss_median_mib") is None:
                return "n/a"
            return f"{d['rss_median_mib']:.2f}"

        rtk_lat = (
            f"{rtk['latency_median_ms']:.2f} / {rtk['latency_p95_ms']:.2f} ({rtk['latency_delta_vs_raw_ms']:+.2f})"
            if rtk
            else "BLOCKED"
        )
        lines.append(
            f"| `{r['command']}` | {raw['latency_median_ms']:.2f} / {raw['latency_p95_ms']:.2f} | "
            f"{byp['latency_median_ms']:.2f} / {byp['latency_p95_ms']:.2f} ({byp['latency_delta_vs_raw_ms']:+.2f}) | "
            f"{btk['latency_median_ms']:.2f} / {btk['latency_p95_ms']:.2f} "
            f"({btk['latency_delta_vs_raw_ms']:+.2f} / {btk['latency_delta_vs_bypass_ms']:+.2f}) | "
            f"{rtk_lat} | "
            f"{_rss(raw)} / {_rss(byp)} / {_rss(btk)} / {_rss(rtk)} |"
        )
    lines.append("")

    # Table 3: Data-Integrity & Truncation Audit
    lines.append("### Data-Integrity, Truncation & Exit-Code Audit")
    lines.append("")
    lines.append("| Command | Fixture | BTK Status | `rtk-oss` Status & Observed Differences |")
    lines.append("| --- | --- | --- | --- |")
    for r in rows:
        t = r["tools"]
        btk_a = t["btk"]["audit"]
        btk_note = "PASS (lossless)" if btk_a["lossless"] else "FLAG: " + "; ".join(btk_a["flags"])
        rtk = t.get("rtk_oss")
        if not rtk:
            rtk_note = "BLOCKED"
        else:
            rtk_a = rtk["audit"]
            rtk_note = "PASS (no drop detected)" if rtk_a["lossless"] else "**FLAG**: " + "; ".join(rtk_a["flags"])
        lines.append(f"| `{r['command']}` | {r['fixture']} | {btk_note} | {rtk_note} |")
    lines.append("")
    return "\n".join(lines)


def print_terminal_summary(report: dict[str, Any]) -> None:
    meta = report["metadata"]
    host = meta["host"]
    h = meta["harness"]
    sizes = meta["binary_sizes_bytes"]
    print("=== BTK M3 Benchmark Summary ===")
    print(f"Host: {host['os_pretty']} ({host['arch']}, {host['cpu']}, {host['cores']} cores, {host['ram_gib']} GiB)")
    print(f"Blood: {meta['blood_version']} | BTK: {meta['btk_version']} ({fmt_mib(sizes['btk'])})")
    print(f"RTK-OSS: {meta['rtk_version']} ({fmt_mib(sizes['rtk_oss'])}) | Tokenizer: {h['reference_tokenizer']}")
    print(f"Samples: warmup={h['warmup_runs']}, n={h['sample_runs']}, seed={h['order_seed']}")
    print("")
    print(
        f"{'COMMAND':<12} {'RAW B':>8} {'BTK B (SAVE)':>18} {'RTK B (SAVE)':>18} "
        f"{'BTK o200k':>14} {'RAW ms':>8} {'BTK ms':>8} {'RTK ms':>8}  NOTES"
    )
    print("-" * 118)
    for r in report["results"]:
        t = r["tools"]
        raw = t["raw"]
        btk = t["btk"]
        rtk = t.get("rtk_oss")
        btk_b = f"{btk['bytes']} ({btk['byte_reduction_display']})"
        rtk_b = f"{rtk['bytes']} ({rtk['byte_reduction_display']})" if rtk else "BLOCKED"
        btk_t = (
            f"{btk['ref_tokens']} ({btk['ref_token_reduction_display']})"
            if btk["ref_tokens"] is not None
            else f"{btk['est_tokens']}e"
        )
        rtk_ms = f"{rtk['latency_median_ms']:.2f}" if rtk else "n/a"
        notes: list[str] = []
        if not btk["audit"]["lossless"]:
            notes.append("BTK:" + ",".join(btk["audit"]["flags"]))
        if rtk and not rtk["audit"]["lossless"]:
            notes.append("RTK:" + "; ".join(rtk["audit"]["flags"]))
        note_str = " | ".join(notes) if notes else "OK"
        print(
            f"{r['command']:<12} {raw['bytes']:>8} {btk_b:>18} {rtk_b:>18} "
            f"{btk_t:>14} {raw['latency_median_ms']:>8.2f} {btk['latency_median_ms']:>8.2f} {rtk_ms:>8}  {note_str}"
        )


def main() -> int:
    parser = argparse.ArgumentParser(description="BTK reproducible M3 benchmark harness.")
    parser.add_argument("--warmup", type=int, default=3, help="Warm-up runs per tool/command (default: 3)")
    parser.add_argument("--samples", type=int, default=20, help="Measured samples per tool/command (default: 20)")
    parser.add_argument("--seed", type=int, default=42, help="PRNG seed for interleaved tool order (default: 42)")
    parser.add_argument("--quick", action="store_true", help="Short pass (warmup=1, samples=5) for local validation")
    parser.add_argument("--btk", default="build/btk", help="Path to btk binary")
    parser.add_argument("--rtk", default=".toolchain/rtk-oss/rtk", help="Path to pinned Apache-2.0 rtk-oss binary")
    parser.add_argument("--json", dest="json_out", help="Optional path to write full JSON report")
    parser.add_argument("--markdown", dest="md_out", help="Optional path to write Markdown report tables")
    args = parser.parse_args()

    warmup = 1 if args.quick else args.warmup
    samples = 5 if args.quick else args.samples
    if warmup < 0 or samples < 1:
        print("ERROR: --warmup must be >= 0 and --samples must be >= 1", file=sys.stderr)
        return 2

    root = Path(__file__).resolve().parent.parent
    btk_path = (root / args.btk).resolve() if not os.path.isabs(args.btk) else Path(args.btk)
    rtk_path = (root / args.rtk).resolve() if not os.path.isabs(args.rtk) else Path(args.rtk)

    if not (btk_path.is_file() and os.access(btk_path, os.X_OK)):
        print(f"ERROR: BTK binary not executable: {btk_path} (run scripts/build.sh first)", file=sys.stderr)
        return 1

    report = run_benchmark_suite(root, btk_path, rtk_path, warmup, samples, args.seed)
    print_terminal_summary(report)

    if args.json_out:
        out_p = Path(args.json_out)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"\nWrote JSON report: {out_p}")

    if args.md_out:
        out_p = Path(args.md_out)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text(render_markdown(report), encoding="utf-8")
        print(f"Wrote Markdown report: {out_p}")

    # Fail if BTK itself failed lossless audit on any command
    btk_failures = [r["command"] for r in report["results"] if not r["tools"]["btk"]["audit"]["lossless"]]
    if btk_failures:
        print(f"ERROR: BTK integrity audit flagged: {', '.join(btk_failures)}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
