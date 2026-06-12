# video-studio-mlx

Local audio API (TTS / ASR / forced alignment) on Apple Silicon MLX, designed to be driven by coding agents for video production.

**Primary implementation is Swift** (`swift/`); the Python implementation (`src/`) is kept as (1) a numerical reference for the voice-cloning port, (2) home for checkpoint-conversion scripts, (3) a working fallback.

## Swift architecture (`swift/`)

- `Sources/StudioCore` — shared DTOs + `JobBoard` actor (job tracking, SSE broadcast). No MLX dependency.
- `Sources/AudioEngine` — `AudioEngine` actor: lazy-loads OmniVoice / Qwen3-ASR / ForcedAligner via vendored mlx-audio-swift; loads are memoized as Tasks and inference is serialized by an async gate (actors are reentrant at await points — the mailbox alone is not enough).
- `Sources/APIServer` — Hummingbird 2 router: `/tts`, `/asr`, `/align`, `/health`, `/queue`, `/events` (SSE).
- `Sources/VSMServer` — `vsm-server` executable.
- `Sources/MonitorApp` — `vsm-monitor` SwiftUI menu-bar app subscribing to `/events`.

### vendor/mlx-audio-swift

Vendored from the maintained fork branch `JacobLinCool/mlx-audio-swift#omnivoice`: upstream main plus two clean commits (Qwen3 backbone rebase; OmniVoice model rebuilt from PR #147 with debug noise removed and all parity fixes folded in). Recreate with `scripts/setup-vendor.sh`; push new fixes to the fork branch so they stay reproducible. Build MLX targets with xcodebuild when metallib errors appear (see vendor `Agents.md`).

**Known limitation**: OmniVoice voice cloning does not work yet — the Swift side lacks the HiggsAudioV2 semantic encode path (HuBERT + SemanticEncoder + fusion), and `mlx-community/OmniVoice-bf16` ships without `semantic_model.*` weights. Port plan: translate `mlx-audio` (Python) `mlx_audio/codec/models/higgs_audio/semantic.py` to Swift; convert a full checkpoint from `k2-fsa/OmniVoice`. The Python engine here is the parity reference.

## Python reference (`src/video_studio_mlx/`)

- `engine.py` — lazy-loaded MLX models (mlx-audio), global lock serializes inference.
- `server.py` — FastAPI: custom JSON API (`/tts`, `/asr`, `/align`, `/health`) + OpenAI-compatible (`/v1/audio/speech`, `/v1/audio/transcriptions`).
- `cli.py` — `vsm` CLI: `serve` / `tts` / `asr` / `align`.
- `config.py` — model IDs and settings via `VSM_*` env vars.

## Usage for agents

Prefer the server (models stay loaded; cold start downloads ~5 GB and takes seconds per model load):

```sh
uv run vsm serve --preload &   # http://127.0.0.1:8100
curl -s localhost:8100/health
```

Then drive with curl — see README.md for full endpoint docs. Key points:

- `/tts` with `"align": true` returns word timestamps in one call (ideal for subtitles).
- Voice cloning needs `ref_audio` (3–10 s wav) **and** `ref_text`.
- `instruct` does voice design: `"female, low pitch, british accent"`.
- ASR `context` biases toward hotwords; language auto-detects.
- Aligner supports ≤5 min audio, 11 languages; pass capitalized names (`"Chinese"`).
- TTS output is 24 kHz mono wav; ASR/aligner consume any sample rate (resampled to 16 kHz internally).

## Development

- `uv sync` to install; Python 3.12 pinned (ML deps not ready for 3.14).
- One-shot CLI (`uv run vsm tts ...`) reloads models per call — fine for testing, slow for production loops.
- ffmpeg (Homebrew) is required for `speed != 1.0` and mp3/flac output.
