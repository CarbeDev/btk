#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Test-only bootstrap for Apache-2.0 rtk-oss (zero BUSL-1.1 rtk-engine code).
# Pinned to develop commit 71ee8894753c3069f1d7170af8018e20cae2e998 (release tag
# dev-1.4.1-rc.741, version 0.49.0). Never invokes `rtk init` or touches config.
tag="dev-1.4.1-rc.741"
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)
        archive="rtk-oss-x86_64-unknown-linux-musl.tar.gz"
        digest="4e109214aed2561c625d89bb255c681f56088a938169da4198a7e8e8fe377066"
        ;;
    *)
        echo "BLOCKED: no pinned rtk-oss archive configured for $(uname -s)-$(uname -m)" >&2
        exit 2
        ;;
esac

mkdir -p .toolchain/rtk-oss
cd .toolchain/rtk-oss

if [[ ! -f "$archive" ]]; then
    curl -fLsS --retry 3 \
        "https://github.com/rtk-ai/rtk/releases/download/$tag/$archive" \
        -o "$archive.part"
    mv "$archive.part" "$archive"
fi

if command -v sha256sum >/dev/null 2>&1; then
    echo "$digest  $archive" | sha256sum -c -
else
    echo "$digest  $archive" | shasum -a 256 -c -
fi

tar -xzf "$archive"
if ! head -n 3 LICENSE | grep -q "Apache License"; then
    echo "Refusing non-Apache rtk archive" >&2
    exit 1
fi
./rtk --version
