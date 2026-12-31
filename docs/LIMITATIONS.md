# Known Limitations

This document collects the known limitations and explicit design boundaries of
BTK across M0–M4.

## 1. Capture Limit and Filter Budgets

- **128 MiB per-stream capture ceiling (exit `125`)**: When a command qualifies
  for filtering, BTK captures `stdout` and `stderr` via Blood's
  `std.sys.run_bytes_batch`, which caps each stream at `128 MiB`
  (`std.sys.MAX_CAPTURE_BYTES`). If either stream exceeds `128 MiB`, the child
  is terminated and reaped, BTK writes the `IoError` diagnostic to `stderr`,
  and exits `125` without re-executing the command or returning partial output.
  Use `btk bypass <cmd> ...` for commands expected to emit more than 128 MiB on
  a single stream.
- **8 MiB / 50,000-line filter budget**: To prevent memory amplification,
  `ls`, `find`, `grep`, `rg`, `git show`, `git grep`, and `btk test` enforce a
  zero-allocation pre-split limit of `8 MiB` and `50,000` newlines. Outputs
  above this threshold (but under 128 MiB) pass through verbatim with exit
  status preserved.

## 2. Filenames, Locales, and Input Formats

- **Embedded newlines in filenames (`ls` and `find`)**: Line-delimited `ls` and
  `find` output cannot unambiguously distinguish a deliberately crafted
  filename containing embedded newlines when every split fragment also resolves
  to a distinct existing path of matching kind on disk. BTK rejects the common
  forged cases via host `lstat`, duplicate detection, operand-prefix checks,
  and `.`/`..` basename checks, falling back to verbatim output. Callers
  requiring newline-safe paths should use `ls --zero` or `find ... -print0`,
  both of which BTK passes through untouched.
- **Non-English `git status` and day-first `ls` locales**: `git status`
  filtering recognizes standard English long-format output only; localized
  output fails closed to passthrough. `ls -l` recognizes English
  `Mon DD HH:MM|YYYY` and ISO `YYYY-MM-DD HH:MM` timestamps; day-before-month
  locales (e.g. `en_GB`) and non-empty `TIME_STYLE`, `QUOTING_STYLE`, or
  `CLICOLOR_FORCE` pass through unchanged.
- **macOS `ls -l` extended attributes (`@`)**: Entries carrying the BSD `@`
  extended-attribute suffix fail closed to passthrough so metadata indicators
  are never silently dropped.
- **`grep` and `rg` require `-n` and explicit non-stdin paths**: Searches
  without `-n`/`--line-number`, single regular files without `-H`, stdin/fd
  reads (including bare `-`, `/dev/stdin`, `/dev/fd/*`, `/proc/*/fd/*`,
  `/dev/tty`, FIFOs, `-f`/`--file*`, and `grep -R`), paths containing colons
  (e.g. `7:1/read_ahead_kb`, `report:7`), or non-empty `GREP_OPTIONS` /
  `RIPGREP_CONFIG_PATH` pass through unchanged.
- **Binary, ANSI, CRLF, non-UTF-8, and non-zero outputs**: Any output
  containing NUL (`0x00`), ESC (`0x1b`), CR (`\r`), or invalid UTF-8 falls back
  to exact original bytes. For colored test runners under `btk test`, set
  `NO_COLOR=1` or disable color flags so plain output compresses cleanly (ANSI
  escape output passes through verbatim). All read-only filters fall back on
  non-zero exits; `btk test` intentionally filters plain `stdout` on both `0`
  and non-zero normal exit codes (while falling back on signaled exits) so
  failing test runs still drop passing-test noise while preserving 100% of
  failure details, `stderr`, and the exact non-zero exit code.

## 3. Intentional Field Omissions (Signalled / Schema-Preserving Compression)

BTK never drops files, entries, paths, commits, hunks, `+`/`-` diff lines,
search matches, or test failures, but six filters intentionally omit verbose
columns, passing-test lines, or boilerplate:

- **`ls -l`**: Drops permission bits (retaining type character `-`/`d`/`l`/`p`/`s`),
  link count, owner, group, and modification timestamps (`total N` header
  omitted). Use `btk bypass ls -la` when those columns are needed.
- **`git log`**: Summarizes multi-line commit bodies behind `(+N body line(s))`,
  shortens SHAs to 7 hex characters, and omits author emails and
  time-of-day/timezone (keeping `YYYY-MM-DD`). Use `btk bypass git log` to read
  full commit bodies or full hashes.
- **`git diff`**: Collapses non-adjacent unchanged context behind
  `... (N unchanged)` markers and drops `index <sha>..<sha>` lines. Compressed
  diffs are for human/agent reading, not direct `git apply`/`patch` input (use
  `btk bypass git diff`).
- **`git show`**: Combines `git log` commit header/body summarization with
  `git diff` context collapse. Use `btk bypass git show` when full commit
  bodies, full hashes, or raw unified patches are needed.
- **`git status`**: Strips Git instructional hint lines (`(use "git ...")`).
- **`btk test`**: Omits strictly recognized passing-test lines (Cargo, Go `-v`,
  TAP/Node, pytest `-v`, Jest/Vitest) behind an explicit
  `[btk test: omitted N passing test lines]` summary while retaining all
  failures, warnings, summaries, and `stderr`.

## 4. Signals and Exit Codes

- **Passthrough signals not relayed**: On direct passthrough runs, the child
  shares the foreground process group and BTK does not proxy signals sent
  solely to BTK's PID.
- **Signal exit mapping**: Signaled children map to `128 + signal` (POSIX shell
  convention), which cannot be distinguished from a normal child exit with the
  same numeric code.

## 5. Platform Validation and Portability

- **CI-validated platforms**: **Linux `x86_64`** (`ubuntu-24.04`), **Linux
  `aarch64`** (`ubuntu-24.04-arm`), and **macOS Apple Silicon (`darwin-arm64`,
  `macos-15`)** all passed build, unit tests, black-box CLI tests, 3-way
  differential conformance, and release packaging in GitHub Actions CI
  ([release run 52799831680](https://github.com/CarbeDev/btk/actions/runs/52799831680)
  on tag `v0.1.0`; build and the full test suite also passed on `linux-x86_64`
  and `macos-arm64` in PR #6
  [run 52773029881](https://github.com/CarbeDev/btk/actions/runs/52773029881)).
- **Benchmark coverage**: Performance, latency, RSS, and token benchmarks in
  [BENCHMARKS.md](BENCHMARKS.md) were measured only on **Linux `x86_64`**
  (Foundry / NixOS 26.05); benchmark results are not claimed for `linux-aarch64`
  or `darwin-arm64`.
- **Unsupported platforms**: **Intel macOS (`darwin-x86_64`)** is unsupported by
  the pinned Blood v0.0.28 toolchain. **Windows** and **musl Linux** are
  unsupported.
- **Linux glibc baseline**: Release binaries link dynamically against
  `libc.so.6` (requiring **glibc >= 2.34** when built with
  `-z nopack-relative-relocs` via `scripts/package_release.sh` on NixOS, or
  **glibc >= 2.36** when built with Blood's default
  `-Wl,-z,pack-relative-relocs` on glibc >= 2.36 hosts such as GitHub Actions
  `ubuntu-24.04` / `ubuntu-24.04-arm`).

## 6. Scope and Non-Goals in Current Releases

- **Output-token reduction is not API cost reduction**: See the methodology
  caveats in [BENCHMARKS.md](BENCHMARKS.md).
- **Local sanitized stats and tiny opt-out config**: BTK stores no raw output
  or full argument history. By default, target command executions append one
  local sanitized JSONL metadata record (`< 512` bytes,
  `O_APPEND | O_NONBLOCK | O_NOFOLLOW`, `fstat`-verified regular file) to
  `${XDG_DATA_HOME:-$HOME/.local/share}/btk/stats.jsonl` (`0700` dir, `0600`
  files; relative `XDG_DATA_HOME`/`XDG_CONFIG_HOME`/`HOME` paths are ignored
  per XDG spec, and `btk stats --reset` verifies resolved absolute stats paths).
  The size check, 5 MiB rotation (`stats.jsonl` -> `stats.jsonl.1`), and append
  are serialized under a non-blocking `flock` on `stats.lock` inside the same
  stats directory (opened `O_NONBLOCK | O_NOFOLLOW`, short bounded retry). If
  the lock cannot be acquired promptly, if any stats path is a FIFO/symlink/
  non-regular file, or if rotation cannot safely reclaim space, BTK skips
  recording rather than blocking or growing past the 5 MiB bound. Stats writes
  temporarily ignore `SIGXFSZ` and `SIGPIPE` (restoring prior dispositions
  immediately and never altering signal behavior seen by the child) so limits
  like `ulimit -f 0` never terminate `btk` or alter exit codes. Token counts in
  `btk stats` are byte-based `ceil(bytes / 4)` approximations, not a model
  tokenizer. Direct passthrough and `btk bypass` inherit `stdout`/`stderr`
  unbuffered (Invariant 9), so their captured/emitted byte counts are recorded
  as `0`. Symlinked stats directories or files are never followed. Recording
  can be disabled via `BTK_NO_STATS=1` or `stats = false` in
  `${XDG_CONFIG_HOME:-$HOME/.config}/btk/config` (missing config means enabled;
  invalid, unreadable, oversized > 4 KiB, or symlinked config fails safe by
  disabling recording without affecting commands). See [PRIVACY.md](PRIVACY.md).
  Opt-in agent hook integration (`btk init`) is idempotent, edits only the
  explicit agent config file requested (with timestamped `0600` backups and
  strict JSON validation), and never runs automatically during installation.
  For Codex CLI, Codex skips untrusted non-managed hooks until reviewed via
  `/hooks`, and project hooks (`.codex/hooks.json`) load only in trusted
  projects. Setting `BTK_NO_REWRITE=1` bypasses `btk rewrite` and `btk hook`
  per session without editing hook configs or disabling `btk <cmd>` filtering.
- **Conservative shell rewriting (`btk rewrite` / `btk hook`)**: `btk rewrite`
  only rewrites single simple commands and intentionally fails closed on pipes,
  redirections, process/command substitution, active `$VAR` parameter
  expansions, unquoted globs (`*`, `?`, `[`), compound chains, subshells,
  heredocs, leading environment assignments, multiline commands, and shell
  `test`, leaving them verbatim so shell semantics are never altered. `btk hook`
  caps `stdin` reads at 8 MiB and fails closed with exit `0` on invalid or
  oversized payloads; the Claude hook omits `permissionDecision` and the
  Antigravity hook omits `decision` so agent approval policies remain intact.
- **Narrow command scope**: Only `git status`, `git diff`, `git log`,
  `git show`, `git grep`, `ls`, `find`, `grep`, `rg`, and explicit
  `btk test <cmd...>` have filters; all other commands pass through directly.
