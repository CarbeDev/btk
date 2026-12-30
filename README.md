# BTK — Blood Token Killer

**Less noise. More context.**

BTK is Kevin Carbeti’s independent, Apache-2.0 command-line project written in Blood.
M0 establishes whether a native wrapper can run a command once and preserve its
arguments, output streams and exit code. It passes output through unchanged.
There are no filters, history, savings estimates or RTK runtime dependencies.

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

The test command rebuilds first. The initial build downloads Blood v0.0.28
from GitHub. Each build verifies and extracts the cached archive in
`.toolchain/`. Blood maintains its own user cache outside the checkout.

## Run

```sh
build/btk printf '%s\n' 'two words; echo INJECTED'
```

The first argument is always the executable. Quote arguments for your own
shell. BTK passes them directly to the program. Shell builtins require an
explicit shell. Missing command input returns 2, a missing executable 127,
and other process errors or unknown status 125. A signaled child yields
128 plus its signal number. BTK does not relay signals sent solely to its PID.

Verified locally on NixOS x86_64. Linux arm64 and macOS arm64 are untested
here. See [architecture](docs/ARCHITECTURE.md) for evidence and limits.
