# BTK Benchmarks & Cross-Platform Validation (M3)

> [!IMPORTANT]
> **Output-token reduction is NOT API cost reduction.**
> The byte and token percentages below measure command `stdout` reduction on
> deterministic local fixtures only. Real LLM API billing depends on prompt
> caching hit rates, conversation history growth across turns, input vs. output
> token pricing, reasoning/tool-call tokens, and whether any dropped output
> forces extra follow-up tool calls. Do not extrapolate stdout token savings
> directly to API bill reductions.

> [!NOTE]
> **Platform validation status:** All benchmark and conformance results below
> were measured on **Linux x86_64 (Foundry / NixOS 26.05)**. **macOS (Apple
> Silicon `Darwin-arm64`) validation has NOT yet been run** on this host and
> will be executed locally on Kevin's Apple Silicon MacBook via
> `scripts/validate_local.sh`. Linux `aarch64` has also not been executed here.

## Reproduction

From the repository root on NixOS (Foundry):

```sh
nix-shell --run scripts/bench.sh
nix-shell --run "scripts/bench.sh --warmup 3 --samples 20 --json build/bench-foundry.json --markdown build/bench-foundry.md"
nix-shell --run scripts/validate_local.sh
```

On non-NixOS Linux or Apple Silicon macOS (requires Bash 3.2+, `curl`, `tar`,
`git`, `rg`, Clang 16+/Xcode CLT, and Python 3):

```sh
scripts/validate_local.sh
scripts/bench.sh
```

`scripts/validate_local.sh [report_path]` runs `scripts/build.sh`,
`scripts/test.sh` (unit, black-box CLI, and 3-way differential conformance), a
live host filter compression vs. passthrough probe, and a short benchmark pass
(`scripts/bench.sh --quick`), writing one consolidated report (default
`build/local-validation-report.md`).

`tiktoken` is strictly a **benchmark-harness-only** dependency (provided by
`shell.nix` on NixOS or bootstrapped into gitignored `.toolchain/bench-venv` on
other hosts). `build/btk` is a standalone Blood binary with **zero Python,
`tiktoken`, or RTK runtime dependencies**.

## Environment & Methodology (Foundry Linux x86_64)

- **Host OS / Kernel**: NixOS 26.05 (Yarara) (`Linux 6.18.59 x86_64`)
- **Hardware**: AMD EPYC 9354P 32-Core Processor (4 vCPU/cores), 15.62 GiB RAM
- **Blood compiler**: `blood 0.0.28 (#de7e0ab5, store vintage #b6a0044a)`
- **BTK**: `btk 0.1.0` (`build/btk`)
- **RTK reference (`rtk-oss`, Apache-2.0 only)**: `rtk 1.4.0`
  (pinned tag `v1.4.0`, commit `53db0fe8254ac6589b4c7f8ff8e4d00b880a3a56`,
  `RTK_TELEMETRY_DISABLED=1`, isolated temp `HOME`/`XDG_*`, never runs
  `rtk init`, zero BUSL-1.1 code)
- **Command versions**:
  - `git`: `git version 2.54.0`
  - `rg`: `ripgrep 15.1.0`
  - `grep`: `grep (GNU grep) 3.12`
  - `ls`: `ls (GNU coreutils) 9.11`
  - `find`: `find (GNU findutils) 4.10.0`
- **Sampling protocol**: `3` warm-up runs + `20` measured samples per command.
  Tool execution order (`raw`, `btk bypass`, `btk`, `rtk-oss`) is randomly
  shuffled on every iteration using a deterministic seed (`seed=42`) to avoid
  thermal or cache-order drift.
- **Latency percentiles**: Median and nearest-rank p95 (`ceil(0.95 * N)`) wall
  time measured around direct `posix_spawn` + `wait4` (zero extra wrapper
  process). Overhead is separated into:
  - `btk bypass - raw`: BTK process startup + direct inherited-stream
    passthrough overhead.
  - `btk - raw`: total BTK capture + pure Blood filter + host `lstat`
    verification overhead.
  - `btk - btk bypass`: incremental capture + filter + verification cost above
    passthrough.
- **Token metrics**:
  - **Estimated tokens**: `ceil(chars / 4)` where `chars` is decoded UTF-8
    character count (`0` for empty output).
  - **Reference tokenizer**: `tiktoken 0.12.0` encoding `o200k_base`
    (`Python 3.13.17`, `encode(text, disallowed_special=())`).
  - **Invariant 12 (no negative savings)**: any case where output grows would
    be reported explicitly as `EXPANSION +X.X%`, never as negative savings.
- **Peak memory (RSS)**: Measured in a dedicated post-latency pass (5 samples
  per tool/command) via external GNU `time` (`time -o <file> -f %M`, KiB
  normalized to MiB; on macOS, `/usr/bin/time -l` bytes normalized to MiB).
  Using a tiny external `time` binary avoids Linux `posix_spawn`/`vfork`
  inheriting the parent Python + `tiktoken` (~117 MiB) `hiwater_rss` into
  child `wait4(2)` counts. Because `wait4` reports the high-water mark across
  a process and its reaped children, wrapper numbers reflect
  `max(wrapper_rss, child_rss)`.

## Deterministic Fixtures

All fixtures are generated freshly inside an isolated temporary workspace
(`tempfile.TemporaryDirectory`) with `LC_ALL=C`, isolated `HOME`/`XDG_*`, and
unset user-config environment variables. System directories are never probed.

| Command | Invocation | Fixture Summary |
| --- | --- | --- |
| `git status` | `git status` | Multi-directory Git repo (8 directories, 32 tracked files) with 6 staged changes (3 modified, 2 added, 1 deleted), 8 unstaged modified files, and 8 untracked files (22 changed paths). |
| `git diff` | `git diff` | 6 modified source files, 3 hunks per file (18 hunks total) with realistic surrounding code context, insertions, deletions, and modifications. |
| `git log` | `git log -n 30` | 40-commit deterministic repository with 4 authors, tags (`v0.1.0`, `v0.2.0`), and multi-line commit bodies on every 3rd commit; benchmarked with fair bounded `-n 30`. |
| `ls` | `ls -la` | Workspace directory with 60 entries (48 files of varied sizes across 6 extensions, 8 subdirectories, 4 symlinks) plus `.` and `..` (62 total entries). |
| `find` | `find . -type f` | 160 regular files distributed across 16 nested directories (10 files per directory). |
| `grep` | `grep -rn FILTER_BUDGET_CHECK src` | 24 source files across 6 nested directories, 5 matches per file (120 line-numbered matches total). |
| `rg` | `rg -n FILTER_BUDGET_CHECK src` | Identical 24-file / 120-match source tree for apples-to-apples comparison with `grep`. |

## Binary Size

| Binary | Size (Bytes) | Size (MiB) | Ratio vs. BTK |
| --- | ---: | ---: | ---: |
| `build/btk` (`btk 0.1.0`, Blood `0.0.28`) | 616,280 | 0.59 | 1.0x |
| `.toolchain/rtk-oss/rtk` (`rtk 1.4.0`, Apache-2.0) | 14,431,096 | 13.76 | 23.4x |

## Benchmark Results (Foundry, Linux x86_64)

### 1. Size & Token Compression

| Command | Raw Bytes | BTK Bytes (Saved) | RTK-OSS Bytes (Saved) | Raw Est Tok | BTK Est Tok (Saved) | RTK-OSS Est Tok (Saved) | Raw `o200k` | BTK `o200k` (Saved) | RTK-OSS `o200k` (Saved) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `git status` | 1,117 | 700 (37.3%) | 659 (41.0%) | 280 | 175 (37.5%) | 165 (41.1%) | 352 | 254 (27.8%) | 236 (33.0%) |
| `git diff` | 7,512 | 5,874 (21.8%) | 6,972 (7.2%) | 1,878 | 1,469 (21.8%) | 1,743 (7.2%) | 2,612 | 1,966 (24.7%) | 2,419 (7.4%) |
| `git log` | 6,540 | 2,523 (61.4%) | 3,563 (45.5%) | 1,635 | 631 (61.4%) | 891 (45.5%) | 2,197 | 775 (64.7%) | 875 (60.2%) |
| `ls` | 4,059 | 1,470 (63.8%) | 1,459 (64.1%)* | 1,015 | 368 (63.7%) | 365 (64.0%)* | 1,647 | 561 (65.9%) | 611 (62.9%)* |
| `find` | 5,220 | 3,097 (40.7%) | 875 (83.2%)* | 1,305 | 775 (40.6%) | 219 (83.2%)* | 1,610 | 1,190 (26.1%) | 290 (82.0%)* |
| `grep` | 12,388 | 9,500 (23.3%) | 12,388 (0.0%) | 3,097 | 2,375 (23.3%) | 3,097 (0.0%) | 4,620 | 3,660 (20.8%) | 4,620 (0.0%) |
| `rg` | 12,388 | 9,500 (23.3%) | 12,388 (0.0%) | 3,097 | 2,375 (23.3%) | 3,097 (0.0%) | 4,620 | 3,660 (20.8%) | 4,620 (0.0%) |

\* `rtk-oss` achieves its `ls` and `find` byte reductions by **truncating entries** (dropping 10/60 files on `ls -la` plus `.`/`..`, and dropping 110/160 files on `find . -type f`) and persisting hidden output on disk via `rtk recall`. BTK preserves 100% of entries, paths, commits, hunks, and match lines with zero raw history persistence.

### 2. Execution Latency, Overhead Breakdown & Peak Memory

| Command | Raw med / p95 (ms) | `btk bypass` med / p95 (Δ vs. raw) | `btk` med / p95 (Δ vs. raw / Δ vs. bypass) | `rtk-oss` med / p95 (Δ vs. raw) | Peak RSS med (MiB: Raw / Bypass / BTK / RTK) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `git status` | 3.85 / 4.26 | 5.20 / 5.87 (+1.36) | 5.59 / 6.73 (+1.75 / +0.39) | 18.34 / 26.04 (+14.49) | 5.18 / 5.29 / 5.29 / 9.01 |
| `git diff` | 3.29 / 3.93 | 4.79 / 5.40 (+1.50) | 4.95 / 6.29 (+1.66 / +0.16) | 16.51 / 23.32 (+13.22) | 5.04 / 5.16 / 5.10 / 9.76 |
| `git log` | 3.54 / 4.54 | 5.47 / 6.41 (+1.93) | 5.72 / 6.99 (+2.19 / +0.25) | 13.84 / 17.91 (+10.30) | 5.03 / 4.96 / 5.08 / 9.14 |
| `ls` | 3.87 / 5.21 | 4.66 / 6.42 (+0.79) | 6.33 / 7.53 (+2.46 / +1.67) | 21.51 / 26.50 (+17.63) | 3.07 / 3.13 / 3.04 / 10.54 |
| `find` | 1.69 / 2.17 | 2.92 / 3.68 (+1.23) | 4.45 / 4.99 (+2.76 / +1.53) | 13.18 / 16.30 (+11.49) | 2.37 / 2.42 / 2.45 / 10.79 |
| `grep` | 1.79 / 2.23 | 3.12 / 3.64 (+1.34) | 4.33 / 5.04 (+2.54 / +1.21) | 11.05 / 12.93 (+9.26) | 2.19 / 2.38 / 2.45 / 10.17 |
| `rg` | 5.43 / 6.87 | 6.57 / 8.45 (+1.14) | 7.33 / 9.46 (+1.91 / +0.77) | 15.68 / 17.34 (+10.26) | 6.51 / 6.43 / 6.44 / 10.17 |

Key observations:

- **Wrapper vs. filter overhead**: `btk bypass` adds **+0.79 to +1.93 ms** median overhead over raw command execution. Full capture + pure Blood filtering + host `lstat` verification (`btk`) adds only **+0.16 to +1.67 ms** on top of `btk bypass` (**+1.66 to +2.76 ms** total over raw).
- **Latency vs. `rtk-oss`**: Across all 7 commands, BTK runs **2.1x to 3.4x faster** end-to-end than `rtk-oss` (with **4.4x to 8.3x lower wrapper overhead**).
- **Peak memory**: BTK adds effectively zero peak RSS above the wrapped child (**2.45–6.44 MiB** total `max(wrapper, child)`), whereas `rtk-oss` peaks at **9.01–10.79 MiB** across all 7 commands.

### 3. Data-Integrity, Truncation & Behavior Audit

| Command | BTK Audit | `rtk-oss` v1.4.0 Observed Differences / Flags |
| --- | --- | --- |
| `git status` | PASS (lossless, exact-once `git` spawn) | No path drops in benchmark fixture; **conformance `git-exactly-once` confirms `rtk-oss` spawns `git` twice** (`rtk=2/2/1` across `status`/`diff`/`log`, violating Invariant 1). |
| `git diff` | PASS (lossless: all 6 files, 18 hunks, all `+`/`-` lines, explicit `... (N unchanged)` markers, exact-once spawn) | Prepends a diffstat summary and preserves hunks on this fixture, but **spawns `git` twice** (confirmed by `git-exactly-once`) and achieves only 7.2% byte / 7.4% token savings. |
| `git log` | PASS (lossless: all 30/30 commits, exact ISO dates, explicit `(+N body lines)` counts) | **FLAG**: preserves all 30 SHAs/subjects on `-n 30`, but **replaces absolute commit dates with non-deterministic relative timestamps** (e.g. `(6 weeks ago)`). |
| `ls` | PASS (lossless: all 60 entries + `.` and `..`, exact sizes and symlink targets, zero history saved) | **FLAG**: **drops 10/60 entries** (`... (10 more)`), **omits `.` and `..`** from `ls -la`, and **persists hidden output to disk** (`[+10 hidden: rtk recall ...]`). |
| `find` | PASS (lossless: all 160/160 paths verified by exact set reconstruction) | **FLAG**: **truncates/drops 110/160 files** (capped at 50 entries) and **persists hidden output** (`rtk recall`). |
| `grep` | PASS (lossless: all 120/120 matches verified by exact `(path, line, text)` reconstruction) | **FLAG**: **unfiltered passthrough (0.0% saved)** when invoked with standard `grep -rn`, while still adding +9.26 ms median latency and ~8 MiB peak RSS. (On larger 240-match conformance cases, `rtk-oss` fails exact-match conformance.) |
| `rg` | PASS (lossless: all 120/120 matches verified by exact `(path, line, text)` reconstruction) | **FLAG**: **unfiltered passthrough (0.0% saved)** when invoked with standard `rg -n`, while still adding +10.26 ms median latency and ~3.7 MiB peak RSS. (On larger 240-match conformance cases, `rtk-oss` fails exact-match conformance.) |

No benchmark cases failed or were skipped on Linux x86_64.

## Cross-Platform Portability & Expected macOS Behavior

`scripts/bootstrap.sh` (Blood `0.0.28`) and `scripts/bootstrap_rtk_oss.sh`
(Apache-2.0 `rtk-oss` `v1.4.0`) pin verified SHA-256 archives for
`Linux-x86_64`, `Linux-aarch64`, and `Darwin-arm64`. All shell scripts and
test harnesses are Bash 3.2 and BSD-userland compatible (no `declare -A`, POSIX
`touch -t`, `shasum -a 256` fallback, guarded GNU-only CLI flags and Linux-only
`/proc/self/fd/0` and `ulimit -v`, without weakening core functional assertions).

### Expected Filter Behavior on macOS (Apple Silicon, BSD Userland)

> **Reminder**: The matrix below is derived from code audit against Apple's
> BSD `ls`/`find`/`grep` behavior and unit tests, and **has NOT yet been
> executed on macOS hardware**. Run `scripts/validate_local.sh` on macOS to
> verify live on hardware.

| Command / Case | Expected Behavior on macOS | Notes |
| --- | --- | --- |
| `git status`, `git diff`, `git log` | **Compresses** (standard formats); **Passthrough** (machine-readable/custom flags) | `git` output format is identical across Linux and macOS. |
| `ls -l`, `ls -la`, `ls -lh`, `ls -lF` (standard `C` / `en_US` locale, no `@` xattr) | **Compresses** | BTK accepts BSD double-spaced columns, BSD `-lh` byte suffixes (`0B`, `33B`, `512B`), and BSD `-lF` symlink suffixes (`link@ -> target`). |
| `ls -l` with macOS `@` extended attributes (e.g. `com.apple.provenance` / `com.apple.quarantine`) | **Safe passthrough** | BTK fails closed on mode suffix `@` so extended-attribute indicators are never silently stripped. |
| `ls -l` with day-first locale (`30 Dec 11:48`, e.g. `en_GB`) or `CLICOLOR_FORCE` set | **Safe passthrough** | Day-before-month dates fail closed in the parser; non-empty `CLICOLOR_FORCE` routes to zero-buffering passthrough pre-capture. |
| `find` (pure read-only listing predicates) | **Compresses** (including BSD `find src/` double-slash paths preserved verbatim); **Passthrough** on `-exec`, `-delete`, `-print0`, etc. | Reconstructed paths preserve exact BSD `find` output verbatim and pass `lstat` host verification. |
| `grep -rn` / `grep -nH` (Apple BSD `grep`) | **Compresses** (line-numbered multi-file/dir/`-H` searches); **Passthrough** on stdin/fd, `-R`, `GREP_OPTIONS`, non-zero exit (`1`/`2`) | Apple BSD `grep` exits `2` on permission errors even when matches exist, matching GNU `grep`; `--dereference-recursive` is GNU-only (unit-tested everywhere; CLI-tested on GNU `grep`). |
| `rg -n` (ripgrep) | **Compresses** (line-numbered explicit-path searches); **Passthrough** on stdin/fd, `--json`, non-`-n`, `RIPGREP_CONFIG_PATH` | `rg` behavior is identical across Linux and macOS. |

## Unexecuted / Out-of-Scope Benchmarks

- **macOS Apple Silicon (`Darwin-arm64`)**: Not executed here (Linux Foundry
  host). Scheduled for local execution on Kevin's MacBook via
  `scripts/validate_local.sh`.
- **Linux `aarch64`**: Not executed here (no arm64 Linux host available).
- **M4 features** (config, opt-in metrics/history, additional filters): Not in
  M3 scope.
