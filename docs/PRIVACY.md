# BTK Privacy & Local Stats

BTK records lightweight, **local-only** compression statistics so you can run
`btk stats` to inspect how much noisy output BTK filtered over time. BTK never
sends telemetry over the network and never stores command output or full
argument history.

## What is stored

For each `btk <command>` invocation that executes a target command (filtered
commands, filter fallbacks, direct passthrough, and `btk bypass`), BTK appends
one compact JSONL record (always under 512 bytes):

```json
{"v":1,"ts":"2026-12-31T15:55:57Z","filter":"git-diff","shape":"git diff --cached <arg>","outcome":"filtered","raw_bytes":4820,"emitted_bytes":1140,"raw_tokens":1205,"emitted_tokens":285,"exit":0,"duration_ms":6}
```

Fields:

- `v`: record schema version (`1`).
- `ts`: UTC timestamp in RFC 3339 whole-second precision (`YYYY-MM-DDTHH:MM:SSZ`).
- `filter`: canonical filter or execution family (`git-status`, `git-diff`,
  `git-log`, `git-show`, `git-grep`, `ls`, `find`, `grep`, `rg`, `test`,
  `passthrough`, or `bypass`).
- `shape`: sanitized command shape built strictly from explicit per-family
  allowlists of known command/subcommand and safe flag names, with all flag
  values (`<val>`), paths, patterns, URLs, and positional arguments (`<arg>`)
  stripped. Any unknown flag, unrecognized short flag, non-allowlisted command,
  or ambiguous token drops the shape down to the `filter` id only.
- `outcome`: `filtered`, `passthrough`, or `fallback`.
- `reason` (optional, fallback only): coarse category such as `non_zero_exit`,
  `empty_output`, `unsupported_format`, `output_too_large`, `output_expanded`,
  `binary_or_control`, `invalid_utf8`, `host_verify_failed`, or `capture_error`.
- `raw_bytes` / `emitted_bytes`: total `stdout + stderr` bytes captured from
  the child and emitted to the caller (`0` for unbuffered direct passthrough
  and `btk bypass`).
- `raw_tokens` / `emitted_tokens`: byte-based approximation `ceil(bytes / 4)`
  (not a model-specific tokenizer).
- `exit`: child exit code (`0`–`255`).
- `duration_ms`: wall duration in milliseconds.

## What is NEVER stored

- Never stores `stdout` or `stderr` output.
- Never stores full `argv`, flag values, search patterns, file paths, branch
  names, commit messages, URLs, credentials, tokens, or environment variables.
- Never records `btk rewrite`, `btk hook`, `btk init`, `btk stats`, `--help`,
  `--version`, or CLI usage errors.

## Where it is stored & safety bounds

- Directory: `${XDG_DATA_HOME:-$HOME/.local/share}/btk/` (created `0700`).
  Per the XDG Base Directory Specification, relative `XDG_DATA_HOME`,
  `XDG_CONFIG_HOME`, or `HOME` paths are ignored (falling back only to an
  absolute `HOME`). If neither is a valid absolute path, recording is silently
  disabled.
- Files: `stats.jsonl` (active), `stats.jsonl.1` (single rotated archive), and
  `stats.lock` (advisory lock file inside the same stats directory), created
  `0600`.
- Bounded size: the size check, rotation decision, and append are serialized
  under a non-blocking exclusive `flock` on `stats.lock` (with a short bounded
  retry so commands never block indefinitely). Before appending a record that
  would exceed **5 MiB** (`5,242,880` bytes), BTK rotates `stats.jsonl` to
  `stats.jsonl.1`, strictly bounding storage to **<= 10 MiB** total even under
  concurrent writers. If the lock cannot be acquired promptly or rotation
  cannot safely reclaim space (for example, `stats.jsonl.1` is a symlink or
  rename fails), BTK skips recording rather than blocking or appending past the
  5 MiB bound.
- Concurrency & non-blocking open: every record is `< 512` bytes (below POSIX
  `PIPE_BUF`) and appended with `O_APPEND | O_NONBLOCK | O_NOFOLLOW` in a
  single `write(2)` call after verifying `fstat` reports a regular file, so
  FIFOs, devices, sockets, directories, and symlinks never hang or get
  followed.
- Symlink refusal: BTK checks `lstat` on the stats directory and stats files,
  opens `stats.lock` and `stats.jsonl` with `O_NONBLOCK | O_NOFOLLOW`, and
  verifies resolved canonical paths in `btk stats --reset`. If any stats path
  is non-absolute, a symlink, or a non-regular file, recording is skipped
  silently and `btk stats` / `btk stats --reset` refuse to follow or delete it.
- Non-interference: recording runs only after command output is emitted,
  temporarily ignores `SIGXFSZ` and `SIGPIPE` around the stats write (restoring
  prior dispositions immediately, never changing signal behavior seen by the
  child), and silently swallows any storage failure (`EFBIG`, `ulimit -f 0`,
  permissions, disk full, read-only filesystem, invalid config) without ever
  altering command `stdout`, `stderr`, or exit code.

## How to disable recording

1. **Per session / environment variable**:
   ```sh
   export BTK_NO_STATS=1
   ```
2. **Persistent config file** (`${XDG_CONFIG_HOME:-$HOME/.config}/btk/config`):
   ```ini
   # Disable local BTK stats recording
   stats = false
   ```
   Supported values are `true`/`false` (`1`/`0`, `yes`/`no`, `on`/`off`), with
   blank lines and `#` comments allowed. A missing config file means recording
   is enabled. An invalid, unreadable, oversized (> 4 KiB), or symlinked config
   file fails safe by disabling recording without affecting any command.

## How to bypass hook rewriting per session

To disable automatic command rewriting for benchmarks or debugging without
editing agent hook configs or system files:

```sh
export BTK_NO_REWRITE=1
```

When `BTK_NO_REWRITE=1` is set, `btk rewrite` and
`btk hook <claude|codex|antigravity>` return commands unchanged. Explicit
`btk <command>` invocations continue filtering normally.

## How to inspect and delete stats

```sh
btk stats                   # human summary (all recorded history)
btk stats --since 24h       # last 24 hours (also 7d, 30d, 15m, 2w, YYYY-MM-DD)
btk stats --json            # machine-readable JSON
btk stats --reset           # delete stats.jsonl and stats.jsonl.1 only
```

`btk stats --reset` removes only regular `stats.jsonl` and `stats.jsonl.1`
files inside `${XDG_DATA_HOME:-$HOME/.local/share}/btk/` and never deletes any
other file or follows symlinks.
