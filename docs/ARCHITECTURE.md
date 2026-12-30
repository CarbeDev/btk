# BTK architecture, decisions, and evidence (M0–M2)

## Package and module layout

One [Blood v0.0.28](https://github.com/anomalyco/blood/tree/v0.0.28) package
(`package.blood`, entry `btk.main`) implements the entire BTK executable with
explicit visibility and small pure functions:

- `src/main.blood` (`namespace btk`): entry point providing `std.sys.Host`,
  wiring CLI dispatch, execution, and registry filtering.
- `src/cli/args.blood` (`namespace btk.cli`): raw POSIX `argv` parsing
  (`--help`/`-h`, `--version`/`-V`, `bypass`, safe Git global flag scanning for
  `-C <dir>` and `--no-pager`, standalone M2 command classification for `ls`,
  `find`, `grep`, and `rg`, and fallback passthrough).
- `src/execution/runner.blood` (`namespace btk.execution`): direct passthrough
  (`run_passthrough`) and single-spawn separate-stream raw capture
  (`run_captured`), plus exit status and spawn error mapping.
- `src/registry/registry.blood` (`namespace btk.registry`): filter target
  resolution (`resolve_git`, `resolve_command`) and pure filter dispatch
  (`apply`).
- `src/filters/common.blood` (`namespace btk.filters`): `FilterInput`,
  `FilterOutcome`, `PassthroughReason`, strict UTF-8 / NUL / ANSI-escape / CR
  guards, ASCII validation helpers, operand-prefix path matching, and the
  non-expansion guard (`finalize_filtered`).
- `src/filters/git/` (`namespace btk.filters.git`):
  - `flags.blood`: conservative flag allowlists for `git status`, `git diff`,
    and `git log`.
  - `status.blood`: standard long-format `git status` compressor.
  - `diff.blood`: standard unified `git diff` compressor.
  - `log.blood`: standard medium-format `git log` compressor.
- `src/filters/system/` (`namespace btk.filters.system`):
  - `ls.blood`: conservative `ls` flag allowlist and GNU/POSIX long-format &
    shared-prefix single-column compressor.
  - `find.blood`: read-only `find` predicate allowlist and directory-grouped
    path compressor.
- `src/filters/search/` (`namespace btk.filters.search`):
  - `common.blood`: shared search output validator and file-header grouper
    supporting line-oriented `path:line:text`, `path:text`, and `rg --heading`.
  - `grep.blood`: stdin-safe `grep` flag allowlist and filter entrypoint.
  - `rg.blood`: stdin-safe `rg` flag allowlist and filter entrypoint.
- `tests/unit/*_tests.blood` (`namespace btk.tests`): native Blood unit tests
  for CLI dispatch, execution/capture, registry invariants, all three M1 Git
  filters, and all four M2 system/search filters (no subprocesses required for
  filter unit tests).
- `tests/differential/run_conformance.sh` and
  `tests/fixtures/conformance_helpers.sh`: 3-way differential conformance
  harness comparing raw commands, Apache-2.0 `rtk-oss` v1.4.0, and `build/btk`.

## Execution and capture architecture

`std.os.args_bytes()` excludes BTK's `argv[0]` and preserves raw POSIX words
without lossy UTF-8 replacement. Two execution paths exist, and every command
invokes at most one OS process:

1. **Direct passthrough (`btk.execution.run_passthrough`)**:
   Uses `std.sys.RawCommand` and `std.sys.run_raw_inherit` with inherited
   `stdin`, `stdout`, and `stderr`, `own_group: false`, and
   `reset_sigpipe: true`. Used unconditionally for `btk bypass`, unsupported
   commands, unsupported Git subcommands/global flags, stdin-reading `grep`/
   `rg`/`git diff` invocations, `find` side-effect or custom-output actions,
   and machine-readable or unrecognized flags. Zero buffering, zero decoding,
   and native TTY/stdin/pager behavior.
2. **Single-spawn raw byte capture (`btk.execution.run_captured`)**:
   Used only when `btk.cli.parse` resolves an eligible M1 Git command
   (`status`, `diff`, `log`) or M2 system/search command (`ls`, `find`,
   `grep`, `rg`) with verified allowlisted flags and zero stdin hazard. Wraps
   the exact `std.sys.RawCommand` in a single-element batch and calls
   `std.sys.run_bytes_batch(cmds, 1u64)`. Blood's POSIX implementation
   (`std/sys/process/spawn.blood`) spawns the child directly via `posix_spawnp`
   (no shell, PATH lookup for bare names, `stdin` attached to `/dev/null`) with
   separate `stdout` and `stderr` pipes monitored by a single `std.sys.Poll`
   queue (`epoll` on Linux, `kqueue` on macOS). Both pipes are drained
   concurrently into raw `Vec<u8>` buffers (up to Blood's
   `std.sys.MAX_CAPTURE_BYTES` = 128 MiB per stream), preventing pipe deadlocks
   on large interleaved outputs. If a captured stream exceeds 128 MiB, Blood's
   `run_bytes_batch` stops draining, terminates and reaps the child, and fails
   with an `IoError` (`EFBIG`); BTK writes the diagnostic to `stderr` and exits
   `125` without re-executing the command or recovering the partial output (use
   `btk bypass` for commands expected to exceed 128 MiB on a single stream).
   Verified by unit tests with 256 KiB interleaved `stdout` + 256 KiB
   interleaved `stderr`, binary NUL/0xFF bytes, and exact-once invocation
   markers across both M1 and M2 commands.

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
  returns `Passthrough(.NonZeroExit)`, preserving `grep`/`rg` no-match exit
  `1`, error exit `2`, `find` permission-denied exit `1`, Git exit `128`, and
  both streams verbatim.
- **Stream separation**: `stderr` is never merged into `stdout`; even when
  `stdout` is filtered, any `stderr` bytes are forwarded unchanged on `stderr`.
- **Fail-closed decoding, UTF-8 boundary safety, and bounded allocation**:
  empty `stdout` returns `.EmptyOutput`; NUL (`0x00`) or ESC (`0x1b`, e.g.
  forced ANSI color) returns `.BinaryOrControl`; invalid UTF-8 returns
  `.InvalidUtf8`; CR (`\r`) returns `.UnsupportedFormat` so CRLF distinctions
  are never lost. Every slice index is verified against ASCII delimiter bytes
  before slicing so valid multi-byte UTF-8 never traps on `utf8_boundary`.
  Allocations never pre-size from untrusted parsed integers.
- **Strict grammar validation per filter**:
  - `git status`: consumes only Git's exact fixed padding (12 columns for
    staged/unstaged, 17 columns for unmerged) to preserve leading filename
    whitespace and rejects partial/unrecognized layouts.
  - `git diff`: validates file headers and unified hunk line counts and
    prefixes (` `, `+`, `-`, `\ No newline at end of file`), preserves both
    distinct non-null paths on two-blob diffs, and rejects combined conflict
    diffs (`diff --cc` / `@@@`), malformed/empty hunks, and `GIT binary patch`.
  - `git log`: requires standard medium-format `commit <40|64-hex>`, ordered
    optional `Merge: `, required `Author: `, required strictly validated
    `Date:   `, and a blank header/message separator.
  - `ls`: strictly validates GNU/POSIX `ls -l` mode strings (10 chars or Linux
    `+`/`.` ACL/SELinux suffix; rejects BSD `@` and char/block device rows),
    link count, owner, group, size (allowing human suffixes only with `-h`/
    `--human-readable`), POSIX (`Mon DD HH:MM|YYYY`) or ISO (`YYYY-MM-DD HH:MM`)
    timestamps, and **exactly one** ASCII space before the filename so leading
    spaces (` lead.txt`), dashes (`-dash.txt`), Unicode, and symlink targets
    (`name -> target`) are preserved verbatim. Single-column listings group by
    parent directory only when every line contains `/` (which mathematically
    excludes embedded-newline continuations since `/` cannot appear in POSIX
    filenames) and grouping strictly shrinks output.
  - `find`: validates that every output line is non-empty, does not start with
    space or end with `/:`, and matches one of the invocation's explicit
    starting path operands (default `.`), catching embedded-newline
    continuations fail-closed. Groups entries by parent directory (`dir/:\n
    name`) per directory only when grouping strictly saves bytes.
  - `grep` and `rg`: require every matched path to match an explicit non-`-`
    path operand, reject colons in path operands and leading-space top-level
    paths, validate 1-indexed strictly increasing line numbers per file under
    `-n` (catching ambiguous colons in filenames such as `c:foo.txt` and
    `c:1:d.txt` as well as single-file `1:text` output), and strictly validate
    `rg --heading` blocks when `--heading` is active.
- **No silent truncation**: every file, entry, path, hunk, commit, and match
  line is preserved verbatim; omitted diff context emits explicit
  `... (N unchanged)` markers and multi-line commit bodies emit
  `(+N body line(s))`.
- **Non-expansion guard (Invariant 12)**: `btk.filters.finalize_filtered`
  checks `filtered_bytes.len() < orig_stdout.len()`; equal or larger output
  falls back to `Passthrough(.OutputExpanded)` and emits original bytes.

### Flag eligibility and stdin/side-effect safety policy

BTK uses strict conservative allowlists in `src/filters/git/flags.blood`,
`src/filters/system/{ls,find}.blood`, and `src/filters/search/{grep,rg}.blood`
(see `README.md` for the complete flag matrix). Because `run_captured` connects
`stdin` to `/dev/null`, ANY invocation that could read `stdin` — including
`git diff` with bare `-` (even after `--`), `grep`/`rg` without an explicit
non-`-` path operand (`rg "pat"` reads piped `stdin`!), `grep`/`rg` with bare
`-` (before or after `--`), or `-f`/`--file*` — routes directly to
zero-buffering `run_passthrough`. Similarly, ANY `find` action with side
effects (`-exec`, `-execdir`, `-ok`, `-okdir`, `-delete`, `-fprint*`, `-fls`)
or custom/binary output (`-ls`, `-printf`, `-print0`, `-quit`) routes directly
to `run_passthrough`.

## 3-way differential conformance harness

`tests/differential/run_conformance.sh` executes isolated temporary Git,
filesystem, and search fixtures (built by
`tests/fixtures/conformance_helpers.sh` with isolated `HOME`, `XDG_*`,
`GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, and
`RTK_TELEMETRY_DISABLED=1`) against three implementations:

1. Raw unfiltered commands (`git`, `ls`, `find`, `grep`, `rg`)
2. Test-only Apache-2.0 `rtk-oss` v1.4.0 (bootstrapped via
   `scripts/bootstrap_rtk_oss.sh`)
3. `build/btk`

Fixtures cover normal compression, empty outputs, unusual filenames (spaces,
leading spaces, leading dashes, Unicode, symlinks), large outputs (120+ items),
machine-readable/unsupported flag passthrough, no-match exit `1`, permission
denied / non-repo / invalid-ref errors, `bypass`, and exact-once spy checks for
both M1 Git and M2 system/search commands. Each case reports `PASS`, `FAIL`,
`UNSUPPORTED`, or `BLOCKED`, followed by a per-command summary table and total
counts. If `rtk-oss` cannot be fetched or executed on a host, RTK columns are
reported as `BLOCKED` rather than silently skipped.

## Host setup and toolchain pinning

The [Blood v0.0.28 release](https://github.com/anomalyco/blood/releases/tag/v0.0.28)
provides per-host archives verified by embedded SHA-256 checksums in
`scripts/bootstrap.sh` before extraction into `.toolchain/`. On NixOS 26.05
x86_64, `scripts/bootstrap.sh` patches only the extracted `blood` and
`blood-dev` ELF interpreters via `patchelf` inside `shell.nix` (which provides
Clang, LLD, `patchelf`, and `ripgrep`). Only Linux x86_64 has been locally
verified; Linux arm64 and macOS arm64 are untested here, and no musl or Windows
support is claimed for BTK itself.

## Reference boundary (Apache-2.0 `rtk-oss` vs BUSL-1.1 `rtk-engine`)

[RTK v1.4.0](https://github.com/rtk-ai/rtk/tree/53db0fe8254ac6589b4c7f8ff8e4d00b880a3a56)
at commit `53db0fe8254ac6589b4c7f8ff8e4d00b880a3a56` (stable release tag
`v1.4.0`) serves solely as an external behavioral reference:

- **Apache-2.0 `rtk-oss` edition**: built via `cargo build --no-default-features`
  and distributed as `rtk-oss-*` release assets containing zero BUSL-1.1 code
  (covering the root `rtk` crate and `rtk-text`). For Linux x86_64 differential
  testing only, `scripts/bootstrap_rtk_oss.sh` fetches
  `rtk-oss-x86_64-unknown-linux-musl.tar.gz` (verified SHA-256
  `73a40ba6c7a1c4d2dc92f59976dfb043203e52d714d20efc906297a254a7a838`,
  reporting `rtk 1.4.0`) into gitignored `.toolchain/rtk-oss/` and verifies its
  bundled Apache-2.0 `LICENSE`. The test harness never runs `rtk init` and
  never touches user/global configuration.
- **Excluded BUSL-1.1 material**: the default `rtk` release binary links the
  BUSL-1.1 `rtk-engine` crate. Neither the default `rtk` binary nor
  `rtk-engine`, `rtk-plugin`, or `rtk-proxy` is downloaded, reused, or ported.
- **Zero runtime dependency**: `build/btk` is a standalone Blood binary with
  no RTK code, library, or runtime dependency.

## Planned future organization (M3+)

Future milestones will add a benchmark harness (M3) and later optional
`src/metrics/` and `src/history/` behind explicit opt-in boundaries. No
benchmark harness or raw history persistence exists in M2.
