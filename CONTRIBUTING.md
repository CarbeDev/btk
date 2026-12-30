# Contributing to BTK

Thank you for your interest in contributing to BTK (Blood Token Killer).

## Setup and Prerequisites

- **NixOS**: Ensure `<nixpkgs>` is configured and wrap build/test commands in
  `nix-shell --run` (see `shell.nix`).
- **Other glibc Linux hosts / Apple Silicon macOS (unvalidated)**: Install Bash
  (3.2+ on macOS), `curl`, `tar`, `sha256sum` or `shasum`, `git`, `rg`
  (ripgrep), `cmp`, `awk`, `python3`, and Clang 16+ with native linker (`lld`
  on Linux; Xcode Command Line Tools on macOS).

See [docs/INSTALL.md](docs/INSTALL.md) for platform details.

## Build, Test, and Validation Commands

On NixOS:

```sh
nix-shell --run scripts/build.sh
nix-shell --run scripts/test.sh
nix-shell --run scripts/validate_local.sh
nix-shell --run scripts/package_release.sh
```

On non-NixOS Linux or Apple Silicon macOS:

```sh
scripts/build.sh
scripts/test.sh
scripts/validate_local.sh
scripts/package_release.sh
```

`scripts/build.sh` downloads pinned Blood v0.0.28 into gitignored `.toolchain/`
(verified by SHA-256), runs `blood check`, `blood lint`, and compiles
`build/btk`. `scripts/test.sh` runs the build, native Blood unit tests
(`BLOOD_NO_VERDICT_CACHE=1 .toolchain/blood test`), black-box CLI checks, the
3-way differential conformance suite (`tests/differential/run_conformance.sh`),
and benchmark harness self-tests (`scripts/bench.py --self-test`).

## Coding Conventions and Invariants

- Keep all code, documentation, comments, and commit messages in **English**.
- Keep the executable in **Blood** (`package.blood`, single package, explicit
  visibility, small pure functions). Shell scripts are strictly for bootstrap,
  builds, packaging, black-box CLI tests, and the differential conformance
  runner.
- Never commit `.toolchain/`, `build/`, or compiled binaries.
- Uphold all twelve invariants documented in [AGENTS.md](AGENTS.md):
  1. Execute a requested command exactly once (never retry after a possible spawn).
  2. Pass `argv` directly (never interpolate user input into shell scripts).
  3. Preserve normal exit codes and document signal handling.
  4. Keep `stdout` and `stderr` separate.
  5. Preserve actionable errors and send wrapper diagnostics to `stderr`.
  6. Fall back to original output on unsupported input or processing failure.
  7. Leave machine-readable data unchanged unless explicitly supported and tested.
  8. Never truncate silently.
  9. Use safe passthrough for interactive or unsupported commands.
  10. Store no raw command or output history by default.
  11. Require no RTK runtime.
  12. Never claim negative token savings; report expansion separately.

### Clean-Room License Boundary

BTK is an independent Apache-2.0 project. Differential tests and benchmarks
reference only the external Apache-2.0 `rtk-oss` binary (pinned in
`scripts/bootstrap_rtk_oss.sh`, never running `rtk init`). **Never** download,
copy, reuse, or port the default `rtk` binary or any BUSL-1.1 `rtk-engine`,
`rtk-plugin`, or `rtk-proxy` material.

## Pull Request Expectations

Before opening a pull request:

1. Run `scripts/build.sh` and `scripts/test.sh` (wrapped in `nix-shell --run`
   on NixOS) and ensure all checks pass without weakening or disabling existing
   tests.
2. Add or update unit tests (`tests/unit/`), black-box CLI tests
   (`scripts/test.sh`), and differential conformance cases
   (`tests/differential/run_conformance.sh`) for any behavior change.
3. Update [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) and
   [docs/LIMITATIONS.md](docs/LIMITATIONS.md) if supported flags, filters, or
   limits change. Do not claim support for behavior or platforms that have not
   been tested.
4. Keep commits focused, clean, and written in clear English.

## License

BTK is licensed under the [Apache License, Version 2.0](LICENSE). Under Section
5 of the Apache License 2.0, any contribution intentionally submitted for
inclusion in BTK is licensed under the terms and conditions of the Apache
License, Version 2.0, without any additional terms or conditions.
