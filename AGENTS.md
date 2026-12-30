# Working on BTK

Keep code, documentation, comments and commits in English. Keep the executable
in Blood. Use one package, explicit visibility and small functions. Shell is
for bootstrap, builds and black-box tests. M0 ends at direct execution.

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
10. Store no raw command or output history by default.
11. Require no RTK runtime.
12. Never claim negative token savings. Report expansion separately.

## Workflow and completion

Use the verified Blood v0.0.28 archive via `scripts/build.sh` and
`scripts/test.sh`. On NixOS wrap each in `nix-shell --run`. Never commit
toolchains or binaries. Keep changes local unless explicitly directed.
Check the diff and run both commands before completion. Report evidence,
scope, limitations and the commit. If Blood blocks a requirement, preserve a
minimal Blood reproduction, document it and report BLOCKED.

Consult only Apache-2.0 RTK root and text material at the revision in
[architecture](docs/ARCHITECTURE.md). Never reuse or port BUSL-1.1 engine,
plugin or proxy material. The distributed RTK executable links the engine.
