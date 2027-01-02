# Changelog

All notable changes to BTK are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- Support `--help` and `-h` on all BTK-own subcommands (`stats`, `init`,
  `hook`, `rewrite`, `bypass`, and `test`), printing subcommand usage and brief
  options to `stdout` and exiting `0` without writing stats, modifying configs,
  or executing a child command.
- For `btk bypass` and `btk test`, treat `--help`/`-h` as BTK help only when it
  is the immediate argument to the subcommand (`btk bypass --help`,
  `btk test -h`), passing `--help`/`-h` for wrapped commands (such as
  `btk bypass git --help`, `btk test ls -h`, and `btk ls -h`) through unchanged.
- For `btk rewrite`, display subcommand help only on an exact `--help`/`-h`
  argument while keeping all other single-string inputs verbatim.

## [0.4.0] - 2026-12-31

### Added

- **`btk stats [--since <duration|date>] [--json]` and `btk stats --reset`**:
  Local-only sanitized compression statistics stored as compact `< 512`-byte
  JSONL records under `${XDG_DATA_HOME:-$HOME/.local/share}/btk/stats.jsonl`
  (`0700` directory, `0600` file, single `O_APPEND | O_NOFOLLOW` write for
  concurrent-agent safety, strict 5 MiB rotation to a single `stats.jsonl.1`
  archive that stops recording if rotation cannot safely reclaim space,
  absolute-only XDG/HOME resolution and canonical `--reset` path checks,
  symlink refusal, `SIGXFSZ`/`SIGPIPE`-safe writes with signal restoration, and
  silent non-interference on storage errors). Records UTC timestamp, filter id,
  strictly allowlisted sanitized command shape (flag values, paths, patterns,
  URLs, and credentials stripped; unknown flags/commands store filter id only),
  captured/emitted bytes, approximate `ceil(bytes / 4)` tokens, outcome
  (`filtered`/`fallback`/`passthrough` + fallback reason category), exit code,
  and duration in ms. Reports totals, per-filter breakdown, fallback/passthrough
  rate, and separate expansion metrics (Invariant 12). Never records `btk
  rewrite`, `btk hook`, `btk init`, `btk stats`, `--help`, or `--version`.
- **Stats opt-out and config (`BTK_NO_STATS=1` and `btk/config`)**: Disable
  recording per session via `BTK_NO_STATS=1` or persistently via
  `stats = false` in `${XDG_CONFIG_HOME:-$HOME/.config}/btk/config` (missing
  config means enabled; invalid, unreadable, oversized, or symlinked config
  fails safe by disabling recording without breaking commands).
- **Per-session hook rewrite bypass (`BTK_NO_REWRITE=1`)**: Causes `btk rewrite`
  and `btk hook <claude|codex|antigravity>` to return commands unchanged for
  benchmarking or debugging without editing hook configs or affecting explicit
  `btk <command>` filtering.
- **Privacy documentation (`docs/PRIVACY.md`)**: Documents the exact JSONL
  record schema, storage paths, rotation/concurrency assumptions, opt-out
  controls, and `btk stats --reset` scope.
- **Refreshed 0.4.0 benchmark suite (`scripts/bench.py`, `docs/BENCHMARKS.md`)**:
  Expanded the reproducible synthetic suite to cover all supported commands
  including 0.2/0.3 additions (`git show`, `git grep`, expanded `grep`/`rg`
  flag allowlists, and `btk test` pass/fail cases), added a dedicated local
  stats-recording overhead comparison (`btk git status` enabled vs.
  `BTK_NO_STATS=1` in isolated `XDG_DATA_HOME`), and documented Foundry
  (`Linux x86_64`) real-session A/B benchmark results and caveats.

### Changed

- Updated Invariant 10 in `AGENTS.md` to permit local sanitized stats metadata
  under the XDG data directory with opt-out and bounded rotation while still
  forbidding raw command output and full argument history.

## [0.3.0] - 2026-12-31

### Added

- **Pure Blood RFC 8259 JSON parser and serializer (`src/json/json.blood`)**:
  Strict parser supporting `null`, booleans, exact raw numbers, strings with
  full escape and Unicode surrogate-pair handling, arrays, and key-order-preserving
  objects, plus compact and 2-space pretty serialization.
- **`btk rewrite "<command string>"`**: Conservative POSIX-like shell lexer
  that prepends `btk ` only to single simple commands matching an active BTK
  filter while failing closed (returning exact original input) on pipes,
  redirections, process/command substitution, active `$` parameter expansions,
  unquoted globs (`*`, `?`, `[`), compound chains, subshells, braces, heredocs,
  newlines, leading environment assignments, comments, control keywords, shell
  `test`, unsupported flags, malformed quotes, and existing `btk` invocations.
- **`btk hook <claude|codex|antigravity>`**: Built-in fail-closed `PreToolUse`
  hook handler reading bounded `stdin` (8 MiB max) and emitting native rewrite
  responses for Claude Code (preserving extra `tool_input` fields and omitting
  `permissionDecision`), Codex CLI (`permissionDecision: "allow"` +
  `updatedInput.command`), and Antigravity (`command` and `CommandLine`
  overwrite without `decision`), always exiting `0` on unchanged, invalid, or
  oversized input.
- **`btk init [--agent claude|codex|antigravity] [-g|--global] [--dry-run] [--uninstall]`**:
  Opt-in, idempotent agent hook configurator with project/global scopes,
  `$CODEX_HOME` support, guided auto-detection (`.claude`, `.codex`, `.agents`,
  or `claude`/`codex`/`agy` on `PATH`), strict JSON validation, symlink and
  non-regular target refusal, strict matcher/type/command matching, preservation
  of unrelated settings and hooks, exclusive `0600` non-clobbering UTC backups
  (`<path>.btk-backup.<YYYYMMDD-HHMMSS>`), and atomic config replacement.

## [0.2.0] - 2026-12-31

### Added

- **`git show` filtering**: Compresses standard commit displays (`git show`,
  `git show <rev>`, `git show <rev> -- <paths>`) by combining commit header/body
  summarization with unified-diff context collapse, while failing closed on
  colon-bearing blob/tree selectors (`HEAD:file`), annotated tags, merge
  `diff --cc`/`diff --combined`, and format-altering/machine-readable flags.
- **`git grep -n` filtering**: Compresses line-numbered working-tree and
  `--cached` repository searches (including single-file repo searches) under
  `<path>:\n  <line>:<text>`, while failing closed on rev-prefixed output,
  colon-containing paths, `--no-index`, and unsupported flags.
- **Expanded `rg` and `grep` flag allowlists**:
  - `rg`: added `--hidden`/`-.`, `--no-ignore`, `--no-ignore-vcs`,
    `-s`/`--case-sensitive`, `-g`/`-g<glob>`, `-t`/`-t<type>`,
    `-T`/`-T<type>`/`--type-not`, and `--max-depth`.
  - `grep`: added `--exclude-dir`, `--exclude`, `--include`, and
    `-I`/`--binary-files=without-match`.
- **`btk test <cmd...>` subcommand**: Generic fail-closed test runner filter
  that omits strictly recognized passing-test lines (Cargo, Go `-v`, TAP / Node
  `--test`, pytest `-v`, Jest / Vitest) behind an explicit
  `[btk test: omitted N passing test lines]` summary while preserving failures,
  warnings, diagnostic sections, file summaries, `stderr`, and exact exit codes
  on both `0` and non-zero exits.

### Changed

- Updated platform and installation documentation to reflect GitHub Actions CI
  validation across Linux `x86_64`, Linux `aarch64`, and macOS Apple Silicon
  (`darwin-arm64`).

## [0.1.0] - 2026-12-30

### Added

- Initial public release of BTK (Blood Token Killer): single-execution direct
  subprocess CLI with separate-stream capture, `btk bypass`, fail-closed pure
  Blood filters for `git status`, `git diff`, `git log`, `ls`, `find`, `grep`,
  and `rg`, 3-way differential conformance suite against Apache-2.0 `rtk-oss`,
  benchmark harness, release packaging with SHA-256 checksums, and Homebrew
  formula template.

[Unreleased]: https://github.com/CarbeDev/btk/compare/v0.4.0...HEAD
[0.4.0]: https://github.com/CarbeDev/btk/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/CarbeDev/btk/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/CarbeDev/btk/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/CarbeDev/btk/releases/tag/v0.1.0
