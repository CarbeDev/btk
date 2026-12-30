---
name: btk
description: Use BTK (Blood Token Killer) to compress noisy CLI output from git, ls, find, grep, and rg while preserving exit codes and falling back safely on unsupported flags or data.
---

# Using BTK (Blood Token Killer)

Wrap supported read-only inspection commands with `btk` to reduce stdout noise
in your context window without silent truncation or background history storage.

## Commands That Compress

Use these forms so BTK's filters engage:

- **Git**:
  - `btk git status` (supports `-C <dir>`, `--no-pager`, pathspecs)
  - `btk git diff` / `btk git diff --cached` (supports refs, pathspecs, `-U<n>`, `-w`)
  - `btk git log -n 20` (always pass `-n N` to bound history)
- **Filesystem**:
  - `btk ls -la` / `btk ls -l <dir>` / `btk ls -lh <dir>` / `btk ls -lF <dir>`
  - `btk find . -type f` (supports read-only predicates: `-maxdepth`, `-mindepth`, `-type f|d|l`, `-name`, `-iname`, `-path`, `-ipath`, `!`, `-a`, `-o`, `(`, `)`)
- **Search** (always include `-n` **and** an explicit path operand):
  - `btk rg -n pattern dir` (or `btk rg -nH pattern file`)
  - `btk grep -rn pattern dir` (or `btk grep -nH pattern file`)

## When Output Passes Through Unchanged

BTK fails closed and emits exact original output (never re-executing the
command) when:

- Running any other command (e.g. `cargo`, `pytest`, `npm`, `git show`).
- Piping stdin into `grep`/`rg` or omitting `-n` / omitting an explicit path
  operand (e.g. `btk rg pattern` passes through; use `btk rg -n pattern .`).
- Using machine-readable or custom-format flags (`git status --porcelain`,
  `git diff --name-only`/`--stat`, `git log --oneline`/`--format=...`,
  `rg --json`, `find ... -print0`, `ls -i`/`-R`/`-S`/`-t`, `grep -c`/`-l`/`-A`/`-B`/`-C`).
- Running `find` side-effect actions (`-exec`, `-delete`, etc.).
- A command exits non-zero, emits ANSI escapes / CRLF / binary / non-UTF-8
  bytes, exceeds the M2 filter budget (8 MiB or 50,000 lines), or would not
  shrink.

## When to Use `btk bypass`

Run `btk bypass <cmd> [args...]` (or call `<cmd>` directly) for:

- **Interactive commands**, TUIs, or pagers.
- **Exact raw metadata/text you must inspect or parse verbatim**, such as:
  - Full `git log` commit bodies, full 40-char SHAs, or author emails (`btk git log` summarizes multi-line bodies behind `(+N body lines)`).
  - `ls -la` permissions, owner, group, or modification timestamps (`btk ls -l` keeps only `<type> <size> <name>`).
  - Exact unified patches to feed into `git apply` / `patch` (`btk git diff` collapses non-adjacent unchanged context).
- **Very large outputs** that could exceed BTK's 128 MiB per-stream capture
  limit (exceeding 128 MiB on a captured command terminates the child and exits
  `125`).

## Exit Codes & Streams

- `stdout` and `stderr` are always kept separate; wrapper errors go to `stderr`.
- Normal exit codes pass through unchanged (e.g. `grep`/`rg` exit `1` on no
  match, `git` exit `128` on errors).
- Signaled children exit with `128 + signal`; missing executable exits `127`;
  usage errors exit `2`; capture/process errors exit `125`.
