#!/usr/bin/env python3
"""Generate per-scene narration via the video-studio-mlx High Level Studio API.

Reads a storyboard JSON, POSTs each scene's narration text to /studio/tts (with
voice cloning via ref_audio/ref_text), which ASR-validates the result against its
own script. Writes <output_dir>/narration/<name>.wav and a manifest.json holding
the exact measured duration of every segment — the master timeline for compose.py.

Usage: generate_narration.py <storyboard.json>
Re-run after editing any narration line; only that segment changes.
"""
import json, os, sys, time, urllib.request


def post(base, path, payload):
    req = urllib.request.Request(
        base + path, data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=600) as r:
        return json.loads(r.read())


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: generate_narration.py <storyboard.json>")
    cfg = json.load(open(sys.argv[1]))
    work = os.path.dirname(os.path.abspath(sys.argv[1]))
    base = cfg.get("server", "http://127.0.0.1:8100")
    out_dir = os.path.join(work, cfg.get("output_dir", "demo"), "narration")
    os.makedirs(out_dir, exist_ok=True)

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
        if cfg.get("ref_audio"):
            payload["ref_audio"] = cfg["ref_audio"]
            payload["ref_text"] = cfg.get("ref_text", "")
        if "instruct" in sc:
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
