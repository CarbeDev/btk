# Changelog

All notable changes to BTK are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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

[0.2.0]: https://github.com/CarbeDev/btk/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/CarbeDev/btk/releases/tag/v0.1.0
