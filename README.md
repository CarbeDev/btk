# BTK — Blood Token Killer

**Less noise. More context.**

BTK is Kevin Carbeti’s independent, Apache-2.0 command-line project written in Blood.
M1 delivers core CLI dispatch, single-execution passthrough and separate-stream
raw capture, explicit `bypass`, and pure Blood output filters for `git status`,
`git diff`, and `git log`. M2 adds pure Blood system and search filters for
`ls`, `find`, `grep`, and `rg`. All other commands, stdin-reading searches,
side-effect actions, and machine-readable or unrecognized flags pass through
directly unchanged. There is no raw history persistence and zero RTK runtime
dependency.

## Build and test

On NixOS with Bash, curl, tar, coreutils and a configured `<nixpkgs>`, run
from the repository root:

```sh
nix-shell --run scripts/build.sh
nix-shell --run scripts/test.sh
```

`shell.nix` provides Clang, LLD, `patchelf`, and `ripgrep` (`rg`). On other
glibc Linux hosts or Apple Silicon macOS, install Bash, curl, tar, SHA-256
tools (`sha256sum` or `shasum`), `cmp`, `rg` (ripgrep), Clang 16+, and the
native linker and development headers. Use Xcode command line tools on macOS.

```sh
scripts/build.sh
scripts/test.sh
```

The test command rebuilds first, runs `blood check`, `blood lint`, native
`BLOOD_NO_VERDICT_CACHE=1 blood test`, black-box CLI checks, and the 3-way
differential conformance suite (`tests/differential/run_conformance.sh`). The
initial build downloads pinned Blood v0.0.28 into gitignored `.toolchain/`,
and the conformance suite downloads the test-only Apache-2.0 `rtk-oss` v1.4.0
binary into gitignored `.toolchain/rtk-oss/` with SHA-256 verification. Blood
maintains its own user cache outside the checkout.

## Usage

```sh
build/btk git status
build/btk git diff
build/btk git log -n 5
build/btk ls -la
build/btk find src -type f
build/btk grep -rn pattern src
build/btk rg -n pattern src
build/btk bypass git status
build/btk --help
build/btk --version
build/btk printf '%s\n' 'two words; echo INJECTED'
```

`--help`/`-h` and `--version`/`-V` are recognized only as the first argument to
`btk` and never swallow target command flags (for example, `btk git --help`
and `btk ls --help` pass through directly). `btk bypass <cmd> [args...]` runs
`<cmd>` directly via inherited streams without filtering.

Missing command input or bare `btk bypass` returns `2`, a missing executable
returns `127`, and other process errors or unknown status return `125`. A
signaled child yields `128` plus its signal number. BTK does not proxy signals
sent solely to its PID on passthrough runs.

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

### M2 System and search filters

- **`ls`**:
  - Supported: default, `-1`, `-l`, `-a`/`--all`, `-A`/`--almost-all`,
    `-h`/`--human-readable`, `-F`/`--classify`, `-r`/`--reverse`,
    `--color=never`, `--color=none`, `--`, and path operands (when `TIME_STYLE`
    and `QUOTING_STYLE` are unset/empty, and `-l` is not combined with `-1`).
    Compresses strictly validated GNU/POSIX long listings (`-l`, `-la`, `-lh`,
    `-lah`, multi-directory headers, POSIX and ISO dates) into
    `<type> <size> <name>` preserving exact filenames (spaces, leading spaces,
    leading dashes, Unicode, symlinks), and groups multi-path single-column
    listings by directory prefix when strictly smaller.
  - Passthrough: conflicting `-l` + `-1` selectors (`-l1`, `-1l`), explicit
    sort options (`-S`, `-t`, `-c`, `-u`, `-v`, `-X`, `--sort=*`, and combined
    forms), non-empty `TIME_STYLE` or `QUOTING_STYLE` env vars, `-Z`, `--zero`,
    `--dired`, `-b`/`--escape`, `-Q`/`--quote-name`, `--quoting-style=*`,
    `--color[=always|auto]`, `-i`/`--inode`, `-s`/`--size`, `-R`/`--recursive`,
    `-m`, `-x`, `-C`, `-d`/`--directory`, `--full-time`, `--time-style=*`,
    `-g`, `-o`, `-n`, bare `-` (before `--`), `--help`, BSD `@` attributes /
    day-before-month dates, char/block devices, outputs exceeding the 8 MiB /
    50,000-line processing budget, and any other unrecognized flag. Known
    residual limitation: raw line-based `ls` output cannot distinguish a
    crafted embedded-newline filename when every split fragment also resolves
    to a distinct existing path; callers requiring newline-safe paths should
    use `ls --zero`, which passes through untouched.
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
    `-w`/`--word-regexp`, `-v`/`--invert-match`, `-e <PAT>`/`--regexp[= ]<PAT>`,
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
    `-S`/`--smart-case`, `-F`/`--fixed-strings`, `-w`/`--word-regexp`,
    `-v`/`--invert-match`, `-e <PAT>`/`--regexp[= ]<PAT>`,
    `-g <GLOB>`/`--glob[= ]<GLOB>`, `-t <TYPE>`/`--type[= ]<TYPE>`,
    `--no-heading`, `--heading`, `--color=never`, `--`. Groups piped
    `path:line:text` matches under `<path>:\n  <line>:<text>` and validates
    `--heading` blocks safely.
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

Verified locally on NixOS x86_64. Linux arm64 and macOS arm64 are untested
here. See [architecture](docs/ARCHITECTURE.md) for evidence, conformance
details, and limits.
