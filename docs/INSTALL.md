# Installing BTK

## Platform Support Status

| Platform | Target name | Status | Notes |
| --- | --- | --- | --- |
| Linux `x86_64` (glibc) | `linux-x86_64` | **Validated** | Built, unit-tested, black-box CLI tested, 3-way conformance tested, benchmarked, and portable-binary smoke-tested. |
| Linux `aarch64` (glibc) | `linux-aarch64` | **Prepared — NOT validated** | Build/bootstrap digests and packaging target exist, but have never been executed on arm64 Linux hardware. |
| macOS Apple Silicon (`arm64`) | `darwin-arm64` | **Prepared — NOT validated** | Build/bootstrap digests and BSD userland support exist, but hardware validation on macOS has been deferred. |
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

> [!NOTE]
> Release artifacts become available once the repository is public and a tagged
> `v*` release is published (see [RELEASING.md](RELEASING.md)).

1. Download the tarball for your platform and `SHA256SUMS` from the GitHub
   Release page (`https://github.com/CarbeDev/btk/releases`):

   ```sh
   VERSION="0.1.0"
   TARGET="linux-x86_64"   # or: linux-aarch64, darwin-arm64 (unvalidated)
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

## Option 2: Install via Homebrew (Once a Tap Exists)

> [!NOTE]
> No Homebrew tap repository has been created yet while BTK is private. The
> formula template lives in
> [packaging/homebrew/btk.rb.template](../packaging/homebrew/btk.rb.template)
> and is rendered at release time via
> [scripts/render_homebrew_formula.sh](../scripts/render_homebrew_formula.sh).

Once the `CarbeDev/homebrew-tap` repository is published:

```sh
brew tap CarbeDev/tap
brew install btk
btk --version
```

Or in one command:

```sh
brew install CarbeDev/tap/btk
```

Supported Homebrew platforms will match the table above (Linux `x86_64`
validated; Apple Silicon macOS and Linux `aarch64` unvalidated; Intel macOS
unsupported).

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

On **other glibc Linux hosts** or **Apple Silicon macOS** (unvalidated):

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
