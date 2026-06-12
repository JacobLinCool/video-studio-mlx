# video-studio-mlx

Local audio toolkit for agent-driven video production on Apple Silicon.
Runs entirely on-device via [MLX](https://github.com/ml-explore/mlx) / [mlx-audio](https://github.com/Blaizzy/mlx-audio):

| Capability | Model | Notes |
|---|---|---|
| Controllable TTS | [OmniVoice](https://huggingface.co/k2-fsa/OmniVoice) (`mlx-community/OmniVoice-bf16`) | voice cloning, instruct-based voice design, speed, `[laughter]`-style tags, 600+ languages, 24 kHz output |
| ASR | [Qwen3-ASR-1.7B](https://huggingface.co/Qwen/Qwen3-ASR-1.7B) (`mlx-community/Qwen3-ASR-1.7B-8bit`) | 52 languages/dialects, auto language detect, context biasing (hotwords) |
| Forced alignment | [Qwen3-ForcedAligner-0.6B](https://huggingface.co/Qwen/Qwen3-ForcedAligner-0.6B) (`mlx-community/Qwen3-ForcedAligner-0.6B-8bit`) | word/char-level timestamps, 11 languages, ≤5 min per call |

Models download from Hugging Face on first use (~5 GB total) and stay resident in memory.

## Quick start

```sh
uv sync

# Start the API server (recommended for agents: models stay loaded)
uv run vsm serve --preload          # http://127.0.0.1:8100, docs at /docs

# Or one-shot CLI calls (reloads the model each time)
uv run vsm tts "Hello world" --instruct "female, low pitch" -o out.wav
uv run vsm asr out.wav
uv run vsm align out.wav --text "Hello world" --language English
```

## API

All custom endpoints take/return JSON and reference **local file paths**, which makes them easy to drive with `curl` from a coding agent.

### POST /tts — synthesize speech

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
| `speed` | 0.5–2.0, pitch-preserving (ffmpeg atempo) |
| `duration_s` | Force exact output duration instead |
| `num_steps` | Diffusion steps: 16 = faster, 32 = better (default) |
| `align` | Also return word-level timestamps (for subtitles) |
| `output` | Output wav path; auto-generated under `output/` if omitted |

### POST /asr — transcribe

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

### OpenAI-compatible

- `POST /v1/audio/speech` — body: `{"input": "...", "voice": "ref:voices/host.wav" | "<instruct text>", "speed": 1.0, "response_format": "wav|mp3|flac"}`; returns binary audio. For `ref:` voices, the transcript comes from `ref_text` in the body or a sidecar `voices/host.txt`.
- `POST /v1/audio/transcriptions` — multipart `file`, optional `language`, `prompt` (context biasing), `response_format=json|text|verbose_json`, `timestamp_granularities[]=word` (verbose_json adds word timestamps via the aligner).

### GET /health

Returns configured model IDs and which ones are loaded.

## Configuration (environment variables)

| Variable | Default |
|---|---|
| `VSM_TTS_MODEL` | `mlx-community/OmniVoice-bf16` |
| `VSM_ASR_MODEL` | `mlx-community/Qwen3-ASR-1.7B-8bit` |
| `VSM_ALIGN_MODEL` | `mlx-community/Qwen3-ForcedAligner-0.6B-8bit` |
| `VSM_OUTPUT_DIR` | `output` |
| `VSM_HOST` / `VSM_PORT` | `127.0.0.1` / `8100` |
