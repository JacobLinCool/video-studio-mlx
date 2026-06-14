# video-studio-mlx

Local audio toolkit for agent-driven video production on Apple Silicon. Runs entirely on-device via [MLX](https://github.com/ml-explore/mlx) / [mlx-audio](https://github.com/Blaizzy/mlx-audio):

| Capability | Model | Notes |
|---|---|---|
| Controllable TTS | [OmniVoice](https://huggingface.co/k2-fsa/OmniVoice) (`mlx-community/OmniVoice`) | voice cloning, instruct-based voice design, speed, `[laughter]`-style tags, 600+ languages, 24 kHz output |
| ASR | [Qwen3-ASR-1.7B](https://huggingface.co/Qwen/Qwen3-ASR-1.7B) (`mlx-community/Qwen3-ASR-1.7B-8bit`) | 52 languages/dialects, auto language detect, context biasing (hotwords) |
| Forced alignment | [Qwen3-ForcedAligner-0.6B](https://huggingface.co/Qwen/Qwen3-ForcedAligner-0.6B) (`mlx-community/Qwen3-ForcedAligner-0.6B-8bit`) | word/char-level timestamps, 11 languages, ≤5 min per call |

Models download from Hugging Face on first use (~5 GB total) and stay resident in memory.

Requires macOS 26+ (the app uses the Liquid Glass design system) on Apple Silicon.

## Quick start

```sh
# Build the macOS app for TTS / ASR / alignment control and server management
scripts/build-macos-app.sh          # dist/Video Studio MLX.app
open "dist/Video Studio MLX.app"    # Start/stop the bundled server from the app

# Or run the Swift API server directly
swift run vsm-server                # http://127.0.0.1:8100
curl -s localhost:8100/health
```

## API

The Swift server exposes two API layers:

| Layer | Endpoints | Purpose |
|---|---|---|
| Low-level model API | `POST /tts`, `POST /asr`, `POST /align`, `POST /denoise`, `GET /health`, `GET /queue`, `GET /events` | Direct model calls with explicit parameters |
| Studio API | `POST /studio/estimate`, `POST /studio/tts` | High-level video workflow with duration planning and ASR validation |

All custom endpoints take/return JSON and reference **local file paths**, which makes them easy to drive with `curl` from a coding agent.

### Low-level: POST /tts — synthesize speech

```sh
curl -s localhost:8100/tts -H 'content-type: application/json' -d '{
  "text": "歡迎收看本週科技新聞 [laughter]",
  "instruct": "female, energetic news anchor",
  "speed": 1.05,
  "align": true,
  "output": "scenes/intro.wav"
}'
```

→ `{"path": "/abs/path/scenes/intro.wav", "duration_s": 3.42, "sample_rate": 24000, "items": [{"text": "歡", "start": 0.12, "end": 0.31}, ...]}`

| Field | Description |
|---|---|
| `text` | Text to speak. Supports non-verbal tags: `[laughter]`, `[sigh]`, … |
| `instruct` | Voice design, e.g. `"male, deep, slow, british accent"` |
| `ref_audio` + `ref_text` | Voice cloning: path to a 3–10 s reference clip + its transcript |
| `language` | Optional, e.g. `"english"`, `"chinese"` |
| `speed` | OmniVoice speed factor; ignored when `duration_s` is supplied |
| `duration_s` | Target output duration in seconds; maps to OmniVoice's audio-token window |
| `num_steps` | Diffusion steps: 16 = faster, 32 = better (default) |
| `guidance_scale` | Classifier-free guidance scale; default 2.0 |
| `position_temperature` | Position sampling temperature; default 5.0 |
| `class_temperature` | Class sampling temperature; default 0.0 |
| `postprocess_output` | Trim/normalize generated audio; default true |
| `align` | Return word-level timestamps (for subtitles). **Defaults on**; set `false` to skip the aligner pass |
| `output` | Output wav path; auto-generated under `output/` if omitted |

Voice cloning passes the reference clip through the HiggsAudioV2 semantic encode path (HuBERT + SemanticEncoder fusion). It requires the full `mlx-community/OmniVoice` checkpoint (the default); stripped checkpoints (e.g. the bf16 variant) are rejected with a 422 explaining the missing weights.

### Studio: POST /studio/estimate — estimate script duration

```sh
curl -s localhost:8100/studio/estimate -H 'content-type: application/json' -d '{
  "text": "Introducing Video Studio MLX, a local creative tool for narration.",
  "speed": 1.0
}'
```

→ `{"estimated_duration_s": 4.72, "min_duration_s": 3.776, "max_duration_s": 5.664, "estimated_tokens": 118, "tokens_per_second": 25, ...}`

The safe range defaults to 80–120% of the estimated duration. Agents can use this endpoint before synthesis to choose a target duration or run a small duration sweep without loading the TTS model.

### Studio: POST /studio/tts — verified TTS with soft time control

```sh
curl -s localhost:8100/studio/tts -H 'content-type: application/json' -d '{
  "text": "Hello from Video Studio MLX.",
  "instruct": "female, clear, calm",
  "language": "English",
  "target_duration_s": 1.7,
  "max_attempts": 5,
  "output": "studio.wav"
}'
```

The Studio TTS endpoint always estimates the natural duration first. If `target_duration_s` differs from the estimate, it tries the requested duration, denoises the generated audio with DeepFilterNet (disable with `"denoise": false`), runs ASR, normalizes both transcript and source text, and compares word error rate. Failed attempts move back toward the estimated duration by at most 10% of the estimate per attempt. The response includes the final (denoised) audio, ASR transcript, normalized comparison, WER, and every attempt.

### Low-level: POST /asr — transcribe

```sh
curl -s localhost:8100/asr -H 'content-type: application/json' -d '{
  "audio": "recording.wav",
  "context": "MLX, Qwen3, OmniVoice"
}'
```

→ `{"text": "...", "language": "English", "audio": "/abs/path/recording.wav"}`

`context` biases recognition toward hotwords / domain vocabulary. `language` is auto-detected if omitted.

### POST /align — forced alignment

```sh
curl -s localhost:8100/align -H 'content-type: application/json' -d '{
  "audio": "scenes/intro.wav",
  "text": "歡迎收看本週科技新聞",
  "language": "Chinese"
}'
```

→ `{"items": [{"text": "歡", "start": 0.12, "end": 0.31}, ...]}`

Languages: Chinese, English, Cantonese, French, German, Italian, Japanese, Korean, Portuguese, Russian, Spanish.

### Low-level: POST /denoise — speech enhancement

```sh
curl -s localhost:8100/denoise -H 'content-type: application/json' -d '{
  "audio": "recording.wav",
  "output": "recording-clean.wav"
}'
```

→ `{"path": "/abs/path/recording-clean.wav", "duration_s": 12.4, "sample_rate": 24000}`

Removes background noise with DeepFilterNet v3. The model runs at 48 kHz internally; any input sample rate is accepted and the output keeps the input's sample rate. `output` is auto-generated under `output/` if omitted.

### GET /health

Returns configured model IDs and which ones are loaded.

## Python reference

The Python implementation under `src/video_studio_mlx/` is reference-only. It remains in the repository for OmniVoice parity work, voice-cloning porting, and checkpoint-conversion/debug scripts. Do not add product features or new API surface there; the supported app and API runtime is Swift.

## Configuration (environment variables)

| Variable | Default |
|---|---|
| `VSM_TTS_MODEL` | `mlx-community/OmniVoice` |
| `VSM_ASR_MODEL` | `mlx-community/Qwen3-ASR-1.7B-8bit` |
| `VSM_ALIGN_MODEL` | `mlx-community/Qwen3-ForcedAligner-0.6B-8bit` |
| `VSM_DENOISE_MODEL` | `mlx-community/DeepFilterNet-mlx` |
| `VSM_OUTPUT_DIR` | `output` |
| `VSM_HOST` / `VSM_PORT` | `127.0.0.1` / `8100` |
