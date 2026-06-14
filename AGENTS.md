# video-studio-mlx

Local audio API (TTS / ASR / forced alignment / denoise) on Apple Silicon MLX, designed to be driven by coding agents for video production.

**Primary implementation and product runtime are Swift** (`swift/`). The Python implementation (`src/`) is reference-only: keep it for OmniVoice parity work, the voice-cloning port, checkpoint-conversion scripts, and debug traces. Do not add product features, Studio API behavior, or new server endpoints to Python.

## Swift architecture (`swift/`)

- `Sources/StudioCore` — shared DTOs + `JobBoard` actor (job tracking, SSE broadcast). No MLX dependency.
- `Sources/AudioEngine` — `AudioEngine` actor: lazy-loads OmniVoice / Qwen3-ASR / ForcedAligner / DeepFilterNet via vendored mlx-audio-swift; loads are memoized as Tasks and inference is serialized by an async gate (actors are reentrant at await points — the mailbox alone is not enough).
- `Sources/APIServer` — Hummingbird 2 router: low-level `/tts`, `/asr`, `/align`, `/denoise`; Studio `/studio/estimate`, `/studio/tts`; `/health`, `/queue`, `/events` (SSE).
- `Sources/VSMServer` — `vsm-server` executable.
- `Sources/MonitorApp` — `video-studio-mlx` SwiftUI macOS app (macOS 26 Liquid Glass design: `NavigationSplitView` sidebar with Speech / Transcribe / Align / Denoise / Activity, floating glass action bars, server control in the toolbar, audio preview on results); bundle with `scripts/build-macos-app.sh`. `VSM_DEFAULT_TOOL` env var selects the initial sidebar tool (UI-testing hook). The package targets `.macOS(.v26)`.

### vendor/mlx-audio-swift

Vendored from the maintained fork branch `JacobLinCool/mlx-audio-swift#omnivoice`: upstream main plus clean commits (Qwen3 backbone rebase; OmniVoice model rebuilt from PR #147 with all parity fixes folded in; duration handling; recursive ModelUtils snapshot validation; HiggsAudioV2 semantic encode path for voice cloning). Recreate with `scripts/setup-vendor.sh`; push new fixes to the fork branch so they stay reproducible. Build MLX targets with xcodebuild when metallib errors appear (see vendor `Agents.md`).

**Voice cloning** works via the HiggsAudioV2 semantic encode path (HuBERT + SemanticEncoder + fc fusion + residual RVQ) ported in `OmniVoiceSemantic.swift`. It requires the **full `mlx-community/OmniVoice` checkpoint** (the default) — the bf16 variant strips `semantic_model.*` and encode() rejects it with a clear error. Encode parity vs the Python reference: 199/200 RVQ frames identical (root flips are fp near-ties); cloned-audio MFCC timbre similarity to the Python clone of the same prompt: 0.994. Parity harness: `scripts/dump_encode_parity.py` + `vsm-debug encode-parity`.

## Python reference-only (`src/video_studio_mlx/`)

- `engine.py` — lazy-loaded MLX models (mlx-audio), global lock serializes inference; use only as a numerical/reference implementation.
- `server.py` — legacy FastAPI surface kept for reference while Swift reaches full parity. Do not extend it.
- `cli.py` — legacy `vsm` CLI. Do not use for product workflows.
- `config.py` — model IDs and settings via `VSM_*` env vars.

## Usage for agents

Use the Swift app or Swift server. Models stay loaded in the Swift server; cold start downloads ~5 GB and takes seconds per model load.

```sh
scripts/build-macos-app.sh
open "dist/Video Studio MLX.app"

# Or, for headless API work:
swift run vsm-server             # http://127.0.0.1:8100
curl -s localhost:8100/health
```

Then drive with curl — see README.md for full endpoint docs. Key points:

- Studio API is the high-level product surface: `/studio/estimate` and `/studio/tts`.
- `/studio/tts` performs soft time control: TTS → DeepFilterNet denoise (default on; `"denoise": false` to skip) → ASR validation with normalized transcript comparison. The returned audio is the denoised one.
- `/denoise` runs DeepFilterNet v3 noise removal on any wav; output keeps the input's sample rate. (`TTSRequest.denoise` is unrelated — it's OmniVoice's cloning-only conditioning token.)
- `/tts` and `/studio/tts` return word timestamps by default (`align` defaults on; pass `"align": false` to skip). Ideal for subtitles and for timing visual effects to speech.
- Voice cloning: `/tts` with `ref_audio` (3–10 s wav) **and** `ref_text`; needs the full `mlx-community/OmniVoice` checkpoint (default).
- `instruct` does voice design: `"female, low pitch, british accent"`.
- ASR `context` biases toward hotwords; language auto-detects.
- Aligner supports ≤5 min audio, 11 languages; pass capitalized names (`"Chinese"`).
- TTS output is 24 kHz mono wav; ASR/aligner consume any sample rate (resampled to 16 kHz internally).

## Development

- Build Swift with `scripts/build-macos-app.sh` or `scripts/build-swift.sh`.
- `uv sync` is only for Python reference/parity tooling; Python 3.12 is pinned because ML deps are not ready for 3.14.
- ffmpeg (Homebrew) is required only for legacy Python mp3/flac/speed tooling.
