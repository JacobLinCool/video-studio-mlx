"""Model engine: lazy-loaded MLX models with serialized inference.

Models are loaded on first use and kept resident. A single global lock
serializes Metal-side inference (MLX inference is not safely concurrent).
"""

from __future__ import annotations

import re
import shutil
import subprocess
import tempfile
import threading
import uuid
from pathlib import Path
from typing import Any

import numpy as np
import soundfile as sf

from . import config

_lock = threading.Lock()
_models: dict[str, Any] = {}


def _get_model(kind: str):
    """Load and cache a model. Caller must hold _lock."""
    if kind in _models:
        return _models[kind]
    if kind == "tts":
        from mlx_audio.tts.utils import load_model

        _models[kind] = load_model(config.TTS_MODEL)
    elif kind == "asr":
        from mlx_audio.stt.utils import load_model

        _models[kind] = load_model(config.ASR_MODEL)
    elif kind == "align":
        from mlx_audio.stt.utils import load_model

        _models[kind] = load_model(config.ALIGN_MODEL)
    else:
        raise ValueError(f"unknown model kind: {kind}")
    return _models[kind]


def loaded_models() -> dict[str, bool]:
    return {k: k in _models for k in ("tts", "asr", "align")}


def preload(kinds: list[str] | None = None) -> None:
    with _lock:
        for kind in kinds or ["tts", "asr", "align"]:
            _get_model(kind)


def _output_path(output: str | None, suffix: str = ".wav") -> Path:
    if output:
        path = Path(output)
        path.parent.mkdir(parents=True, exist_ok=True)
        return path
    config.OUTPUT_DIR.mkdir(parents=True, exist_ok=True)
    return config.OUTPUT_DIR / f"tts-{uuid.uuid4().hex[:12]}{suffix}"


def _apply_speed(path: Path, speed: float) -> None:
    """Time-stretch audio in place with ffmpeg atempo (pitch-preserving)."""
    if abs(speed - 1.0) < 1e-3:
        return
    if not 0.5 <= speed <= 2.0:
        raise ValueError("speed must be between 0.5 and 2.0")
    if shutil.which("ffmpeg") is None:
        raise RuntimeError("ffmpeg not found; required for speed != 1.0")
    with tempfile.NamedTemporaryFile(suffix=path.suffix, delete=False) as tmp:
        tmp_path = Path(tmp.name)
    subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error", "-i", str(path),
         "-filter:a", f"atempo={speed}", str(tmp_path)],
        check=True,
    )
    shutil.move(tmp_path, path)


_TAG_RE = re.compile(r"\[[^\]]*\]")


def strip_tags(text: str) -> str:
    """Remove non-verbal tags like [laughter] before forced alignment."""
    return re.sub(r"\s{2,}", " ", _TAG_RE.sub(" ", text)).strip()


def tts(
    text: str,
    *,
    instruct: str | None = None,
    ref_audio: str | None = None,
    ref_text: str | None = None,
    language: str | None = None,
    duration_s: float | None = None,
    speed: float = 1.0,
    num_steps: int = 32,
    output: str | None = None,
) -> dict:
    """Synthesize speech with OmniVoice. Returns metadata incl. output path."""
    if ref_audio and not ref_text:
        raise ValueError("ref_text is required when ref_audio is given (voice cloning)")
    if ref_audio and not Path(ref_audio).exists():
        raise FileNotFoundError(f"ref_audio not found: {ref_audio}")

    with _lock:
        model = _get_model("tts")
        chunks: list[np.ndarray] = []
        sample_rate = 24000
        for result in model.generate(
            text=text,
            instruct=instruct or "None",
            ref_audio=ref_audio,
            ref_text=ref_text,
            language=(language or "None").lower(),
            duration_s=duration_s,
            num_steps=num_steps,
        ):
            chunks.append(np.asarray(result.audio, dtype=np.float32))
            sample_rate = result.sample_rate

    if not chunks:
        raise RuntimeError("TTS produced no audio")
    audio = np.concatenate(chunks)

    path = _output_path(output)
    sf.write(path, audio, sample_rate)
    _apply_speed(path, speed)

    info = sf.info(str(path))
    return {
        "path": str(path.resolve()),
        "duration_s": round(info.duration, 3),
        "sample_rate": info.samplerate,
    }


def asr(
    audio: str,
    *,
    language: str | None = None,
    context: str | None = None,
) -> dict:
    """Transcribe audio with Qwen3-ASR. `context` enables hotword/domain biasing."""
    if not Path(audio).exists():
        raise FileNotFoundError(f"audio not found: {audio}")
    language = config.normalize_language(language)

    with _lock:
        model = _get_model("asr")
        result = model.generate(
            audio,
            language=language,
            system_prompt=context,
        )

    return {
        "text": result.text.strip(),
        "language": result.language,
        "audio": str(Path(audio).resolve()),
    }


def align(
    audio: str,
    text: str,
    *,
    language: str | None = None,
) -> dict:
    """Force-align text to audio. Returns word/char-level timestamps."""
    if not Path(audio).exists():
        raise FileNotFoundError(f"audio not found: {audio}")
    language = config.normalize_language(language) or "English"

    with _lock:
        model = _get_model("align")
        result = model.generate(audio, text, language=language)

    items = [
        {"text": it.text, "start": round(it.start_time, 3), "end": round(it.end_time, 3)}
        for it in result.items
    ]
    return {
        "audio": str(Path(audio).resolve()),
        "language": language,
        "items": items,
    }
