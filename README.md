# BTK — Blood Token Killer

**Less noise. More context.**

BTK is Kevin Carbeti’s independent, Apache-2.0 command-line project written in Blood.
M1 delivers core CLI dispatch, single-execution passthrough and separate-stream
raw capture, explicit `bypass`, and pure Blood output filters for `git status`,
`git diff`, and `git log`. All other commands (including M2 targets such as
`ls`, `find`, `grep`, and `rg`) and machine-readable or unrecognized Git flags
pass through directly unchanged. There is no raw history persistence and zero
RTK runtime dependency.

## Build and test

On NixOS with Bash, curl, tar, coreutils and a configured `<nixpkgs>`, run
from the repository root:

```sh
nix-shell --run scripts/build.sh
nix-shell --run scripts/test.sh
```

On other glibc Linux hosts or Apple Silicon macOS, install Bash, curl, tar,
SHA-256 tools (sha256sum or shasum), cmp, Clang 16+ and the native linker
and development headers. Use Xcode command line tools on macOS.

```sh
scripts/build.sh
scripts/test.sh
```

The test command rebuilds first, runs `blood check`, `blood lint`, native
`BLOOD_NO_VERDICT_CACHE=1 blood test`, black-box CLI checks, and the 3-way
differential conformance suite (`tests/differential/run_conformance.sh`). The
initial build downloads pinned Blood v0.0.28 into gitignored `.toolchain/`,
and the conformance suite downloads the test-only Apache-2.0 `rtk-oss` v0.49.0
binary into gitignored `.toolchain/rtk-oss/` with SHA-256 verification. Blood
maintains its own user cache outside the checkout.

## Usage

```sh
build/btk git status
build/btk git diff
build/btk git log -n 5
build/btk bypass git status
build/btk --help
build/btk --version
build/btk printf '%s\n' 'two words; echo INJECTED'
```

`--help`/`-h` and `--version`/`-V` are recognized only as the first argument to
`btk` and never swallow target command flags (for example, `btk git --help`
passes through to `git`). `btk bypass <cmd> [args...]` runs `<cmd>` directly
via inherited streams without filtering.

Missing command input or bare `btk bypass` returns `2`, a missing executable
returns `127`, and other process errors or unknown status return `125`. A
signaled child yields `128` plus its signal number. BTK does not proxy signals
sent solely to its PID on passthrough runs.

## M1 Git filter support matrix

BTK executes the underlying `git` command **exactly once** with your original
`argv`. Unsupported flags, unrecognized Git global flags, non-zero exit codes,
non-UTF-8/binary output, ANSI escapes, unrecognized formats, and outputs that
would not shrink fall back to the original output without re-executing `git`.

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

Verified locally on NixOS x86_64. Linux arm64 and macOS arm64 are untested
here. See [architecture](docs/ARCHITECTURE.md) for evidence, conformance
details, and limits.
