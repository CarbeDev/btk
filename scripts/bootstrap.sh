#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=0.0.28
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) platform=linux-x86_64; digest=6722f48ec0407017595c0539682077132385607710f1657e3766884a6483365b ;;
    Linux-aarch64) platform=linux-arm64; digest=657610f36a2c0b04148a651f2f1308f58ef304e11f2991a4b7e0ad2207db1bce ;;
    Darwin-arm64) platform=macos-arm64; digest=67037f4b13d6e8eacfd9f320dac2a02f9f6fe393263bed06d02ba281db2d9ee1 ;;
    *) echo "Unsupported host" >&2; exit 1 ;;
esac
mkdir -p .toolchain
cd .toolchain
archive=blood-$version-$platform.tar.gz
if [[ ! -f $archive ]]; then
    curl -fLsS --retry 3 "https://github.com/anomalyco/blood/releases/download/v$version/$archive" -o "$archive.part"
    mv "$archive.part" "$archive"
fi
# Digests from v0.0.28 SHA256SUMS.txt, checked before extraction.
if command -v sha256sum >/dev/null; then
    echo "$digest  $archive" | sha256sum -c -
else
    echo "$digest  $archive" | shasum -a 256 -c -
fi
tar xzf "$archive"
if [[ -e /etc/NIXOS ]]; then
    loader=$(cat "$NIX_CC/nix-support/dynamic-linker")
    for tool in blood blood-dev; do
        patchelf --set-interpreter "$loader" "$tool"
    done
fi
./blood --version
