# Worked example: demoing the Video Studio MLX macOS app

**This is one illustrative target app, not the skill's subject.** The skill makes
demos of *any* app or website; here the target happens to be Video Studio MLX
(repo: `~/Documents/GitHub/video-studio-mlx`).

Note the dual role: this same app also *hosts* the Studio API the skill uses for
narration (see `studio-api.md`) — but that's coincidental. When you demo a
**different** app, only the Studio API stays constant; everything below (window
geometry, AX selectors, env hooks, element rects, the recorder) is specific to
**this** example and will be different for your target.

## Window placement & crop

Window at logical `(60, 60, 1280, 820)`; Retina **2×**, so the `avfoundation`
"Capture screen 0" crop is `crop=2560:1640:120:120`. Probe the screen device once:

```bash
ffmpeg -f avfoundation -list_devices true -i "" 2>&1 | grep "Capture screen"
ffmpeg -y -f avfoundation -framerate 30 -i "6" -t 1.5 -vf crop=2560:1640:120:120 probe.mp4
```

```applescript
tell application "System Events" to tell process "Video Studio MLX"
  set frontmost to true
  set position of window 1 to {60, 60}
  set size of window 1 to {1280, 820}
end tell
```

## AX automation primitives (this app's SwiftUI layout)

Outline: `outline 1 of scroll area 1 of group 1 of splitter group 1 of group 1 of window 1`.
Detail group: `group 2 of splitter group 1 of group 1 of window 1`.

- **Switch tool:** `select row N of <outline>` (coordinate clicks don't work on a
  SwiftUI `List`). Rows: `Speech=2, Transcribe=4, Align=5, Denoise=6, Activity=8`
  (odd rows are Section headers).
- **Action button:** `click button K of <detail group>`. Speech: `1`=Estimate,
  `2`=Generate; single-button views: `1`.
- **Segmented control** (Voice Design/Reference, Timing): AXPress the Nth element
  whose `role is "AXRadioButton"` (Voice = items 1–2, Timing = 3–5).

### Known-flaky here → relaunch-to-state

- `select row 8` (Activity) silently no-ops (that row has a `.badge`); arrow keys
  won't cross the Section gap.
- The Voice→Reference radio race-fails right after a view switch.

So for the Activity and cloning scenes, launch already in that state and only
press the action button. Gated env hooks (in `MonitorApp/QueueModel.swift`):

- `VSM_DEFAULT_TOOL=Activity|Transcribe|Align|Denoise|Speech` — initial tool.
- `VSM_DEMO_DIR=<repo>/demo` — pre-fills every form with sample inputs.
- `VSM_DEMO_VOICE=reference` — open Speech in cloning mode.

```bash
open --env VSM_DEMO_DIR="$PWD/demo" --env VSM_DEFAULT_TOOL=Activity "dist/Video Studio MLX.app"
```

## Recorder

`record_scenes.sh` is turnkey for this app: records each scene (cropped, cursor
off) to `footage/sceneN.mp4`, using `select row` + action-button for simple scenes
and relaunch-to-state for Activity/cloning. Records longer than narration
(results land 5–7s after a click). `press_track` also logs a `{t,type,rect}` event
to `footage/<scene>.track.json` via `emit_track.py` (rect = AX `position`+`size`
→ footage `(g−60)·2`).

## Element-rect map (`elements.example.json`)

Named element rects per view in **footage px** (`(global_logical − 60) × 2`). To
(re)measure: launch each view at the fixed geometry and dump static-text label
positions, then build each row's rect as a content-width band at the label's y;
buttons/pickers use their own AX rect:

```applescript
repeat with e in (entire contents of (group 2 of splitter group 1 of group 1 of window 1))
  if role of e is "AXStaticText" then log (value of e) & " " & (position of e)
end repeat
```

Trust the **footage frame** over stale AX numbers if they disagree (scroll state
differs); verify by extracting each focus frame and nudging.

**Gotcha:** a SwiftUI `TextEditor` (the Script / Reference-Transcript boxes) is
**not** in the static-text dump and AX exposes no usable rect for it — don't
eyeball it. Measure its box by a luminance/pixel scan of a clean footage frame
(the fill is a distinct shade) or a fine gridded crop. Always extract a frame at
**every** focus's word-time and confirm the ring is on the element before
shipping — one eyeballed rect (the Script box) shipped badly offset until measured
(correct box ≈ footage `815,205,1395,218`).

## This-app gotchas (from building the example)

- The Studio API originally had no cloning — `ref_audio`/`ref_text` were added to
  `StudioTTSRequest` + threaded through `runStudioTTS`. `align` was made
  default-on so `/studio/tts` returns word timestamps.
- This machine's ffmpeg has no `drawtext` → captions via Pillow (compose handles).
