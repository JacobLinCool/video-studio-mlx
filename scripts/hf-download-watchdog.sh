#!/usr/bin/env bash
# Download HF repos with a progress watchdog: if the cache stops growing for
# STALL_SECS, kill and restart (hf resumes from where it left off).
# Usage: hf-download-watchdog.sh <repo> [repo...]
set -uo pipefail

cd "$(dirname "$0")/.."
HF=.venv/bin/hf
STALL_SECS=30
export HF_HUB_ENABLE_HF_TRANSFER=1

cache_dir_for() {
    echo "$HOME/.cache/huggingface/hub/models--${1//\//--}"
}

for repo in "$@"; do
    dir=$(cache_dir_for "$repo")
    echo "[watchdog] downloading $repo"
    while true; do
        "$HF" download "$repo" >/dev/null 2>&1 &
        pid=$!
        last=$(du -sk "$dir" 2>/dev/null | cut -f1 || echo 0)
        stalled=0
        while kill -0 "$pid" 2>/dev/null; do
            sleep 10
            now=$(du -sk "$dir" 2>/dev/null | cut -f1 || echo 0)
            if [ "$now" -gt "$last" ]; then
                stalled=0
                echo "[watchdog] $repo: $((now / 1024)) MB"
            else
                stalled=$((stalled + 10))
                if [ "$stalled" -ge "$STALL_SECS" ]; then
                    echo "[watchdog] $repo stalled ${STALL_SECS}s at $((now / 1024)) MB; restarting"
                    kill "$pid" 2>/dev/null
                    wait "$pid" 2>/dev/null
                    break
                fi
            fi
            last=$now
        done
        if wait "$pid" 2>/dev/null; then
            echo "[watchdog] $repo complete"
            break
        fi
        sleep 3
    done
done
echo "[watchdog] all done"
