# Working on BTK

Keep code, documentation, comments and commits in English. Keep the executable
in Blood. Use one package, explicit visibility and small functions. Shell is
for bootstrap, builds, black-box CLI tests, and the differential conformance
runner. M1 covers CLI dispatch, direct passthrough and separate-stream capture,
`bypass`, and Git filters (`git status`, `git diff`, `git log`). M2 adds
pure Blood system and search filters (`ls`, `find`, `grep`, `rg`) while keeping
stdin-reading searches, side-effect actions, machine-readable flags, and all
other commands on safe zero-buffering passthrough.

## Twelve invariants

1. Execute a requested command exactly once. Never retry after a possible spawn.
2. Pass argv directly. Never interpolate user input into shell scripts.
3. Preserve normal exit codes and document signal handling.
4. Keep stdout and stderr separate.
5. Preserve actionable errors and send wrapper diagnostics to stderr.
6. Fall back to original output on unsupported input or processing failure.
7. Leave machine-readable data unchanged unless explicitly supported and tested.
8. Never truncate silently.
9. Use safe passthrough for interactive or unsupported commands.
10. Store no raw output or full argument history; local sanitized stats metadata (filter id, sanitized command shape, byte/token counts, outcome, exit code, duration) is allowed under XDG data dir with opt-out and bounded rotation.
11. Require no RTK runtime.
12. Never claim negative token savings. Report expansion separately.

## Workflow and completion

BTK uses Neon for implementation and Astra for review. Use the verified Blood
v0.0.28 archive via `scripts/build.sh` and `scripts/test.sh`. On NixOS wrap
each in `nix-shell --run`. Never commit toolchains or binaries. Keep changes
local unless explicitly directed. Check the diff and run both commands before
completion. Report evidence, scope, limitations and the commit. If Blood
blocks a requirement, preserve a minimal Blood reproduction, document it and
report BLOCKED.

Consult only Apache-2.0 RTK material at the revision pinned in
[architecture](docs/ARCHITECTURE.md). RTK offers an Apache-2.0 `rtk-oss`
edition (`cargo build --no-default-features` / `rtk-oss-*` release assets) with
zero BUSL-1.1 code, used strictly as a test-only differential reference (never
run `rtk init` or touch global config). Never download, reuse, or port the
default `rtk` binary or BUSL-1.1 `rtk-engine`, `rtk-plugin`, or `rtk-proxy`
material.
