#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/bootstrap.sh
mkdir -p build
.toolchain/blood check
.toolchain/blood lint
.toolchain/blood build -o build/btk
