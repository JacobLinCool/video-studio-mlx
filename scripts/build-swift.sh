#!/usr/bin/env bash
# Build the Swift package and colocate mlx.metallib next to the executables.
#
# `swift build` does not produce the Metal library that mlx-swift needs at
# runtime ("Failed to load the default metallib"). The Python mlx wheel ships
# a prebuilt mlx.metallib for the same MLX core version, so we borrow it.
# (Alternative: build with xcodebuild, which bundles it properly.)
set -euo pipefail

cd "$(dirname "$0")/../swift"

CONFIG="${1:-debug}"
swift build -c "$CONFIG"

METALLIB="../.venv/lib/python3.12/site-packages/mlx/lib/mlx.metallib"
if [ ! -f "$METALLIB" ]; then
    echo "warning: $METALLIB not found (run 'uv sync' first); executables may fail to load Metal kernels" >&2
    exit 0
fi
cp "$METALLIB" ".build/$CONFIG/mlx.metallib"
echo "Build complete: swift/.build/$CONFIG/{vsm-server,video-studio-mlx} (+ mlx.metallib)"
