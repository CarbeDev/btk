#!/usr/bin/env bash
set -euo pipefail
ORIG_PWD="$(pwd)"
cd "$(dirname "$0")/.."

ROOT="$(pwd)"
TEMPLATE="$ROOT/packaging/homebrew/btk.rb.template"

resolve_path() {
    case "$1" in
        -|/*) printf '%s\n' "$1" ;;
        *) printf '%s\n' "$ORIG_PWD/$1" ;;
    esac
}

usage() {
    cat <<'EOF'
usage:
  scripts/render_homebrew_formula.sh --from-sha256sums <version> <SHA256SUMS> [-o <out_file>]
  scripts/render_homebrew_formula.sh <version> --linux-x86_64 <sha> --linux-aarch64 <sha> --darwin-arm64 <sha> [-o <out_file>]
  scripts/render_homebrew_formula.sh <version> <sha_linux_x86_64> <sha_linux_aarch64> <sha_darwin_arm64> [out_file]

Renders packaging/homebrew/btk.rb.template with verified version and SHA-256 checksums.
Writes to stdout when out_file is omitted or '-'.
EOF
}

validate_sha256() {
    local label="$1" val="$2"
    if ! printf '%s\n' "$val" | grep -Eq '^[0-9a-f]{64}$'; then
        echo "Error: invalid SHA-256 for $label: '$val' (expected 64 lowercase hex characters)" >&2
        exit 2
    fi
}

lookup_sha() {
    local file="$1" archive="$2"
    awk -v target="$archive" '$2 == target || $2 == ("*" target) { print $1; exit }' "$file"
}

VERSION=""
SHA_LINUX_X86_64=""
SHA_LINUX_AARCH64=""
SHA_DARWIN_ARM64=""
CHECKSUMS_FILE=""
OUT_FILE="-"

if [[ $# -eq 0 ]]; then
    usage >&2
    exit 2
fi

POSITIONAL=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --from-sha256sums)
            if [[ $# -lt 3 ]]; then
                echo "Error: --from-sha256sums requires <version> <SHA256SUMS>" >&2
                exit 2
            fi
            VERSION="$2"
            CHECKSUMS_FILE="$3"
            shift 3
            ;;
        --linux-x86_64)
            [[ $# -ge 2 ]] || { echo "Error: --linux-x86_64 requires a SHA-256" >&2; exit 2; }
            SHA_LINUX_X86_64="$2"
            shift 2
            ;;
        --linux-aarch64)
            [[ $# -ge 2 ]] || { echo "Error: --linux-aarch64 requires a SHA-256" >&2; exit 2; }
            SHA_LINUX_AARCH64="$2"
            shift 2
            ;;
        --darwin-arm64)
            [[ $# -ge 2 ]] || { echo "Error: --darwin-arm64 requires a SHA-256" >&2; exit 2; }
            SHA_DARWIN_ARM64="$2"
            shift 2
            ;;
        -o|--output)
            [[ $# -ge 2 ]] || { echo "Error: $1 requires an output path" >&2; exit 2; }
            OUT_FILE="$2"
            shift 2
            ;;
        -*)
            echo "Error: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        *)
            POSITIONAL+=("$1")
            shift
            ;;
    esac
done

if [[ -z "$VERSION" && "${#POSITIONAL[@]}" -ge 1 ]]; then
    VERSION="${POSITIONAL[0]}"
fi

if [[ -n "$CHECKSUMS_FILE" ]]; then
    CHECKSUMS_FILE="$(resolve_path "$CHECKSUMS_FILE")"
    if [[ ! -f "$CHECKSUMS_FILE" ]]; then
        echo "Error: checksums file not found: $CHECKSUMS_FILE" >&2
        exit 1
    fi
    VERSION="${VERSION#v}"
    SHA_LINUX_X86_64="$(lookup_sha "$CHECKSUMS_FILE" "btk-${VERSION}-linux-x86_64.tar.gz")"
    SHA_LINUX_AARCH64="$(lookup_sha "$CHECKSUMS_FILE" "btk-${VERSION}-linux-aarch64.tar.gz")"
    SHA_DARWIN_ARM64="$(lookup_sha "$CHECKSUMS_FILE" "btk-${VERSION}-darwin-arm64.tar.gz")"
elif [[ "${#POSITIONAL[@]}" -ge 4 ]]; then
    SHA_LINUX_X86_64="${POSITIONAL[1]}"
    SHA_LINUX_AARCH64="${POSITIONAL[2]}"
    SHA_DARWIN_ARM64="${POSITIONAL[3]}"
    if [[ "${#POSITIONAL[@]}" -ge 5 ]]; then
        OUT_FILE="${POSITIONAL[4]}"
    fi
    if [[ "${#POSITIONAL[@]}" -gt 5 ]]; then
        echo "Error: too many positional arguments" >&2
        usage >&2
        exit 2
    fi
elif [[ "${#POSITIONAL[@]}" -gt 1 ]]; then
    echo "Error: unexpected positional arguments" >&2
    usage >&2
    exit 2
fi

VERSION="${VERSION#v}"
if [[ -z "$VERSION" ]] || ! printf '%s\n' "$VERSION" | grep -Eq '^[0-9A-Za-z][0-9A-Za-z._-]*$' || printf '%s\n' "$VERSION" | grep -q '\.\.'; then
    echo "Error: invalid version: '$VERSION'" >&2
    exit 2
fi

validate_sha256 "linux-x86_64" "$SHA_LINUX_X86_64"
validate_sha256 "linux-aarch64" "$SHA_LINUX_AARCH64"
validate_sha256 "darwin-arm64" "$SHA_DARWIN_ARM64"

if [[ ! -f "$TEMPLATE" ]]; then
    echo "Error: template not found: $TEMPLATE" >&2
    exit 1
fi

RENDERED="$(sed \
    -e "s|__VERSION__|${VERSION}|g" \
    -e "s|__SHA256_LINUX_X86_64__|${SHA_LINUX_X86_64}|g" \
    -e "s|__SHA256_LINUX_AARCH64__|${SHA_LINUX_AARCH64}|g" \
    -e "s|__SHA256_DARWIN_ARM64__|${SHA_DARWIN_ARM64}|g" \
    "$TEMPLATE")"

if printf '%s\n' "$RENDERED" | grep -Eq '__[A-Z0-9_]+__'; then
    echo "Error: unresolved template placeholder remained in rendered formula" >&2
    exit 1
fi

OUT_FILE="$(resolve_path "$OUT_FILE")"
if [[ "$OUT_FILE" == "-" ]]; then
    printf '%s\n' "$RENDERED"
else
    mkdir -p "$(dirname "$OUT_FILE")"
    printf '%s\n' "$RENDERED" >"$OUT_FILE"
    echo "Rendered Homebrew formula: $OUT_FILE"
fi
