# BTK Benchmarks & Cross-Platform Validation (v0.4.0)

> [!IMPORTANT]
> **Output-token reduction is NOT API cost reduction.**
> The synthetic byte and token percentages below measure command `stdout`
> reduction on deterministic local fixtures only. Real LLM API billing depends
> on prompt caching hit rates, conversation history growth across turns, input
> vs. output token pricing, reasoning/tool-call tokens, agent command choices,
> and whether any omitted output forces extra follow-up tool calls. Do not
> extrapolate stdout token savings directly to API bill reductions.

> [!NOTE]
> **Platform validation & benchmark scope:** All synthetic and real-session
> benchmark numbers below were measured **only on Linux `x86_64` (Foundry /
> NixOS 26.05)** on **2026-12-31** — no benchmark results are claimed for
> macOS (`darwin-arm64`) or Linux `aarch64`. Build, unit tests, black-box CLI
> checks, 3-way differential conformance, and release packaging passed in GitHub
> Actions CI on **Linux `x86_64`** (`ubuntu-24.04`), **Linux `aarch64`**
> (`ubuntu-24.04-arm`), and **macOS Apple Silicon (`darwin-arm64`, `macos-15`)**
> in [release run 52799831680](https://github.com/CarbeDev/btk/actions/runs/52799831680)
> on tag `v0.1.0` (with subsequent CI verification across PRs through `0.4.0`
> release preparation).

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

- **Measured (UTC)**: `2026-12-31T17:16:36Z`
- **Host OS / Kernel**: NixOS 26.05 (Yarara) (`Linux 6.18.59 x86_64`)
- **Hardware**: AMD EPYC 9354P 32-Core Processor (4 vCPU/cores), 15.62 GiB RAM
- **Blood compiler**: `blood 0.0.28 (#de7e0ab5, store vintage #b6a0044a)`
- **BTK**: `btk 0.4.0` (`build/btk`, built from base commit `e58a485b5205` with
  `VERSION_LINE = "btk 0.4.0\n"`)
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
  latency samples, and RSS pass) is checked against the case's expected exit
  code (`0` for normal cases, `101` for `btk test (fail)`); any unexpected exit
  or `raw`/`btk bypass`/`btk`/stats-overhead integrity failure fails the
  benchmark with a non-zero exit code and a `### Benchmark Failures` section.
- **Default stats enabled in main suite**: Main suite runs use an isolated temp
  `XDG_DATA_HOME` with default local stats recording enabled (matching normal
  `btk 0.4.0` execution). A dedicated microbenchmark compares `btk git status`
  with stats enabled vs. `BTK_NO_STATS=1` in separate isolated `XDG_DATA_HOME`
  directories.
- **Latency percentiles**: Median and nearest-rank p95 (`ceil(0.95 * N)`) wall
  time measured around direct `posix_spawn` + `wait4` (zero extra wrapper
  process). Overhead is separated into:
  - `btk bypass - raw`: BTK process startup + direct inherited-stream
    passthrough + default local stats append overhead.
  - `btk - raw`: total BTK capture + pure Blood filter + host `lstat`
    verification + default local stats append overhead.
  - `btk - btk bypass`: incremental capture + filter + verification cost above
    `btk bypass` (both arms include default local stats recording).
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
unset user-config / BTK opt-out environment variables. System directories are
never probed.

| Command | Invocation | Fixture Summary |
| --- | --- | --- |
| `git status` | `git status` | Multi-directory Git repo (8 directories, 32 tracked files) with 6 staged changes (3 modified, 2 added, 1 deleted), 8 unstaged modified files, and 8 untracked files (22 changed paths). |
| `git diff` | `git diff` | 6 modified source files, 3 hunks per file (18 hunks total) with realistic surrounding code context, insertions, deletions, and modifications. |
| `git log` | `git log -n 30` | 40-commit deterministic repository with 4 authors, tags (`v0.1.0`, `v0.2.0`), and 2-line commit bodies on every 3rd commit; benchmarked with fair bounded `-n 30`. |
| `git show` | `git show HEAD` | Commit with 2-line body and 3 modified source files (9 hunks total, realistic code context). |
| `git grep` | `git grep -n FILTER_BUDGET_CHECK` | 24 tracked source files across 6 nested directories, 5 matches per file (120 line-numbered matches total). |
| `ls` | `ls -la` | Workspace directory with 60 entries (48 files of varied sizes across 6 extensions, 8 subdirectories, 4 symlinks) plus `.` and `..` (62 total entries). |
| `find` | `find . -type f` | 160 regular files distributed across 16 nested directories (10 files per directory). |
| `grep` | `grep -rn FILTER_BUDGET_CHECK src` | 24 source files across 6 nested directories, 5 matches per file (120 line-numbered matches total). |
| `grep (flags)` | `grep -rn --exclude-dir=.git --include=*.blood -I FILTER_BUDGET_CHECK .` | 25 `.blood` files (incl. `.hidden_cfg.blood`, 123 matches) alongside excluded `.git/` and `.md` noise files. |
| `rg` | `rg -n FILTER_BUDGET_CHECK src` | Identical 24-file / 120-match source tree for apples-to-apples comparison with `grep`. |
| `rg (flags)` | `rg -n --hidden -g *.blood -g !.git/** --max-depth=4 FILTER_BUDGET_CHECK .` | Identical 25-`.blood`-file / 123-match tree (incl. `.hidden_cfg.blood`, excluding `.git/` and `.md`) for apples-to-apples comparison with `grep (flags)`. |
| `btk test (pass)` | `btk test cat cargo_pass.txt` | Deterministic 40-test passing Cargo output (`exit 0`). |
| `btk test (fail)` | `btk test sh -c 'cat "$1"; ... >&2; exit 101' _ cargo_fail.txt` | Deterministic 40-test Cargo output with 39 passing tests, 1 failure with panic/assertion diff, `stderr` error line, and `exit 101`. |

## Binary Size

| Binary | Size (Bytes) | Size (MiB) | Ratio vs. BTK |
| --- | ---: | ---: | ---: |
| `build/btk` (`btk 0.4.0`, Blood `0.0.28`) | 930,120 | 0.89 | 1.0x |
| `.toolchain/rtk-oss/rtk` (`rtk 1.4.0`, Apache-2.0) | 14,431,096 | 13.76 | 15.5x |

## Synthetic Benchmark Results (Foundry, Linux x86_64)

### 1. Size & Token Compression

| Command | Raw Bytes | BTK Bytes (Saved) | RTK-OSS Bytes (Saved) | Raw Est Tok | BTK Est Tok (Saved) | RTK-OSS Est Tok (Saved) | Raw `o200k` | BTK `o200k` (Saved) | RTK-OSS `o200k` (Saved) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `git status` | 1,117 | 700 (37.3%) | 659 (41.0%) | 280 | 175 (37.5%) | 165 (41.1%) | 352 | 254 (27.8%) | 236 (33.0%) |
| `git diff` | 7,512 | 5,874 (21.8%) | 6,972 (7.2%) | 1,878 | 1,469 (21.8%) | 1,743 (7.2%) | 2,612 | 1,966 (24.7%) | 2,419 (7.4%) |
| `git log` | 6,540 | 2,523 (61.4%)† | 3,563 (45.5%)† | 1,635 | 631 (61.4%)† | 891 (45.5%)† | 2,197 | 775 (64.7%)† | 875 (60.2%)† |
| `git show` | 4,089 | 3,042 (25.6%)† | 3,637 (11.1%)† | 1,023 | 761 (25.6%)† | 910 (11.0%)† | 1,403 | 1,015 (27.7%)† | 1,257 (10.4%)† |
| `git grep` | 12,388 | 9,500 (23.3%) | 12,388 (0.0%) | 3,097 | 2,375 (23.3%) | 3,097 (0.0%) | 4,620 | 3,660 (20.8%) | 4,620 (0.0%) |
| `ls` | 4,059 | 1,470 (63.8%) | 1,459 (64.1%)* | 1,015 | 368 (63.7%) | 365 (64.0%)* | 1,647 | 561 (65.9%) | 611 (62.9%)* |
| `find` | 5,220 | 3,097 (40.7%) | 875 (83.2%)* | 1,305 | 775 (40.6%) | 219 (83.2%)* | 1,610 | 1,190 (26.1%) | 290 (82.0%)* |
| `grep` | 12,388 | 9,500 (23.3%) | 12,388 (0.0%) | 3,097 | 2,375 (23.3%) | 3,097 (0.0%) | 4,620 | 3,660 (20.8%) | 4,620 (0.0%) |
| `grep (flags)` | 12,991 | 9,878 (24.0%) | 12,991 (0.0%) | 3,248 | 2,470 (24.0%) | 3,248 (0.0%) | 4,836 | 3,772 (22.0%) | 4,836 (0.0%) |
| `rg` | 12,388 | 9,500 (23.3%) | 12,388 (0.0%) | 3,097 | 2,375 (23.3%) | 3,097 (0.0%) | 4,620 | 3,660 (20.8%) | 4,620 (0.0%) |
| `rg (flags)` | 12,991 | 9,878 (24.0%) | 12,991 (0.0%) | 3,248 | 2,470 (24.0%) | 3,248 (0.0%) | 4,836 | 3,772 (22.0%) | 4,836 (0.0%) |
| `btk test (pass)` | 1,473 | 155 (89.5%) | 228 (84.5%)* | 369 | 39 (89.4%) | 57 (84.6%)* | 519 | 50 (90.4%) | 81 (84.4%)* |
| `btk test (fail)` | 1,687 | 403 (76.1%) | 249 (85.2%)* | 422 | 101 (76.1%) | 63 (85.1%)* | 589 | 132 (77.6%) | 86 (85.4%)* |

No case expanded output (`0` expansions across all 13 cases; Invariant 12).

† **Fidelity note on `git log` and `git show`**: BTK preserves all commits,
7-char SHAs, exact ISO dates (`YYYY-MM-DD`), authors, subjects, and (for
`git show`) all diff files, hunk headers, and `+/-` change lines while
**explicitly summarizing multi-line commit bodies behind `(+N body lines)`**
and collapsing unchanged diff context behind `... (N unchanged)`. By contrast,
`rtk-oss` replaces absolute dates with relative timestamps (`(N weeks ago)` /
`(0 seconds ago)`) and on `git show` drops the 2-line commit body silently
without a count marker.

\* **Truncation & failure-preservation note on `ls`, `find`, and `btk test`**:
`rtk-oss` achieves its `ls`, `find`, and `btk test (fail)` byte reductions by
**truncating output** — dropping 10/60 files plus `.`/`..` on `ls -la`,
dropping 110/160 files on `find . -type f`, and printing only
`OUTPUT (last 5 lines)` on `btk test (fail)`, which **drops the panic location,
assertion diff (`left: 41` / `right: 42`), `FAILED` test line, and `stderr`
(`40 B -> 0 B`)** while persisting hidden output to disk via `rtk recall`. BTK
never drops entries, paths, commits, hunks, match lines, test failures, or
`stderr`, and stores zero raw output history.

### 2. Execution Latency, Overhead Breakdown & Peak Memory

| Command | Raw med / p95 (ms) | `btk bypass` med / p95 (Δ vs. raw) | `btk` med / p95 (Δ vs. raw / Δ vs. bypass) | `rtk-oss` med / p95 (Δ vs. raw) | Peak RSS med (MiB: Raw / Bypass / BTK / RTK) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `git status` | 3.52 / 4.45 | 4.98 / 5.56 (+1.46) | 5.43 / 6.20 (+1.91 / +0.45) | 16.03 / 18.29 (+12.51) | 5.23 / 5.25 / 5.26 / 9.01 |
| `git diff` | 3.29 / 3.63 | 4.73 / 5.76 (+1.43) | 5.02 / 5.64 (+1.72 / +0.29) | 15.39 / 17.11 (+12.10) | 5.15 / 5.13 / 5.18 / 9.76 |
| `git log` | 2.83 / 3.29 | 4.33 / 4.72 (+1.51) | 4.63 / 5.30 (+1.81 / +0.30) | 11.94 / 12.99 (+9.11) | 5.10 / 5.05 / 5.09 / 9.14 |
| `git show` | 3.10 / 3.90 | 4.77 / 5.82 (+1.67) | 5.17 / 6.81 (+2.08 / +0.40) | 22.93 / 27.08 (+19.84) | 5.13 / 5.11 / 5.20 / 9.89 |
| `git grep` | 3.69 / 4.14 | 5.18 / 5.90 (+1.49) | 5.09 / 6.93 (+1.40 / -0.09) | 12.68 / 13.83 (+8.98) | 5.39 / 5.30 / 5.42 / 8.88 |
| `ls` | 3.66 / 5.40 | 5.33 / 6.76 (+1.68) | 6.45 / 7.47 (+2.79 / +1.11) | 22.24 / 25.84 (+18.58) | 3.14 / 3.17 / 3.14 / 10.79 |
| `find` | 1.88 / 2.41 | 3.36 / 4.12 (+1.48) | 4.86 / 5.48 (+2.98 / +1.50) | 15.04 / 18.04 (+13.16) | 2.44 / 2.66 / 2.73 / 10.79 |
| `grep` | 1.93 / 2.35 | 3.34 / 4.00 (+1.41) | 4.47 / 4.95 (+2.54 / +1.13) | 12.01 / 14.36 (+10.09) | 2.23 / 2.66 / 2.73 / 10.17 |
| `grep (flags)` | 1.96 / 2.28 | 3.68 / 4.33 (+1.71) | 4.69 / 5.36 (+2.72 / +1.01) | 12.14 / 14.20 (+10.18) | 2.24 / 2.66 / 2.85 / 10.17 |
| `rg` | 5.80 / 6.97 | 7.50 / 8.39 (+1.71) | 8.00 / 9.32 (+2.20 / +0.49) | 16.96 / 21.01 (+11.16) | 6.45 / 6.49 / 6.43 / 9.92 |
| `rg (flags)` | 6.08 / 7.64 | 7.39 / 8.70 (+1.30) | 8.16 / 8.89 (+2.08 / +0.77) | 16.33 / 21.12 (+10.25) | 6.64 / 6.55 / 6.61 / 9.92 |
| `btk test (pass)` | 1.86 / 2.22 | 3.08 / 4.03 (+1.22) | 4.32 / 5.86 (+2.46 / +1.25) | 12.60 / 15.77 (+10.74) | 2.62 / 2.66 / 2.79 / 9.76 |
| `btk test (fail)` | 4.12 / 5.20 | 5.73 / 6.75 (+1.61) | 5.57 / 7.02 (+1.44 / -0.17) | 18.28 / 20.12 (+14.16) | 3.52 / 3.48 / 3.47 / 10.29 |

Key observations (all ranges computed directly from the table above):

- **Wrapper vs. filter overhead**: `btk bypass` adds **+1.22 to +1.71 ms**
  median overhead over raw command execution (including default local stats
  recording). Full capture + pure Blood filtering + host `lstat` verification
  (`btk`) adds **-0.17 to +1.50 ms** on top of `btk bypass` (both arms include
  default local stats recording; **+1.40 to +2.98 ms** total median overhead
  over raw).
- **Latency vs. `rtk-oss`**: Across all 13 cases, BTK runs **2.0x to 4.4x
  faster** end-to-end than `rtk-oss` (`16.33 / 8.16 = 2.00x` on `rg (flags)`
  to `22.93 / 5.17 = 4.43x` on `git show`), with **3.7x to 9.8x lower added
  wrapper overhead** (`10.18 / 2.72 = 3.74x` on `grep (flags)` to
  `14.16 / 1.44 = 9.81x` on `btk test (fail)`).
- **Peak memory**: BTK stays within ~0.6 MiB of the wrapped child's own peak
  RSS (**2.73–6.61 MiB** total `max(wrapper, child)`), whereas `rtk-oss` peaks
  at **8.88–10.79 MiB** across all 13 cases.

### 3. Local Stats Recording Overhead (Isolated `XDG_DATA_HOME`)

Measured on `btk git status` (`3` warm-up + `20` shuffled samples per arm,
separate isolated `XDG_DATA_HOME` per arm, verifying exact output parity,
`24/24` valid `< 512`-byte JSONL records written when enabled, and zero
`stats.jsonl` created when `BTK_NO_STATS=1`):

| Command | Stats Enabled med / p95 (ms) | `BTK_NO_STATS=1` med / p95 (ms) | Δ Median (ms) | Records Written | Audit |
| --- | ---: | ---: | ---: | ---: | --- |
| `btk git status` | 4.42 / 5.30 | 4.33 / 5.62 | +0.10 | 24/24 | PASS |

Local sanitized stats recording adds **~0.10 ms** median overhead (within
single-millisecond scheduling noise on `git status`).

### 4. Data-Integrity, Fidelity & Behavior Audit

BTK separates **lossless 1:1 structural grouping** (`find`, `grep`,
`grep (flags)`, `rg`, `rg (flags)`, `git grep`) from **schema-preserving /
signalled compression** (`git status`, `git diff`, `git log`, `git show`, `ls`,
`btk test`), where boilerplate columns, passing-test lines, or long
context/bodies are shortened with explicit markers rather than silent
truncation. Every audit below is verified programmatically by `scripts/bench.py`
(with negative corruption and execution-failure self-tests executed by
`scripts/test.sh` via `scripts/bench.py --self-test`). `btk bypass` passed
exact-output parity on all 13 cases.

| Command | BTK Audit & Exact Fidelity | `rtk-oss` v1.4.0 Observed Differences / Flags |
| --- | --- | --- |
| `git status` | PASS — exact branch (`main`) and all 22 staged/unstaged/untracked `(status, path)` pairs verified; strips Git hint text; exact-once `git` spawn. | No path or status drops in this fixture; conformance `git-exactly-once` confirms `rtk-oss` spawns `git` twice on `status` and `diff` (violating Invariant 1). |
| `git diff` | PASS — all 6 files, 18 hunk headers, and 100% of added (`+`) and deleted (`-`) lines verified; unchanged context collapsed behind exact `... (N unchanged)` counts. | Prepends a diffstat summary and achieves only 7.2% byte / 7.4% `o200k_base` reduction (spawns `git` twice). |
| `git log` | PASS — all 30/30 commits, 7-char SHAs, exact ISO dates (`YYYY-MM-DD`), authors, and subjects verified; bodies summarized via verified `(+N body lines)` counts. | **FLAG**: replaces absolute commit dates with non-deterministic relative timestamps (`(N weeks ago)`). |
| `git show` | PASS — commit SHA, ISO date, author, subject, `(+2 body lines)` count, all 3 files, 9 hunk headers, 100% of `+/-` lines, and exact context counts verified. | **FLAG**: drops the 2-line commit body silently without a count marker and replaces the absolute date with a relative timestamp (`(0 seconds ago)`). |
| `git grep` | PASS — **lossless 1:1** exact `(path, line, text)` reconstruction verified across all 120/120 matches. | **FLAG**: unfiltered passthrough (0.0% saved) while adding +8.98 ms median latency. |
| `ls` | PASS — all 62/62 entries (60 workspace items + `.` and `..`), file kinds, exact byte sizes, and exact symlink targets (`name -> target`) verified; drops perms/owner/mtime; zero history persisted. | **FLAG**: drops 10/60 entries (`... (10 more)`), omits `.` and `..` from `ls -la`, and persists hidden output to disk (`rtk recall`). |
| `find` | PASS — **lossless 1:1** exact path reconstruction verified across all 160/160 files. | **FLAG**: truncates/drops 110/160 files (capped at 50 entries) and persists hidden output (`rtk recall`). |
| `grep` / `grep (flags)` | PASS — **lossless 1:1** exact `(path, line, text)` reconstruction verified across all 120/120 (`grep`) and 123/123 (`grep (flags)`, confirming `.git/` and `.md` exclusions). | **FLAG**: unfiltered passthrough (0.0% saved) on both invocations while adding +10.09–10.18 ms median latency and ~8 MiB peak RSS. |
| `rg` / `rg (flags)` | PASS — **lossless 1:1** exact `(path, line, text)` reconstruction verified across all 120/120 (`rg`) and 123/123 (`rg (flags)`, confirming `.hidden_cfg.blood` inclusion and `.git/`/`.md` exclusions). | **FLAG**: unfiltered passthrough (0.0% saved) on both invocations while adding +10.25–11.16 ms median latency. |
| `btk test (pass)` | PASS — exit `0`, empty `stderr`, summary lines preserved, all 40 passing lines omitted behind `[btk test: omitted 40 passing test lines]`. | **FLAG**: drops `running 40 tests` header via `OUTPUT (last 5 lines)`. |
| `btk test (fail)` | PASS — exit `101`, exact `stderr` (`40 B`) preserved, 100% of failure/panic/assertion lines preserved, 39 passing lines omitted behind `[btk test: omitted 39 passing test lines]`. | **FLAG**: drops `stderr` (`40 B -> 0 B`), drops 7/8 required failure/panic/assertion lines (`OUTPUT (last 5 lines)`), and persists hidden output via `rtk recall`. |

No synthetic benchmark cases failed or were skipped on Linux `x86_64`.

## Real-Session Benchmark on Foundry (2026-12-31)

### Setup, Hook Verification & Blockers

- **Target repository**: Scratch clones of `tj/commander.js` (MIT) pinned at
  `6d7d1143f1a681dae2116f216cf255212a6208f8`, reusing the 5 realistic developer
  tasks and automated checker from `/home/developer/btk-eval` (`t1_history_intro`,
  `t2_find_usages`, `t3_inspect_change`, `t4_fix_bug`, `t5_list_tests`).
- **Foundry system config left untouched**: Neither `/etc`, Bedrock,
  `/etc/codex/hooks.json`, `~/.gemini/config/hooks.json`, nor `~/.codex/AGENTS.md`
  was edited. Each run used an isolated scratch repo and isolated
  `XDG_DATA_HOME` so developer's live `~/.local/share/btk/stats.jsonl` was never
  modified.
- **`BTK_NO_REWRITE=1` verification (important host finding)**:
  1. Foundry's system-installed `/run/current-system/sw/bin/btk` was `btk 0.3.0`
     at measurement time, which predates PR #12 (`BTK_NO_REWRITE=1` and
     `btk stats`), so `BTK_NO_REWRITE=1 /run/current-system/sw/bin/btk rewrite "git status"`
     still returned `btk git status`.
  2. Because `/etc/codex/hooks.json` invokes bare `"btk hook codex"` via `PATH`,
     prepending a scratch directory containing the freshly built `btk 0.4.0`
     binary (`build/btk`) to `PATH` (with `__ETC_PROFILE_SOURCED=1`) inside each
     `codex exec` process environment exercised `btk 0.4.0` through the real
     `/etc/codex/hooks.json` hook without modifying any system or user config.
  3. A live verification probe on an isolated Git repo confirmed `codex exec`
     (`codex-cli 0.179.0`, `gpt-6-luna`) inherits both `PATH` and
     `BTK_NO_REWRITE=1` into its `PreToolUse` hook subprocess:
     - **Hooks on** (`BTK_NO_REWRITE` unset): plain `git status` was rewritten to
       `btk git status` (`branch: main\nunstaged:\n  M a.txt\n...`).
     - **Hooks off** (`BTK_NO_REWRITE=1`): plain `git status` executed unrewritten
       (`On branch main\nChanges not staged for commit:...`).
- **Antigravity (`gemini-helium`) — Controlled A/B Comparison BLOCKED**:
  - `gemini-helium` is accessible through T3 Code (while standalone `agy` CLI
    `1.6.1` is signed out on Foundry), so model availability itself is not the
    blocker.
  - However, a controlled `hooks_on` vs. `hooks_off` (`BTK_NO_REWRITE=1`)
    comparison cannot be run without editing system/hook configs because T3 Code
    does not expose per-session environment injection (`BTK_NO_REWRITE=1` or
    per-session `PATH` override) into Antigravity's hook subprocess, and
    Foundry's system-installed `/run/current-system/sw/bin/btk` is `0.3.0`
    (which predates `BTK_NO_REWRITE=1`). No Antigravity runs were executed or
    fabricated.

### Codex (`gpt-6-luna`) A/B Results (`n = 5` sessions per arm; `n = 1` per task)

Model: `codex exec -m gpt-6-luna -c model_reasoning_effort=medium -s workspace-write`,
interleaved arm order per task. Tool-output tokens sum all `command_execution`
`aggregated_output` payloads measured with `tiktoken o200k_base` (and
`ceil(chars / 4)`). Hook rewrites were verified directly by diffing each
model-emitted `custom_tool_call` in Codex rollout logs against the executed
`command_execution` command.

| Task | Arm | Pass | Cmds | Hook-Rewritten | Model-Typed `btk` | Tool Out (`o200k`) | Tool Out (Est) | `btk stats` Filtered (Raw -> Emitted B) | Duration (s) |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | --- | ---: |
| `t1_history_intro` | `hooks_off` | PASS | 3 | 0 | 0 | 44 | 28 | — | 17.6 |
| `t1_history_intro` | `hooks_on` | PASS | 4 | 0 | 3 | 186 | 88 | 0 (3 passthrough) | 13.7 |
| `t2_find_usages` | `hooks_off` | PASS | 2 | 0 | 0 | 784 | 772 | — | 8.6 |
| `t2_find_usages` | `hooks_on` | PASS | 2 | 0 | 2 | 1,431 | 1,399 | 1 (`3,087 -> 2,567`, -16.8%) | 13.2 |
| `t3_inspect_change` | `hooks_off` | PASS | 2 | 0 | 2† | 2,842 | 2,219 | 0 (4 passthrough) | 12.7 |
| `t3_inspect_change` | `hooks_on` | PASS | 4 | 0 | 2 | 2,804 | 2,191 | 0 (3 passthrough) | 14.8 |
| `t4_fix_bug` | `hooks_off` | PASS | 9 | 0 | 0 | 12,536 | 11,966 | — | 32.8 |
| `t4_fix_bug` | `hooks_on` | FAIL | 11 | 0 | 4 | 39,464 | 36,028 | 1 (`151,959 -> 110,717`, -27.1%)‡ | 34.2 |
| `t5_list_tests` | `hooks_off` | PASS | 2 | 0 | 0 | 971 | 991 | — | 11.1 |
| `t5_list_tests` | `hooks_on` | PASS | 2 | 0 | 0 | 972 | 992 | — | 11.0 |
| **TOTAL (`n=5`)** | **`hooks_off`** | **5/5** | **18** | **0 / 18 (0.0%)** | **2 / 18 (11.1%)** | **17,177** | **15,976** | **0 filtered (4 passthrough)** | **82.7** |
| **TOTAL (`n=5`)** | **`hooks_on`** | **4/5** | **23** | **0 / 23 (0.0%)** | **11 / 23 (47.8%)** | **44,857** | **40,698** | **2 filtered (`155,046 -> 113,284`, -26.9%)** | **86.8** |

† In `t3_inspect_change` (`hooks_off`), Codex voluntarily emitted explicit `btk`
subcommands inside compound shell strings (e.g. `pwd && btk git status --short && btk git show --stat ...`)
because Foundry's live `~/.codex/AGENTS.md` (`/etc/bedrock/agents/btk.md`)
instructs Codex to use `btk`. `BTK_NO_REWRITE=1` only disables automatic hook
rewriting and leaves explicit `btk <cmd>` invocations active by design.

‡ In `t4_fix_bug` (`hooks_on`), `btk stats` also recorded 1 safe fallback
(`btk test node --test tests/help.suggestion.test.js`, `636 -> 636 B`,
`reason=unsupported_format` on Node 22's default spec output, preserving exit `1`
and all failure lines verbatim) and 2 `btk bypass` calls.

### Honest Interpretation, Confounders & Sample-Size Caveats

1. **Small sample size (`n = 5` sessions/arm, `n = 1`/task)**: Single-run
   stochastic variance in agent strategy completely dominates aggregate tool
   output tokens. In `t4_fix_bug`, the `hooks_on` session ran an overly broad
   repo-wide search (`btk rg -n "suggestion|help" tests/help.suggestion.test.js .`,
   which BTK compressed by **27.1%** from `151,959 B` to `110,717 B`, saving
   `41,242 B` / `40.3 KiB` vs. raw) and later stopped after applying an
   incomplete fix condition in `lib/suggestSimilar.js` while `node --test` still
   exited `1` (BTK preserved the failing test output and exit code verbatim),
   whereas `hooks_off` ran a narrower search over `lib tests` and found the
   working fix. With `n = 1` stochastic run per task, this outcome cannot
   establish or rule out causality between the arm and the failure.
2. **Foundry `~/.codex/AGENTS.md` confounder explains the `0/23` hook-rewrite
   fraction**: Because Foundry's live `~/.codex/AGENTS.md` tells Codex to use
   `btk`, the model **self-prefixed** `btk` on both hook-eligible simple
   commands in `hooks_on` (`btk rg -n` in `t2` and `t4`), leaving `btk hook codex`
   nothing to rewrite (`0/23` rewritten by the hook vs. `11/23` explicitly
   prefixed by the model). On the remaining `12/23` non-`btk` commands, Codex
   used compound `&&`/`;`/pipe chains, heredocs, `python3` scripts, `rg --files`,
   or `node --test`, which `btk rewrite` intentionally leaves unchanged to
   preserve shell semantics.
3. **Observed compression on actual filtered commands**: On the two real-session
   commands whose filters engaged (`t2` `rg -n` and `t4` `rg -n`), BTK reduced
   stdout by **16.8%** (`3,087 -> 2,567 B`, `784 -> 678` `o200k_base` tokens,
   `-13.5%`) and **27.1%** (`151,959 -> 110,717 B`, saving `41,242 B` /
   `40.3 KiB`), respectively, with zero data loss or exit-code mismatches.
   Meanwhile, 10 model-authored `btk` calls used passthrough flags (`--short`,
   `--stat`, `--format=...`, `btk bypass`) and passed through cleanly.
4. **Conclusion**: Automatic hook rewriting and per-session `BTK_NO_REWRITE=1`
   bypass in Codex with `btk 0.4.0` were established by the **separate
   controlled probe** above, not by the 5-task sessions (where `0/23` `hooks_on`
   commands were rewritten by the hook because Codex self-prefixed `btk` under
   `~/.codex/AGENTS.md` or ran compound/non-rewritable commands). The `n = 5`
   sessions confirm real per-command compression on the two filtered `rg -n`
   commands and clean passthrough/fallback on the rest, but **do not** establish
   end-to-end hook rewriting in multi-step sessions or support any claim of
   aggregate session-level token or API cost reduction at this sample size.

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
| `git status`, `git diff`, `git log`, `git show`, `git grep` | **Compresses** (standard formats); **Passthrough** (machine-readable/custom flags) | `git` output format is identical across Linux and macOS. |
| `ls -l`, `ls -la`, `ls -lh`, `ls -lF` (standard `C` / `en_US` locale, no `@` xattr) | **Compresses** | BTK accepts BSD double-spaced columns, BSD `-lh` byte suffixes (`0B`, `33B`, `512B`), and BSD `-lF` symlink suffixes (`link@ -> target`). |
| `ls -l` with macOS `@` extended attributes (e.g. `com.apple.provenance` / `com.apple.quarantine`) | **Safe passthrough** | BTK fails closed on mode suffix `@` so extended-attribute indicators are never silently stripped. |
| `ls -l` with day-first locale (`30 Dec 11:48`, e.g. `en_GB`) or `CLICOLOR_FORCE` set | **Safe passthrough** | Day-before-month dates fail closed in the parser; non-empty `CLICOLOR_FORCE` routes to zero-buffering passthrough pre-capture. |
| `find` (pure read-only listing predicates) | **Compresses** (including BSD `find src/` double-slash paths preserved verbatim); **Passthrough** on `-exec`, `-delete`, `-print0`, etc. | Reconstructed paths preserve exact BSD `find` output verbatim and pass `lstat` host verification. |
| `grep -rn` / `grep -nH` (Apple BSD `grep`) | **Compresses** (line-numbered multi-file/dir/`-H` searches, incl. `--exclude-dir`/`--include`/`-I`); **Passthrough** on stdin/fd, `-R`, `-S`, `GREP_OPTIONS`, non-zero exit (`1`/`2`) | Apple BSD `grep` (2.6.0-FreeBSD) exits `2` on permission errors even when matches exist and treats `-R` as a non-dereferencing synonym for `-r`; `--dereference-recursive` is probed by capability rather than version banner. |
| `rg -n` (ripgrep) | **Compresses** (line-numbered explicit-path searches, incl. `--hidden`, `-g`, `-t`/`-T`, `--max-depth`); **Passthrough** on stdin/fd, `--json`, non-`-n`, `RIPGREP_CONFIG_PATH` | `rg` behavior is identical across Linux and macOS. |
| `btk test <cmd...>` | **Compresses** (plain Cargo, Go `-v`, TAP/Node, pytest `-v`, Jest/Vitest passing lines on exit `0` and non-zero); **Passthrough** on ANSI/unrecognized/signaled exits | Pure Blood line filter independent of host userland. |

## Unmeasured / Out-of-Scope Benchmarks

- **macOS Apple Silicon (`darwin-arm64`)**: Build and full test suite passed in
  GitHub Actions CI (`macos-15`), but benchmarks were not measured on macOS. Run
  `scripts/bench.sh` or `scripts/validate_local.sh` locally on Apple Silicon to
  collect local numbers.
- **Linux `aarch64`**: Build and full test suite passed in GitHub Actions CI
  (`ubuntu-24.04-arm`), but benchmarks were not measured on `aarch64`.
- **Antigravity (`gemini-helium`) real-session A/B**: Controlled `hooks_on` vs.
  `hooks_off` comparison is blocked on Foundry without editing system/hook
  configs (`gemini-helium` is available via T3 Code, but T3 Code does not expose
  per-session env injection into the Antigravity hook subprocess, standalone
  `agy 1.6.1` CLI is signed out, and system `btk` is `0.3.0`, predating
  `BTK_NO_REWRITE=1`).
