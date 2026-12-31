#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$(pwd)"

if [[ ! -x "$ROOT/build/btk" ]]; then
    scripts/build.sh
fi

if [[ ! -x "$ROOT/.toolchain/rtk-oss/rtk" ]]; then
    # Best-effort bootstrap for pinned Apache-2.0 rtk-oss; bench.py reports BLOCKED if unavailable.
    scripts/bootstrap_rtk_oss.sh || true
fi

export PYTHONDONTWRITEBYTECODE=1
unset BTK_NO_STATS BTK_NO_REWRITE
export TIKTOKEN_CACHE_DIR="$ROOT/.toolchain/tiktoken-cache"
mkdir -p "$TIKTOKEN_CACHE_DIR"

resolve_python() {
    if [[ -n "${BTK_BENCH_PYTHON:-}" && -x "${BTK_BENCH_PYTHON}" ]]; then
        echo "$BTK_BENCH_PYTHON"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1 && python3 -c "import tiktoken" >/dev/null 2>&1; then
        command -v python3
        return 0
    fi
    local venv_py="$ROOT/.toolchain/bench-venv/bin/python3"
    if [[ -x "$venv_py" ]] && "$venv_py" -c "import tiktoken" >/dev/null 2>&1; then
        echo "$venv_py"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        if python3 -m venv "$ROOT/.toolchain/bench-venv" >/dev/null 2>&1; then
            if "$venv_py" -m pip install --quiet --disable-pip-version-check "tiktoken==0.12.0" >/dev/null 2>&1; then
                echo "$venv_py"
                return 0
            fi
        fi
        # Fall back to system python3; bench.py will disclose tiktoken as unavailable.
        command -v python3
        return 0
    fi
    echo "ERROR: python3 is required to run scripts/bench.sh (on NixOS, run via nix-shell --run scripts/bench.sh)" >&2
    return 1
}

PYTHON_BIN="$(resolve_python)"
exec "$PYTHON_BIN" "$ROOT/scripts/bench.py" "$@"
