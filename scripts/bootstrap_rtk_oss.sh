#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Test-only bootstrap for Apache-2.0 rtk-oss (zero BUSL-1.1 rtk-engine code).
# Pinned to stable release v1.4.0 (commit 53db0fe8254ac6589b4c7f8ff8e4d00b880a3a56).
# Never invokes `rtk init` or touches config.
tag="v1.4.0"
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)
        archive="rtk-oss-x86_64-unknown-linux-musl.tar.gz"
        digest="73a40ba6c7a1c4d2dc92f59976dfb043203e52d714d20efc906297a254a7a838"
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

rm -f rtk LICENSE
tar -xzf "$local_archive"
if ! head -n 3 LICENSE | grep -q "Apache License"; then
    echo "Refusing non-Apache rtk archive" >&2
    exit 1
fi
./rtk --version
