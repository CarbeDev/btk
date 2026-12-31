# Installing BTK

## Platform Support Status

| Platform | Target name | Status | Notes |
| --- | --- | --- | --- |
| Linux `x86_64` (glibc) | `linux-x86_64` | **Validated (CI + benchmarks)** | Build, full test suite (unit, CLI, 3-way conformance), and release packaging passed in GitHub Actions CI (`ubuntu-24.04`, [release run 52799831680](https://github.com/CarbeDev/btk/actions/runs/52799831680)); build and full test suite also passed in [PR #6 run 52773029881](https://github.com/CarbeDev/btk/actions/runs/52773029881), and benchmarks were measured locally on NixOS `x86_64`. |
| Linux `aarch64` (glibc) | `linux-aarch64` | **Validated (CI)** | Build, full test suite (unit, CLI, 3-way conformance), and release packaging passed in GitHub Actions CI (`ubuntu-24.04-arm`, [release run 52799831680](https://github.com/CarbeDev/btk/actions/runs/52799831680)). Benchmarks were measured on Linux `x86_64` only. |
| macOS Apple Silicon (`arm64`) | `darwin-arm64` | **Validated (CI)** | Build, full test suite (unit, CLI, 3-way conformance), and release packaging passed in GitHub Actions CI (`macos-15`, [release run 52799831680](https://github.com/CarbeDev/btk/actions/runs/52799831680)); build and full test suite also passed in [PR #6 run 52773029881](https://github.com/CarbeDev/btk/actions/runs/52773029881). Benchmarks were measured on Linux `x86_64` only; `ls -l` entries with `@` extended attributes safely pass through unchanged. |
| Intel macOS (`x86_64`) | — | **Unsupported** | Pinned Blood v0.0.28 provides no `macos-x86_64` toolchain archive. |
| Windows / musl Linux | — | **Unsupported** | Not targeted or tested. |

### Linux Runtime Requirements (Prebuilt Binaries)

Prebuilt `linux-x86_64` binaries are dynamically linked solely against
`libc.so.6` using the standard system loader (`/lib64/ld-linux-x86-64.so.2`)
with no RPATH/RUNPATH and baseline `BLOOD_CPU=generic` code generation (no AVX2
required):

- Binaries packaged with `scripts/package_release.sh` on NixOS (built with
  `-z nopack-relative-relocs`) require **glibc >= 2.34** (e.g. Ubuntu 22.04+,
  Debian 12+, Fedora 35+, RHEL/Rocky/Alma 9+, Arch Linux).
- Binaries built with default Blood v0.0.28 linker flags on glibc >= 2.36 hosts
  (such as GitHub Actions `ubuntu-24.04`) include `GLIBC_ABI_DT_RELR` and
  require **glibc >= 2.36** (e.g. Ubuntu 24.04+, Debian 12+, Fedora 37+, Arch
  Linux).

## Option 1: Install from GitHub Release Artifacts

Prebuilt archives (`btk-0.4.0-linux-x86_64.tar.gz`,
`btk-0.4.0-linux-aarch64.tar.gz`, `btk-0.4.0-darwin-arm64.tar.gz`) and
`SHA256SUMS` are published on the
[v0.4.0 GitHub Release](https://github.com/CarbeDev/btk/releases/tag/v0.4.0).

1. Download the tarball for your platform and `SHA256SUMS`:

   ```sh
   VERSION="0.4.0"
   TARGET="linux-x86_64"   # or: linux-aarch64, darwin-arm64
   BASE="https://github.com/CarbeDev/btk/releases/download/v${VERSION}"

   curl -fLO "${BASE}/btk-${VERSION}-${TARGET}.tar.gz"
   curl -fLO "${BASE}/SHA256SUMS"
   ```

2. Verify the SHA-256 checksum before extracting:

   ```sh
   # Linux:
   grep "btk-${VERSION}-${TARGET}.tar.gz" SHA256SUMS | sha256sum -c -

   # macOS:
   grep "btk-${VERSION}-${TARGET}.tar.gz" SHA256SUMS | shasum -a 256 -c -
   ```

3. Extract and install `btk` into a directory on your `PATH`:

   ```sh
   tar -xzf "btk-${VERSION}-${TARGET}.tar.gz"
   install -d "${HOME}/.local/bin"
   install -m 0755 "btk-${VERSION}-${TARGET}/btk" "${HOME}/.local/bin/btk"
   ```

   (Or install system-wide with `sudo install -m 0755 ... /usr/local/bin/btk`.)

4. Verify the installation:

   ```sh
   btk --version
   btk --help
   ```

## Option 2: Install via Homebrew

Install directly from the `CarbeDev/homebrew-tap` tap:

```sh
brew install carbedev/tap/btk
btk --version
```

Or tap first and install:

```sh
brew tap carbedev/tap
brew install btk
btk --version
```

Supported Homebrew platforms match the table above: Linux `x86_64`, Linux
`aarch64`, and Apple Silicon macOS (`darwin-arm64`) are CI-validated; Intel
macOS (`x86_64`) is unsupported. The formula template lives in
[packaging/homebrew/btk.rb.template](../packaging/homebrew/btk.rb.template) and
is rendered via
[scripts/render_homebrew_formula.sh](../scripts/render_homebrew_formula.sh).

## Option 3: Build from Source

### Prerequisites

- **All hosts**: Bash (3.2+ on macOS, 4+ on Linux), `curl`, `tar`, SHA-256
  checksum utility (`sha256sum` or `shasum`), and Clang 16+ with native linker:
  - **Linux**: `clang` (16+), `lld`, and standard C development headers (`libc`).
  - **macOS (Apple Silicon only)**: Xcode Command Line Tools (`xcode-select --install`).
- **Running the test and validation suites** additionally requires `git`,
  `rg` (ripgrep), `cmp`, `awk`, and `python3` (plus `tiktoken` for reference
  token counts in `scripts/bench.sh`, never required by the `btk` binary).
- **NixOS**: `shell.nix` supplies Clang, LLD, `patchelf`, `ripgrep`, GNU `time`,
  and harness-only `python3` + `tiktoken`.

### Build Commands

On **NixOS** (requires a configured `<nixpkgs>`):

```sh
nix-shell --run scripts/build.sh
nix-shell --run scripts/test.sh
```

On **other glibc Linux hosts** or **Apple Silicon macOS**:

```sh
scripts/build.sh
scripts/test.sh
```

The first build downloads pinned Blood v0.0.28 into gitignored `.toolchain/`,
verifies its SHA-256 digest before extraction, runs `blood check` and
`blood lint`, and writes the standalone executable to `build/btk`.

Install the locally built binary:

```sh
install -d "${HOME}/.local/bin"
install -m 0755 build/btk "${HOME}/.local/bin/btk"
```

> [!TIP]
> On NixOS, `build/btk` is linked against your local Nix store loader so it
> runs directly on NixOS. To build a portable Linux release tarball with the
> standard `/lib64/ld-linux-x86-64.so.2` loader and checksums, run
> `nix-shell --run scripts/package_release.sh`.

## Optional: Configure Agent Hooks (`btk init`)

> [!IMPORTANT]
> Installing BTK (via GitHub Releases, Homebrew, or source) **never modifies
> any AI coding agent configuration files** (`~/.claude`, `~/.codex`,
> `~/.gemini`, or project hook files). Hook integration is strictly opt-in via
> `btk init`.

Preview or install BTK's `PreToolUse` hook for Claude Code, Codex CLI, or
Antigravity:

```sh
# Preview without creating directories or modifying files
btk init --agent claude --dry-run

# Project-scoped setup (default)
btk init --agent claude        # .claude/settings.json
btk init --agent codex         # .codex/hooks.json
btk init --agent antigravity   # .agents/hooks.json

# User-global setup (-g / --global)
btk init --agent claude -g       # ~/.claude/settings.json
btk init --agent codex -g        # $CODEX_HOME/hooks.json or ~/.codex/hooks.json
btk init --agent antigravity -g  # ~/.gemini/config/hooks.json

# Auto-detect installed agents in project directories or on PATH
btk init

# Remove only BTK's hook entry (leaving other settings and hooks intact)
btk init --agent claude --uninstall
```

When updating an existing JSON config file, `btk init` is idempotent (skipping
duplicate installs), writes a timestamped `0600` backup
(`<path>.btk-backup.<YYYYMMDD-HHMMSS>`) before modifying the file, preserves
unrelated settings and hooks, and refuses to touch symlinks or files with
invalid JSON. Installed hooks invoke `btk hook claude|codex|antigravity`
(Claude omits `permissionDecision`; Antigravity omits `decision`), and you can
preview how any single command is rewritten with `btk rewrite "<command>"`
(pipes, redirections, process/command substitution, `$VAR` expansions, unquoted
globs, chains, heredocs, and leading env assignments stay unchanged). For Codex
CLI, Codex skips untrusted non-managed hooks until you review and trust them
via `/hooks`, and project-level hooks (`.codex/hooks.json`) load only in
trusted projects.
