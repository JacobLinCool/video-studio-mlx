# Narration backend: the Studio API

This is the **one fixed dependency** of the skill, independent of whatever app or
website you're demoing. It generates and validates the voiceover; the scripts
(`generate_narration.py`) call it for you.

## Endpoint

- `POST /studio/tts` (default `http://127.0.0.1:8100`) — generates a line, ASR-
  validates it against its own text (retrying on word-error), and returns the
  audio path, exact `duration_s`, `word_error_rate`, and per-word `items`
  (`{text, start, end}`).
- Override the base URL with `"server"` in the storyboard.

## Request fields the skill uses

- `text` — the line to speak.
- `ref_audio` + `ref_text` — voice cloning from a reference clip (both required
  together). See "One voice across all scenes" below for how the skill keeps the
  voice consistent when the user gives no reference.
- `align` — word timestamps. **Defaults on**, so `items` comes back without
  asking; that's what lets focus effects anchor to spoken words. (If a deployment
  still treats `align` as opt-in, pass `"align": true` or enable the default.)
- `max_word_error_rate`, `max_attempts`, `language`, `output`.

## One voice across all scenes (voice locking)

`generate_narration.py` synthesizes each scene as a separate `/studio/tts` call,
so the voice is only consistent if every call shares one reference. The storyboard
controls this, in precedence order:

- `ref_audio` + `ref_text` (top level) — clone the user's own reference; wins when set.
- `voice` (top level) — a design instruct, e.g. `"female, clear, calm, mid pitch"`.
  With no `ref_audio`, the script designs ONE clip from this instruct
  (`narration/_voice_ref.wav`), takes its ASR transcript as the ref text, and clones
  every scene from it. Designed once and cached (sidecar `_voice_ref.json`); re-runs
  reuse it, so the voice never changes. Delete the wav or edit `voice` to redesign.
- `voice_ref_text` (top level, optional) — the line spoken to design the locked
  voice; defaults to a neutral English sentence. Set it in the project's language
  for non-English narration.
- Neither `ref_audio` nor `voice` → each scene is synthesized independently and the
  timbre can drift between scenes. The script warns; avoid this for real videos.

A per-scene `instruct` is honored only when no voice is locked; under a locked
voice it is ignored (it would fight the clone and reintroduce drift).

## Reference clip for cloning

- 3–15s, 24 kHz mono wav, **plus its exact transcript**. Confirm the transcript by
  transcribing the clip via `/asr` first — cloning quality depends on audio↔text
  alignment, not on trimming to a "recommended" length.
- Cloning needs the full TTS checkpoint (a voice-stripped/quantized variant won't
  clone); the server side handles model selection.

## Manifest

`generate_narration.py` writes `<output_dir>/narration/manifest.json` keyed by
scene name, each entry holding `text`, `path`, `duration_s`, `wer`, `passed`, and
`words` (the per-word timestamps `compose.py` uses for focus timing).

## Setting it up (example host)

The reference implementation is the video-studio-mlx repo: start with
`swift run vsm-server` (or its bundled app), `curl -s localhost:8100/health` to
check. That repo also exposes `/tts`, `/asr`, `/align`, `/denoise`. Point
`generate_narration.py` at whatever host serves `/studio/tts`.
