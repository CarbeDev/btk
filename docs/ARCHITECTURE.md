# BTK architecture, decisions, and evidence (M0–M1)

## Package and module layout

One [Blood v0.0.28](https://github.com/anomalyco/blood/tree/v0.0.28) package
(`package.blood`, entry `btk.main`) implements the entire BTK executable with
explicit visibility and small pure functions:

- `src/main.blood` (`namespace btk`): entry point providing `std.sys.Host`,
  wiring CLI dispatch, execution, and registry filtering.
- `src/cli/args.blood` (`namespace btk.cli`): raw POSIX `argv` parsing
  (`--help`/`-h`, `--version`/`-V`, `bypass`, safe Git global flag scanning for
  `-C <dir>` and `--no-pager`, and fallback passthrough).
- `src/execution/runner.blood` (`namespace btk.execution`): direct passthrough
  (`run_passthrough`) and single-spawn separate-stream raw capture
  (`run_captured`), plus exit status and spawn error mapping.
- `src/registry/registry.blood` (`namespace btk.registry`): filter target
  resolution (`resolve_git`) and pure filter dispatch (`apply`).
- `src/filters/common.blood` (`namespace btk.filters`): `FilterInput`,
  `FilterOutcome`, `PassthroughReason`, strict UTF-8 / NUL / ANSI-escape
  guards, and the non-expansion guard (`finalize_filtered`).
- `src/filters/git/` (`namespace btk.filters.git`):
  - `flags.blood`: conservative flag allowlists for `git status`, `git diff`,
    and `git log`.
  - `status.blood`: standard long-format `git status` compressor.
  - `diff.blood`: standard unified `git diff` compressor.
  - `log.blood`: standard medium-format `git log` compressor.
- `tests/unit/*_tests.blood` (`namespace btk.tests`): native Blood unit tests
  for CLI dispatch, execution/capture, registry invariants, and all three Git
  filters (no `git` subprocess required for filter unit tests).
- `tests/differential/run_conformance.sh` and
  `tests/fixtures/conformance_helpers.sh`: 3-way differential conformance
  harness comparing raw `git`, Apache-2.0 `rtk-oss`, and `build/btk`.

## Execution and capture architecture

`std.os.args_bytes()` excludes BTK's `argv[0]` and preserves raw POSIX words
without lossy UTF-8 replacement. Two execution paths exist, and every command
invokes at most one OS process:

1. **Direct passthrough (`btk.execution.run_passthrough`)**:
   Uses `std.sys.RawCommand` and `std.sys.run_raw_inherit` with inherited
   `stdin`, `stdout`, and `stderr`, `own_group: false`, and
   `reset_sigpipe: true`. Used unconditionally for `btk bypass`, non-Git
   commands (including future M2 commands), unsupported Git subcommands,
   unrecognized Git global flags, and unsupported/machine-readable subcommand
   flags. Zero buffering, zero decoding, and native TTY/pager behavior.
2. **Single-spawn raw byte capture (`btk.execution.run_captured`)**:
   Used only when `btk.cli.parse` resolves an eligible M1 Git command (`status`,
   `diff`, or `log` with allowed flags). Wraps the exact `std.sys.RawCommand`
   in a single-element batch and calls `std.sys.run_bytes_batch(cmds, 1u64)`.
   Blood's POSIX implementation (`std/sys/process/spawn.blood`) spawns the
   child directly via `posix_spawnp` (no shell, PATH lookup for bare names,
   `stdin` attached to `/dev/null`) with separate `stdout` and `stderr` pipes
   monitored by a single `std.sys.Poll` queue (`epoll` on Linux, `kqueue` on
   macOS). Both pipes are drained concurrently into raw `Vec<u8>` buffers
   (up to Blood's `std.sys.MAX_CAPTURE_BYTES` = 128 MiB per stream), preventing
   pipe deadlocks on large interleaved outputs. If a captured stream exceeds
   128 MiB, Blood's `run_bytes_batch` stops draining, terminates and reaps the
   child, and fails with an `IoError` (`EFBIG`); BTK writes the diagnostic to
   `stderr` and exits `125` without re-executing the command or recovering the
   partial output (use `btk bypass` for commands expected to exceed 128 MiB on
   a single stream). Verified by unit tests with 256 KiB interleaved `stdout` +
   256 KiB interleaved `stderr`, binary NUL/0xFF bytes, and exact-once
   invocation markers.

### Exit codes and signal handling

| Condition | Exit code |
| --- | --- |
| Normal exit `Exit.Code { code }` | `code` |
| Signaled child `Exit.Signal { number }` (`number <= 127`) | `128 + number` (e.g. `SIGTERM` -> `143`) |
| `Exit.Unknown` or spawn/I/O error (other than `NotFound`) | `125` |
| Missing executable (`IoKind.NotFound`) | `127` |
| Missing command or bare `btk bypass` | `2` |
| `btk --help` / `-h` / `--version` / `-V` | `0` |

Note that mapping signaled exits to `128 + sig` follows POSIX shell convention
and cannot distinguish a normal exit with the same numeric code. On passthrough
runs, the child shares the foreground process group and BTK does not proxy
signals sent solely to BTK's PID. On captured runs, `run_bytes_batch` places
the child in its own process group and guards `SIGHUP`/`SIGINT`/`SIGTERM` so
termination of BTK cleans up its child process group cleanly. Wrapper
diagnostics always write to `stderr`.

## Filter contract and invariant enforcement

Filters are pure Blood functions taking `FilterInput`
`(subcommand, args, stdout, stderr, exit)` and returning either
`FilterOutcome.Filtered { stdout, stderr }` or
`FilterOutcome.Passthrough { reason }`. On `Passthrough`, `main.blood` emits
the original captured `stdout` and `stderr` bytes verbatim without ever
re-executing the child.

- **Non-zero exit preservation**: any exit other than `Code { code: 0 }`
  returns `Passthrough(.NonZeroExit)`, preserving actionable errors and both
  streams verbatim.
- **Stream separation**: `stderr` is never merged into `stdout`; even when
  `stdout` is filtered, any `stderr` bytes are forwarded unchanged on `stderr`.
- **Fail-closed decoding and strict grammar validation**: empty `stdout`
  returns `.EmptyOutput`; NUL (`0x00`) or ESC (`0x1b`, e.g. forced ANSI color)
  returns `.BinaryOrControl`; invalid UTF-8 returns `.InvalidUtf8`; CR (`\r`)
  returns `.UnsupportedFormat` so CRLF changes are never lost. Each filter
  validates the entire output strictly: `git status` consumes only Git's exact
  fixed padding (12 columns for staged/unstaged, 17 columns for unmerged) to
  preserve leading filename whitespace and rejects partial/unrecognized
  layouts; `git diff` validates file headers and unified hunk line counts and
  prefixes (` `, `+`, `-`, `\ No newline at end of file`), preserves both
  distinct non-null paths on two-blob diffs, and rejects combined conflict
  diffs (`diff --cc` / `@@@`), malformed/empty hunks, and `GIT binary patch`;
  `git log` requires standard medium-format `commit <40|64-hex>`, ordered
  optional `Merge: `, required `Author: `, required `Date:   `, and a blank
  header/message separator, rejecting `short` or custom configured formats.
- **No silent truncation**: all files in `git status`, all files/hunks/changed
  lines in `git diff`, and all commits in `git log` are preserved. Any omitted
  leading, inner, or trailing diff context lines emit an explicit
  `... (N unchanged)` marker (and are omitted only when the marker strictly
  saves bytes), and multi-line commit bodies emit an explicit
  `(+N body line(s))` marker.
- **Non-expansion guard (Invariant 12)**: `btk.filters.finalize_filtered`
  checks `filtered_bytes.len() < orig_stdout.len()`; equal or larger output
  falls back to `Passthrough(.OutputExpanded)` and emits original bytes.

### Flag eligibility policy

BTK uses conservative flag allowlists in `src/filters/git/flags.blood` (see
`README.md` for the full flag list). Any machine-readable, interactive,
format-changing, or unrecognized `-*` option before `--` routes straight to
zero-buffering `run_passthrough` before spawning `git` (and is also re-checked
inside each filter for decoupled unit testing). Positional pathspecs and
everything after `--` stay eligible for filtering, except bare `-` in
`git diff` (which reads `stdin` even after `--` and routes to inherited-stream
passthrough).

## 3-way differential conformance harness

`tests/differential/run_conformance.sh` executes isolated temporary Git
repository fixtures (built by `tests/fixtures/conformance_helpers.sh` with
isolated `HOME`, `XDG_*`, `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`,
and `RTK_TELEMETRY_DISABLED=1`) against three implementations:

1. Raw unfiltered `git`
2. Test-only Apache-2.0 `rtk-oss` (bootstrapped via `scripts/bootstrap_rtk_oss.sh`)
3. `build/btk`

Each fixture asserts mandatory semantic facts (exit status, error/warning
presence, filenames/paths, branch and conflict/detached state, commit IDs,
changed diff lines, and byte-exact passthrough for machine-readable flags and
`bypass`) plus an exactly-once spy `git` check for the filtered path. Each
entry prints an explicit status: `PASS`, `FAIL`, `UNSUPPORTED`, or `BLOCKED`.
If `rtk-oss` cannot be fetched or executed on a host, RTK columns are reported
as `BLOCKED` rather than silently skipped.

## Host setup and toolchain pinning

The [Blood v0.0.28 release](https://github.com/anomalyco/blood/releases/tag/v0.0.28)
provides per-host archives verified by embedded SHA-256 checksums in
`scripts/bootstrap.sh` before extraction into `.toolchain/`. On NixOS 26.05
x86_64, `scripts/bootstrap.sh` patches only the extracted `blood` and
`blood-dev` ELF interpreters via `patchelf` inside `shell.nix` (which provides
Clang, LLD, and patchelf). Only Linux x86_64 has been locally verified; Linux
arm64 and macOS arm64 are untested here, and no musl or Windows support is
claimed for BTK itself.

## Reference boundary (Apache-2.0 `rtk-oss` vs BUSL-1.1 `rtk-engine`)

[RTK 0.49.0](https://github.com/rtk-ai/rtk/tree/71ee8894753c3069f1d7170af8018e20cae2e998)
on `develop` at commit `71ee8894753c3069f1d7170af8018e20cae2e998` (release tag
`dev-1.4.1-rc.741`) serves solely as an external behavioral reference:

- **Apache-2.0 `rtk-oss` edition**: built via `cargo build --no-default-features`
  and distributed as `rtk-oss-*` release assets containing zero BUSL-1.1 code
  (covering the root `rtk` crate and `rtk-text`). For Linux x86_64 differential
  testing only, `scripts/bootstrap_rtk_oss.sh` fetches
  `rtk-oss-x86_64-unknown-linux-musl.tar.gz` (verified SHA-256
  `4e109214aed2561c625d89bb255c681f56088a938169da4198a7e8e8fe377066`,
  reporting `rtk 0.49.0`) into gitignored `.toolchain/rtk-oss/` and verifies
  its bundled Apache-2.0 `LICENSE`. The test harness never runs `rtk init` and
  never touches user/global configuration.
- **Excluded BUSL-1.1 material**: the default `rtk` release binary links the
  BUSL-1.1 `rtk-engine` crate. Neither the default `rtk` binary nor
  `rtk-engine`, `rtk-plugin`, or `rtk-proxy` is downloaded, reused, or ported.
- **Zero runtime dependency**: `build/btk` is a standalone Blood binary with
  no RTK code, library, or runtime dependency.

## Planned future organization (M2+)

Future milestones will add `src/filters/system/` (`ls`, `find`) and
`src/filters/search/` (`grep`, `rg`) under the existing single-package layout,
and later optional `src/metrics/` and `src/history/` behind explicit opt-in
boundaries. No M2 filters or history persistence exist in M1.
