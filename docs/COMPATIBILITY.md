# BTK Command Compatibility Matrix

BTK executes every requested command **exactly once** with your original `argv`
and zero shell interpolation. Commands and flags outside the conservative
allowlists below route directly to zero-buffering inherited-stream passthrough.
Captured outputs that exit non-zero, contain NUL/ESC/CR/invalid UTF-8, fail
strict grammar or host `lstat` validation, exceed filter budgets, or would not
shrink fall back to exact original captured bytes without re-executing the
child.

Only behavior covered by BTK's unit tests (`tests/unit/*_tests.blood`),
black-box CLI checks (`scripts/test.sh`), and 3-way differential conformance
suite (`tests/differential/run_conformance.sh`) is listed as supported below.

## Quick Overview

| Command | Compression mode | Compresses when... | Passes through unchanged when... |
| --- | --- | --- | --- |
| `git status` | Schema-preserving (strips hints) | Standard English long format + allowlisted flags | `--porcelain*`, `-s`, `-z`, `-b`, `-uall`, `-v`, non-English output, non-zero exit |
| `git diff` | Signalled context collapse (`... (N unchanged)`) | Standard unified diff + allowlisted flags | `--name-only`, `--stat*`, `--numstat`, `--raw`, `--binary`, bare `-`, `diff --cc`, non-zero exit |
| `git log` | Signalled body summary (`(+N body lines)`) | Standard medium format + allowlisted flags | `--oneline`, `--format*`, `--pretty*`, `-p`, `--graph`, `--stat*`, `--date*`, non-zero exit |
| `git show` | Signalled commit summary + context collapse | Standard commit display + allowlisted flags | Blob/tree/tag shows (`HEAD:file`), merge `diff --cc`/`--combined`, `--stat*`, `--name-only`, `--format*`, `-s`, non-zero exit |
| `git grep` | Lossless 1:1 file-header grouping (`path:\n  line:text`) | `-n` working-tree / `--cached` repo search + allowlisted flags | Missing `-n`, rev-prefixed output (`HEAD:path:...`), colon paths, `-h`/`-c`/`-l`/`-A/-B/-C`/`--no-index`, exit `1`/`2`/`128` |
| `ls` | Schema-preserving (`-l`) / prefix-grouped (`-1`) | Standard GNU/BSD `-l`/`-la`/`-lh`/`-lF` or multi-path single-column | Sort flags (`-S`, `-t`), `-l1`/`-1l`, `-i`, `-R`, `-Q`, `--zero`, env overrides, `@` xattr, >8 MiB / >50k lines |
| `find` | Lossless 1:1 directory grouping (`dir/:\n  name`) | Pure read-only predicates (`-type f\|d\|l`, `-name`, `-maxdepth`, etc.) | Any side-effect/output action (`-exec`, `-delete`, `-print0`, `-printf`, `-ls`), >8 MiB / >50k lines |
| `grep` | Lossless 1:1 file-header grouping (`path:\n  line:text`) | `-n` + explicit non-stdin path(s) with filename prefix (`-r` dir, `-H`, or 2+ paths) + allowlisted flags (`--exclude-dir`, `--exclude`, `--include`, `-I`) | Stdin/fd paths, missing `-n`, single file without `-H`, `-R`, `-c`/`-l`/`-o`/`-A/-B/-C`, `GREP_OPTIONS`, colon paths, exit `1`/`2` |
| `rg` | Lossless 1:1 file-header grouping (`path:\n  line:text`) | `-n` + explicit non-stdin path(s) with filename prefix (dir, `-H`, or 2+ paths) + allowlisted flags (`--hidden`/`-.`, `--no-ignore*`, `-s`, `-g`/`-t`/`-T`, `--max-depth`) | Stdin/fd paths, missing `-n`, single file without `-H`, `--json`, `-0`, `--vimgrep`, `-c`/`-l`/`-o`/`-A/-B/-C`, `-L`/`--follow`, `RIPGREP_CONFIG_PATH`, colon paths, exit `1`/`2` |
| `test <cmd...>` | Signalled passing-line omission (`[btk test: omitted N passing test lines]`) | Plain Cargo, Go `-v`, TAP/Node, pytest `-v`, or Jest/Vitest output (on **both `0` and non-zero** normal exit codes) | Unrecognized format (0 passing lines matched), ANSI escapes, CR/NUL/invalid UTF-8, signaled exit, >8 MiB / >50k lines, non-shrinking |
| `rewrite "<cmd>"` | Conservative shell-command prefixing (`btk <cmd>`) | Single simple command matching an active BTK filter (supports quotes/escapes) | Any pipe, redirect, process/command substitution, active `$` expansion, unquoted glob (`*`, `?`, `[`), chain, subshell, brace, newline, comment, leading env var, unsupported flag, malformed quote, or existing `btk` |
| `hook <agent>` | Built-in `PreToolUse` JSON hook (`claude`, `codex`, `antigravity`) | Valid hook JSON for `Bash` / `run_command` whose command rewrites via `btk rewrite` | Unchanged commands, other tool names, invalid/non-object JSON, or stdin > 8 MiB (always exits `0`: empty stdout for Claude/Codex, `{}` for Antigravity) |
| `init [flags]` | Idempotent JSON hook installer/uninstaller | Valid/new JSON config for `claude`, `codex`, `antigravity` (project or `-g` global) | Invalid JSON or wrong root/container type (refuses modification and exits `1`); existing BTK hook (no-op) |
| `bypass` | None (always passthrough) | Never | Always executes `<cmd> [args...]` directly with inherited streams |
| All other commands | None (always passthrough) | Never | Always executes directly with inherited streams |

## Global CLI Rules

- Top-level `--help` / `-h` and `--version` / `-V` are handled as the **first**
  argument to `btk`, and `--help` / `-h` prints subcommand usage to `stdout`
  with exit `0` on BTK's own subcommands (`init`, `hook`, `rewrite`, `stats`,
  and as the immediate argument to `bypass` and `test`). Target flags such as
  `btk git --help`, `btk ls --help`, `btk ls -h`, `btk bypass git --help`, and
  `btk test ls -h` pass through unchanged to the underlying command. For
  `btk rewrite`, only an exact `--help` / `-h` argument displays help; other
  single-string inputs remain verbatim.
- `btk` with no arguments, bare `btk bypass` / `btk test` / `btk rewrite` /
  `btk hook`, unknown hook agents, or invalid `btk init` / `btk stats` flags
  write usage to `stderr` and exit `2`.
- **Git global flags before the subcommand**:
  - Supported for filtering: `-C <dir>`, `--no-pager`.
  - Passthrough: `-c <k=v>`, `-p` / `--paginate`, `--git-dir`, `--work-tree`,
    attached `-C<dir>`, and any other leading `-*` flag.

## Per-Command Matrix

### 1. `git status`

- **Compresses**:
  - Default long format (clean, dirty, detached `HEAD`, merge conflicts,
    upstream ahead/behind/diverged tracking).
  - Pathspecs (including after `--`).
  - Flags: `--long`, `-u`, `-uno`, `-unormal`, `--untracked-files`,
    `--untracked-files=no`, `--untracked-files=normal`, `--renames`,
    `--no-renames`, `--ahead-behind`, `--no-ahead-behind`.
  - Output format: `branch: ...`, `staged:`, `unstaged:`, `unmerged:`,
    `untracked:` with compact status codes (`M`, `A`, `D`, `R`, `C`, `T`,
    `UU`, etc.) and instructional hint lines removed. Preserves exact leading
    spaces in filenames via Git's fixed-column prefix layout.
- **Passes through unchanged**:
  - Machine-readable / alternate formats: `--porcelain*`, `-z`, `-s` /
    `--short`, `-b` / `--branch`, `--show-stash`, `--ignored*`, `-uall`,
    `--untracked-files=all`, `-v` / `--verbose`, `-h` / `--help`, and any
    unrecognized flag.
  - Non-English localized Git status output, ANSI escapes, CRLF, non-zero exit
    (e.g. exit `128` outside a Git repo), or non-shrinking output.
- **Known limitations**: English Git output only; strips instructional hints.
- **Test coverage**: `tests/unit/git_status_tests.blood`,
  `tests/unit/cli_tests.blood`, `scripts/test.sh`, and conformance cases
  `status-clean`, `status-dirty`, `status-detached`, `status-conflict`,
  `status-porcelain`, `status-non-repo`, `git-exactly-once`.

### 2. `git diff`

- **Compresses**:
  - Default unified diff (modified, added, deleted, renamed, copied, mode
    changes, binary-differ headers), refs/ranges/pathspecs (including after
    `--`, except bare `-`).
  - Flags: `--cached` / `--staged`, `-w` / `--ignore-all-space`, `-b` /
    `--ignore-space-change`, `--ignore-space-at-eol`, `--ignore-blank-lines`,
    `--ignore-cr-at-eol`, `--patience`, `--minimal`, `--histogram`,
    `--diff-algorithm=*`, `-M` / `-M<n>%` / `--find-renames[=<n>%]`, `-C` /
    `-C<n>%` / `--find-copies[=<n>%]`, `--no-renames`, `-U <n>` / `-U<n>` /
    `--unified=<n>`, `--color=never`, `--no-color`, `--no-ext-diff`.
  - Output format: compact file header + hunk headers + 100% of `+`/`-` change
    lines, with non-adjacent unchanged context collapsed behind explicit
    `... (N unchanged)` counts.
- **Passes through unchanged**:
  - Machine-readable / summary / alternate formats: `--raw`, `--numstat`,
    `--shortstat`, `--name-only`, `--name-status`, `--stat*`, `--dirstat*`,
    `--summary`, `--compact-summary`, `--check`, `--binary`, `-z`,
    `--exit-code`, `-q` / `--quiet`, `--word-diff*`, `--color-words*`,
    `--no-patch` / `-s`, `--no-index`, `--color[=always|auto]`, `-h` /
    `--help`, and any unrecognized flag.
  - Stdin-consuming bare `-` (before or after `--`), combined conflict diffs
    (`diff --cc` / `@@@`), `GIT binary patch`, non-UTF-8/binary diff content,
    empty diffs, non-zero exit (e.g. invalid ref exit `128`).
- **Known limitations**: Drops `index <sha>..<sha>` metadata lines and
  collapses non-adjacent unchanged context behind `... (N unchanged)`. Use
  `btk bypass git diff` if applying the output directly with `git apply` or
  `patch`.
- **Test coverage**: `tests/unit/git_diff_tests.blood`,
  `tests/unit/cli_tests.blood`, `scripts/test.sh` (including non-UTF-8 and
  `git diff -- -` stdin regressions), and conformance cases `diff-modified`,
  `diff-add-del`, `diff-name-only`, `diff-empty`, `diff-invalid-ref`,
  `git-exactly-once`.

### 3. `git log`

- **Compresses**:
  - Default medium commit format, refs/ranges/pathspecs (including after `--`).
  - Flags: `-<N>`, `-n <N>` / `-n<N>`, `--max-count[= ]<N>`, `--skip[= ]<N>`,
    `--all`, `--branches`, `--tags`, `--remotes`, `--first-parent`, `--merges`,
    `--no-merges`, `--reverse`, `--follow`, `--author[= ]<pat>`,
    `--committer[= ]<pat>`, `--grep[= ]<pat>`, `--since[= ]<date>`,
    `--after[= ]<date>`, `--until[= ]<date>`, `--before[= ]<date>`,
    `--decorate[=short|full|auto|no]`, `--no-decorate`, `--color=never`,
    `--no-color`.
  - Output format: one compact line per commit with 7-char SHA, `YYYY-MM-DD`
    date, author name, optional decoration/merge markers, subject, and explicit
    `(+N body line(s))` count when a multi-line body is present.
- **Passes through unchanged**:
  - Alternate / machine-readable / patch formats: `--format*`, `--pretty*`,
    `--oneline`, `--raw`, `--name-only`, `--name-status`, `--numstat`,
    `--shortstat`, `--stat*`, `-z`, `-p` / `--patch`, `-u`, `--graph`,
    `--stdin`, `--notes*`, `--show-signature`, `--date*`, `--abbrev-commit`,
    `--no-abbrev-commit`, `--color[=always|auto]`, bare `-`, `-h` / `--help`,
    and any unrecognized flag.
  - Non-zero exit (e.g. unborn branch exit `128`), ANSI/CRLF/non-UTF-8 output.
- **Known limitations**: Summarizes multi-line commit bodies behind
  `(+N body line(s))`, abbreviates SHAs to 7 hex chars, and omits author emails
  and time-of-day/timezone. Use `btk bypass git log` to read full commit bodies
  or full hashes.
- **Test coverage**: `tests/unit/git_log_tests.blood`,
  `tests/unit/cli_tests.blood`, and conformance cases `log-multi`, `log-n2`,
  `log-oneline`, `log-format`, `log-unborn`, `git-exactly-once`.

### 3a. `git show`

- **Compresses**:
  - Standard commit display (`git show`, `git show <rev>`,
    `git show <rev> -- <paths>`, multi-commit `git show <rev1> <rev2>`),
    combining `git log` commit header/body summarization with `git diff`
    unified-diff context collapse.
  - Flags: `-U <n>` / `-U<n>` / `--unified=<n>`, `-w` / `--ignore-all-space`,
    `-b` / `--ignore-space-change`, `--ignore-space-at-eol`,
    `--ignore-blank-lines`, `--ignore-cr-at-eol`, `-M` / `-M<n>%` /
    `--find-renames[=<n>%]`, `-C` / `-C<n>%` / `--find-copies[=<n>%]`,
    `--no-renames`, `--no-ext-diff`, `--color=never`, `--no-color`,
    `--patience`, `--minimal`, `--histogram`, `--diff-algorithm=*`,
    `--decorate[=short|full|auto|no]`, `--no-decorate`.
- **Passes through unchanged**:
  - Blob, tree, and annotated-tag shows (e.g. `git show HEAD:README.md`,
    `git show HEAD:src`, `git show v0.1.0`), merge commits emitting `diff --cc`
    or `diff --combined`, `GIT binary patch`, CRLF/ANSI/non-UTF-8 output,
    outputs exceeding 8 MiB / 50,000 lines, non-zero exit (e.g. exit `128`), or
    non-shrinking output.
  - Format-altering / machine-readable / summary flags: `--stat*`, `--numstat`,
    `--shortstat`, `--name-only`, `--name-status`, `--format*`, `--pretty*`,
    `--oneline`, `--raw`, `-s` / `--no-patch`, `--binary`, `-z`,
    `--color=always|auto`, `--graph`, `--cc` / `-c` / `-m`, `--word-diff*`,
    `--date*`, `--quiet` / `-q`, `-h` / `--help`, bare `-` (before or after
    `--`), and any unrecognized flag.
- **Known limitations**: Summarizes multi-line commit bodies behind
  `(+N body line(s))` and collapses non-adjacent unchanged diff context behind
  `... (N unchanged)`. Use `btk bypass git show` when full raw commit bodies or
  raw patches are needed.
- **Test coverage**: `tests/unit/git_show_tests.blood`,
  `tests/unit/cli_tests.blood`, `scripts/test.sh`, and conformance cases
  `show-commit`, `show-blob`, `show-stat`, `show-merge-cc`, `show-invalid-ref`.

### 3b. `git grep`

- **Compresses**:
  - Line-numbered (`-n` / `--line-number`) working-tree and `--cached`
    repository searches (including single-file repo searches, which `git grep`
    always prefixes with filenames).
  - Flags: `-i` / `--ignore-case`, `-E` / `--extended-regexp`, `-F` /
    `--fixed-strings`, `-w` / `--word-regexp`, `-v` / `--invert-match`, `-I`,
    `-e <PAT>` / `--regexp[= ]<PAT>`, `--color=never`, `--no-color`,
    `--cached`, `--` pathspecs.
  - Output format: lossless 1:1 grouping under `<path>:\n  <line>:<text>` using
    BTK's shared strict `search/common.blood` validator.
- **Passes through unchanged**:
  - Searches without `-n` / `--line-number`, rev-prefixed output
    (`<rev>:<path>:<line>:<text>`, e.g. `git grep -n pat HEAD`), colon-containing
    paths, `--no-index`, `-h` (no filename), `-c` / `--count`, `-l` /
    `--files-with-matches`, `-L`, `-o`, `-A` / `-B` / `-C`, `-p`, `-W`, `-z`,
    `-f`, `--break`, `--heading`, `--column`, `--threads`, `-O` /
    `--open-files-in-pager`, `--and` / `--or` / `--not`, bare `-`, outputs
    exceeding 8 MiB / 50,000 lines, non-zero exits (`1` no match, `2` / `128`
    error), or non-shrinking output.
- **Test coverage**: `tests/unit/git_grep_tests.blood`,
  `tests/unit/cli_tests.blood`, `scripts/test.sh`, and conformance cases
  `git-grep-multi`, `git-grep-single`, `git-grep-rev`, `git-grep-nomatch`,
  `git-grep-count`.

### 4. `ls`

- **Compresses**:
  - Long listings (`-l`, `-la`, `-lA`, `-lh`, `-lF`, `-lr`, `-lah`, plus long
    equivalents `--all`, `--almost-all`, `--human-readable`, `--classify`,
    `--reverse`, `--color=never`, `--color=none`, `--`, and path operands) into
    `<type> <size> <name>` (with multi-directory headers preserved). Accepts
    GNU/POSIX and standard macOS BSD columns (including BSD `-lh` `B` byte
    suffixes and BSD `-lF` `link@ -> target`, POSIX and ISO dates). Preserves
    exact filenames including spaces, leading spaces, leading dashes, Unicode,
    and symlink targets, verified on host via `lstat`.
  - Multi-path single-column listings (`ls` / `ls -1` with path operands that
    share directory prefixes) grouped by directory prefix when strictly
    smaller.
- **Passes through unchanged**:
  - Bare `ls` / `ls <dir>` without `-l` when output is a flat directory listing
    without shared path prefixes (cannot shrink).
  - Conflicting `-l` + `-1` selectors (`-l1`, `-1l`).
  - Explicit sort flags (`-S`, `-t`, `-c`, `-u`, `-v`, `-X`, `--sort=*`, and
    combined forms such as `-lS`, `-lt`).
  - Machine-readable, metadata, recursive, or custom-format flags: `-Z`,
    `--zero`, `--dired`, `-b` / `--escape`, `-Q` / `--quote-name`,
    `--quoting-style=*`, `--color[=always|auto]`, `-i` / `--inode`, `-s` /
    `--size`, `-R` / `--recursive`, `-m`, `-x`, `-C`, `-d` / `--directory`,
    `--full-time`, `--time-style=*`, `-g`, `-o`, `-n`, bare `-` (before `--`),
    `--help`, and any unrecognized flag.
  - Non-empty environment variables: `TIME_STYLE`, `QUOTING_STYLE`,
    `CLICOLOR_FORCE`.
  - Output formats that fail closed: macOS BSD `@` extended attributes,
    day-before-month locales (e.g. `30 Dec`), char/block devices, duplicate
    names within a block, embedded-newline forged rows failing `lstat`, outputs
    exceeding 8 MiB or 50,000 lines, non-zero exit (e.g. permission denied).
- **Known limitations**: Long-format compression intentionally drops
  permission bits (retaining entry type), link count, owner, group, and
  timestamps. Crafted filenames with embedded newlines whose every split
  fragment also resolves to a distinct existing path of matching kind cannot be
  distinguished from line-delimited output; use `ls --zero` for newline-safe
  listings.
- **Test coverage**: `tests/unit/system_ls_tests.blood`,
  `tests/unit/cli_tests.blood`, `scripts/test.sh` (env guards, `-l1`/`-1l`,
  `-S`/`-t`, forged newline `lstat`, unusual names, large output, permission
  denied), and conformance cases `ls-long`, `ls-human`, `ls-empty`,
  `ls-unusual`, `ls-large`, `ls-unsupported-i`, `ls-error-denied`,
  `m2-exactly-once`.

### 5. `find`

- **Compresses**:
  - Pure read-only listing invocations using only leading `-H` / `-L` / `-P`,
    starting paths (default `.`), `-maxdepth <N>`, `-mindepth <N>`,
    `-type f|d|l`, `-name <PAT>`, `-iname <PAT>`, `-path <PAT>`, `-ipath <PAT>`,
    `!` / `-not`, `-a` / `-and`, `-o` / `-or`, balanced `(` / `)`, and `-print`.
  - Output format: lossless 1:1 directory grouping (`dir/:\n  name`) applied
    per directory only when strictly smaller, with host `lstat` verification on
    every emitted path (O(emitted paths), no parent directory scans).
- **Passes through unchanged**:
  - ALL side-effect actions (`-exec`, `-execdir`, `-ok`, `-okdir`, `-delete`,
    `-fprint`, `-fprint0`, `-fprintf`, `-fls`) and custom/binary output actions
    (`-ls`, `-printf`, `-print0`, `-quit`, etc.).
  - Unbalanced parentheses, unsupported predicates or `-type` values, duplicate
    paths, `.`/`..` child basenames, lines not matching operand prefixes,
    embedded-newline paths failing `lstat`, outputs exceeding 8 MiB or 50,000
    lines, empty outputs, non-zero exit (e.g. permission denied exit `1`).
- **Known limitations**: Crafted filenames containing embedded newlines whose
  every split fragment resolves to a distinct existing path cannot be
  distinguished from raw line-delimited `find` output; use `find ... -print0`
  (passes through untouched) for newline-safe traversal.
- **Test coverage**: `tests/unit/system_find_tests.blood`,
  `tests/unit/cli_tests.blood`, `scripts/test.sh` (`-exec`, `-delete`,
  `-print0`, forged newline paths, `/nix/store` `ulimit -v 8192` regression,
  unusual names, large output, permission denied), and conformance cases
  `find-tree`, `find-type-f`, `find-empty`, `find-unusual`, `find-large`,
  `find-print0`, `find-error-denied`, `m2-exactly-once`.

### 6. `grep`

- **Compresses**:
  - Line-numbered (`-n` / `--line-number`) searches with explicit non-stdin/fd
    path operand(s) where filename prefixes are guaranteed:
    - `-H` / `--with-filename` with 1+ verified regular file/directory paths, OR
    - 2+ verified regular file/directory paths, OR
    - `-r` / `--recursive` with a single host-verified directory (`lstat`).
  - Additional allowlisted flags: `-i` / `--ignore-case`, `-F` /
    `--fixed-strings`, `-E` / `--extended-regexp`, `-w` / `--word-regexp`,
    `-v` / `--invert-match`, `-I` / `--binary-files=without-match`,
    `-e <PAT>` / `--regexp[= ]<PAT>`, `--exclude-dir[= ]<DIR>`,
    `--exclude[= ]<GLOB>`, `--include[= ]<GLOB>`, `--color=never`,
    `--colour=never`, `--`.
  - Requires `GREP_OPTIONS` to be unset or empty.
  - Output format: lossless 1:1 grouping under `<path>:\n  <line>:<text>`,
    verified on host via `lstat` (each header must be a non-directory).
- **Passes through unchanged**:
  - ANY stdin/fd-reading invocation: no path operand, bare `-` (before or after
    `--`), `/dev/stdin`, `/dev/fd/*`, `/proc/*/fd/*`, `/dev/tty`, FIFOs or
    devices, symlinks targeting stdin/fd paths, `-f` / `--file*`, and `-R` /
    `--dereference-recursive`.
  - Searches without `-n` / `--line-number`, or single regular file without
    `-H` (even with `-r`).
  - Non-empty `GREP_OPTIONS`.
  - Machine-readable / summary / context flags: `-l` / `--files-with-matches`,
    `-L` / `--files-without-match`, `-c` / `--count`, `-o` / `--only-matching`,
    `-Z` / `--null`, `-z` / `--null-data`, `-b` / `--byte-offset`, `-A` / `-B` /
    `-C` context flags, `--color=always`, and any unrecognized flag.
  - Colon-ambiguous paths or match lines with secondary `:<positive-digits>:`
    ambiguity, outputs exceeding 8 MiB or 50,000 lines, non-zero exits (`1` no
    match, `2` error), or non-shrinking output.
- **Known limitations**: Requires `-n` and explicit non-stdin paths; paths
  containing colons fail closed to passthrough.
- **Test coverage**: `tests/unit/search_grep_tests.blood`,
  `tests/unit/cli_tests.blood`, `scripts/test.sh` (piped stdin, `-f -`,
  `/dev/stdin`/`/dev/fd/0`/`/proc/self/fd/0`, `-R`, `GREP_OPTIONS`, colon
  paths, single-file preservation, 60k-line `ulimit -v 262144` budget fallback,
  exit `1` / permission denied), and conformance cases `grep-recursive`,
  `grep-exclude-dir`, `grep-nomatch`, `grep-unusual`,
  `grep-large`, `grep-count`, `grep-error-denied`, `m2-exactly-once`.

### 7. `rg` (ripgrep)

- **Compresses**:
  - Line-numbered (`-n` / `--line-number`) searches with explicit non-stdin/fd
    path operand(s) where filename prefixes are guaranteed:
    - `-H` / `--with-filename` with 1+ verified regular file/directory paths, OR
    - 2+ verified regular file/directory paths, OR
    - A single host-verified directory (`lstat`).
  - Additional allowlisted flags: `-i` / `--ignore-case`, `-S` /
    `--smart-case`, `-s` / `--case-sensitive`, `-F` / `--fixed-strings`,
    `-w` / `--word-regexp`, `-v` / `--invert-match`, `-.` / `--hidden`,
    `--no-ignore`, `--no-ignore-vcs`, `-e <PAT>` / `--regexp[= ]<PAT>`,
    `-g <GLOB>` / `-g<GLOB>` / `--glob[= ]<GLOB>`,
    `-t <TYPE>` / `-t<TYPE>` / `--type[= ]<TYPE>`,
    `-T <TYPE>` / `-T<TYPE>` / `--type-not[= ]<TYPE>`,
    `--max-depth[= ]<N>`, `--no-heading`, `--heading`, `--color=never`, `--`.
  - Requires `RIPGREP_CONFIG_PATH` to be unset or empty.
  - Output format: lossless 1:1 grouping under `<path>:\n  <line>:<text>`
    (also validates `--heading` blocks), verified on host via `lstat`.
- **Passes through unchanged**:
  - ANY stdin/fd-reading invocation: no path operand (`rg pat`), bare `-`
    (before or after `--`), `/dev/stdin`, `/dev/fd/*`, `/proc/*/fd/*`,
    `/dev/tty`, FIFOs or devices, symlinks targeting stdin/fd paths, `-f` /
    `--file*`.
  - Searches without `-n` / `--line-number` or with `-N` / `--no-line-number`,
    or single regular file without `-H`.
  - Non-empty `RIPGREP_CONFIG_PATH`.
  - Machine-readable / summary / context / symlink flags: `--json`, `-0` /
    `--null`, `--null-data`, `--vimgrep`, `-l` / `--files-with-matches`,
    `--files-without-match`, `-L` / `--follow`, `-c` / `--count`,
    `--count-matches`, `--stats`, `-o` / `--only-matching`, `--files`,
    `--type-list`, `--color=always`, `-b` / `--byte-offset`, `-A` / `-B` / `-C`
    context flags, and any unrecognized flag.
  - Colon-ambiguous paths, outputs exceeding 8 MiB or 50,000 lines, non-zero
    exits (`1` no match, `2` error), or non-shrinking output.
- **Known limitations**: Requires `-n` and an explicit path operand (even `.`,
  unlike raw `rg` which defaults to searching `.` when stdin is a TTY); paths
  containing colons fail closed to passthrough.
- **Test coverage**: `tests/unit/search_rg_tests.blood`,
  `tests/unit/cli_tests.blood`, `scripts/test.sh` (piped stdin, `-f -`,
  `/dev/stdin`/`/dev/fd/0`/`/dev/fd/3`/`/proc/self/fd/0`, `RIPGREP_CONFIG_PATH`,
  colon paths, single-file preservation, 60k-line & >9 MiB `ulimit -v 262144`
  budget fallback, exit `1` / permission denied), and conformance cases
  `rg-line-num`, `rg-hidden-glob`, `rg-no-line-num`, `rg-colon-path`,
  `rg-nomatch`, `rg-unusual`, `rg-large`, `rg-json`, `rg-error-denied`,
  `m2-exactly-once`.

### 8. `test <command> [args...]`

- **Behavior**: `btk test <command> [args...]` executes `<command> [args...]`
  directly once with zero shell interpolation, captures `stdout` and `stderr`
  separately, preserves `stderr` verbatim, and preserves the exact child exit
  code. Unlike read-only git/search filters, `btk test` filters `stdout` on
  **both `0` and non-zero normal exit codes** so failing test runs drop passing
  noise while preserving 100% of failure diagnostics, `stderr`, and the failing
  exit code.
- **Compresses** (strictly recognized passing-test line patterns only):
  - Cargo / Rust: `test <name> ... ok`
  - Go verbose (`go test -v`): `[    ]--- PASS: <name> (<dur>)` (retains
    package summaries `ok  pkg ...` and all `FAIL` lines)
  - TAP / Node (`node --test`): `[  ]ok <digits> ...` (never `not ok` or `#`
    diagnostics/directives) and indented `✔ <name>` / `✓ <name>` passing lines
  - Pytest verbose: `<node::id> PASSED` and `<node::id> PASSED [<pct>%]`
  - Jest / Vitest: indented `✓ <name>` / `✔ <name>` passing lines
  - Appends `[btk test: omitted N passing test lines]` at the end of filtered
    `stdout`.
- **Safety guard & passthrough**:
  - Never drops any line containing `FAIL`, `ERROR`, `WARN`, `WARNING`,
    `PANIC`, `not ok` (case-insensitive), or `✖`/`✗`/`✕`/`×`.
  - Falls back to exact original `stdout` when 0 passing lines match
    (unrecognized format), on signaled exit, on ANSI escapes (use `NO_COLOR=1`
    or plain output when running colored test runners), NUL, CR, invalid UTF-8,
    outputs exceeding 8 MiB / 50,000 lines, or non-shrinking output.
- **Error case**: Bare `btk test` (no target command) prints usage to `stderr`
  and exits `2`.
- **Test coverage**: `tests/unit/test_runner_tests.blood`,
  `tests/unit/cli_tests.blood`, `scripts/test.sh`, and conformance cases
  `test-cargo-pass`, `test-pytest-fail`, `test-go-fail`, `test-tap-fail`,
  `test-unrecognized`.

### 9. `bypass`

- **Behavior**: `btk bypass <command> [args...]` unconditionally executes
  `<command>` directly once via inherited `stdin`, `stdout`, and `stderr` with
  zero buffering, zero capture limit, and zero filtering.
- **Error case**: Bare `btk bypass` (no target command) prints usage to
  `stderr` and exits `2`.
- **Test coverage**: `tests/unit/cli_tests.blood`, `scripts/test.sh`, and
  conformance case `bypass-git-status`.

### 10. `rewrite`, `hook`, and `init`

- **`btk rewrite "<command string>"`**:
  - Lexes a single POSIX-like shell command (supporting single quotes, double
    quotes with `\"`/`\\`/`\$`/`\`` escapes, and unquoted backslash escapes) and
    delegates token classification to `btk.cli.parse`.
  - Prepends `btk ` (preserving leading whitespace and all original quoting and
    spacing verbatim) only when the command matches an active BTK filter
    (`git status`, `git diff`, `git log`, `git show`, `git grep -n`, `ls`,
    `find`, `grep -n`, `rg -n` with allowlisted flags).
  - Returns the exact original string unchanged on pipes (`|`, `|&`),
    redirections (`>`, `>>`, `<`, `<<`, `<<<`, `>&`, `<&`, `2>`, `1>`, `&>`,
    `<>`), process substitution (`<(`, `>(`), command substitution (`$(`, `` ` ``
    outside single quotes), active `$` parameter expansions (`$VAR`, `${VAR}`,
    `"$VAR"`), unquoted glob metacharacters (`*`, `?`, `[`), chains/lists/
    subshells/braces/newlines (`&&`, `||`, `;`, `&`, `(`, `)`, `{`, `}`, `\n`,
    `\r`), leading environment assignments, comments, control keywords, shell
    `test`, existing `btk` invocations, unterminated quotes, trailing
    backslashes, or non-filtered commands/flags.
  - Exits `0` with `<command>\n` on `stdout`; bare `btk rewrite` or extra
    arguments exit `2` with usage on `stderr`.
- **`btk hook <claude|codex|antigravity>`**:
  - Reads up to 8 MiB of JSON on `stdin` and always exits `0` without blocking
    the agent (failing closed on invalid/oversized/unmatched input).
  - `claude`: inspects `tool_name == "Bash"` (if present) and
    `tool_input.command`; when rewritten, preserves all other `tool_input`
    fields in `hookSpecificOutput.updatedInput` while omitting
    `permissionDecision` so normal user approval prompts remain intact.
    Emits empty `stdout` when unchanged or invalid.
  - `codex`: inspects `tool_name == "Bash"` (if present) and
    `tool_input.command`; when rewritten, emits `hookSpecificOutput` with
    `permissionDecision: "allow"` and `updatedInput: {"command": "<rewritten>"}`.
    Emits empty `stdout` when unchanged or invalid.
  - `antigravity`: inspects `toolCall.name == "run_command"` (if present) and
    `toolCall.args.command` (or fallback `toolCall.args.CommandLine`); when
    rewritten, emits `{"overwrite":{"<matched_key>":"<rewritten>"}}` (omitting
    `decision`). Emits `{}` when unchanged or invalid.
- **`btk init [--agent claude|codex|antigravity] [-g|--global] [--dry-run] [--uninstall]`**:
  - Project paths (default): `.claude/settings.json`, `.codex/hooks.json`,
    `.agents/hooks.json`.
  - Global paths (`-g`/`--global`): `$HOME/.claude/settings.json`,
    `$CODEX_HOME/hooks.json` (fallback `$HOME/.codex/hooks.json`),
    `$HOME/.gemini/config/hooks.json`.
  - Guided default when `--agent` is omitted: auto-detects project dirs
    (`.claude`, `.codex`, `.agents`) or `PATH` executables (`claude`, `codex`,
    `agy`); prints guided instructions and exits `0` if none are detected.
  - Preserves existing unrelated keys and hooks, matches BTK hook entries
    strictly by matcher (`Bash` / `run_command`), `type: "command"`, and
    command (`btk hook <agent>`), skips duplicate installs (idempotent),
    refuses symlinked config directories/files and non-regular targets, creates
    exclusive `0600` non-clobbering UTC backups
    (`<path>.btk-backup.<YYYYMMDD-HHMMSS>`), replaces config files atomically
    while preserving existing file permissions, and refuses invalid JSON or
    wrong root types with exit `1`.
  - **Codex CLI trust requirement**: Codex skips untrusted non-managed hooks
    until reviewed and trusted via `/hooks`; project-level `.codex/hooks.json`
    hooks load only in trusted projects.
- **Test coverage**: `tests/unit/json_tests.blood`,
  `tests/unit/rewrite_tests.blood`, `tests/unit/hook_tests.blood`,
  `tests/unit/init_tests.blood`, `tests/unit/cli_tests.blood`, `scripts/test.sh`,
  and conformance case `rewrite-hook-init`.
