# BTK Benchmarks & Cross-Platform Validation (M3)

> [!IMPORTANT]
> **Output-token reduction is NOT API cost reduction.**
> The byte and token percentages below measure command `stdout` reduction on
> deterministic local fixtures only. Real LLM API billing depends on prompt
> caching hit rates, conversation history growth across turns, input vs. output
> token pricing, reasoning/tool-call tokens, and whether any omitted output
> forces extra follow-up tool calls. Do not extrapolate stdout token savings
> directly to API bill reductions.

> [!NOTE]
> **Platform validation & benchmark scope:** All benchmark numbers below were
> measured **only on Linux `x86_64` (Foundry / NixOS 26.05)** — no benchmark
> results are claimed for other platforms. Build, unit tests, black-box CLI
> checks, 3-way differential conformance, and release packaging passed in GitHub
> Actions CI on **Linux `x86_64`** (`ubuntu-24.04`), **Linux `aarch64`**
> (`ubuntu-24.04-arm`), and **macOS Apple Silicon (`darwin-arm64`, `macos-15`)**
> in [release run 52799831680](https://github.com/CarbeDev/btk/actions/runs/52799831680)
> on tag `v0.1.0` (build and the full test suite also passed on `linux-x86_64`
> and `macos-arm64` in PR #6
> [run 52773029881](https://github.com/CarbeDev/btk/actions/runs/52773029881)).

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
`scripts/test.sh` (unit tests, black-box CLI checks, 3-way differential
conformance, and `scripts/bench.py --self-test`), a live host filter
compression vs. passthrough probe, and a short benchmark pass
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
  thermal or cache-order drift. Every run's exit status (capture, warm-up,
  latency samples, and RSS pass) is checked; any unexpected non-zero exit or
  `raw`/`btk bypass`/`btk` integrity failure fails the benchmark with a
  non-zero exit code and a `### Benchmark Failures` section in the report.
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
  - **Invariant 12 (no negative savings)**: any case where output grows is
    reported explicitly as `EXPANSION +X.X%`, never as negative savings.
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
| `git log` | `git log -n 30` | 40-commit deterministic repository with 4 authors, tags (`v0.1.0`, `v0.2.0`), and 2-line commit bodies on every 3rd commit; benchmarked with fair bounded `-n 30`. |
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
| `git log` | 6,540 | 2,523 (61.4%)† | 3,563 (45.5%)† | 1,635 | 631 (61.4%)† | 891 (45.5%)† | 2,197 | 775 (64.7%)† | 875 (60.2%)† |
| `ls` | 4,059 | 1,470 (63.8%) | 1,459 (64.1%)* | 1,015 | 368 (63.7%) | 365 (64.0%)* | 1,647 | 561 (65.9%) | 611 (62.9%)* |
| `find` | 5,220 | 3,097 (40.7%) | 875 (83.2%)* | 1,305 | 775 (40.6%) | 219 (83.2%)* | 1,610 | 1,190 (26.1%) | 290 (82.0%)* |
| `grep` | 12,388 | 9,500 (23.3%) | 12,388 (0.0%) | 3,097 | 2,375 (23.3%) | 3,097 (0.0%) | 4,620 | 3,660 (20.8%) | 4,620 (0.0%) |
| `rg` | 12,388 | 9,500 (23.3%) | 12,388 (0.0%) | 3,097 | 2,375 (23.3%) | 3,097 (0.0%) | 4,620 | 3,660 (20.8%) | 4,620 (0.0%) |

† **Fidelity note on `git log`**: BTK preserves all 30 commits, 7-char SHAs, exact ISO dates (`YYYY-MM-DD`), authors, and subjects, while **intentionally summarizing multi-line commit bodies behind explicit `(+N body lines)` counts** (signalled compression; time-of-day/timezone and author emails are also omitted). By contrast, `rtk-oss` retains the commit body text on this fixture (contributing to its larger byte/token count) while replacing absolute commit dates with relative timestamps (`(6 weeks ago)`).

\* **Truncation note on `ls` and `find`**: `rtk-oss` achieves its `ls` and `find` byte reductions by **truncating entries** (dropping 10/60 files on `ls -la` plus `.`/`..`, and dropping 110/160 files on `find . -type f`) and persisting hidden output on disk via `rtk recall`. BTK never drops entries, paths, commits, hunks, or match lines and stores zero raw history.

### 2. Execution Latency, Overhead Breakdown & Peak Memory

| Command | Raw med / p95 (ms) | `btk bypass` med / p95 (Δ vs. raw) | `btk` med / p95 (Δ vs. raw / Δ vs. bypass) | `rtk-oss` med / p95 (Δ vs. raw) | Peak RSS med (MiB: Raw / Bypass / BTK / RTK) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `git status` | 3.80 / 4.78 | 5.19 / 5.87 (+1.39) | 5.19 / 5.94 (+1.39 / +0.00) | 17.91 / 20.59 (+14.10) | 5.27 / 5.23 / 5.14 / 9.01 |
| `git diff` | 3.65 / 4.66 | 5.54 / 7.10 (+1.88) | 5.89 / 7.20 (+2.23 / +0.35) | 17.69 / 24.85 (+14.03) | 5.07 / 5.18 / 5.11 / 9.92 |
| `git log` | 3.62 / 4.42 | 4.87 / 5.58 (+1.25) | 5.50 / 7.31 (+1.88 / +0.63) | 15.34 / 22.79 (+11.72) | 5.05 / 5.06 / 5.09 / 9.14 |
| `ls` | 4.12 / 5.20 | 5.68 / 6.97 (+1.56) | 6.75 / 7.78 (+2.63 / +1.07) | 22.50 / 30.67 (+18.38) | 3.04 / 3.06 / 3.10 / 10.79 |
| `find` | 2.01 / 2.28 | 3.50 / 4.16 (+1.49) | 5.22 / 6.96 (+3.20 / +1.72) | 18.72 / 21.16 (+16.70) | 2.37 / 2.45 / 2.45 / 10.79 |
| `grep` | 2.20 / 2.79 | 3.49 / 4.46 (+1.29) | 4.98 / 6.01 (+2.79 / +1.49) | 14.29 / 18.35 (+12.09) | 2.21 / 2.44 / 2.43 / 10.17 |
| `rg` | 5.93 / 7.29 | 6.99 / 8.55 (+1.06) | 7.64 / 9.29 (+1.71 / +0.65) | 16.53 / 20.99 (+10.60) | 6.47 / 6.39 / 6.39 / 10.17 |

Key observations (all ranges computed directly from the table above):

- **Wrapper vs. filter overhead**: `btk bypass` adds **+1.06 to +1.88 ms** median overhead over raw command execution. Full capture + pure Blood filtering + host `lstat` verification (`btk`) adds **+0.00 to +1.72 ms** on top of `btk bypass` (**+1.39 to +3.20 ms** total over raw).
- **Latency vs. `rtk-oss`**: Across all 7 commands, BTK runs **2.2x to 3.6x faster** end-to-end than `rtk-oss` (`16.53 / 7.64 = 2.16x` on `rg` to `18.72 / 5.22 = 3.59x` on `find`), with **4.3x to 10.1x lower added wrapper overhead** (`12.09 / 2.79 = 4.33x` on `grep` to `14.10 / 1.39 = 10.14x` on `git status`).
- **Peak memory**: BTK stays within noise of the wrapped child's own peak RSS (**2.43–6.39 MiB** total `max(wrapper, child)`), whereas `rtk-oss` peaks at **9.01–10.79 MiB** across all 7 commands.

### 3. Data-Integrity, Fidelity & Behavior Audit

BTK separates **lossless 1:1 structural grouping** (`find`, `grep`, `rg`) from **schema-preserving / signalled compression** (`git status`, `git diff`, `git log`, `ls`), where boilerplate columns or long context/bodies are shortened with explicit markers rather than silent truncation. Every audit below is verified programmatically by `scripts/bench.py` (with negative corruption and execution-failure self-tests executed by `scripts/test.sh` via `scripts/bench.py --self-test`). `btk bypass` passed exact-output parity on all 7 commands.

| Command | BTK Audit & Exact Fidelity | `rtk-oss` v1.4.0 Observed Differences / Flags |
| --- | --- | --- |
| `git status` | PASS — exact branch (`main`) and all 22 staged/unstaged/untracked `(status, path)` pairs verified; strips Git instructional hint text; exact-once `git` spawn. | No path or status drops in this fixture; **conformance `git-exactly-once` confirms `rtk-oss` spawns `git` twice** (`rtk=2/2/1` across `status`/`diff`/`log`, violating Invariant 1). |
| `git diff` | PASS — all 6 files, 18 hunk headers, and 100% of added (`+`) and deleted (`-`) lines verified; non-adjacent unchanged context collapsed behind exact `... (N unchanged)` counts; exact-once spawn. | Prepends a diffstat summary and preserves all files/hunks/`+`/`-` lines on this fixture, but **spawns `git` twice** (confirmed by `git-exactly-once`) and achieves only 7.2% byte / 7.4% `o200k_base` reduction. |
| `git log` | PASS — all 30/30 commits, 7-char SHAs, exact ISO dates (`YYYY-MM-DD`), authors, and subjects verified; multi-line commit bodies summarized via verified `(+N body lines)` counts (signalled compression; time-of-day and author emails omitted). | **FLAG**: preserves all 30 SHAs, authors, subjects, and body text on `-n 30`, but **replaces absolute commit dates with non-deterministic relative timestamps** (e.g. `(6 weeks ago)`). |
| `ls` | PASS — all 62/62 entries (60 workspace items + `.` and `..`), file kinds, exact byte sizes, and exact symlink targets (`name -> target`) verified; drops permissions, link count, owner, group, and mtime columns; zero history persisted. | **FLAG**: **drops 10/60 entries** (`... (10 more)`), **omits `.` and `..`** from `ls -la`, and **persists hidden output to disk** (`[+10 hidden: rtk recall ...]`). |
| `find` | PASS — **lossless 1:1** exact path reconstruction verified across all 160/160 files (no duplicates or dangling headers). | **FLAG**: **truncates/drops 110/160 files** (capped at 50 entries) and **persists hidden output** (`rtk recall`). |
| `grep` | PASS — **lossless 1:1** exact `(path, line, text)` reconstruction verified across all 120/120 matches. | **FLAG**: **unfiltered passthrough (0.0% saved)** for standard `grep -rn`, while still adding +12.09 ms median latency and ~8.0 MiB peak RSS (`10.17` vs. `2.21` MiB). (On larger 240-match conformance cases, `rtk-oss` fails exact-match conformance.) |
| `rg` | PASS — **lossless 1:1** exact `(path, line, text)` reconstruction verified across all 120/120 matches. | **FLAG**: **unfiltered passthrough (0.0% saved)** for standard `rg -n`, while still adding +10.60 ms median latency and ~3.7 MiB peak RSS (`10.17` vs. `6.47` MiB). (On larger 240-match conformance cases, `rtk-oss` fails exact-match conformance.) |

No benchmark cases failed or were skipped on Linux x86_64.

## Cross-Platform Portability & macOS Behavior

`scripts/bootstrap.sh` (Blood `0.0.28`) and `scripts/bootstrap_rtk_oss.sh`
(Apache-2.0 `rtk-oss` `v1.4.0`) pin verified SHA-256 archives for
`Linux-x86_64`, `Linux-aarch64`, and `Darwin-arm64`. All shell scripts and
test harnesses are Bash 3.2 and BSD-userland compatible (no `declare -A`, POSIX
`touch -t`, `shasum -a 256` fallback, capability probes for GNU-only
`ls --sort=*` and `grep --dereference-recursive`, and Linux-only guards for
`/proc/self/fd/0` and `ulimit -v`, without weakening core functional assertions).

### Filter Behavior on macOS (Apple Silicon, BSD Userland)

> **Validation note**: Build, unit tests, black-box CLI checks, 3-way
> differential conformance, and release packaging passed in GitHub Actions CI on
> `macos-15` (`darwin-arm64`) in
> [release run 52799831680](https://github.com/CarbeDev/btk/actions/runs/52799831680);
> build and the full test suite also passed on `macos-15` in
> [PR #6 run 52773029881](https://github.com/CarbeDev/btk/actions/runs/52773029881).
> The `@` extended-attribute and day-first locale passthrough rules below are
> enforced by unit tests and fail-closed parser invariants (CI runs under
> `LC_ALL=C` on temporary files without extended attributes). Benchmarks have
> not been measured on macOS.

| Command / Case | Behavior on macOS | Notes |
| --- | --- | --- |
| `git status`, `git diff`, `git log` | **Compresses** (standard formats); **Passthrough** (machine-readable/custom flags) | `git` output format is identical across Linux and macOS. |
| `ls -l`, `ls -la`, `ls -lh`, `ls -lF` (standard `C` / `en_US` locale, no `@` xattr) | **Compresses** | BTK accepts BSD double-spaced columns, BSD `-lh` byte suffixes (`0B`, `33B`, `512B`), and BSD `-lF` symlink suffixes (`link@ -> target`). |
| `ls -l` with macOS `@` extended attributes (e.g. `com.apple.provenance` / `com.apple.quarantine`) | **Safe passthrough** | BTK fails closed on mode suffix `@` so extended-attribute indicators are never silently stripped. |
| `ls -l` with day-first locale (`30 Dec 11:48`, e.g. `en_GB`) or `CLICOLOR_FORCE` set | **Safe passthrough** | Day-before-month dates fail closed in the parser; non-empty `CLICOLOR_FORCE` routes to zero-buffering passthrough pre-capture. |
| `find` (pure read-only listing predicates) | **Compresses** (including BSD `find src/` double-slash paths preserved verbatim); **Passthrough** on `-exec`, `-delete`, `-print0`, etc. | Reconstructed paths preserve exact BSD `find` output verbatim and pass `lstat` host verification. |
| `grep -rn` / `grep -nH` (Apple BSD `grep`) | **Compresses** (line-numbered multi-file/dir/`-H` searches); **Passthrough** on stdin/fd, `-R`, `-S`, `GREP_OPTIONS`, non-zero exit (`1`/`2`) | Apple BSD `grep` (2.6.0-FreeBSD) exits `2` on permission errors even when matches exist and treats `-R` as a non-dereferencing synonym for `-r`; `--dereference-recursive` is probed by capability rather than version banner. |
| `rg -n` (ripgrep) | **Compresses** (line-numbered explicit-path searches); **Passthrough** on stdin/fd, `--json`, non-`-n`, `RIPGREP_CONFIG_PATH` | `rg` behavior is identical across Linux and macOS. |

## Unmeasured / Out-of-Scope Benchmarks

- **macOS Apple Silicon (`darwin-arm64`)**: Build and full test suite passed in
  GitHub Actions CI (`macos-15`,
  [run 52799831680](https://github.com/CarbeDev/btk/actions/runs/52799831680)),
  but benchmarks were not measured on macOS. Run `scripts/bench.sh` or
  `scripts/validate_local.sh` locally on Apple Silicon to collect local numbers.
- **Linux `aarch64`**: Build and full test suite passed in GitHub Actions CI
  (`ubuntu-24.04-arm`,
  [run 52799831680](https://github.com/CarbeDev/btk/actions/runs/52799831680)),
  but benchmarks were not measured on `aarch64`.
- **M4+ features** (config, opt-in metrics/history, additional filters): Not in
  M3 benchmark scope.
