# BTK — Blood Token Killer

**Less noise. More context.**

BTK is Kevin Carbeti’s independent, Apache-2.0 command-line project written in Blood.
M1 delivers core CLI dispatch, single-execution passthrough and separate-stream
raw capture, explicit `bypass`, and pure Blood output filters for `git status`,
`git diff`, and `git log`. M2 adds pure Blood system and search filters for
`ls`, `find`, `grep`, and `rg`. M3 adds a reproducible benchmark harness
(`scripts/bench.sh` + `scripts/bench.py`), a single-command local validation
runner (`scripts/validate_local.sh`), cross-platform macOS/BSD portability
fixes, and documented results in [benchmarks](docs/BENCHMARKS.md). M4 adds
open-source release readiness: installation and compatibility docs, known
limitations, an agent usage skill, portable release packaging with SHA-256
checksums, a Homebrew formula template, CI and release workflows, and
contribution/release checklists. All other commands, stdin-reading searches,
side-effect actions, and machine-readable or unrecognized flags pass through
directly unchanged. BTK stores no raw output or full argument history (only
optional local sanitized compression stats under XDG data dir; see
[Privacy & Local Stats](docs/PRIVACY.md)) and has zero RTK runtime dependency.

## Documentation

- [Installation](docs/INSTALL.md) — GitHub Release artifacts
  ([v0.4.0](https://github.com/CarbeDev/btk/releases/tag/v0.4.0)), Homebrew
  (`brew install carbedev/tap/btk`), source builds, prerequisites, and platform
  validation status.
- [Changelog](CHANGELOG.md) — release history and notable changes.
- [Compatibility Matrix](docs/COMPATIBILITY.md) — per-command compression vs.
  passthrough rules and test coverage.
- [Known Limitations](docs/LIMITATIONS.md) — capture ceiling, filter budgets,
  locale/newline/signal boundaries, and platform limits.
- [Privacy & Local Stats](docs/PRIVACY.md) — what `btk stats` stores locally,
  where it lives, rotation/concurrency bounds, and how to disable or delete it.
- [Agent Usage Skill](skills/btk/SKILL.md) — concise instructions for AI coding
  agents.
- [Benchmarks](docs/BENCHMARKS.md) — Foundry (`Linux x86_64`) token, latency,
  memory, and data-integrity measurements.
- [Architecture](docs/ARCHITECTURE.md) — package layout, execution model, and
  reference boundaries.
- [Contributing](CONTRIBUTING.md) and [Releasing](docs/RELEASING.md) — workflow
  conventions, invariants, and release checklist.

## Quick Install

Install via Homebrew (`CarbeDev/homebrew-tap`, macOS Apple Silicon and Linux):

```sh
brew install carbedev/tap/btk
```

Or download prebuilt tarballs (`btk-0.4.0-linux-x86_64.tar.gz`,
`btk-0.4.0-linux-aarch64.tar.gz`, `btk-0.4.0-darwin-arm64.tar.gz`) and
`SHA256SUMS` from the [v0.4.0 GitHub Release](https://github.com/CarbeDev/btk/releases/tag/v0.4.0).
See [docs/INSTALL.md](docs/INSTALL.md) for checksum verification and source builds.

## Build, test, benchmark, and local validation

On NixOS with Bash, curl, tar, coreutils and a configured `<nixpkgs>`, run
from the repository root:

```sh
nix-shell --run scripts/build.sh
nix-shell --run scripts/test.sh
nix-shell --run scripts/bench.sh
nix-shell --run scripts/validate_local.sh
```

`shell.nix` provides Clang, LLD, `patchelf`, `ripgrep` (`rg`), GNU `time`, and
harness-only `python3` with `tiktoken` (used strictly by `scripts/bench.py`,
never linked into or required by `build/btk`). On other glibc Linux hosts or
Apple Silicon macOS, install Bash (macOS stock Bash 3.2 is supported), `curl`,
`tar`, SHA-256 tools (`sha256sum` or `shasum`), `cmp`, `rg` (ripgrep), Python 3
(for benchmarks), and Clang 16+ with the native linker and development headers
(Xcode Command Line Tools on macOS).

```sh
scripts/build.sh
scripts/test.sh
scripts/bench.sh
scripts/validate_local.sh
```

The test command rebuilds first, runs `blood check`, `blood lint`, native
`BLOOD_NO_VERDICT_CACHE=1 blood test`, black-box CLI checks, and the 3-way
differential conformance suite (`tests/differential/run_conformance.sh`). The
local validation script (`scripts/validate_local.sh [report_path]`) runs build,
full tests, a live host filter-compression probe, and a short benchmark pass,
writing a consolidated Markdown report to `build/local-validation-report.md`
(or the requested path). The initial build downloads pinned Blood v0.0.28 into
gitignored `.toolchain/`, and the conformance/benchmark suites download the
test-only Apache-2.0 `rtk-oss` v1.4.0 binary (`Linux-x86_64`, `Linux-aarch64`,
and `Darwin-arm64` digests pinned) into gitignored `.toolchain/rtk-oss/` with
SHA-256 and Apache-2.0 `LICENSE` verification before use. Blood maintains its
own user cache outside the checkout.

## Usage

```sh
build/btk git status
build/btk git diff
build/btk git log -n 5
build/btk git show HEAD
build/btk git grep -n pattern
build/btk ls -la
build/btk find src -type f
build/btk grep -rn --exclude-dir=.git pattern src
build/btk rg -n --hidden -g '*.blood' pattern src
build/btk test cargo test
build/btk bypass git status
build/btk rewrite 'git status'
build/btk hook claude < payload.json
build/btk init --agent claude --dry-run
build/btk stats
build/btk stats --since 7d --json
build/btk stats --reset
build/btk --help
build/btk --version
build/btk printf '%s\n' 'two words; echo INJECTED'
```

Top-level `--help`/`-h` and `--version`/`-V` are recognized as the first
argument to `btk`, and `--help`/`-h` is also supported on BTK's own subcommands
(`init`, `hook`, `rewrite`, `stats`, and as the immediate argument to `bypass`
and `test`). BTK never swallows target command flags (for example,
`btk git --help`, `btk ls --help`, `btk ls -h`, `btk bypass git --help`, and
`btk test ls -h` pass through to the underlying command). For `btk rewrite`,
only an exact `--help`/`-h` argument displays subcommand help; all other
single-string inputs are treated verbatim. `btk bypass <cmd> [args...]` runs
`<cmd>` directly via inherited streams without filtering. `btk test <cmd> [args...]`
runs `<cmd>` directly once and filters only strictly recognized passing-test
lines from plain `stdout` while preserving failures, `stderr`, and the exact
exit code (both `0` and non-zero).

### Agent hook integration (`btk rewrite`, `btk hook`, `btk init`)

Installing BTK never modifies any agent configuration automatically. To opt in
to automatic command rewriting for Claude Code, Codex CLI, or Antigravity:

```sh
btk init --agent claude --dry-run          # preview project .claude/settings.json
btk init --agent claude                    # install project hook
btk init --agent codex -g                  # install global Codex hook ($CODEX_HOME or ~/.codex/hooks.json)
btk init --agent antigravity -g            # install global Antigravity hook (~/.gemini/config/hooks.json)
btk init                                   # auto-detect agents in project dirs or on PATH
btk init --agent claude --uninstall        # remove only BTK's hook entry (with timestamped backup)
```

- **`btk rewrite "<command>"`**: Pure Blood POSIX-like shell lexer that
  conservatively prepends `btk ` only when the command is a single simple
  command matching an active BTK filter. Pipes, redirections, process/command
  substitution, active `$VAR` parameter expansions, unquoted globs (`*`, `?`,
  `[`), compound chains, subshells, heredocs, leading environment assignments,
  unsupported flags, and malformed quotes return the original command
  byte-for-byte unchanged.
- **`btk hook <claude|codex|antigravity>`**: Built-in `PreToolUse` JSON hook
  handler reading up to 8 MiB on `stdin`. Always fails closed and exits `0`
  (empty stdout for Claude/Codex, `{}` for Antigravity) on unchanged commands,
  malformed JSON, or oversized input so hooks never block an agent. The Claude
  hook omits `permissionDecision` (preserving normal user approval prompts),
  and the Antigravity hook omits `decision`.
- **`btk init`**: Idempotent JSON config updater supporting `claude`, `codex`,
  and `antigravity` in project or global (`-g`/`--global`) scope with
  `--dry-run` and `--uninstall`. It preserves all unrelated settings and hooks,
  writes timestamped backups (`<file>.btk-backup.<YYYYMMDD-HHMMSS>`) before
  modifying existing files, and refuses to touch symlinks or files containing
  invalid JSON or non-object roots. For Codex CLI, Codex skips untrusted
  non-managed hooks until reviewed via `/hooks`, and project hooks
  (`.codex/hooks.json`) load only in trusted projects.
- **Per-session hook bypass (`BTK_NO_REWRITE=1`)**: Setting `BTK_NO_REWRITE=1`
  makes `btk rewrite` and `btk hook <claude|codex|antigravity>` return commands
  unchanged without modifying hook configurations or system files. Explicit
  `btk <command>` invocations still filter normally.

### Local compression statistics (`btk stats`)

```sh
btk stats                   # human-readable summary & per-filter breakdown
btk stats --since 24h       # filter window: <N>m, <N>h, <N>d, <N>w, or YYYY-MM-DD
btk stats --since 2026-12-01 --json   # machine-readable JSON output
btk stats --reset           # remove only stats.jsonl and stats.jsonl.1
```

For each executed target command (filtered, fallback, direct passthrough, and
`btk bypass`), BTK records one sanitized JSONL line (`< 512` bytes, single
`O_APPEND | O_NOFOLLOW` write) under `${XDG_DATA_HOME:-$HOME/.local/share}/btk/stats.jsonl`
(`0700` directory, `0600` file, strict 5 MiB bound rotating to one archive
`stats.jsonl.1`—stopping recording if rotation cannot safely reclaim space—
ignoring relative XDG/HOME paths, and never following symlinks). Command shapes
use strict per-family flag allowlists and drop to the filter id on any unknown
or ambiguous flag. Token counts use the documented byte-based `ceil(bytes / 4)`
approximation (not a tokenizer), expansion (`emitted > raw`) is reported
separately from savings, and `btk rewrite`, `btk hook`, `btk init`, `btk stats`,
`--help`, and `--version` are never recorded. Recording temporarily ignores
`SIGXFSZ`/`SIGPIPE` (restoring prior dispositions immediately without affecting
child signal behavior) and never alters command output, `stderr`, or exit codes.
Disable recording via `BTK_NO_STATS=1` or `stats = false` in
`${XDG_CONFIG_HOME:-$HOME/.config}/btk/config` (missing config means enabled;
invalid/unreadable/symlinked config fails safe by disabling recording). See
[docs/PRIVACY.md](docs/PRIVACY.md) for the exact record format and privacy
guarantees.

Missing command input, bare `btk bypass` / `btk test` / `btk rewrite` /
`btk hook`, or invalid `btk init` / `btk stats` flags return `2`, a missing executable
returns `127`, and other process errors or unknown status return `125`. A
signaled child yields `128` plus its signal number. BTK does not proxy
signals sent solely to its PID on passthrough runs.

## Filter support matrix (M1 + M2)

BTK executes every requested command **exactly once** with your original `argv`.
Unsupported flags, stdin-consuming invocations, side-effect actions, non-zero
exit codes, non-UTF-8/binary output, CRLF, ANSI escapes, unrecognized formats,
and outputs that would not shrink fall back to the original output without
re-executing the child.

### M1 Git filters

- **Git global flags before subcommand**:
  - Supported for filtering: `-C <dir>`, `--no-pager`.
  - Passthrough: `-c <k=v>`, `-p`/`--paginate`, `--git-dir`, `--work-tree`,
    and any other leading `-*` flag (including attached `-C<dir>`).
- **`git status`**:
  - Supported: default long format, pathspecs (including after `--`), `--long`,
    `-u`, `-uno`, `-unormal`, `--untracked-files[=no|normal]`,
    `--[no-]renames`, `--[no-]ahead-behind`.
  - Passthrough: `--porcelain*`, `-z`, `-s`/`--short`, `-b`/`--branch`,
    `--show-stash`, `--ignored*`, `-uall`, `--untracked-files=all`,
    `-v`/`--verbose`, `-h`/`--help`, and any other unrecognized flag.
- **`git diff`**:
  - Supported: default unified diff, refs/ranges/pathspecs (including after
    `--`, except bare `-`), `--cached`/`--staged`, `-w`/`--ignore-all-space`,
    `-b`/`--ignore-space-change`, `--ignore-space-at-eol`,
    `--ignore-blank-lines`, `--ignore-cr-at-eol`, `--patience`, `--minimal`,
    `--histogram`, `--diff-algorithm=*`, `-M*`/`--find-renames*`,
    `-C*`/`--find-copies*`, `--no-renames`, `-U<n>`/`--unified=<n>`,
    `--color=never`, `--no-color`, `--no-ext-diff`.
  - Passthrough: `--raw`, `--numstat`, `--shortstat`, `--name-only`,
    `--name-status`, `--stat*`, `--dirstat*`, `--summary`, `--compact-summary`,
    `--check`, `--binary`, `-z`, `--exit-code`, `-q`/`--quiet`,
    `--word-diff*`, `--color-words*`, `--no-patch`/`-s`, `--no-index`,
    `--color[=always|auto]`, bare `-` (before or after `--`), `-h`/`--help`,
    and any other unrecognized flag.
- **`git log`**:
  - Supported: default medium format, refs/ranges/pathspecs (including after
    `--`), `-<N>`, `-n <N>`/`-n<N>`, `--max-count[= ]<N>`, `--skip[= ]<N>`,
    `--all`, `--branches`, `--tags`, `--remotes`, `--first-parent`, `--merges`,
    `--no-merges`, `--reverse`, `--follow`, `--author`, `--committer`,
    `--grep`, `--since`/`--after`, `--until`/`--before`,
    `--decorate[=short|full|auto|no]`, `--no-decorate`, `--color=never`,
    `--no-color`.
  - Passthrough: `--format*`, `--pretty*`, `--oneline`, `--raw`,
    `--name-only`, `--name-status`, `--numstat`, `--shortstat`, `--stat*`,
    `-z`, `-p`/`--patch`, `-u`, `--graph`, `--stdin`, `--notes*`,
    `--show-signature`, `--date*`, `--abbrev-commit`, `--no-abbrev-commit`,
    `--color[=always|auto]`, `-h`/`--help`, and any other unrecognized flag.
- **`git show`**:
  - Supported: standard commit display (`git show`, `git show <rev>`,
    `git show <rev> -- <paths>`), combining `git log` commit-header/body
    summarization with `git diff` unified-diff context collapse. Allowlisted
    flags: `-U <n>`/`-U<n>`/`--unified=<n>`, `-w`/`--ignore-all-space`,
    `-b`/`--ignore-space-change`, `--ignore-space-at-eol`,
    `--ignore-blank-lines`, `--ignore-cr-at-eol`, `-M*`/`--find-renames*`,
    `-C*`/`--find-copies*`, `--no-renames`, `--no-ext-diff`, `--color=never`,
    `--no-color`, `--patience`, `--minimal`, `--histogram`,
    `--diff-algorithm=*`, `--decorate[=short|full|auto|no]`, `--no-decorate`.
  - Passthrough: blob/tree/tag shows (e.g. `git show HEAD:README.md`), merge
    commits emitting `diff --cc` or `diff --combined`, `--stat*`, `--numstat`,
    `--shortstat`, `--name-only`, `--name-status`, `--format*`, `--pretty*`,
    `--oneline`, `--raw`, `-s`/`--no-patch`, `--binary`, `-z`,
    `--color=always|auto`, `--graph`, `--cc`/`-c`/`-m`, `--word-diff*`,
    `--date*`, `--quiet`/`-q`, `-h`/`--help`, bare `-` (before or after `--`),
    outputs exceeding the 8 MiB / 50,000-line budget, non-zero exits, and any
    other unrecognized flag.
- **`git grep`**:
  - Supported: line-numbered (`-n`/`--line-number`) working-tree and `--cached`
    repository searches with safe flags: `-i`/`--ignore-case`,
    `-E`/`--extended-regexp`, `-F`/`--fixed-strings`, `-w`/`--word-regexp`,
    `-v`/`--invert-match`, `-I`, `-e <PAT>`/`--regexp[= ]<PAT>`,
    `--color=never`, `--no-color`, `--cached`, `--` pathspecs. Groups
    strictly-validated `<path>:<line>:<text>` matches under
    `<path>:\n  <line>:<text>` (including single-file repo searches, which
    `git grep` always prefixes with filenames).
  - Passthrough: searches without `-n`/`--line-number`, rev-prefixed output
    (`<rev>:<path>:<line>:<text>`), colon-containing paths, `--no-index`,
    `-h` (no filename), `-c`/`--count`, `-l`/`--files-with-matches`, `-L`,
    `-o`, `-A`/`-B`/`-C`, `-p`, `-W`, `-z`, `-f`, `--break`, `--heading`,
    `--column`, `--threads`, `-O`/`--open-files-in-pager`,
    `--and`/`--or`/`--not`, bare `-`, outputs exceeding the 8 MiB /
    50,000-line budget, non-zero exits (`1`/`2`/`128`), and any other
    unrecognized flag.

### M2 System and search filters

- **`ls`**:
  - Supported: default, `-1`, `-l`, `-a`/`--all`, `-A`/`--almost-all`,
    `-h`/`--human-readable`, `-F`/`--classify`, `-r`/`--reverse`,
    `--color=never`, `--color=none`, `--`, and path operands (when `TIME_STYLE`,
    `QUOTING_STYLE`, and `CLICOLOR_FORCE` are unset/empty, and `-l` is not
    combined with `-1`). Compresses strictly validated GNU/POSIX and standard
    macOS BSD long listings (`-l`, `-la`, `-lh` including BSD `B` byte
    suffixes, `-lF` including BSD `link@ -> target`, `-lah`, multi-directory
    headers, POSIX and ISO dates) into `<type> <size> <name>` preserving exact
    filenames (spaces, leading spaces, leading dashes, Unicode, symlinks), and
    groups multi-path single-column listings by directory prefix when strictly
    smaller.
  - Passthrough: conflicting `-l` + `-1` selectors (`-l1`, `-1l`), explicit
    sort options (`-S`, `-t`, `-c`, `-u`, `-v`, `-X`, `--sort=*`, and combined
    forms), non-empty `TIME_STYLE`, `QUOTING_STYLE`, or `CLICOLOR_FORCE` env
    vars, `-Z`, `--zero`, `--dired`, `-b`/`--escape`, `-Q`/`--quote-name`,
    `--quoting-style=*`, `--color[=always|auto]`, `-i`/`--inode`, `-s`/`--size`,
    `-R`/`--recursive`, `-m`, `-x`, `-C`, `-d`/`--directory`, `--full-time`,
    `--time-style=*`, `-g`, `-o`, `-n`, bare `-` (before `--`), `--help`,
    macOS BSD `@` extended attributes / day-before-month dates, char/block
    devices, outputs exceeding the 8 MiB / 50,000-line processing budget, and
    any other unrecognized flag. Known residual limitation: raw line-based `ls`
    output cannot distinguish a crafted embedded-newline filename when every
    split fragment also resolves to a distinct existing path; callers requiring
    newline-safe paths should use `ls --zero`, which passes through untouched.
- **`find`**:
  - Supported: pure read-only listing options and predicates only — leading
    `-H`/`-L`/`-P`, starting paths, `-maxdepth <N>`, `-mindepth <N>`,
    `-type f|d|l`, `-name <PAT>`, `-iname <PAT>`, `-path <PAT>`,
    `-ipath <PAT>`, `!`/`-not`, `-a`/`-and`, `-o`/`-or`, `(`, `)`, `-print`.
    Groups paths by parent directory (`dir/:\n  name`) when strictly smaller
    while preserving every exact path verbatim.
  - Passthrough: ALL side-effect or custom/binary output actions (`-exec`,
    `-execdir`, `-ok`, `-okdir`, `-delete`, `-fprint`, `-fprint0`, `-fprintf`,
    `-fls`, `-ls`, `-printf`, `-print0`, `-quit`, etc.), unbalanced
    parentheses, unsupported predicates/types, duplicate paths, `.`/`..` child
    basenames, outputs exceeding the 8 MiB / 50,000-line processing budget,
    and any other unrecognized flag. Known residual limitation: raw line-based
    `find` output cannot distinguish a deliberately crafted filename
    containing embedded newlines when every fragment of that name also
    resolves to a distinct existing path on disk. BTK rejects the cheap,
    non-canonical cases (non-existent fragments via `lstat`, duplicates,
    `.`/`..` child basenames), and callers requiring newline-safe paths should
    use `find -print0`, which BTK passes through untouched.
- **`grep`**:
  - Supported: line-numbered (`-n`/`--line-number`) searches with explicit
    non-stdin/fd path operand(s) where filename prefixes are guaranteed
    (`-H`/`--with-filename`, 2+ path operands, or a single verified directory
    with `-r`/`--recursive`), when `GREP_OPTIONS` is unset/empty, plus
    `-i`/`--ignore-case`, `-F`/`--fixed-strings`, `-E`/`--extended-regexp`,
    `-w`/`--word-regexp`, `-v`/`--invert-match`, `-I`/
    `--binary-files=without-match`, `-e <PAT>`/`--regexp[= ]<PAT>`,
    `--exclude-dir[= ]<DIR>`, `--exclude[= ]<GLOB>`, `--include[= ]<GLOB>`,
    `--color=never`, `--colour=never`, `--`. Groups matches under
    `<path>:\n  <line>:<text>`.
  - Passthrough: ANY stdin/fd-reading invocation (no path operand, bare `-`
    before or after `--`, `/dev/stdin`, `/dev/fd/*`, `/proc/*/fd/*`, `/dev/tty`,
    FIFOs/devices, symlinks to stdin/fd paths, `-f`/`--file*`), `-R` /
    `--dereference-recursive` (which can dereference symlinks to stdin inside
    directories), non-empty `GREP_OPTIONS`, searches without
    `-n`/`--line-number`, single regular files without `-H` (even with `-r`),
    `-l`/`--files-with-matches`, `-L`/`--files-without-match`, `-c`/`--count`,
    `-o`/`--only-matching`, `-Z`/`--null`, `-z`/`--null-data`,
    `-b`/`--byte-offset`, `-A`/`-B`/`-C` context flags, `--color=always`,
    colon-ambiguous paths, outputs exceeding the 8 MiB / 50,000-line budget,
    non-zero exits (`1` / `2`), and any other unrecognized flag.
- **`rg` (ripgrep)**:
  - Supported: line-numbered (`-n`/`--line-number`) searches with explicit
    non-stdin/fd path operand(s) where filename prefixes are guaranteed
    (`-H`/`--with-filename`, 2+ path operands, or a single verified directory),
    when `RIPGREP_CONFIG_PATH` is unset/empty, plus `-i`/`--ignore-case`,
    `-S`/`--smart-case`, `-s`/`--case-sensitive`, `-F`/`--fixed-strings`,
    `-w`/`--word-regexp`, `-v`/`--invert-match`, `-.`/`--hidden`,
    `--no-ignore`, `--no-ignore-vcs`, `-e <PAT>`/`--regexp[= ]<PAT>`,
    `-g <GLOB>`/`-g<GLOB>`/`--glob[= ]<GLOB>`,
    `-t <TYPE>`/`-t<TYPE>`/`--type[= ]<TYPE>`,
    `-T <TYPE>`/`-T<TYPE>`/`--type-not[= ]<TYPE>`,
    `--max-depth[= ]<N>`, `--no-heading`, `--heading`, `--color=never`, `--`.
    Groups piped `path:line:text` matches under `<path>:\n  <line>:<text>`
    and validates `--heading` blocks safely.
  - Passthrough: ANY stdin/fd-reading invocation (`rg "pat"` with no path,
    bare `-` before or after `--`, `/dev/stdin`, `/dev/fd/*`, `/proc/*/fd/*`,
    `/dev/tty`, FIFOs/devices, symlinks to stdin/fd paths, `-f`/`--file*`),
    non-empty `RIPGREP_CONFIG_PATH`, searches without `-n`/`--line-number` or
    with `-N`/`--no-line-number`, single regular files without `-H`, `--json`,
    `-0`/`--null`, `--null-data`, `--vimgrep`, `-l`/`--files-with-matches`,
    `--files-without-match`, `-L`/`--follow`, `-c`/`--count`,
    `--count-matches`, `--stats`, `-o`/`--only-matching`, `--files`,
    `--type-list`, `--color=always`, `-b`/`--byte-offset`, `-A`/`-B`/`-C`
    context flags, colon-ambiguous paths, outputs exceeding the 8 MiB /
    50,000-line budget, non-zero exits (`1` / `2`), and any other unrecognized
    flag.

### Generic test runner filter (`btk test`)

- **`btk test <command> [args...]`**:
  - Supported: runs `<command> [args...]` directly once (zero shell
    interpolation), captures `stdout` and `stderr` separately, preserves
    `stderr` verbatim, and preserves the exact exit code. Filters `stdout` on
    **both `0` and non-zero normal exit codes** (so failing test runs still
    omit passing-test noise while keeping 100% of failure output, `stderr`,
    and the failing exit code).
  - Strictly recognized passing-test line formats:
    - Cargo / Rust: `test <name> ... ok`
    - Go verbose (`go test -v`): `--- PASS: <name> (<dur>)` (retains package
      `ok  pkg ...` summaries and all `FAIL` lines)
    - TAP / Node (`node --test`): `ok <digits> ...` (never `not ok` or `#`
      diagnostics/directives) and indented `✔ <name>` / `✓ <name>` passing
      lines
    - Pytest verbose: `<node::id> PASSED` and `<node::id> PASSED [<pct>%]`
    - Jest / Vitest: indented `✓ <name>` / `✔ <name>` passing lines
  - Safety guard & fallback: never drops lines containing failure, error,
    warning, panic, `not ok`, or `✖`/`✗`/`✕`/`×` markers. Appends an explicit
    `[btk test: omitted N passing test lines]` summary line when `N > 0`.
    Falls back to exact original `stdout` when 0 passing lines match, on
    signaled exit, on ANSI escapes (run with `NO_COLOR=1` or plain output to
    compress colored runners), NUL, CR, invalid UTF-8, >8 MiB / >50,000 lines,
    or non-shrinking output. Bare `btk test` writes usage to `stderr` and
    exits `2`.

## Benchmarks & cross-platform validation

See [benchmarks](docs/BENCHMARKS.md) for the full BTK 0.4.0 Foundry
(`Linux x86_64`) synthetic benchmark results across all supported command
families (13 cases covering `git status`, `git diff`, `git log`, `git show`,
`git grep`, `ls`, `find`, `grep`, `rg`, expanded `grep`/`rg` flags, and
`btk test` pass/fail, plus local stats-recording overhead, bytes,
`ceil(chars/4)` estimated tokens, `tiktoken o200k_base` tokens, latency
median/p95, wrapper vs. filter overhead breakdown, peak RSS, binary sizes, and
`rtk-oss` truncation/behavior audit), Foundry real-session A/B benchmark
results, and the macOS BSD filter compression vs. passthrough matrix.

Build, unit tests, black-box CLI tests, 3-way differential conformance, and
release packaging passed in GitHub Actions CI across **Linux `x86_64`**
(`ubuntu-24.04`), **Linux `aarch64`** (`ubuntu-24.04-arm`), and **macOS Apple
Silicon (`darwin-arm64`, `macos-15`)** in
[release run 52799831680](https://github.com/CarbeDev/btk/actions/runs/52799831680)
on tag `v0.1.0` (build and the full test suite also passed on `linux-x86_64`
and `macos-arm64` in PR #6 CI
[run 52773029881](https://github.com/CarbeDev/btk/actions/runs/52773029881)).
Benchmarks in [docs/BENCHMARKS.md](docs/BENCHMARKS.md) were measured only on
**Linux `x86_64`** (Foundry / NixOS 26.05). Intel macOS (`x86_64`) is
unsupported by the pinned Blood v0.0.28 toolchain. See
[docs/INSTALL.md](docs/INSTALL.md), [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md),
[docs/LIMITATIONS.md](docs/LIMITATIONS.md), and
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for details.
