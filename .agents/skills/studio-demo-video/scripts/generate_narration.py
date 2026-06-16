#!/usr/bin/env python3
"""Generate per-scene narration via the video-studio-mlx High Level Studio API.

Reads a storyboard JSON, POSTs each scene's narration text to /studio/tts, which
ASR-validates the result against its own script. Writes <output_dir>/narration/
<name>.wav and a manifest.json holding the exact measured duration of every
segment — the master timeline for compose.py.

Voice consistency: every scene is a separate /studio/tts call, so the voice only
stays the same if every call clones one shared reference. The storyboard picks how
that reference is obtained (see lock_voice / references/studio-api.md):
  - `ref_audio` + `ref_text` — clone the user's own reference clip (wins if set).
  - `voice` — a design instruct; the script designs ONE clip from it up front and
    clones every scene from that, so the whole video keeps one identical voice.
  - neither — each scene is synthesized independently and the timbre can drift.

Usage: generate_narration.py <storyboard.json>
Re-run after editing any narration line; only that segment changes (the locked
voice clip is cached, so re-runs keep the identical voice).
"""
import json, os, sys, time, urllib.request

# Neutral line spoken to design a locked voice when the storyboard sets `voice`
# but no `ref_audio`. Override with `voice_ref_text` (e.g. for a non-English
# project, write this line in that language).
DEFAULT_VOICE_REF_TEXT = (
    "This is the narration voice for the demo. It stays exactly the same across "
    "every scene so the whole video sounds like one consistent speaker."
)


def post(base, path, payload):
    req = urllib.request.Request(
        base + path, data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=600) as r:
        return json.loads(r.read())


def lock_voice(base, cfg, out_dir):
    """Resolve the single voice reference shared by every scene.

    Returns (ref_audio, ref_text), or (None, None) when no voice is locked. A
    user-supplied `ref_audio` always wins. Otherwise, if the storyboard sets a
    `voice` design instruct, synthesize one neutral clip with that instruct and
    reuse it as the clone source for all scenes — designed once and cached
    (sidecar _voice_ref.json) so re-runs keep the identical voice.
    """
    if cfg.get("ref_audio"):
        return cfg["ref_audio"], cfg.get("ref_text", "")

    voice = cfg.get("voice")
    if not voice:
        print("WARNING: no `ref_audio` and no `voice` instruct — each scene is "
              "synthesized independently, so the voice may drift between scenes. "
              "Set `voice` (or `ref_audio`) in the storyboard to lock one voice.",
              file=sys.stderr)
        return None, None

    ref_wav = os.path.join(out_dir, "_voice_ref.wav")
    sidecar = os.path.join(out_dir, "_voice_ref.json")
    lang = cfg.get("language", "English")
    # Reuse the cached voice when the instruct/language are unchanged, so editing
    # a narration line and re-running never silently swaps the speaker.
    if os.path.exists(ref_wav) and os.path.exists(sidecar):
        meta = json.load(open(sidecar))
        if meta.get("instruct") == voice and meta.get("language") == lang:
            print(f"[voice] reusing locked voice -> {ref_wav}")
            return ref_wav, meta["ref_text"]

    ref_text_in = cfg.get("voice_ref_text", DEFAULT_VOICE_REF_TEXT)
    print(f"[voice] designing locked voice: {voice!r}")
    res = post(base, "/studio/tts", {
        "text": ref_text_in,
        "instruct": voice,
        "language": lang,
        "max_word_error_rate": cfg.get("max_word_error_rate", 0.2),
        "max_attempts": cfg.get("max_attempts", 4),
        "output": ref_wav,
    })
    # The ASR transcript of the generated clip is the most faithful ref_text:
    # cloning quality tracks audio<->text alignment, not the input wording.
    ref_text = res.get("transcript") or ref_text_in
    json.dump({"instruct": voice, "language": lang, "ref_text": ref_text},
              open(sidecar, "w"), indent=2)
    print(f"[voice] locked -> {ref_wav}  ({res['duration_s']:.2f}s, "
          f"wer={res['word_error_rate']:.3f})")
    return ref_wav, ref_text


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: generate_narration.py <storyboard.json>")
    cfg = json.load(open(sys.argv[1]))
    work = os.path.dirname(os.path.abspath(sys.argv[1]))
    base = cfg.get("server", "http://127.0.0.1:8100")
    out_dir = os.path.join(work, cfg.get("output_dir", "demo"), "narration")
    os.makedirs(out_dir, exist_ok=True)

    ref_audio, ref_text = lock_voice(base, cfg, out_dir)

    manifest = {}
    for sc in cfg["scenes"]:
        text = sc.get("narration")
        if not text:
            continue
        name = sc["name"]
        out = os.path.join(out_dir, f"{name}.wav")
        payload = {
            "text": text,
            "language": cfg.get("language", "English"),
            "max_word_error_rate": cfg.get("max_word_error_rate", 0.2),
            "max_attempts": cfg.get("max_attempts", 4),
            "output": out,
        }
        if ref_audio:
            # Locked voice: clone every scene from the one reference so the timbre
            # is identical across the video. A per-scene `instruct` would fight the
            # clone and reintroduce drift, so it is intentionally ignored here.
            payload["ref_audio"] = ref_audio
            payload["ref_text"] = ref_text
        elif "instruct" in sc:
            payload["instruct"] = sc["instruct"]
        t0 = time.time()
        res = post(base, "/studio/tts", payload)
        # align defaults on -> res["items"] holds per-word {text,start,end},
        # the anchor data the compositor uses to time focus effects to speech.
        words = [{"text": w["text"], "start": w["start"], "end": w["end"]}
                 for w in (res.get("items") or [])]
        manifest[name] = {
            "text": text, "path": res["path"], "duration_s": res["duration_s"],
            "passed": res["validation_passed"], "wer": round(res["word_error_rate"], 3),
            "transcript": res["transcript"], "words": words,
        }
        flag = "" if res["validation_passed"] else "  !! FAILED"
        print(f"[{name}] {res['duration_s']:.2f}s  wer={manifest[name]['wer']}  "
              f"({time.time()-t0:.1f}s){flag}")
        if not res["validation_passed"]:
            print(f"    transcript: {res['transcript']}", file=sys.stderr)

    json.dump(manifest, open(os.path.join(out_dir, "manifest.json"), "w"), indent=2)
    total = sum(e["duration_s"] for e in manifest.values())
    print(f"\n{len(manifest)} segments, {total:.2f}s narration -> {out_dir}/manifest.json")


if __name__ == "__main__":
    main()
