#!/usr/bin/env python3
"""Reproducible BTK synthetic benchmark harness.

Compares raw commands, `build/btk bypass` (passthrough overhead), `build/btk` (filtered),
and pinned Apache-2.0 `.toolchain/rtk-oss/rtk` (v1.4.0, commit 53db0fe8254ac6589b4c7f8ff8e4d00b880a3a56)
across all supported commands (`git status`, `git diff`, `git log`, `git show`, `git grep`,
`ls`, `find`, `grep`, `grep` expanded flags, `rg`, `rg` expanded flags, and `btk test` pass/fail)
plus a dedicated stats-recording overhead comparison (`btk git status` with stats enabled vs
`BTK_NO_STATS=1`) using deterministic fixtures inside an isolated temporary workspace.

Harness-only `tiktoken` (`o200k_base`) provides reference token counts; BTK itself has zero
Python or tiktoken runtime dependency.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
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
        "BTK_NO_STATS",
        "BTK_NO_REWRITE",
        "NO_COLOR",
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


def probe_time_candidate(cand: str, host_platform: str) -> str | None:
    """Probe an external `time` executable by actual behavior rather than assuming OS defaults.

    - On Darwin (`macOS`), `getrusage(2)` reports `ru_maxrss` in bytes; only accept a BSD `time`
      that exits 0 on `-l true` and emits `<bytes> maximum resident set size` on stderr.
      GNU `time` (e.g. from Homebrew/Nix on macOS) rejects `-l` with exit 125 and is skipped.
    - On Linux / other platforms, probe GNU `-o <file> -f %M true` and require exit 0 plus an
      integer KiB value written to `<file>`.
    """
    if not (os.path.isfile(cand) and os.access(cand, os.X_OK)):
        return None
    if host_platform == "darwin":
        rc, _, err = run_cmd_simple([cand, "-l", "true"])
        if rc == 0 and re.search(r"^\s*\d+\s+maximum resident set size\b", err, re.MULTILINE):
            return "bsd"
        return None

    with tempfile.TemporaryDirectory(prefix="btk-time-probe-") as td:
        probe_file = Path(td) / "rss.txt"
        rc, _, _ = run_cmd_simple([cand, "-o", str(probe_file), "-f", "%M", "true"])
        if rc == 0 and probe_file.is_file():
            try:
                raw_txt = probe_file.read_text(encoding="utf-8").strip().splitlines()[-1].strip()
                if raw_txt.isdigit():
                    return "gnu"
            except (OSError, IndexError):
                pass
    return None


def find_external_time_bin(
    candidates: list[str] | None = None,
    host_platform: str | None = None,
) -> tuple[str | None, str | None]:
    """Locate a verified external `time` binary for uncontaminated per-child peak RSS measurement.

    Spawning directly from a Python process that has loaded `tiktoken` (~117 MiB RSS) causes
    Linux `wait4(2)` after `vfork`/`posix_spawn` to inherit the parent's `hiwater_rss`. Running
    the target command via a tiny external `time` binary avoids parent RSS contamination.
    Returns `(path, flavor)` where flavor is `'gnu'` or `'bsd'`, or `(None, None)`.
    """
    plat = sys.platform if host_platform is None else host_platform
    if candidates is None:
        ordered: list[str] = []
        which_time = shutil.which("time")
        usr_bin_time = "/usr/bin/time" if (os.path.isfile("/usr/bin/time") and os.access("/usr/bin/time", os.X_OK)) else None
        if plat == "darwin":
            # Prefer Apple's native BSD `/usr/bin/time` ahead of any Homebrew/Nix GNU `time` on PATH.
            if usr_bin_time:
                ordered.append(usr_bin_time)
            if which_time and which_time not in ordered:
                ordered.append(which_time)
        else:
            if which_time:
                ordered.append(which_time)
            if usr_bin_time and usr_bin_time not in ordered:
                ordered.append(usr_bin_time)
    else:
        ordered = list(candidates)

    for cand in ordered:
        flavor = probe_time_candidate(cand, plat)
        if flavor is not None:
            return cand, flavor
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
) -> tuple[float | None, int]:
    """Measure uncontaminated child peak RSS (KiB) and exit code via external `time` binary."""
    if time_flavor == "gnu":
        cmd = [time_bin, "-o", str(rss_file), "-f", "%M", *argv]
        with open(out_file, "wb") as fout, open(err_file, "wb") as ferr:
            proc = subprocess.run(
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
            return float(int(raw_txt)), proc.returncode
        except (OSError, IndexError, ValueError):
            return None, proc.returncode

    if time_flavor == "bsd":
        cmd = [time_bin, "-l", *argv]
        with open(out_file, "wb") as fout, open(err_file, "wb") as ferr:
            proc = subprocess.run(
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
                return float(int(m.group(1))) / 1024.0, proc.returncode
        except (OSError, ValueError):
            return None, proc.returncode
        return None, proc.returncode
    return None, 0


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
    expected_staged = {("M", p) for p in staged_mod} | {("A", p) for p in staged_add} | {("D", p) for p in staged_del}
    expected_unstaged = {("M", p) for p in unstaged_mod}
    expected_untracked = set(untracked)
    return {
        "cwd": repo,
        "argv": ["git", "status"],
        "description": "Multi-dir repo: 6 staged (3M/2A/1D), 8 unstaged modified, 8 untracked (22 changed paths)",
        "expected_paths": expected_paths,
        "expected_branch": "main",
        "expected_staged": expected_staged,
        "expected_unstaged": expected_unstaged,
        "expected_untracked": expected_untracked,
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

    commits_meta: list[dict[str, Any]] = []
    for i in range(1, 41):
        author_name, author_email = authors[(i - 1) % len(authors)]
        area = areas[(i - 1) % len(areas)]
        day = 1 + ((i - 1) // 2)
        hour = 9 + ((i - 1) % 2) * 5
        iso_date = f"2026-11-{day:02d}"
        ts = f"{iso_date}T{hour:02d}:15:00+00:00"
        subject = f"feat({area}): deterministic milestone update #{i:02d}"
        body_lines_list: list[str] = []
        msg = subject
        if i % 3 == 0:
            body_lines_list = [
                f"Preserve exact parser invariants for case #{i:02d}.",
                "Verified against unit and differential regression tests.",
            ]
            msg += "\n\n" + "\n".join(body_lines_list)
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
        commits_meta.append(
            {
                "sha": short_sha,
                "author": author_name,
                "date": iso_date,
                "subject": subject,
                "body_lines": len(body_lines_list),
                "body_texts": body_lines_list,
            }
        )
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

    expected_symlinks: list[str] = []
    for i in range(1, 5):
        link_name = f"alias_{i:02d}.blood"
        target_name = f"component_{i:02d}.blood"
        os.symlink(target_name, ls_dir / link_name)
        expected_entries.append(link_name)
        expected_symlinks.append(f"{link_name} -> {target_name}")

    return {
        "cwd": ls_dir,
        "argv": ["ls", "-la"],
        "description": "60 workspace entries (48 files, 8 subdirs, 4 symlinks) plus `.` and `..` (`ls -la`)",
        "expected_entries": expected_entries,
        "expected_symlinks": expected_symlinks,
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


def build_git_show_fixture(root: Path, env: dict[str, str]) -> dict[str, Any]:
    """Commit with multi-line body and 3 modified source files (9 hunks total) for `git show HEAD`."""
    repo = root / "git_show_repo"
    init_git_repo(repo, env)
    files = [
        "src/cli/dispatch.blood",
        "src/filters/git/show_parser.blood",
        "src/filters/search/line_grouper.blood",
    ]
    for idx, rel in enumerate(files, start=1):
        p = repo / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(make_realistic_source(idx, "before"), encoding="utf-8")

    git_run(repo, env, "add", ".")
    ts0 = "2026-12-01T10:00:00+00:00"
    git_run(
        repo,
        env,
        "commit",
        "-q",
        "-m",
        "Base snapshot",
        extra_env={"GIT_AUTHOR_DATE": ts0, "GIT_COMMITTER_DATE": ts0},
    )

    for idx, rel in enumerate(files, start=1):
        (repo / rel).write_text(make_realistic_source(idx, "after"), encoding="utf-8")

    subject = "feat(git-show): compress commit header and unified diff hunks"
    body_lines = [
        "Combine compact commit summary formatting with diff context collapse.",
        "Preserve all file headers, hunk headers, and +/- change lines verbatim.",
    ]
    ts1 = "2026-12-18T14:30:00+00:00"
    git_run(
        repo,
        env,
        "commit",
        "-q",
        "-am",
        subject + "\n\n" + "\n".join(body_lines),
        extra_env={
            "GIT_AUTHOR_NAME": "Alice Chen",
            "GIT_AUTHOR_EMAIL": "alice@example.com",
            "GIT_COMMITTER_NAME": "Alice Chen",
            "GIT_COMMITTER_EMAIL": "alice@example.com",
            "GIT_AUTHOR_DATE": ts1,
            "GIT_COMMITTER_DATE": ts1,
        },
    )
    short_sha = git_run(repo, env, "rev-parse", "--short=7", "HEAD").strip()
    return {
        "cwd": repo,
        "argv": ["git", "show", "HEAD"],
        "description": "Commit with 2-line body + 3 modified source files (9 hunks total, `git show HEAD`)",
        "expected_commit": {
            "sha": short_sha,
            "author": "Alice Chen",
            "date": "2026-12-18",
            "subject": subject,
            "body_lines": len(body_lines),
            "body_texts": body_lines,
        },
        "expected_files": files,
    }


def build_git_grep_fixture(root: Path, env: dict[str, str]) -> dict[str, Any]:
    """Git repository with 24 tracked source files across 6 dirs (120 matches) for `git grep -n`."""
    repo = root / "git_grep_repo"
    init_git_repo(repo, env)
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
        p = repo / d
        p.mkdir(parents=True, exist_ok=True)
        for f_idx in range(1, 5):
            rel = f"{d}/handler_{d_idx}_{f_idx}.blood"
            expected_files.append(rel)
            lines: list[str] = [f"namespace btk.bench.gg_{d_idx}_{f_idx}", ""]
            for ln in range(1, 56):
                if ln in (6, 17, 28, 39, 50):
                    match_seq += 1
                    mid = f"GG_MATCH_{match_seq:03d}"
                    expected_match_ids.append(mid)
                    lines.append(f"    let budget_{ln} = FILTER_BUDGET_CHECK(buf, {ln}u64) // {mid}")
                else:
                    lines.append(f"    let local_step_{ln}: u64 = {ln}u64 + {f_idx}u64")
            (repo / rel).write_text("\n".join(lines) + "\n", encoding="utf-8")

    git_run(repo, env, "add", ".")
    ts = "2026-12-10T10:00:00+00:00"
    git_run(
        repo,
        env,
        "commit",
        "-q",
        "-m",
        "Tracked source tree for git grep benchmark",
        extra_env={"GIT_AUTHOR_DATE": ts, "GIT_COMMITTER_DATE": ts},
    )
    return {
        "cwd": repo,
        "argv": ["git", "grep", "-n", "FILTER_BUDGET_CHECK"],
        "description": "24 tracked source files across 6 dirs, 120 matches (`git grep -n FILTER_BUDGET_CHECK`)",
        "expected_files": expected_files,
        "expected_match_ids": expected_match_ids,
    }


def build_expanded_search_fixture(root: Path) -> dict[str, Any]:
    """Tree with `.git/`, hidden `.blood` file, `.md` noise, and 24 `.blood` files for expanded grep/rg flags."""
    tree = root / "search_expanded_tree"
    (tree / ".git").mkdir(parents=True, exist_ok=True)
    (tree / ".git" / "ignored_index.blood").write_text(
        "FILTER_BUDGET_CHECK // EXCLUDED_GIT_1\nFILTER_BUDGET_CHECK // EXCLUDED_GIT_2\n",
        encoding="utf-8",
    )
    (tree / ".hidden_cfg.blood").write_text(
        "// hidden config\n"
        "let h1 = FILTER_BUDGET_CHECK(buf, 1u64) // HIDDEN_MATCH_01\n"
        "let h2 = FILTER_BUDGET_CHECK(buf, 2u64) // HIDDEN_MATCH_02\n"
        "let h3 = FILTER_BUDGET_CHECK(buf, 3u64) // HIDDEN_MATCH_03\n",
        encoding="utf-8",
    )
    (tree / "notes.md").write_text(
        "FILTER_BUDGET_CHECK // EXCLUDED_MD_1\nFILTER_BUDGET_CHECK // EXCLUDED_MD_2\n",
        encoding="utf-8",
    )
    subdirs = [
        "src/cli",
        "src/execution",
        "src/registry",
        "src/filters/git",
        "src/filters/system",
        "src/filters/search",
    ]
    expected_match_ids: list[str] = ["HIDDEN_MATCH_01", "HIDDEN_MATCH_02", "HIDDEN_MATCH_03"]
    match_seq = 0
    for d_idx, d in enumerate(subdirs, start=1):
        p = tree / d
        p.mkdir(parents=True, exist_ok=True)
        (p / "README.md").write_text("FILTER_BUDGET_CHECK // EXCLUDED_SUB_MD\n", encoding="utf-8")
        for f_idx in range(1, 5):
            rel = f"{d}/handler_{d_idx}_{f_idx}.blood"
            lines: list[str] = [f"namespace btk.bench.exp_{d_idx}_{f_idx}", ""]
            for ln in range(1, 56):
                if ln in (6, 17, 28, 39, 50):
                    match_seq += 1
                    mid = f"EXP_MATCH_{match_seq:03d}"
                    expected_match_ids.append(mid)
                    lines.append(f"    let budget_{ln} = FILTER_BUDGET_CHECK(buf, {ln}u64) // {mid}")
                else:
                    lines.append(f"    let local_step_{ln}: u64 = {ln}u64 + {f_idx}u64")
            (tree / rel).write_text("\n".join(lines) + "\n", encoding="utf-8")

    return {
        "cwd": tree,
        "description_grep": "25 `.blood` files (123 matches) + excluded `.git/` & `.md` (`grep -rn --exclude-dir=.git --include=*.blood -I`)",
        "description_rg": "25 `.blood` files incl. `.hidden_cfg.blood` (123 matches) + excluded `.git/` & `.md` (`rg -n --hidden -g *.blood -g !.git/** --max-depth=4`)",
        "expected_match_ids": expected_match_ids,
        "excluded_markers": ["EXCLUDED_GIT_1", "EXCLUDED_MD_1", "EXCLUDED_SUB_MD"],
        "required_markers": ["HIDDEN_MATCH_01", "HIDDEN_MATCH_03"],
    }


def build_test_runner_fixtures(root: Path) -> tuple[dict[str, Any], dict[str, Any]]:
    """Deterministic Cargo-format passing (exit 0) and failing (exit 101) test output fixtures."""
    tdir = root / "test_runner_dir"
    tdir.mkdir(parents=True, exist_ok=True)

    pass_lines = ["running 40 tests"]
    for i in range(1, 41):
        pass_lines.append(f"test suite_{i // 10}::test_case_{i:02d} ... ok")
    pass_lines.append("")
    pass_lines.append(
        "test result: ok. 40 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.12s"
    )
    pass_file = tdir / "cargo_pass.txt"
    pass_file.write_text("\n".join(pass_lines) + "\n", encoding="utf-8")

    fail_lines = ["running 40 tests"]
    for i in range(1, 39):
        fail_lines.append(f"test suite_{i // 10}::test_case_{i:02d} ... ok")
    fail_lines.append("test suite_3::test_case_39 ... FAILED")
    fail_lines.append("test suite_4::test_case_40 ... ok")
    fail_lines.append("")
    fail_lines.append("failures:")
    fail_lines.append("")
    fail_lines.append("---- suite_3::test_case_39 stdout ----")
    fail_lines.append("thread 'suite_3::test_case_39' panicked at src/parser.rs:88:9:")
    fail_lines.append("assertion `left == right` failed")
    fail_lines.append("  left: 41")
    fail_lines.append(" right: 42")
    fail_lines.append("")
    fail_lines.append("failures:")
    fail_lines.append("    suite_3::test_case_39")
    fail_lines.append("")
    fail_lines.append(
        "test result: FAILED. 39 passed; 1 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.14s"
    )
    fail_file = tdir / "cargo_fail.txt"
    fail_file.write_text("\n".join(fail_lines) + "\n", encoding="utf-8")

    pass_fx = {
        "cwd": tdir,
        "argv": ["cat", str(pass_file)],
        "description": "40-test passing Cargo output (exit 0, deterministic `cat` fixture)",
        "expected_exit_code": 0,
        "expected_omitted": 40,
        "required_lines": [
            "running 40 tests",
            "test result: ok. 40 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.12s",
        ],
        "omitted_sample": "test suite_0::test_case_01 ... ok",
    }
    fail_fx = {
        "cwd": tdir,
        "argv": [
            "sh",
            "-c",
            'cat "$1"; printf "error: test failed, to rerun pass --lib\\n" >&2; exit 101',
            "_",
            str(fail_file),
        ],
        "description": "40-test Cargo output with 1 failure, panic/assertion details, stderr, exit 101",
        "expected_exit_code": 101,
        "expected_omitted": 39,
        "required_lines": [
            "running 40 tests",
            "test suite_3::test_case_39 ... FAILED",
            "---- suite_3::test_case_39 stdout ----",
            "thread 'suite_3::test_case_39' panicked at src/parser.rs:88:9:",
            "assertion `left == right` failed",
            "  left: 41",
            " right: 42",
            "test result: FAILED. 39 passed; 1 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.14s",
        ],
        "omitted_sample": "test suite_0::test_case_01 ... ok",
        "expected_stderr": "error: test failed, to rerun pass --lib\n",
    }
    return pass_fx, fail_fx


# ---------------------------------------------------------------------------
# Integrity / truncation / discrepancy auditors
# ---------------------------------------------------------------------------


def parse_btk_git_status(text: str) -> tuple[str | None, set[tuple[str, str]], set[tuple[str, str]], set[str]] | None:
    """Strictly parse BTK compressed `git status` output."""
    branch: str | None = None
    section: str | None = None
    staged: set[tuple[str, str]] = set()
    unstaged: set[tuple[str, str]] = set()
    untracked: set[str] = set()
    for line in text.splitlines():
        if line.startswith("branch: "):
            if branch is not None:
                return None
            branch = line[len("branch: ") :]
            section = None
        elif line == "staged:":
            section = "staged"
        elif line == "unstaged:":
            section = "unstaged"
        elif line == "untracked:":
            section = "untracked"
        elif line.startswith("  "):
            body = line[2:]
            if section in ("staged", "unstaged"):
                parts = body.split(" ", 1)
                if len(parts) != 2 or parts[0] not in ("M", "A", "D", "R", "C", "T") or not parts[1]:
                    return None
                target = staged if section == "staged" else unstaged
                target.add((parts[0], parts[1]))
            elif section == "untracked":
                if not body:
                    return None
                untracked.add(body)
            else:
                return None
        else:
            return None
    return branch, staged, unstaged, untracked


def parse_rtk_git_status(text: str) -> tuple[str | None, set[tuple[str, str]], set[tuple[str, str]], set[str]] | None:
    """Parse `rtk-oss` compact `git status` output (`* branch` + porcelain XY rows)."""
    branch: str | None = None
    staged: set[tuple[str, str]] = set()
    unstaged: set[tuple[str, str]] = set()
    untracked: set[str] = set()
    for line in text.splitlines():
        if not line:
            continue
        if line.startswith("* "):
            branch = line[2:].strip().split()[0]
        elif line.startswith("?? "):
            untracked.add(line[3:])
        elif len(line) >= 4 and line[2] == " ":
            x, y, path = line[0], line[1], line[3:]
            if x != " ":
                staged.add((x, path))
            if y != " ":
                unstaged.add((y, path))
        else:
            return None
    return branch, staged, unstaged, untracked


def parse_raw_unified_diff(text: str) -> list[dict[str, Any]] | None:
    """Parse raw unified `git diff` into per-file hunks with exact +/- lines and context counts."""
    files: list[dict[str, Any]] = []
    cur_file: dict[str, Any] | None = None
    cur_hunk: dict[str, Any] | None = None
    for line in text.splitlines():
        if line.startswith("diff --git "):
            m = re.match(r"^diff --git a/(.+) b/(.+)$", line)
            if not m:
                return None
            cur_file = {"path": m.group(2), "hunks": []}
            files.append(cur_file)
            cur_hunk = None
        elif line.startswith("@@ "):
            if cur_file is None:
                return None
            cur_hunk = {"header": line, "changes": [], "context_count": 0}
            cur_file["hunks"].append(cur_hunk)
        elif cur_hunk is not None:
            if line.startswith(("+", "-")) and not line.startswith(("+++ ", "--- ")):
                cur_hunk["changes"].append(line)
            elif line.startswith(" "):
                cur_hunk["context_count"] += 1
            elif line == r"\ No newline at end of file":
                cur_hunk["changes"].append(line)
            else:
                return None
    return files if files else None


def parse_btk_diff(text: str) -> list[dict[str, Any]] | None:
    """Strictly parse BTK compressed `git diff` output, verifying all +/- lines and context counts."""
    files: list[dict[str, Any]] = []
    cur_file: dict[str, Any] | None = None
    cur_hunk: dict[str, Any] | None = None
    omit_re = re.compile(r"^  \.\.\. \((\d+) unchanged\)$")
    for line in text.splitlines():
        if line.startswith("=== "):
            path = line[4:]
            if not path:
                return None
            cur_file = {"path": path, "hunks": []}
            files.append(cur_file)
            cur_hunk = None
        elif line.startswith("@@ "):
            if cur_file is None:
                return None
            cur_hunk = {"header": line, "changes": [], "context_count": 0}
            cur_file["hunks"].append(cur_hunk)
        elif cur_hunk is not None:
            m_omit = omit_re.match(line)
            if m_omit:
                n = int(m_omit.group(1))
                if n < 2:
                    return None
                cur_hunk["context_count"] += n
            elif line.startswith(("+", "-")):
                cur_hunk["changes"].append(line)
            elif line.startswith(" "):
                cur_hunk["context_count"] += 1
            elif line == r"\ No newline at end of file":
                cur_hunk["changes"].append(line)
            else:
                return None
        else:
            return None
    return files if files else None


def parse_rtk_diff(text: str, expected_files: list[str]) -> tuple[list[str], list[str], list[str]]:
    """Extract files, hunk headers, and all +/- change lines from `rtk-oss git diff` output."""
    lines = text.splitlines()
    start_idx = 0
    for idx, line in enumerate(lines):
        if line.strip() == "Changes:":
            start_idx = idx + 1
            break
    seen_files: list[str] = []
    hunk_headers: list[str] = []
    changes: list[str] = []
    expected_set = set(expected_files)
    in_hunk = False
    for line in lines[start_idx:]:
        stripped = line.strip()
        if stripped in expected_set:
            seen_files.append(stripped)
            in_hunk = False
        elif line.startswith("@@ "):
            hunk_headers.append(line)
            in_hunk = True
        elif in_hunk:
            if line.startswith(("+", "-")) and not re.match(r"^\s*\+\d+\s+-\d+$", line):
                changes.append(line)
            elif line == r"\ No newline at end of file":
                changes.append(line)
            elif re.match(r"^\s*\+\d+\s+-\d+$", line):
                in_hunk = False
    return seen_files, hunk_headers, changes


_BTK_LOG_RE = re.compile(
    r"^([0-9a-f]{7})(?: \(([^)]+)\))? (\d{4}-\d{2}-\d{2}) ([^:]+): (.+?)(?: \(\+(\d+) body lines?\))?$"
)


def parse_btk_git_log(text: str) -> list[dict[str, Any]] | None:
    """Strictly parse BTK `git log` lines including SHA, ISO date, author, subject, and body count."""
    rows: list[dict[str, Any]] = []
    for line in text.splitlines():
        m = _BTK_LOG_RE.match(line)
        if not m:
            return None
        body_n = int(m.group(6)) if m.group(6) is not None else 0
        # Enforce singular/plural suffix consistency if present
        if m.group(6) is not None:
            expected_suffix = " (+1 body line)" if body_n == 1 else f" (+{body_n} body lines)"
            if not line.endswith(expected_suffix):
                return None
        rows.append(
            {
                "sha": m.group(1),
                "refs": m.group(2) or "",
                "date": m.group(3),
                "author": m.group(4),
                "subject": m.group(5),
                "body_lines": body_n,
            }
        )
    return rows if rows else None


_RAW_LS_ROW_RE = re.compile(
    r"^([-dlps])[-rwxstST+.]+\s+\d+\s+\S+\s+\S+\s+(\S+)\s+"
    r"(?:(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+\d{1,2}\s+(?:\d{2}:\d{2}|\d{4})|\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}) (.+)$"
)


def parse_raw_ls_long(text: str) -> list[tuple[str, str, str]] | None:
    """Parse GNU/BSD `ls -la` rows into `(kind, size, exact_name)` tuples."""
    rows: list[tuple[str, str, str]] = []
    for line in text.splitlines():
        if line.startswith("total "):
            continue
        m = _RAW_LS_ROW_RE.match(line)
        if not m:
            return None
        rows.append((m.group(1), m.group(2), m.group(3)))
    return rows if rows else None


def parse_btk_ls_long(text: str) -> list[tuple[str, str, str]] | None:
    """Strictly parse BTK compressed `ls -la` rows into `(kind, size, exact_name)` tuples."""
    rows: list[tuple[str, str, str]] = []
    seen_names: set[str] = set()
    for line in text.splitlines():
        if len(line) < 5 or line[0] not in "-dlps" or line[1] != " ":
            return None
        rest = line[2:]
        sp = rest.find(" ")
        if sp <= 0 or sp + 1 >= len(rest):
            return None
        size = rest[:sp]
        name = rest[sp + 1 :]
        if name in seen_names:
            return None
        seen_names.add(name)
        rows.append((line[0], size, name))
    return rows if rows else None


def reconstruct_btk_find(text: str) -> list[str] | None:
    """Strictly reconstruct BTK grouped `find` output; rejects dangling headers and malformed lines."""
    paths: list[str] = []
    prefix = ""
    prefix_children = 0
    for line in text.splitlines():
        if line.startswith("  "):
            if not prefix:
                return None
            paths.append(prefix + line[2:])
            prefix_children += 1
        elif line.endswith("/:"):
            if prefix and prefix_children == 0:
                return None
            prefix = line[:-1]
            prefix_children = 0
        else:
            if prefix and prefix_children == 0:
                return None
            if not line:
                return None
            prefix = ""
            prefix_children = 0
            paths.append(line)
    if prefix and prefix_children == 0:
        return None
    return paths if paths else None


def reconstruct_btk_search(text: str) -> list[tuple[str, str, str]] | None:
    """Strictly reconstruct BTK grouped search output; rejects dangling headers and malformed lines."""
    records: list[tuple[str, str, str]] = []
    header = ""
    matches = 0
    for line in text.splitlines():
        if line.startswith("  "):
            if not header or ":" not in line[2:]:
                return None
            lno, body = line[2:].split(":", 1)
            if not lno.isdigit() or int(lno) <= 0:
                return None
            records.append((header, lno, body))
            matches += 1
        elif line.endswith(":"):
            if header and matches == 0:
                return None
            header = line[:-1]
            if not header:
                return None
            matches = 0
        else:
            return None
    if not header or matches == 0:
        return None
    return records


def split_raw_lf_keepends(data: bytes) -> list[bytes]:
    """Split raw bytes on ASCII LF (`0x0a`) while preserving every byte and line terminator."""
    if not data:
        return []
    parts = data.split(b"\n")
    lines = [p + b"\n" for p in parts[:-1]]
    if parts[-1]:
        lines.append(parts[-1])
    return lines


def split_rg_raw_file_blocks(data: bytes) -> list[tuple[bytes, tuple[bytes, ...]]] | None:
    """Split raw `rg -n` stdout into contiguous per-file raw-byte blocks.

    Concurrent `rg` traversal can reorder whole file blocks across threads, but emits each file's
    matches contiguously in exact in-file order. Preserves every raw byte and line terminator;
    returns `None` on lines lacking a path prefix or on non-contiguous (interleaved) file paths.
    """
    lines = split_raw_lf_keepends(data)
    if not lines:
        return []
    blocks: list[tuple[bytes, tuple[bytes, ...]]] = []
    seen_paths: set[bytes] = set()
    cur_path: bytes | None = None
    cur_lines: list[bytes] = []
    for ln in lines:
        colon = ln.find(b":")
        if colon <= 0:
            return None
        path = ln[:colon]
        if path != cur_path:
            if cur_path is not None:
                blocks.append((cur_path, tuple(cur_lines)))
            if path in seen_paths:
                return None
            seen_paths.add(path)
            cur_path = path
            cur_lines = [ln]
        else:
            cur_lines.append(ln)
    if cur_path is not None:
        blocks.append((cur_path, tuple(cur_lines)))
    return blocks


def audit_bypass_output(
    cmd_id: str,
    raw_res: RunMeasurement,
    byp_res: RunMeasurement,
    exec_errors: list[str],
) -> dict[str, Any]:
    """Audit `btk bypass` against raw output on raw bytes, preserving all line terminators."""
    bypass_flags: list[str] = list(exec_errors)
    if byp_res.exit_code != raw_res.exit_code:
        bypass_flags.append(f"exit_code_diff ({byp_res.exit_code} != {raw_res.exit_code})")
    if cmd_id in ("rg", "rg (flags)"):
        # Concurrent `rg` can reorder whole contiguous per-file blocks, never matches within a
        # file. Compare raw byte lengths and multisets of contiguous raw-byte per-file blocks
        # (preserving exact intra-file order, line terminators, and raw bytes).
        raw_blocks = split_rg_raw_file_blocks(raw_res.stdout)
        byp_blocks = split_rg_raw_file_blocks(byp_res.stdout)
        if raw_blocks is None or byp_blocks is None:
            rg_ok = byp_res.stdout == raw_res.stdout
        else:
            rg_ok = len(byp_res.stdout) == len(raw_res.stdout) and sorted(byp_blocks) == sorted(raw_blocks)
        if not rg_ok:
            bypass_flags.append(
                f"stdout_diff (raw={len(raw_res.stdout)}B, bypass={len(byp_res.stdout)}B)"
            )
    elif byp_res.stdout != raw_res.stdout:
        bypass_flags.append(
            f"stdout_diff (raw={len(raw_res.stdout)}B, bypass={len(byp_res.stdout)}B)"
        )
    if byp_res.stderr != raw_res.stderr:
        bypass_flags.append(f"stderr_diff (raw={len(raw_res.stderr)}B, bypass={len(byp_res.stderr)}B)")
    return {
        "ok": len(bypass_flags) == 0,
        "fidelity": "exact raw passthrough",
        "flags": bypass_flags,
    }


def parse_raw_search(text: str) -> list[tuple[str, str, str]] | None:
    records: list[tuple[str, str, str]] = []
    for line in text.splitlines():
        parts = line.split(":", 2)
        if len(parts) != 3 or not parts[0] or not parts[1].isdigit() or int(parts[1]) <= 0:
            return None
        records.append((parts[0], parts[1], parts[2]))
    return records if records else None


def audit_output(
    cmd_id: str,
    impl: str,
    fixture: dict[str, Any],
    raw_res: RunMeasurement,
    res: RunMeasurement,
) -> dict[str, Any]:
    """Strictly audit exit code, stderr, schema fidelity, data loss, and truncation."""
    flags: list[str] = []
    fidelity = "verified"

    if res.exit_code != raw_res.exit_code:
        flags.append(f"exit_code_diff (raw={raw_res.exit_code}, {impl}={res.exit_code})")
    if res.stderr != raw_res.stderr:
        flags.append(f"stderr_diff (raw={len(raw_res.stderr)}B, {impl}={len(res.stderr)}B)")

    raw_text = raw_res.stdout.decode("utf-8", errors="replace")
    out_text = res.stdout.decode("utf-8", errors="replace")

    if len(res.stdout) > len(raw_res.stdout):
        flags.append(f"expanded ({len(raw_res.stdout)}B -> {len(res.stdout)}B)")

    if cmd_id == "git status":
        fidelity = "preserves branch + all staged/unstaged/untracked statuses & paths (strips hint text)"
        exp_branch = fixture["expected_branch"]
        exp_staged = fixture["expected_staged"]
        exp_unstaged = fixture["expected_unstaged"]
        exp_untracked = fixture["expected_untracked"]
        if impl == "btk":
            parsed = parse_btk_git_status(out_text)
            if parsed is None:
                flags.append("malformed BTK git status output")
            else:
                branch, staged, unstaged, untracked = parsed
                if branch != exp_branch:
                    flags.append(f"branch mismatch (got {branch!r}, expected {exp_branch!r})")
                if staged != exp_staged:
                    flags.append(f"staged set mismatch (missing={len(exp_staged - staged)}, extra={len(staged - exp_staged)})")
                if unstaged != exp_unstaged:
                    flags.append(f"unstaged set mismatch (missing={len(exp_unstaged - unstaged)}, extra={len(unstaged - exp_unstaged)})")
                if untracked != exp_untracked:
                    flags.append(f"untracked set mismatch (missing={len(exp_untracked - untracked)}, extra={len(untracked - exp_untracked)})")
        else:
            parsed = parse_rtk_git_status(out_text)
            if parsed is None:
                missing = [p for p in fixture["expected_paths"] if p not in out_text]
                if missing:
                    flags.append(f"dropped {len(missing)}/{len(fixture['expected_paths'])} changed paths")
                else:
                    flags.append("unrecognized rtk git status format")
            else:
                branch, staged, unstaged, untracked = parsed
                if branch != exp_branch:
                    flags.append(f"branch mismatch (got {branch!r}, expected {exp_branch!r})")
                if staged != exp_staged or unstaged != exp_unstaged or untracked != exp_untracked:
                    flags.append("status/path set mismatch vs raw")

    elif cmd_id == "git diff":
        fidelity = "preserves all files, hunk headers, and +/- lines (unchanged context signalled via `... (N unchanged)`)"
        raw_files = parse_raw_unified_diff(raw_text)
        if raw_files is None:
            flags.append("failed to parse raw unified diff")
        elif impl == "btk":
            btk_files = parse_btk_diff(out_text)
            if btk_files is None:
                flags.append("malformed BTK diff output")
            elif [f["path"] for f in btk_files] != [f["path"] for f in raw_files]:
                flags.append("diff file list mismatch vs raw")
            else:
                for rf, bf in zip(raw_files, btk_files):
                    if len(bf["hunks"]) != len(rf["hunks"]):
                        flags.append(f"hunk count mismatch in {rf['path']} ({len(bf['hunks'])} != {len(rf['hunks'])})")
                        break
                    for rh, bh in zip(rf["hunks"], bf["hunks"]):
                        if bh["header"] != rh["header"]:
                            flags.append(f"hunk header mismatch in {rf['path']}")
                            break
                        if bh["changes"] != rh["changes"]:
                            flags.append(f"changed +/- lines mismatch in {rf['path']}")
                            break
                        if bh["context_count"] != rh["context_count"]:
                            flags.append(
                                f"context line count mismatch in {rf['path']} "
                                f"({bh['context_count']} != {rh['context_count']})"
                            )
                            break
        else:
            raw_paths = [f["path"] for f in raw_files]
            raw_headers = [h["header"] for f in raw_files for h in f["hunks"]]
            raw_changes = [ln for f in raw_files for h in f["hunks"] for ln in h["changes"]]
            rtk_paths, rtk_headers, rtk_changes = parse_rtk_diff(out_text, fixture["expected_files"])
            if set(rtk_paths) != set(raw_paths):
                flags.append(f"dropped {len(set(raw_paths) - set(rtk_paths))}/{len(raw_paths)} diff files")
            if len(rtk_headers) != len(raw_headers):
                flags.append(f"hunk count mismatch ({len(rtk_headers)}/{len(raw_headers)})")
            if rtk_changes != raw_changes:
                flags.append(f"changed +/- lines mismatch ({len(rtk_changes)} vs {len(raw_changes)})")

    elif cmd_id == "git log":
        fidelity = "preserves all commits, SHAs, ISO dates, authors, subjects; bodies summarized via `(+N body lines)`"
        commits = fixture["expected_commits"]
        if impl == "btk":
            parsed = parse_btk_git_log(out_text)
            if parsed is None:
                flags.append("malformed BTK git log output")
            elif len(parsed) != len(commits):
                flags.append(f"commit count mismatch ({len(parsed)} != {len(commits)})")
            else:
                for exp, got in zip(commits, parsed):
                    if got["sha"] != exp["sha"]:
                        flags.append(f"SHA mismatch (got {got['sha']}, expected {exp['sha']})")
                        break
                    if got["date"] != exp["date"]:
                        flags.append(f"ISO date mismatch on {exp['sha']} (got {got['date']}, expected {exp['date']})")
                        break
                    if got["author"] != exp["author"]:
                        flags.append(f"author mismatch on {exp['sha']} (got {got['author']!r}, expected {exp['author']!r})")
                        break
                    if got["subject"] != exp["subject"]:
                        flags.append(f"subject mismatch on {exp['sha']}")
                        break
                    if got["body_lines"] != exp["body_lines"]:
                        flags.append(
                            f"body-line count mismatch on {exp['sha']} "
                            f"(got {got['body_lines']}, expected {exp['body_lines']})"
                        )
                        break
        else:
            missing_shas = [c["sha"] for c in commits if c["sha"] not in out_text]
            missing_subjs = [c["subject"] for c in commits if c["subject"] not in out_text]
            missing_authors = [c["author"] for c in commits if c["author"] not in out_text]
            if missing_shas:
                flags.append(f"dropped {len(missing_shas)}/{len(commits)} commits (SHAs missing)")
            elif missing_subjs:
                flags.append(f"altered/truncated {len(missing_subjs)}/{len(commits)} commit subjects")
            if missing_authors:
                flags.append(f"missing authors on {len(missing_authors)} commits")
            for marker in ("v0.2.0", "v0.1.0"):
                if marker in raw_text and marker not in out_text:
                    flags.append(f"drops ref/tag '{marker}'")
                    break
            if re.search(r"\(\d+\s+(seconds?|minutes?|hours?|days?|weeks?|months?|years?)\s+ago\)", out_text):
                flags.append("replaces absolute dates with relative timestamps")

    elif cmd_id == "ls":
        fidelity = "preserves all entries (incl. `.`/`..`), kinds, exact sizes, and symlink targets (drops perms/owner/mtime)"
        raw_rows = parse_raw_ls_long(raw_text)
        if raw_rows is None:
            flags.append("failed to parse raw ls -la output")
        elif impl == "btk":
            btk_rows = parse_btk_ls_long(out_text)
            if btk_rows is None:
                flags.append("malformed BTK ls -la output")
            elif sorted(btk_rows) != sorted(raw_rows):
                missing_n = len(set(raw_rows) - set(btk_rows))
                extra_n = len(set(btk_rows) - set(raw_rows))
                flags.append(f"ls entry/size/symlink mismatch vs raw (missing={missing_n}, altered/extra={extra_n})")
        else:
            entries = fixture["expected_entries"]
            missing = [e for e in entries if e not in out_text]
            if missing:
                flags.append(f"dropped {len(missing)}/{len(entries)} entries")
            has_dot = any(re.search(r"(^|\s)\.$", ln) for ln in out_text.splitlines())
            has_dotdot = any(re.search(r"(^|\s)\.\.$", ln) for ln in out_text.splitlines())
            if not (has_dot and has_dotdot):
                flags.append("omits '.' and/or '..' entries from `ls -la`")
            missing_links = [lk for lk in fixture["expected_symlinks"] if lk not in out_text]
            if missing_links:
                flags.append(f"missing/altered {len(missing_links)}/{len(fixture['expected_symlinks'])} symlink targets")

    elif cmd_id == "find":
        fidelity = "lossless 1:1 path reconstruction (all paths preserved verbatim)"
        expected = set(fixture["expected_paths"])
        if impl == "btk":
            rec = reconstruct_btk_find(out_text)
            if rec is None:
                flags.append("malformed BTK find output")
            elif len(rec) != len(set(rec)):
                flags.append("duplicate paths in BTK find output")
            elif set(rec) != expected:
                missing_n = len(expected - set(rec))
                extra_n = len(set(rec) - expected)
                flags.append(f"find path mismatch (missing={missing_n}, extra={extra_n})")
        else:
            found_count = 0
            for full_p in expected:
                rel = full_p[2:] if full_p.startswith("./") else full_p
                base = os.path.basename(rel)
                parent = os.path.dirname(rel)
                if rel in out_text or (parent in out_text and base in out_text):
                    found_count += 1
            if found_count < len(expected):
                flags.append(f"truncated/dropped {len(expected) - found_count}/{len(expected)} files")

    elif cmd_id == "git show":
        fidelity = "preserves commit SHA/ISO date/author/subject (`(+N body lines)`), all files, hunk headers, and +/- lines"
        raw_lines = raw_text.splitlines()
        diff_start = next((idx for idx, ln in enumerate(raw_lines) if ln.startswith("diff --git ")), None)
        raw_diff_text = "\n".join(raw_lines[diff_start:]) if diff_start is not None else ""
        raw_files = parse_raw_unified_diff(raw_diff_text) if raw_diff_text else None
        exp_commit = fixture["expected_commit"]
        if raw_files is None:
            flags.append("failed to parse raw git show unified diff")
        elif impl == "btk":
            out_lines = out_text.splitlines()
            btk_diff_start = next((idx for idx, ln in enumerate(out_lines) if ln.startswith("=== ")), None)
            if not out_lines or btk_diff_start is None or btk_diff_start != 1:
                flags.append("malformed BTK git show output")
            else:
                parsed_hdr = parse_btk_git_log(out_lines[0])
                btk_files = parse_btk_diff("\n".join(out_lines[btk_diff_start:]))
                if not parsed_hdr or len(parsed_hdr) != 1:
                    flags.append("malformed BTK git show commit header")
                else:
                    got = parsed_hdr[0]
                    if got["sha"] != exp_commit["sha"]:
                        flags.append(f"SHA mismatch (got {got['sha']}, expected {exp_commit['sha']})")
                    if got["date"] != exp_commit["date"]:
                        flags.append(f"ISO date mismatch (got {got['date']}, expected {exp_commit['date']})")
                    if got["author"] != exp_commit["author"]:
                        flags.append(f"author mismatch (got {got['author']!r}, expected {exp_commit['author']!r})")
                    if got["subject"] != exp_commit["subject"]:
                        flags.append("subject mismatch")
                    if got["body_lines"] != exp_commit["body_lines"]:
                        flags.append(
                            f"body-line count mismatch (got {got['body_lines']}, expected {exp_commit['body_lines']})"
                        )
                if btk_files is None:
                    flags.append("malformed BTK git show diff body")
                elif [f["path"] for f in btk_files] != [f["path"] for f in raw_files]:
                    flags.append("diff file list mismatch vs raw")
                else:
                    for rf, bf in zip(raw_files, btk_files):
                        if len(bf["hunks"]) != len(rf["hunks"]):
                            flags.append(f"hunk count mismatch in {rf['path']}")
                            break
                        for rh, bh in zip(rf["hunks"], bf["hunks"]):
                            if bh["header"] != rh["header"]:
                                flags.append(f"hunk header mismatch in {rf['path']}")
                                break
                            if bh["changes"] != rh["changes"]:
                                flags.append(f"changed +/- lines mismatch in {rf['path']}")
                                break
                            if bh["context_count"] != rh["context_count"]:
                                flags.append(f"context line count mismatch in {rf['path']}")
                                break
        else:
            if exp_commit["sha"] not in out_text:
                flags.append("missing commit SHA")
            if exp_commit["subject"] not in out_text:
                flags.append("missing commit subject")
            if exp_commit["body_lines"] > 0 and all(bt not in out_text for bt in exp_commit["body_texts"]):
                flags.append("drops commit body lines silently")
            if re.search(r"\(\d+\s+(seconds?|minutes?|hours?|days?|weeks?|months?|years?)\s+ago\)", out_text):
                flags.append("replaces absolute date with relative timestamp")
            raw_paths = [f["path"] for f in raw_files]
            raw_headers = [h["header"] for f in raw_files for h in f["hunks"]]
            raw_changes = [ln for f in raw_files for h in f["hunks"] for ln in h["changes"]]
            rtk_paths, rtk_headers, rtk_changes = parse_rtk_diff(out_text, fixture["expected_files"])
            if set(rtk_paths) != set(raw_paths):
                flags.append(f"dropped {len(set(raw_paths) - set(rtk_paths))}/{len(raw_paths)} diff files")
            if len(rtk_headers) != len(raw_headers):
                flags.append(f"hunk count mismatch ({len(rtk_headers)}/{len(raw_headers)})")
            if rtk_changes != raw_changes:
                flags.append(f"changed +/- lines mismatch ({len(rtk_changes)} vs {len(raw_changes)})")

    elif cmd_id in ("grep", "grep (flags)", "rg", "rg (flags)", "git grep"):
        fidelity = "lossless 1:1 `(path, line, text)` reconstruction (all matches preserved verbatim)"
        raw_rec = parse_raw_search(raw_text)
        if raw_rec is None:
            flags.append("failed to parse raw search output")
        elif impl == "btk":
            btk_rec = reconstruct_btk_search(out_text)
            if btk_rec is None:
                flags.append("malformed BTK search output")
            elif sorted(btk_rec) != sorted(raw_rec):
                flags.append(f"search match mismatch vs raw (got {len(btk_rec)}, expected {len(raw_rec)})")
            for bad_marker in fixture.get("excluded_markers", []):
                if bad_marker in out_text:
                    flags.append(f"excluded marker leaked: {bad_marker}")
            for req_marker in fixture.get("required_markers", []):
                if req_marker not in out_text:
                    flags.append(f"required marker missing: {req_marker}")
        else:
            rtk_rec = parse_raw_search(out_text)
            if rtk_rec is None or sorted(rtk_rec) != sorted(raw_rec):
                missing_ids = [mid for mid in fixture["expected_match_ids"] if mid not in out_text]
                if missing_ids:
                    flags.append(f"truncated/dropped {len(missing_ids)}/{len(fixture['expected_match_ids'])} match lines")
                else:
                    flags.append("altered search records vs raw")

    elif cmd_id in ("btk test (pass)", "btk test (fail)"):
        fidelity = "omits recognized passing lines behind `[btk test: omitted N passing test lines]`; keeps all failures, summaries, stderr, exit code"
        out_lines = out_text.splitlines()
        req_lines = fixture["required_lines"]
        if impl == "btk":
            expected_footer = f"[btk test: omitted {fixture['expected_omitted']} passing test lines]"
            if not out_lines or out_lines[-1] != expected_footer:
                flags.append(f"missing or wrong omitted-count footer (expected {expected_footer!r})")
            if fixture["omitted_sample"] in out_text:
                flags.append("failed to omit passing test lines")
            missing_req = [ln for ln in req_lines if ln not in out_lines]
            if missing_req:
                flags.append(f"dropped {len(missing_req)}/{len(req_lines)} required failure/summary lines")
            if len(res.stdout) >= len(raw_res.stdout):
                flags.append("did not shrink test output")
        else:
            missing_req = [ln for ln in req_lines if ln not in out_text]
            if missing_req:
                flags.append(f"dropped {len(missing_req)}/{len(req_lines)} required failure/summary lines")

    # Detect explicit truncation ellipses or raw-history recall hooks emitted by compressors
    if impl != "btk" and re.search(r"(\.\.\.\s*\+?\d+|\btruncated\b|\bmore (files|lines|matches|entries|commits)\b|OUTPUT \(last \d+ lines\))", out_text, re.I):
        if not any("truncat" in f or "dropped" in f for f in flags):
            flags.append("emits truncation marker")
    if impl != "btk" and "rtk recall " in out_text:
        flags.append("persists hidden output via `rtk recall`")
    if impl != "btk" and len(res.stdout) == len(raw_res.stdout) and cmd_id in ("grep", "grep (flags)", "rg", "rg (flags)", "git grep"):
        flags.append("unfiltered passthrough (0.0% saved)")

    return {
        "ok": len(flags) == 0,
        "fidelity": fidelity,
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


def collect_metadata(
    root: Path,
    btk_path: Path,
    rtk_path: Path,
    warmup: int,
    samples: int,
    seed: int,
    time_bin: str | None,
    time_flavor: str | None,
) -> dict[str, Any]:
    blood_bin = root / ".toolchain" / "blood"
    rtk_available = rtk_path.is_file() and os.access(rtk_path, os.X_OK)

    ls_ver = first_line(["ls", "--version"], fallback="BSD ls (no --version)")
    find_ver = first_line(["find", "--version"], fallback="BSD find (no --version)")
    grep_ver = first_line(["grep", "--version"], fallback="BSD grep")
    rg_ver = first_line(["rg", "--version"], fallback="missing")
    git_ver = first_line(["git", "--version"], fallback="missing")

    btk_size = btk_path.stat().st_size if btk_path.is_file() else None
    rtk_size = rtk_path.stat().st_size if rtk_available else None

    if time_bin and time_flavor == "gnu":
        rss_note = f"Dedicated external GNU time (`{time_bin} -f %M`, KiB -> MiB) avoiding Python/tiktoken fork RSS contamination; for wrappers reflects max(wrapper, child)."
    elif time_bin and time_flavor == "bsd":
        rss_note = f"Dedicated external BSD time (`{time_bin} -l`, bytes -> MiB) avoiding Python/tiktoken fork RSS contamination; for wrappers reflects max(wrapper, child)."
    else:
        rss_note = "UNAVAILABLE (no compatible external `time` binary found for this OS)."

    return {
        "host": detect_cpu_and_ram(),
        "measured_date_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "btk_commit": first_line(["git", "-C", str(root), "rev-parse", "--short=12", "HEAD"], fallback="unknown"),
        "btk_commit_full": first_line(["git", "-C", str(root), "rev-parse", "HEAD"], fallback="unknown"),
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
    btk_prefix: list[str] = field(default_factory=list)
    rtk_prefix: list[str] = field(default_factory=list)
    expected_exit_code: int = 0
    description: str = ""


def run_stats_overhead_benchmark(
    btk_path: Path,
    case_cwd: Path,
    argv: list[str],
    base_env: dict[str, str],
    work: Path,
    warmup: int,
    samples: int,
    seed: int,
) -> dict[str, Any]:
    """Measure `btk git status` latency with local stats enabled vs `BTK_NO_STATS=1` in isolated XDG_DATA_HOME."""
    xdg_on = work / "stats_overhead_on"
    xdg_off = work / "stats_overhead_off"
    xdg_on.mkdir(parents=True, exist_ok=True)
    xdg_off.mkdir(parents=True, exist_ok=True)

    env_on = dict(base_env)
    env_on["XDG_DATA_HOME"] = str(xdg_on)
    env_on.pop("BTK_NO_STATS", None)

    env_off = dict(base_env)
    env_off["XDG_DATA_HOME"] = str(xdg_off)
    env_off["BTK_NO_STATS"] = "1"

    cmd = [str(btk_path), *argv]
    out_file = work / "stats_stdout.bin"
    err_file = work / "stats_stderr.bin"
    rng = random.Random(seed + 101)

    arms = ("stats_enabled", "stats_disabled")
    envs = {"stats_enabled": env_on, "stats_disabled": env_off}
    exec_errors: dict[str, list[str]] = {a: [] for a in arms}
    captured: dict[str, RunMeasurement] = {}
    for arm in arms:
        m = measure_once(cmd, case_cwd, envs[arm], out_file, err_file, capture_bytes=True)
        captured[arm] = m
        if m.exit_code != 0:
            exec_errors[arm].append(f"capture exited {m.exit_code}")

    for w_idx in range(warmup):
        order = list(arms)
        rng.shuffle(order)
        for arm in order:
            m = measure_once(cmd, case_cwd, envs[arm], out_file, err_file, capture_bytes=False)
            if m.exit_code != 0:
                exec_errors[arm].append(f"warmup #{w_idx + 1} exited {m.exit_code}")

    latencies: dict[str, list[float]] = {a: [] for a in arms}
    for s_idx in range(samples):
        order = list(arms)
        rng.shuffle(order)
        for arm in order:
            m = measure_once(cmd, case_cwd, envs[arm], out_file, err_file, capture_bytes=False)
            latencies[arm].append(m.elapsed_ms)
            if m.exit_code != 0:
                exec_errors[arm].append(f"sample #{s_idx + 1} exited {m.exit_code}")

    flags: list[str] = []
    for arm in arms:
        flags.extend(f"{arm}: {e}" for e in exec_errors[arm])

    if captured["stats_enabled"].stdout != captured["stats_disabled"].stdout:
        flags.append("stdout mismatch between stats_enabled and stats_disabled")
    if captured["stats_enabled"].stderr or captured["stats_disabled"].stderr:
        flags.append("unexpected stderr in stats overhead runs")

    expected_records = 1 + warmup + samples
    stats_file_on = xdg_on / "btk" / "stats.jsonl"
    stats_file_off = xdg_off / "btk" / "stats.jsonl"
    records_on = 0
    if not stats_file_on.is_file():
        flags.append("stats_enabled did not create stats.jsonl")
    else:
        raw_lines = [ln for ln in stats_file_on.read_text(encoding="utf-8").splitlines() if ln.strip()]
        records_on = len(raw_lines)
        if records_on != expected_records:
            flags.append(f"stats.jsonl record count mismatch (got {records_on}, expected {expected_records})")
        for idx, ln in enumerate(raw_lines):
            if len(ln.encode("utf-8")) >= 512:
                flags.append(f"stats.jsonl line {idx + 1} exceeded 512 bytes")
                break
            try:
                rec = json.loads(ln)
            except json.JSONDecodeError:
                flags.append(f"stats.jsonl line {idx + 1} invalid JSON")
                break
            if rec.get("outcome") != "filtered" or rec.get("filter") != "git-status":
                flags.append(f"stats.jsonl line {idx + 1} unexpected record: {rec.get('filter')}/{rec.get('outcome')}")
                break

    if stats_file_off.exists():
        flags.append("BTK_NO_STATS=1 unexpectedly created stats.jsonl")

    med_on = statistics.median(latencies["stats_enabled"])
    p95_on = percentile_nearest_rank(latencies["stats_enabled"], 95.0)
    med_off = statistics.median(latencies["stats_disabled"])
    p95_off = percentile_nearest_rank(latencies["stats_disabled"], 95.0)
    return {
        "command": " ".join(argv),
        "samples": samples,
        "warmup": warmup,
        "expected_records": expected_records,
        "recorded_records": records_on,
        "stats_enabled": {
            "latency_median_ms": round(med_on, 3),
            "latency_p95_ms": round(p95_on, 3),
        },
        "stats_disabled": {
            "latency_median_ms": round(med_off, 3),
            "latency_p95_ms": round(p95_off, 3),
        },
        "delta_median_ms": round(med_on - med_off, 3),
        "audit": {
            "ok": len(flags) == 0,
            "flags": flags,
        },
    }


def run_benchmark_suite(
    root: Path,
    btk_path: Path,
    rtk_path: Path,
    warmup: int,
    samples: int,
    seed: int,
) -> dict[str, Any]:
    time_bin, time_flavor = find_external_time_bin()
    meta = collect_metadata(root, btk_path, rtk_path, warmup, samples, seed, time_bin, time_flavor)
    rtk_available = bool(meta["rtk_available"])
    rng = random.Random(seed)

    with tempfile.TemporaryDirectory(prefix="btk-bench-") as tmp_str:
        work = Path(tmp_str)
        env = make_isolated_env(work)

        # Build all deterministic fixtures inside temp workspace
        f_status = build_git_status_fixture(work, env)
        f_diff = build_git_diff_fixture(work, env)
        f_log = build_git_log_fixture(work, env)
        f_show = build_git_show_fixture(work, env)
        f_git_grep = build_git_grep_fixture(work, env)
        f_ls = build_ls_fixture(work)
        f_find = build_find_fixture(work)
        f_search = build_search_fixture(work)
        f_exp_search = build_expanded_search_fixture(work)
        f_test_pass, f_test_fail = build_test_runner_fixtures(work)

        cases = [
            BenchCase("git status", f_status["cwd"], f_status["argv"], f_status),
            BenchCase("git diff", f_diff["cwd"], f_diff["argv"], f_diff),
            BenchCase("git log", f_log["cwd"], f_log["argv"], f_log),
            BenchCase("git show", f_show["cwd"], f_show["argv"], f_show),
            BenchCase("git grep", f_git_grep["cwd"], f_git_grep["argv"], f_git_grep),
            BenchCase("ls", f_ls["cwd"], f_ls["argv"], f_ls),
            BenchCase("find", f_find["cwd"], f_find["argv"], f_find),
            BenchCase(
                "grep",
                f_search["cwd"],
                ["grep", "-rn", "FILTER_BUDGET_CHECK", "src"],
                f_search,
            ),
            BenchCase(
                "grep (flags)",
                f_exp_search["cwd"],
                [
                    "grep",
                    "-rn",
                    "--exclude-dir=.git",
                    "--include=*.blood",
                    "-I",
                    "FILTER_BUDGET_CHECK",
                    ".",
                ],
                f_exp_search,
                description=f_exp_search["description_grep"],
            ),
            BenchCase(
                "rg",
                f_search["cwd"],
                ["rg", "-n", "FILTER_BUDGET_CHECK", "src"],
                f_search,
            ),
            BenchCase(
                "rg (flags)",
                f_exp_search["cwd"],
                [
                    "rg",
                    "-n",
                    "--hidden",
                    "-g",
                    "*.blood",
                    "-g",
                    "!.git/**",
                    "--max-depth=4",
                    "FILTER_BUDGET_CHECK",
                    ".",
                ],
                f_exp_search,
                description=f_exp_search["description_rg"],
            ),
            BenchCase(
                "btk test (pass)",
                f_test_pass["cwd"],
                f_test_pass["argv"],
                f_test_pass,
                btk_prefix=["test"],
                rtk_prefix=["test"],
                expected_exit_code=f_test_pass["expected_exit_code"],
            ),
            BenchCase(
                "btk test (fail)",
                f_test_fail["cwd"],
                f_test_fail["argv"],
                f_test_fail,
                btk_prefix=["test"],
                rtk_prefix=["test"],
                expected_exit_code=f_test_fail["expected_exit_code"],
            ),
        ]

        out_file = work / "stdout.bin"
        err_file = work / "stderr.bin"
        rss_file = work / "rss.txt"
        rss_samples_count = min(5, max(3, samples))
        results: list[dict[str, Any]] = []

        for case in cases:
            exp_rc = case.expected_exit_code
            tool_argvs: dict[str, list[str]] = {
                "raw": case.argv,
                "btk_bypass": [str(btk_path), "bypass", *case.argv],
                "btk": [str(btk_path), *case.btk_prefix, *case.argv],
            }
            if rtk_available:
                tool_argvs["rtk_oss"] = [str(rtk_path), *case.rtk_prefix, *case.argv]

            tools = list(tool_argvs.keys())

            # Capture representative output once per tool for byte/token/integrity inspection
            captured: dict[str, RunMeasurement] = {}
            exec_errors: dict[str, list[str]] = {t: [] for t in tools}
            for tool in tools:
                m = measure_once(
                    tool_argvs[tool], case.cwd, env, out_file, err_file, capture_bytes=True
                )
                captured[tool] = m
                if m.exit_code != exp_rc:
                    exec_errors[tool].append(f"capture run exited {m.exit_code} (expected {exp_rc})")

            # Warm-up runs (randomized interleaved order)
            for w_idx in range(warmup):
                order = list(tools)
                rng.shuffle(order)
                for tool in order:
                    m = measure_once(tool_argvs[tool], case.cwd, env, out_file, err_file, capture_bytes=False)
                    if m.exit_code != exp_rc:
                        exec_errors[tool].append(f"warmup #{w_idx + 1} exited {m.exit_code} (expected {exp_rc})")

            # Measured latency samples (randomized interleaved order per iteration; zero wrapper overhead)
            latencies: dict[str, list[float]] = {t: [] for t in tools}
            for s_idx in range(samples):
                order = list(tools)
                rng.shuffle(order)
                for tool in order:
                    m = measure_once(tool_argvs[tool], case.cwd, env, out_file, err_file, capture_bytes=False)
                    latencies[tool].append(m.elapsed_ms)
                    if m.exit_code != exp_rc:
                        exec_errors[tool].append(f"sample #{s_idx + 1} exited {m.exit_code} (expected {exp_rc})")

            # Dedicated peak-RSS pass via external `time` (uncontaminated by Python/tiktoken RSS)
            rss_kib: dict[str, list[float]] = {t: [] for t in tools}
            if time_bin and time_flavor:
                for r_idx in range(rss_samples_count):
                    for tool in tools:
                        val, rss_rc = measure_rss_kib_once(
                            time_bin, time_flavor, tool_argvs[tool], case.cwd, env, out_file, err_file, rss_file
                        )
                        if rss_rc != exp_rc:
                            exec_errors[tool].append(f"rss run #{r_idx + 1} exited {rss_rc} (expected {exp_rc})")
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

                if tool == "raw":
                    raw_flags: list[str] = list(exec_errors[tool])
                    exp_stderr = case.fixture.get("expected_stderr")
                    if exp_stderr is not None:
                        if cap.stderr.decode("utf-8", errors="replace") != exp_stderr:
                            raw_flags.append(f"unexpected stderr (got {len(cap.stderr)}B)")
                    elif cap.stderr:
                        raw_flags.append(f"unexpected stderr ({len(cap.stderr)}B)")
                    audit = {
                        "ok": len(raw_flags) == 0,
                        "fidelity": "baseline raw command",
                        "flags": raw_flags,
                    }
                elif tool == "btk_bypass":
                    audit = audit_bypass_output(case.cmd_id, raw_cap, cap, exec_errors[tool])
                else:
                    audit = audit_output(case.cmd_id, tool, case.fixture, raw_cap, cap)
                    if exec_errors[tool]:
                        audit["flags"].extend(exec_errors[tool])
                        audit["ok"] = False

                tool_summaries[tool] = {
                    "exit_code": cap.exit_code,
                    "expected_exit_code": exp_rc,
                    "execution_errors": exec_errors[tool],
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
                    "expected_exit_code": exp_rc,
                    "fixture": case.description or case.fixture["description"],
                    "tools": tool_summaries,
                }
            )

        stats_overhead = run_stats_overhead_benchmark(
            btk_path, f_status["cwd"], f_status["argv"], env, work, warmup, samples, seed
        )

    report: dict[str, Any] = {
        "metadata": meta,
        "results": results,
        "stats_overhead": stats_overhead,
    }
    failures = collect_benchmark_failures(report)
    report["status"] = "PASS" if not failures else "FAIL"
    report["failures"] = failures
    return report


def collect_benchmark_failures(report: dict[str, Any]) -> list[str]:
    """Return every fatal execution error or raw/bypass/btk integrity failure in a benchmark report."""
    failures: list[str] = []
    for row in report.get("results", []):
        cmd = row["command"]
        exp_rc = row.get("expected_exit_code", 0)
        tools = row["tools"]
        for tool_name, summary in tools.items():
            errs = summary.get("execution_errors", [])
            if errs:
                failures.append(f"{cmd} [{tool_name}]: execution error ({'; '.join(errs)})")
            elif summary.get("exit_code", exp_rc) != exp_rc:
                failures.append(f"{cmd} [{tool_name}]: unexpected exit code {summary['exit_code']} (expected {exp_rc})")
            if tool_name in ("raw", "btk_bypass", "btk"):
                audit = summary.get("audit", {})
                if not audit.get("ok", False):
                    flags = audit.get("flags", [])
                    failures.append(f"{cmd} [{tool_name}]: audit failed ({'; '.join(flags) or 'unknown'})")
    stats_ov = report.get("stats_overhead")
    if isinstance(stats_ov, dict):
        s_audit = stats_ov.get("audit", {})
        if not s_audit.get("ok", False):
            flags = s_audit.get("flags", [])
            failures.append(f"stats_overhead: audit failed ({'; '.join(flags) or 'unknown'})")
    return failures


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
    if meta.get("measured_date_utc"):
        lines.append(f"- **Measured (UTC)**: `{meta['measured_date_utc']}`")
    lines.append(f"- **Blood compiler**: `{meta['blood_version']}`")
    commit_str = f" (`{meta['btk_commit']}`)" if meta.get("btk_commit") else ""
    lines.append(f"- **BTK**: `{meta['btk_version']}`{commit_str} — binary size: **{fmt_mib(sizes['btk'])}**")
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
    lines.append("| Command | Fixture | `btk bypass` | BTK Status & Fidelity | `rtk-oss` Status & Observed Differences |")
    lines.append("| --- | --- | --- | --- | --- |")
    for r in rows:
        t = r["tools"]
        byp_a = t["btk_bypass"]["audit"]
        byp_note = "PASS" if byp_a["ok"] else "**FAIL**: " + "; ".join(byp_a["flags"])
        btk_a = t["btk"]["audit"]
        btk_note = f"PASS ({btk_a['fidelity']})" if btk_a["ok"] else "**FAIL**: " + "; ".join(btk_a["flags"])
        rtk = t.get("rtk_oss")
        if not rtk:
            rtk_note = "BLOCKED"
        else:
            rtk_a = rtk["audit"]
            rtk_note = "PASS (no drop detected)" if rtk_a["ok"] else "**FLAG**: " + "; ".join(rtk_a["flags"])
        lines.append(f"| `{r['command']}` | {r['fixture']} | {byp_note} | {btk_note} | {rtk_note} |")
    lines.append("")

    stats_ov = report.get("stats_overhead")
    if isinstance(stats_ov, dict):
        s_on = stats_ov["stats_enabled"]
        s_off = stats_ov["stats_disabled"]
        s_audit = stats_ov["audit"]
        s_status = "PASS" if s_audit["ok"] else "**FAIL**: " + "; ".join(s_audit["flags"])
        lines.append("### Local Stats Recording Overhead (Isolated `XDG_DATA_HOME`)")
        lines.append("")
        lines.append("| Command | Stats Enabled med / p95 (ms) | `BTK_NO_STATS=1` med / p95 (ms) | Δ Median (ms) | Records Written | Audit |")
        lines.append("| --- | ---: | ---: | ---: | ---: | --- |")
        lines.append(
            f"| `btk {stats_ov['command']}` | {s_on['latency_median_ms']:.2f} / {s_on['latency_p95_ms']:.2f} | "
            f"{s_off['latency_median_ms']:.2f} / {s_off['latency_p95_ms']:.2f} | "
            f"{stats_ov['delta_median_ms']:+.2f} | "
            f"{stats_ov['recorded_records']}/{stats_ov['expected_records']} | {s_status} |"
        )
        lines.append("")

    failures = collect_benchmark_failures(report)
    if failures:
        lines.append("### Benchmark Failures")
        lines.append("")
        for item in failures:
            lines.append(f"- **FAIL**: {item}")
        lines.append("")
    return "\n".join(lines)


def print_terminal_summary(report: dict[str, Any]) -> None:
    meta = report["metadata"]
    host = meta["host"]
    h = meta["harness"]
    sizes = meta["binary_sizes_bytes"]
    status = report.get("status", "PASS" if not collect_benchmark_failures(report) else "FAIL")
    print(f"=== BTK Benchmark Summary ({status}) ===")
    print(f"Host: {host['os_pretty']} ({host['arch']}, {host['cpu']}, {host['cores']} cores, {host['ram_gib']} GiB)")
    print(f"Blood: {meta['blood_version']} | BTK: {meta['btk_version']} ({meta.get('btk_commit', '?')}, {fmt_mib(sizes['btk'])})")
    print(f"RTK-OSS: {meta['rtk_version']} ({fmt_mib(sizes['rtk_oss'])}) | Tokenizer: {h['reference_tokenizer']}")
    print(f"Samples: warmup={h['warmup_runs']}, n={h['sample_runs']}, seed={h['order_seed']}")
    print("")
    print(
        f"{'COMMAND':<16} {'RAW B':>8} {'BTK B (SAVE)':>18} {'RTK B (SAVE)':>18} "
        f"{'BTK o200k':>14} {'RAW ms':>8} {'BTK ms':>8} {'RTK ms':>8}  NOTES"
    )
    print("-" * 122)
    for r in report["results"]:
        t = r["tools"]
        raw = t["raw"]
        byp = t["btk_bypass"]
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
        if not raw["audit"]["ok"]:
            notes.append("RAW:" + "; ".join(raw["audit"]["flags"]))
        if not byp["audit"]["ok"]:
            notes.append("BYPASS:" + "; ".join(byp["audit"]["flags"]))
        if not btk["audit"]["ok"]:
            notes.append("BTK:" + "; ".join(btk["audit"]["flags"]))
        if rtk and not rtk["audit"]["ok"]:
            notes.append("RTK:" + "; ".join(rtk["audit"]["flags"]))
        note_str = " | ".join(notes) if notes else "OK"
        print(
            f"{r['command']:<16} {raw['bytes']:>8} {btk_b:>18} {rtk_b:>18} "
            f"{btk_t:>14} {raw['latency_median_ms']:>8.2f} {btk['latency_median_ms']:>8.2f} {rtk_ms:>8}  {note_str}"
        )
    stats_ov = report.get("stats_overhead")
    if isinstance(stats_ov, dict):
        s_on = stats_ov["stats_enabled"]
        s_off = stats_ov["stats_disabled"]
        s_ok = "OK" if stats_ov["audit"]["ok"] else "FAIL:" + "; ".join(stats_ov["audit"]["flags"])
        print("")
        print(
            f"Stats overhead (`btk {stats_ov['command']}`, isolated XDG_DATA_HOME): "
            f"enabled={s_on['latency_median_ms']:.2f}ms (p95 {s_on['latency_p95_ms']:.2f}ms) vs "
            f"BTK_NO_STATS=1={s_off['latency_median_ms']:.2f}ms (p95 {s_off['latency_p95_ms']:.2f}ms), "
            f"delta={stats_ov['delta_median_ms']:+.2f}ms, "
            f"records={stats_ov['recorded_records']}/{stats_ov['expected_records']} [{s_ok}]"
        )


def run_self_tests() -> int:
    """Self-tests proving benchmark audits catch data corruption and execution/bypass failures fail cleanly."""
    def _m(text: str, rc: int = 0, err: str = "") -> RunMeasurement:
        return RunMeasurement(rc, 1.0, text.encode("utf-8"), err.encode("utf-8"))

    # 1. git diff: removing deleted `-` lines or corrupting omitted-context count must FAIL audit.
    raw_diff = (
        "diff --git a/src/a.blood b/src/a.blood\n"
        "index 1111111..2222222 100644\n"
        "--- a/src/a.blood\n"
        "+++ b/src/a.blood\n"
        "@@ -1,6 +1,6 @@ fn f()\n"
        " ctx1\n"
        " ctx2\n"
        " ctx3\n"
        "-old_line\n"
        "+new_line\n"
        " ctx4\n"
    )
    good_diff = (
        "=== src/a.blood\n"
        "@@ -1,6 +1,6 @@ fn f()\n"
        "  ... (2 unchanged)\n"
        " ctx3\n"
        "-old_line\n"
        "+new_line\n"
        " ctx4\n"
    )
    diff_fx = {"expected_files": ["src/a.blood"], "expected_markers": []}
    assert audit_output("git diff", "btk", diff_fx, _m(raw_diff), _m(good_diff))["ok"]
    no_del_diff = good_diff.replace("-old_line\n", "")
    assert not audit_output("git diff", "btk", diff_fx, _m(raw_diff), _m(no_del_diff))["ok"], (
        "git diff audit must fail when deleted lines are removed"
    )
    bad_ctx_diff = good_diff.replace("... (2 unchanged)", "... (9 unchanged)")
    assert not audit_output("git diff", "btk", diff_fx, _m(raw_diff), _m(bad_ctx_diff))["ok"], (
        "git diff audit must fail when omitted context count is wrong"
    )

    # 2. ls -la: corrupting a file size or symlink target must FAIL audit.
    raw_ls = (
        "total 16\n"
        "drwxr-xr-x 2 dev users 4096 Dec 30 12:00 .\n"
        "drwxr-xr-x 3 dev users 4096 Dec 30 12:00 ..\n"
        "-rw-r--r-- 1 dev users  297 Dec 30 12:00 component_01.blood\n"
        "lrwxrwxrwx 1 dev users   18 Dec 30 12:00 alias_01.blood -> component_01.blood\n"
    )
    good_ls = (
        "d 4096 .\n"
        "d 4096 ..\n"
        "- 297 component_01.blood\n"
        "l 18 alias_01.blood -> component_01.blood\n"
    )
    ls_fx = {
        "expected_entries": ["component_01.blood", "alias_01.blood"],
        "expected_symlinks": ["alias_01.blood -> component_01.blood"],
    }
    assert audit_output("ls", "btk", ls_fx, _m(raw_ls), _m(good_ls))["ok"]
    bad_size_ls = good_ls.replace("- 297 component_01.blood", "- 0 component_01.blood")
    assert not audit_output("ls", "btk", ls_fx, _m(raw_ls), _m(bad_size_ls))["ok"], (
        "ls audit must fail when a file size is corrupted"
    )
    bad_link_ls = good_ls.replace("-> component_01.blood", "-> wrong_target.blood")
    assert not audit_output("ls", "btk", ls_fx, _m(raw_ls), _m(bad_link_ls))["ok"], (
        "ls audit must fail when a symlink target is corrupted"
    )

    # 3. git log: removing or altering `(+N body lines)` count must FAIL audit.
    raw_log = (
        "commit 1234567890abcdef1234567890abcdef12345678\n"
        "Author: Alice Chen <alice@example.com>\n"
        "Date:   Fri Nov 20 14:15:00 2026 +0000\n\n"
        "    feat(cli): update #01\n\n"
        "    Body line 1.\n"
        "    Body line 2.\n"
    )
    good_log = "1234567 2026-11-20 Alice Chen: feat(cli): update #01 (+2 body lines)\n"
    log_fx = {
        "expected_commits": [
            {
                "sha": "1234567",
                "author": "Alice Chen",
                "date": "2026-11-20",
                "subject": "feat(cli): update #01",
                "body_lines": 2,
                "body_texts": ["Body line 1.", "Body line 2."],
            }
        ]
    }
    assert audit_output("git log", "btk", log_fx, _m(raw_log), _m(good_log))["ok"]
    no_body_count = "1234567 2026-11-20 Alice Chen: feat(cli): update #01\n"
    assert not audit_output("git log", "btk", log_fx, _m(raw_log), _m(no_body_count))["ok"], (
        "git log audit must fail when body-line count marker is omitted"
    )
    wrong_body_count = "1234567 2026-11-20 Alice Chen: feat(cli): update #01 (+1 body line)\n"
    assert not audit_output("git log", "btk", log_fx, _m(raw_log), _m(wrong_body_count))["ok"], (
        "git log audit must fail when body-line count is wrong"
    )

    # 4. git status: altering a status code (M -> A) must FAIL audit.
    raw_status = (
        "On branch main\nChanges to be committed:\n\tmodified:   src/a.blood\n"
        "Changes not staged for commit:\n\tmodified:   src/b.blood\n"
        "Untracked files:\n\tnew.txt\n"
    )
    good_status = "branch: main\nstaged:\n  M src/a.blood\nunstaged:\n  M src/b.blood\nuntracked:\n  new.txt\n"
    st_fx = {
        "expected_paths": ["src/a.blood", "src/b.blood", "new.txt"],
        "expected_branch": "main",
        "expected_staged": {("M", "src/a.blood")},
        "expected_unstaged": {("M", "src/b.blood")},
        "expected_untracked": {"new.txt"},
    }
    assert audit_output("git status", "btk", st_fx, _m(raw_status), _m(good_status))["ok"]
    bad_status = good_status.replace("  M src/a.blood", "  A src/a.blood")
    assert not audit_output("git status", "btk", st_fx, _m(raw_status), _m(bad_status))["ok"], (
        "git status audit must fail when status code is altered"
    )

    # 5. find & grep/rg: dangling header or altered line number must FAIL audit.
    raw_find = "./src/a.blood\n./src/b.blood\n"
    find_fx = {"expected_paths": ["./src/a.blood", "./src/b.blood"]}
    assert audit_output("find", "btk", find_fx, _m(raw_find), _m("./src/:\n  a.blood\n  b.blood\n"))["ok"]
    assert not audit_output("find", "btk", find_fx, _m(raw_find), _m("./src/:\n  a.blood\n  b.blood\n./empty/:\n"))["ok"]

    raw_srch = "src/a.blood:8:hit one\nsrc/a.blood:19:hit two\n"
    srch_fx = {"expected_files": ["src/a.blood"], "expected_match_ids": ["hit one", "hit two"]}
    assert audit_output("grep", "btk", srch_fx, _m(raw_srch), _m("src/a.blood:\n  8:hit one\n  19:hit two\n"))["ok"]
    assert not audit_output("grep", "btk", srch_fx, _m(raw_srch), _m("src/a.blood:\n  8:hit one\n  20:hit two\n"))["ok"]
    assert audit_output("git grep", "btk", srch_fx, _m(raw_srch), _m("src/a.blood:\n  8:hit one\n  19:hit two\n"))["ok"]
    assert not audit_output("git grep", "btk", srch_fx, _m(raw_srch), _m("src/a.blood:\n  8:hit one\n  20:hit two\n"))["ok"]

    # 5b. git show: missing body count or dropped `-` line must FAIL audit.
    raw_show = raw_log + "\n" + raw_diff
    good_show = good_log + good_diff
    show_fx = {
        "expected_commit": log_fx["expected_commits"][0],
        "expected_files": ["src/a.blood"],
    }
    assert audit_output("git show", "btk", show_fx, _m(raw_show), _m(good_show))["ok"]
    assert not audit_output("git show", "btk", show_fx, _m(raw_show), _m(no_body_count + good_diff))["ok"], (
        "git show audit must fail when body-line count marker is omitted"
    )
    assert not audit_output("git show", "btk", show_fx, _m(raw_show), _m(good_log + no_del_diff))["ok"], (
        "git show audit must fail when deleted diff line is removed"
    )

    # 5c. btk test (fail): dropping failure line, wrong omitted count, or altered stderr must FAIL audit.
    raw_tf = (
        "running 4 tests\n"
        "test a::one ... ok\n"
        "test a::two ... ok\n"
        "test a::three ... ok\n"
        "test a::bad ... FAILED\n"
        "assertion failed\n"
        "test result: FAILED. 3 passed; 1 failed\n"
    )
    good_tf = (
        "running 4 tests\n"
        "test a::bad ... FAILED\n"
        "assertion failed\n"
        "test result: FAILED. 3 passed; 1 failed\n"
        "[btk test: omitted 3 passing test lines]\n"
    )
    tf_fx = {
        "expected_omitted": 3,
        "required_lines": ["running 4 tests", "test a::bad ... FAILED", "assertion failed", "test result: FAILED. 3 passed; 1 failed"],
        "omitted_sample": "test a::one ... ok",
    }
    assert audit_output("btk test (fail)", "btk", tf_fx, _m(raw_tf, 101, "err\n"), _m(good_tf, 101, "err\n"))["ok"]
    assert not audit_output("btk test (fail)", "btk", tf_fx, _m(raw_tf, 101, "err\n"), _m(good_tf.replace("assertion failed\n", ""), 101, "err\n"))["ok"]
    assert not audit_output("btk test (fail)", "btk", tf_fx, _m(raw_tf, 101, "err\n"), _m(good_tf.replace("omitted 3", "omitted 9"), 101, "err\n"))["ok"]
    assert not audit_output("btk test (fail)", "btk", tf_fx, _m(raw_tf, 101, "err\n"), _m(good_tf, 101, ""))["ok"]

    # 6. Exact byte-preserving bypass audit checks (whole-file rg block reordering allowed;
    #    intra-file reordering, interleaving, trailing newline, CRLF, and raw-byte changes fail).
    raw_rg_b = RunMeasurement(
        0, 1.0, b"a.blood:8:hit one\na.blood:19:hit two\nb.blood:8:hit three\nb.blood:19:hit four\n", b""
    )
    perm_file_blocks_rg_b = RunMeasurement(
        0, 1.0, b"b.blood:8:hit three\nb.blood:19:hit four\na.blood:8:hit one\na.blood:19:hit two\n", b""
    )
    intra_file_reordered_rg_b = RunMeasurement(
        0, 1.0, b"a.blood:19:hit two\na.blood:8:hit one\nb.blood:8:hit three\nb.blood:19:hit four\n", b""
    )
    interleaved_rg_b = RunMeasurement(
        0, 1.0, b"a.blood:8:hit one\nb.blood:8:hit three\na.blood:19:hit two\nb.blood:19:hit four\n", b""
    )
    no_lf_rg_b = RunMeasurement(
        0, 1.0, b"a.blood:8:hit one\na.blood:19:hit two\nb.blood:8:hit three\nb.blood:19:hit four", b""
    )
    extra_lf_rg_b = RunMeasurement(
        0, 1.0, b"a.blood:8:hit one\na.blood:19:hit two\nb.blood:8:hit three\nb.blood:19:hit four\n\n", b""
    )
    crlf_rg_b = RunMeasurement(
        0, 1.0, b"a.blood:8:hit one\r\na.blood:19:hit two\r\nb.blood:8:hit three\r\nb.blood:19:hit four\r\n", b""
    )
    raw_nonutf8 = RunMeasurement(0, 1.0, b"a.blood:1:\xff\n", b"")
    bad_nonutf8 = RunMeasurement(0, 1.0, b"a.blood:1:\xfe\n", b"")

    assert audit_bypass_output("rg", raw_rg_b, perm_file_blocks_rg_b, [])["ok"], (
        "rg bypass should accept legitimate whole-file block reordering"
    )
    assert not audit_bypass_output("rg", raw_rg_b, intra_file_reordered_rg_b, [])["ok"], (
        "rg bypass must fail when matches within the same file are reordered"
    )
    assert not audit_bypass_output("rg", raw_rg_b, interleaved_rg_b, [])["ok"], (
        "rg bypass must fail when file blocks are interleaved/split"
    )
    assert not audit_bypass_output("rg", raw_rg_b, no_lf_rg_b, [])["ok"], "rg bypass must fail when final newline is removed"
    assert not audit_bypass_output("rg", raw_rg_b, extra_lf_rg_b, [])["ok"], "rg bypass must fail when extra final newline is added"
    assert not audit_bypass_output("rg", raw_rg_b, crlf_rg_b, [])["ok"], "rg bypass must fail on LF -> CRLF change"
    assert not audit_bypass_output("rg", raw_nonutf8, bad_nonutf8, [])["ok"], "rg bypass must fail on raw non-UTF-8 byte change"
    assert not audit_bypass_output("ls", raw_rg_b, perm_file_blocks_rg_b, [])["ok"], "non-rg bypass must require exact byte order"

    # 7. External `time` selection logic: probe actual GNU vs BSD capability regardless of PATH order.
    with tempfile.TemporaryDirectory(prefix="btk-time-selftest-") as td:
        fake_gnu = Path(td) / "gnu_time"
        fake_gnu.write_text(
            "#!/bin/sh\n"
            "out=''\n"
            "while [ $# -gt 0 ]; do\n"
            "  case \"$1\" in\n"
            "    -l) echo 'invalid option -- l' >&2; exit 125 ;;\n"
            "    -o) out=\"$2\"; shift 2 ;;\n"
            "    -f) shift 2 ;;\n"
            "    *) break ;;\n"
            "  esac\n"
            "done\n"
            "\"$@\"\n"
            "rc=$?\n"
            "if [ -n \"$out\" ]; then echo 4096 >\"$out\"; fi\n"
            "exit $rc\n",
            encoding="utf-8",
        )
        fake_gnu.chmod(0o755)

        fake_bsd = Path(td) / "bsd_time"
        fake_bsd.write_text(
            "#!/bin/sh\n"
            "if [ \"$1\" != \"-l\" ]; then exit 2; fi\n"
            "shift\n"
            "\"$@\"\n"
            "rc=$?\n"
            "echo '        4194304  maximum resident set size' >&2\n"
            "exit $rc\n",
            encoding="utf-8",
        )
        fake_bsd.chmod(0o755)

        # Darwin with GNU time first on PATH + BSD time second -> must skip GNU time and select BSD time.
        sel_bin, sel_flav = find_external_time_bin([str(fake_gnu), str(fake_bsd)], host_platform="darwin")
        assert (sel_bin, sel_flav) == (str(fake_bsd), "bsd"), f"unexpected darwin selection: {(sel_bin, sel_flav)}"
        # Darwin with ONLY GNU time available -> must return (None, None) honestly rather than failing with exit 125.
        assert find_external_time_bin([str(fake_gnu)], host_platform="darwin") == (None, None)
        # Linux with BSD time first + GNU time second -> must skip BSD time and select GNU time.
        sel_bin2, sel_flav2 = find_external_time_bin([str(fake_bsd), str(fake_gnu)], host_platform="linux")
        assert (sel_bin2, sel_flav2) == (str(fake_gnu), "gnu"), f"unexpected linux selection: {(sel_bin2, sel_flav2)}"
        # No usable time binary -> returns (None, None).
        assert find_external_time_bin([], host_platform="linux") == (None, None)

    # 8. Non-zero measured run exit & btk_bypass audit failure must produce report failures & non-zero exit.
    synth_report = {
        "metadata": {
            "host": {"os": "Linux", "os_pretty": "Test", "kernel": "0", "arch": "x86_64", "cpu": "Test", "cores": 1, "ram_gib": 1.0},
            "blood_version": "0.0.28",
            "btk_version": "0.4.0",
            "rtk_available": False,
            "rtk_version": "BLOCKED",
            "rtk_pinned_commit": RTK_PINNED_COMMIT,
            "commands": {"git": "x", "rg": "x", "grep": "x", "ls": "x", "find": "x"},
            "binary_sizes_bytes": {"btk": 100, "rtk_oss": None},
            "harness": {
                "python_version": "3",
                "estimated_token_formula": EST_TOKEN_FORMULA,
                "reference_tokenizer": "n/a",
                "warmup_runs": 0,
                "sample_runs": 1,
                "order_seed": 42,
                "rss_unit_note": "n/a",
            },
        },
        "results": [
            {
                "command": "ls",
                "argv": ["ls", "-la"],
                "fixture": "test",
                "tools": {
                    "raw": {
                        "exit_code": 0, "execution_errors": [], "bytes": 10, "byte_reduction_display": "0.0%",
                        "est_tokens": 3, "est_token_reduction_display": "0.0%", "ref_tokens": None,
                        "ref_token_reduction_display": "n/a", "latency_median_ms": 1.0, "latency_p95_ms": 1.0,
                        "latency_delta_vs_raw_ms": 0.0, "rss_median_mib": None,
                        "audit": {"ok": True, "fidelity": "baseline", "flags": []},
                    },
                    "btk_bypass": {
                        "exit_code": 0, "execution_errors": [], "bytes": 10, "byte_reduction_display": "0.0%",
                        "est_tokens": 3, "est_token_reduction_display": "0.0%", "ref_tokens": None,
                        "ref_token_reduction_display": "n/a", "latency_median_ms": 1.0, "latency_p95_ms": 1.0,
                        "latency_delta_vs_raw_ms": 0.0, "rss_median_mib": None,
                        "audit": {"ok": False, "fidelity": "exact raw passthrough", "flags": ["stdout_diff"]},
                    },
                    "btk": {
                        "exit_code": 0, "execution_errors": ["sample #1 exited 2 (expected 0)"], "bytes": 5,
                        "byte_reduction_display": "50.0%", "est_tokens": 2, "est_token_reduction_display": "33.3%",
                        "ref_tokens": None, "ref_token_reduction_display": "n/a", "latency_median_ms": 1.0,
                        "latency_p95_ms": 1.0, "latency_delta_vs_raw_ms": 0.0, "latency_delta_vs_bypass_ms": 0.0,
                        "rss_median_mib": None,
                        "audit": {"ok": False, "fidelity": "test", "flags": ["sample #1 exited 2 (expected 0)"]},
                    },
                },
            }
        ],
    }
    fails = collect_benchmark_failures(synth_report)
    assert any("btk_bypass" in f and "stdout_diff" in f for f in fails), f"missing bypass failure: {fails}"
    assert any("sample #1 exited 2" in f for f in fails), f"missing sample exit failure: {fails}"
    md = render_markdown(synth_report)
    assert "### Benchmark Failures" in md and "**FAIL**" in md

    # 7. Live end-to-end check: broken `--btk` binary returning exit 2 must cause bench.py to exit non-zero.
    with tempfile.TemporaryDirectory(prefix="btk-bench-selftest-") as td:
        bad_btk = Path(td) / "bad_btk.sh"
        bad_btk.write_text("#!/bin/sh\nexit 2\n", encoding="utf-8")
        bad_btk.chmod(0o755)
        md_path = Path(td) / "fail.md"
        proc = subprocess.run(
            [
                sys.executable,
                str(Path(__file__).resolve()),
                "--warmup",
                "0",
                "--samples",
                "1",
                "--btk",
                str(bad_btk),
                "--rtk",
                str(Path(td) / "no_rtk"),
                "--markdown",
                str(md_path),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc.returncode != 0, "bench.py must exit non-zero when btk fails"
        assert md_path.is_file() and "### Benchmark Failures" in md_path.read_text(encoding="utf-8")

    print(
        "PASS bench.py self-tests (corrupted diff/ls/log/status/find/search audits, "
        "exact-byte rg bypass newlines, GNU/BSD time probing, failed execution & bypass exit checks)"
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="BTK reproducible M3 benchmark harness.")
    parser.add_argument("--warmup", type=int, default=3, help="Warm-up runs per tool/command (default: 3)")
    parser.add_argument("--samples", type=int, default=20, help="Measured samples per tool/command (default: 20)")
    parser.add_argument("--seed", type=int, default=42, help="PRNG seed for interleaved tool order (default: 42)")
    parser.add_argument("--quick", action="store_true", help="Short pass (warmup=1, samples=5) for local validation")
    parser.add_argument("--self-test", action="store_true", help="Run negative audit & failure-exit self-tests and exit")
    parser.add_argument("--btk", default="build/btk", help="Path to btk binary")
    parser.add_argument("--rtk", default=".toolchain/rtk-oss/rtk", help="Path to pinned Apache-2.0 rtk-oss binary")
    parser.add_argument("--json", dest="json_out", help="Optional path to write full JSON report")
    parser.add_argument("--markdown", dest="md_out", help="Optional path to write Markdown report tables")
    args = parser.parse_args()

    if args.self_test:
        return run_self_tests()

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

    failures = collect_benchmark_failures(report)
    if failures:
        print("ERROR: benchmark failed:", file=sys.stderr)
        for item in failures:
            print(f"  - {item}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
