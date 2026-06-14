#!/usr/bin/env bash
# Set up vendor/mlx-audio-swift from the maintained fork branch.
#
# The branch JacobLinCool/mlx-audio-swift#omnivoice is upstream main plus
# clean commits: a Qwen3 backbone rebase (mlx-swift-lm based, embeddings-level
# API), the OmniVoice model (rebuilt and cleaned from PR #147, verified
# against the Python mlx-audio reference), duration handling, recursive
# ModelUtils snapshot validation, and the HiggsAudioV2 semantic encode path
# (voice cloning).
# Known-good revision: f78dc0c (2026-06-13).
set -euo pipefail

cd "$(dirname "$0")/.."

if [ -d vendor/mlx-audio-swift ]; then
    echo "vendor/mlx-audio-swift already exists; remove it first to recreate." >&2
    exit 1
fi

mkdir -p vendor
git clone --branch omnivoice https://github.com/JacobLinCool/mlx-audio-swift.git vendor/mlx-audio-swift
git -C vendor/mlx-audio-swift remote add upstream https://github.com/Blaizzy/mlx-audio-swift.git
echo "vendor/mlx-audio-swift ready (JacobLinCool fork, branch omnivoice)."
