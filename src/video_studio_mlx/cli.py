"""CLI: one-shot tts/asr/align commands and the API server.

    vsm serve [--host HOST] [--port PORT] [--preload]
    vsm tts "text" [--instruct ...] [--ref-audio f.wav --ref-text ...] [-o out.wav]
    vsm asr audio.wav [--language Chinese] [--context "hotwords"]
    vsm align audio.wav --text "..." [--language English]
"""

from __future__ import annotations

import argparse
import json
import sys


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="vsm", description="Local TTS / ASR / alignment on Apple Silicon MLX"
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("serve", help="start the API server")
    p.add_argument("--host", default=None)
    p.add_argument("--port", type=int, default=None)
    p.add_argument("--preload", action="store_true", help="load all models at startup")

    p = sub.add_parser("tts", help="synthesize speech")
    p.add_argument("text")
    p.add_argument("--instruct", help='voice design, e.g. "female, low pitch"')
    p.add_argument("--ref-audio", help="3-10s reference clip for voice cloning")
    p.add_argument("--ref-text", help="transcript of the reference clip")
    p.add_argument("--language", help='e.g. "english", "chinese"')
    p.add_argument("--duration", type=float, dest="duration_s", help="force duration (s)")
    p.add_argument("--speed", type=float, default=1.0, help="0.5-2.0, pitch-preserving")
    p.add_argument("--num-steps", type=int, default=32, help="16 = faster, 32 = better")
    p.add_argument("-o", "--output", help="output wav path")
    p.add_argument("--align", action="store_true", help="also output word timestamps")

    p = sub.add_parser("asr", help="transcribe audio")
    p.add_argument("audio")
    p.add_argument("--language", help='e.g. "Chinese" (default: auto-detect)')
    p.add_argument("--context", help="hotwords / domain text for biasing")

    p = sub.add_parser("align", help="force-align text to audio")
    p.add_argument("audio")
    p.add_argument("--text", required=True)
    p.add_argument("--language", default="English")

    args = parser.parse_args(argv)

    if args.command == "serve":
        import uvicorn

        from . import config, engine

        if args.preload:
            print("Preloading models...", file=sys.stderr)
            engine.preload()
        uvicorn.run(
            "video_studio_mlx.server:app",
            host=args.host or config.HOST,
            port=args.port or config.PORT,
        )
        return 0

    from . import engine

    if args.command == "tts":
        result = engine.tts(
            args.text,
            instruct=args.instruct,
            ref_audio=args.ref_audio,
            ref_text=args.ref_text,
            language=args.language,
            duration_s=args.duration_s,
            speed=args.speed,
            num_steps=args.num_steps,
            output=args.output,
        )
        if args.align:
            clean = engine.strip_tags(args.text)
            if clean:
                result["items"] = engine.align(
                    result["path"], clean, language=args.language
                )["items"]
    elif args.command == "asr":
        result = engine.asr(args.audio, language=args.language, context=args.context)
    else:
        result = engine.align(args.audio, args.text, language=args.language)

    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
