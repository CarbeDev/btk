---
name: btk
description: Use BTK (Blood Token Killer) to compress noisy CLI output from git (status, diff, log, show, grep), ls, find, grep, rg, and test runners (`btk test`) while preserving exit codes and falling back safely on unsupported flags or data.
---

# Using BTK (Blood Token Killer)

Wrap supported read-only inspection commands (or test runs via `btk test`) with
`btk` to reduce stdout noise in your context window without silent truncation
or background history storage.

## Commands That Compress

Use these forms so BTK's filters engage:

- **Git**:
  - `btk git status` (supports `-C <dir>`, `--no-pager`, pathspecs)
  - `btk git diff` / `btk git diff --cached` (supports refs, pathspecs, `-U<n>`, `-w`)
  - `btk git log -n 20` (always pass `-n N` to bound history)
  - `btk git show HEAD` / `btk git show <rev> -- <paths>` (standard commit + unified diff)
  - `btk git grep -n pattern` / `btk git grep -n pattern -- <paths>` (always include `-n`)
- **Filesystem**:
  - `btk ls -la` / `btk ls -l <dir>` / `btk ls -lh <dir>` / `btk ls -lF <dir>`
  - `btk find . -type f` (supports read-only predicates: `-maxdepth`, `-mindepth`, `-type f|d|l`, `-name`, `-iname`, `-path`, `-ipath`, `!`, `-a`, `-o`, `(`, `)`)
- **Search** (always include `-n` **and** an explicit path operand):
  - `btk rg -n pattern dir` (supports `--hidden`/`-.`, `--no-ignore`, `--no-ignore-vcs`, `-s`, `-g`/`-t`/`-T`, `--max-depth`, `-H`)
  - `btk grep -rn pattern dir` (supports `--exclude-dir`, `--exclude`, `--include`, `-I`, `--binary-files=without-match`, `-H`)
- **Test runners** (use plain output / `NO_COLOR=1` when runners emit ANSI escapes):
  - `NO_COLOR=1 btk test cargo test`
  - `btk test go test -v ./...`
  - `btk test pytest -v --color=no`
  - `NO_COLOR=1 btk test node --test` / `NO_COLOR=1 btk test npm test`
  - Filters passing-test lines on both exit `0` and failing non-zero exits while preserving 100% of failure output, warnings, summaries, `stderr`, and the exact exit code.

## When Output Passes Through Unchanged

BTK fails closed and emits exact original output (never re-executing the
command) when:

- Running any other command without `btk test` (e.g. `cat`, `git commit`, `cargo build`).
- Piping stdin into `grep`/`rg` or omitting `-n` / omitting an explicit path
  operand (e.g. `btk rg pattern` passes through; use `btk rg -n pattern .`).
- Using machine-readable or custom-format flags (`git status --porcelain`,
  `git diff --name-only`/`--stat`, `git log --oneline`/`--format=...`,
  `git show --stat`/`--name-only`/`--format=...`, `git show HEAD:file`,
  merge `git show` with `diff --cc`, `git grep` without `-n` or with `<rev>`
  prefix / `-h`/`-c`/`-l`, `rg --json`, `find ... -print0`,
  `ls -i`/`-R`/`-S`/`-t`, `grep -c`/`-l`/`-A`/`-B`/`-C`).
- Running `find` side-effect actions (`-exec`, `-delete`, etc.).
- A read-only command exits non-zero, or any command emits ANSI escapes / CRLF /
  binary / non-UTF-8 bytes, exceeds the 8 MiB / 50,000-line filter budget,
  matches 0 passing-test lines under `btk test`, or would not shrink.

## When to Use `btk bypass`

Run `btk bypass <cmd> [args...]` (or call `<cmd>` directly) for:

- **Interactive commands**, TUIs, or pagers.
- **Exact raw metadata/text you must inspect or parse verbatim**, such as:
  - Full `git log` / `git show` commit bodies, full 40-char SHAs, or author emails (`btk git log` and `btk git show` summarize multi-line bodies behind `(+N body lines)`).
  - `ls -la` permissions, owner, group, or modification timestamps (`btk ls -l` keeps only `<type> <size> <name>`).
  - Exact unified patches to feed into `git apply` / `patch` (`btk git diff` and `btk git show` collapse non-adjacent unchanged context).
- **Very large outputs** that could exceed BTK's 128 MiB per-stream capture
  limit (exceeding 128 MiB on a captured command terminates the child and exits
  `125`).

## Exit Codes & Streams

- `stdout` and `stderr` are always kept separate; wrapper errors go to `stderr`.
- Normal exit codes pass through unchanged (e.g. `grep`/`rg`/`git grep` exit
  `1` on no match, `git` exit `128` on errors, `btk test` preserves test
  runner failure codes like `1` or `101`).
- Signaled children exit with `128 + signal`; missing executable exits `127`;
  usage errors exit `2`; capture/process errors exit `125`.

## Optional Hook Integration (`btk init`, `btk hook`, `btk rewrite`)

To enable automatic, fail-closed `PreToolUse` command rewriting in supported
agents (opt-in; never modified automatically during installation):

- Preview, install, or remove hooks with
  `btk init [--agent claude|codex|antigravity] [-g|--global] [--dry-run] [--uninstall]`
  (project scope by default, `-g` for user-global; idempotent; writes
  timestamped `0600` backups before modifying existing JSON configs). For Codex
  CLI, Codex skips untrusted non-managed hooks until reviewed via `/hooks`, and
  project hooks (`.codex/hooks.json`) load only in trusted projects.
- Test how a command will be handled with `btk rewrite "<command>"` (only
  single simple commands matching an active filter are rewritten; pipes,
  redirections, process/command substitution, `$VAR` expansions, unquoted
  globs, chains, heredocs, env-assignment prefixes, and unsupported flags
  remain unchanged).
- Built-in hook handler `btk hook <claude|codex|antigravity>` reads bounded
  JSON (up to 8 MiB) on `stdin` and always fails closed with exit `0` on
  unchanged or invalid payloads (Claude omits `permissionDecision`; Antigravity
  omits `decision`).
