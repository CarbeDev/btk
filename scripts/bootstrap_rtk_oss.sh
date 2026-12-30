#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Test-only bootstrap for Apache-2.0 rtk-oss (zero BUSL-1.1 rtk-engine code).
# Pinned to stable release v1.4.0 (commit 53db0fe8254ac6589b4c7f8ff8e4d00b880a3a56).
# Digests verified against official v1.4.0 checksums.txt.
# Never invokes `rtk init` or touches config.
tag="v1.4.0"
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)
        archive="rtk-oss-x86_64-unknown-linux-musl.tar.gz"
        digest="73a40ba6c7a1c4d2dc92f59976dfb043203e52d714d20efc906297a254a7a838"
        ;;
    Linux-aarch64)
        archive="rtk-oss-aarch64-unknown-linux-musl.tar.gz"
        digest="0e36be83aaffe3e7d035547b5c7bd496c27c9b1d0956353ed47fcae39f9f3f08"
        ;;
    Darwin-arm64)
        archive="rtk-oss-aarch64-apple-darwin.tar.gz"
        digest="a8914701b8b7406924b48f2427e819c79fc6e0a56c7f4ef871301cf4fe1b56cc"
        ;;
    *)
        echo "BLOCKED: no pinned rtk-oss archive configured for $(uname -s)-$(uname -m)" >&2
        exit 2
        ;;
esac

mkdir -p .toolchain/rtk-oss
cd .toolchain/rtk-oss

local_archive="${tag}-${archive}"
if [[ ! -f "$local_archive" ]]; then
    curl -fLsS --retry 3 \
        "https://github.com/rtk-ai/rtk/releases/download/$tag/$archive" \
        -o "$local_archive.part"
    mv "$local_archive.part" "$local_archive"
fi

if command -v sha256sum >/dev/null 2>&1; then
    echo "$digest  $local_archive" | sha256sum -c -
else
    echo "$digest  $local_archive" | shasum -a 256 -c -
fi

stage="$(mktemp -d ./stage.XXXXXX)"
trap 'rm -rf "$stage"' EXIT
tar -xzf "$local_archive" -C "$stage"
if [[ ! -f "$stage/LICENSE" ]] || ! head -n 3 "$stage/LICENSE" | grep -q "Apache License"; then
    echo "Refusing non-Apache rtk archive" >&2
    exit 1
fi
if [[ ! -f "$stage/rtk" ]]; then
    echo "Missing rtk binary in archive $local_archive" >&2
    exit 1
fi
chmod +x "$stage/rtk"
rm -f rtk LICENSE
mv "$stage/rtk" ./rtk
mv "$stage/LICENSE" ./LICENSE
RTK_TELEMETRY_DISABLED=1 ./rtk --version
