#!/usr/bin/env bash
set -euo pipefail
ORIG_PWD="$(pwd)"
cd "$(dirname "$0")/.."

ROOT="$(pwd)"
OUT_DIR="$ROOT/build/release"
VERSION=""

usage() {
    cat <<'EOF'
usage: scripts/package_release.sh [version] [--out-dir <dir>]

Builds a release binary for the current host, checks Linux ELF portability,
packages btk-<version>-<os>-<arch>.tar.gz (binary, LICENSE, README.md, NOTICE,
licenses/BLOOD-LICENSE.txt), and writes + verifies SHA256SUMS in the output
directory (default: build/release).
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --out-dir)
            if [[ $# -lt 2 ]]; then
                echo "Error: --out-dir requires a directory path" >&2
                exit 2
            fi
            OUT_DIR="$2"
            shift 2
            ;;
        --out-dir=*)
            OUT_DIR="${1#--out-dir=}"
            shift
            ;;
        -*)
            echo "Error: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        *)
            if [[ -n "$VERSION" ]]; then
                echo "Error: unexpected extra argument: $1" >&2
                usage >&2
                exit 2
            fi
            VERSION="$1"
            shift
            ;;
    esac
done

case "$OUT_DIR" in
    /*) ;;
    *) OUT_DIR="$ORIG_PWD/$OUT_DIR" ;;
esac

if [[ -z "$VERSION" ]]; then
    VERSION="$(awk -F'"' '/pub const VERSION_LINE/ { sub(/^btk /, "", $2); sub(/\\n$/, "", $2); print $2; exit }' "$ROOT/src/cli/args.blood")"
fi
VERSION="${VERSION#v}"

if [[ -z "$VERSION" ]] || ! printf '%s\n' "$VERSION" | grep -Eq '^[0-9A-Za-z][0-9A-Za-z._-]*$' || printf '%s\n' "$VERSION" | grep -q '\.\.'; then
    echo "Error: invalid version string: '$VERSION'" >&2
    exit 2
fi

OS_NAME="$(uname -s)"
ARCH_NAME="$(uname -m)"
TARGET=""
STD_INTERP=""
BLOOD_CPU_VAL=""

case "${OS_NAME}-${ARCH_NAME}" in
    Linux-x86_64)
        TARGET="linux-x86_64"
        STD_INTERP="/lib64/ld-linux-x86-64.so.2"
        BLOOD_CPU_VAL="generic"
        ;;
    Linux-aarch64)
        TARGET="linux-aarch64"
        STD_INTERP="/lib/ld-linux-aarch64.so.1"
        BLOOD_CPU_VAL="generic"
        ;;
    Darwin-arm64)
        TARGET="darwin-arm64"
        ;;
    Darwin-x86_64)
        echo "Error: Intel macOS (Darwin-x86_64) is unsupported by the pinned Blood v0.0.28 toolchain" >&2
        exit 1
        ;;
    *)
        echo "Error: unsupported host platform: ${OS_NAME}-${ARCH_NAME}" >&2
        exit 1
        ;;
esac

for req in LICENSE README.md NOTICE licenses/BLOOD-LICENSE.txt; do
    if [[ ! -f "$ROOT/$req" ]]; then
        echo "Error: required release file missing: $req" >&2
        exit 1
    fi
done

scripts/bootstrap.sh
if [[ ! -f "$ROOT/.toolchain/LICENSE" ]] || ! cmp -s "$ROOT/licenses/BLOOD-LICENSE.txt" "$ROOT/.toolchain/LICENSE"; then
    echo "Error: licenses/BLOOD-LICENSE.txt does not match pinned Blood .toolchain/LICENSE" >&2
    exit 1
fi
.toolchain/blood check
.toolchain/blood lint

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

STAGED_BIN="$WORK/btk"
PKG_NAME="btk-${VERSION}-${TARGET}"
STAGE_DIR="$WORK/$PKG_NAME"
mkdir -p "$STAGE_DIR" "$OUT_DIR"

if [[ "$OS_NAME" == "Linux" ]]; then
    if [[ -e /etc/NIXOS ]]; then
        if ! command -v patchelf >/dev/null 2>&1; then
            echo "Error: patchelf is required on NixOS to produce a portable Linux binary (run via nix-shell)" >&2
            exit 1
        fi
        # Clear Nix's -rpath and disable DT_RELR so the packaged binary needs only glibc >= 2.34
        # (e.g. Ubuntu 22.04+) and contains zero /nix/store references.
        NIX_LDFLAGS="-z nopack-relative-relocs" BLOOD_CPU="$BLOOD_CPU_VAL" \
            .toolchain/blood build --release -o "$STAGED_BIN"
    else
        BLOOD_CPU="$BLOOD_CPU_VAL" .toolchain/blood build --release -o "$STAGED_BIN"
    fi
else
    .toolchain/blood build --release -o "$STAGED_BIN"
fi

# Verify the compiled binary reports the exact packaged version.
BUILT_VER="$("$STAGED_BIN" --version | head -n 1)"
if [[ "$BUILT_VER" != "btk $VERSION" ]]; then
    echo "Error: version mismatch: binary reports '$BUILT_VER', expected 'btk $VERSION'" >&2
    exit 1
fi

if [[ "$OS_NAME" == "Linux" ]]; then
    if [[ -e /etc/NIXOS ]]; then
        patchelf --set-interpreter "$STD_INTERP" --remove-rpath "$STAGED_BIN"
        if [[ -n "${NIX_CC:-}" && -f "$NIX_CC/nix-support/dynamic-linker" ]]; then
            nix_loader="$(cat "$NIX_CC/nix-support/dynamic-linker")"
            patched_ver="$("$nix_loader" --library-path "$(dirname "$nix_loader")" "$STAGED_BIN" --version | head -n 1)"
            if [[ "$patched_ver" != "btk $VERSION" ]]; then
                echo "Error: post-patchelf verification failed: got '$patched_ver'" >&2
                exit 1
            fi
        fi
    fi

    if command -v readelf >/dev/null 2>&1; then
        interp_line="$(readelf -l "$STAGED_BIN" | grep 'Requesting program interpreter:' || true)"
        if ! printf '%s\n' "$interp_line" | grep -qF "Requesting program interpreter: ${STD_INTERP}]"; then
            echo "Error: unexpected ELF interpreter: $interp_line (expected $STD_INTERP)" >&2
            exit 1
        fi
        rpath_lines="$(readelf -d "$STAGED_BIN" | grep -E '\((RPATH|RUNPATH)\)' || true)"
        if [[ -n "$rpath_lines" ]]; then
            echo "Error: unexpected RPATH/RUNPATH baked into release binary:" >&2
            printf '%s\n' "$rpath_lines" >&2
            exit 1
        fi
        needed_libs="$(readelf -d "$STAGED_BIN" | awk '/\(NEEDED\)/ { gsub(/^.*\[|\].*$/, ""); print }')"
        if [[ "$needed_libs" != "libc.so.6" ]]; then
            echo "Error: unexpected NEEDED libraries (expected only libc.so.6): $needed_libs" >&2
            exit 1
        fi
        if grep -qao '/nix/store' "$STAGED_BIN"; then
            echo "Error: /nix/store string found in packaged Linux binary" >&2
            exit 1
        fi
        glibc_vers="$(readelf -V "$STAGED_BIN" | awk '/Name: GLIBC_/ { print $3 }' | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
        echo "ELF check PASS: interp=${STD_INTERP} needed=[${needed_libs}] rpath=none glibc=[${glibc_vers}]"
    elif [[ -e /etc/NIXOS ]]; then
        echo "Error: readelf is required on NixOS to verify Linux ELF portability" >&2
        exit 1
    fi
fi

mkdir -p "$STAGE_DIR/licenses"
cp "$STAGED_BIN" "$STAGE_DIR/btk"
cp "$ROOT/LICENSE" "$STAGE_DIR/LICENSE"
cp "$ROOT/README.md" "$STAGE_DIR/README.md"
cp "$ROOT/NOTICE" "$STAGE_DIR/NOTICE"
cp "$ROOT/licenses/BLOOD-LICENSE.txt" "$STAGE_DIR/licenses/BLOOD-LICENSE.txt"
chmod 0755 "$STAGE_DIR/btk"
chmod 0644 "$STAGE_DIR/LICENSE" "$STAGE_DIR/README.md" "$STAGE_DIR/NOTICE" "$STAGE_DIR/licenses/BLOOD-LICENSE.txt"

ARCHIVE_NAME="${PKG_NAME}.tar.gz"
ARCHIVE_PATH="$OUT_DIR/$ARCHIVE_NAME"
CHECKSUM_PATH="$OUT_DIR/SHA256SUMS"

COPYFILE_DISABLE=1 tar -czf "$ARCHIVE_PATH" -C "$WORK" "$PKG_NAME"

if command -v sha256sum >/dev/null 2>&1; then
    (cd "$OUT_DIR" && sha256sum "$ARCHIVE_NAME" > SHA256SUMS && sha256sum -c SHA256SUMS)
else
    (cd "$OUT_DIR" && shasum -a 256 "$ARCHIVE_NAME" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
fi

ARCHIVE_BYTES="$(wc -c <"$ARCHIVE_PATH" | tr -d '[:space:]')"
ARCHIVE_SHA="$(awk '{ print $1; exit }' "$CHECKSUM_PATH")"

echo "Packaged:  $ARCHIVE_PATH ($ARCHIVE_BYTES bytes)"
echo "Checksums: $CHECKSUM_PATH ($ARCHIVE_SHA)"
