"""FastAPI server: agent-friendly endpoints plus an OpenAI-compatible layer.

Custom API (JSON in / JSON out, file paths on the local machine):
    POST /tts    - controllable synthesis (instruct / voice cloning / speed / align)
    POST /asr    - transcription with optional context biasing
    POST /align  - forced alignment (word/char-level timestamps)
    GET  /health - status and loaded models

OpenAI-compatible:
    POST /v1/audio/speech         - returns binary audio
    POST /v1/audio/transcriptions - multipart upload, json/text/verbose_json
"""

from __future__ import annotations

import shutil
import subprocess
import tempfile
from pathlib import Path

from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.responses import JSONResponse, PlainTextResponse, Response
from pydantic import BaseModel, Field

from . import config, engine

app = FastAPI(
    title="video-studio-mlx audio API",
    description="Local controllable TTS / ASR / forced alignment on Apple Silicon MLX",
    version="0.1.0",
)


@app.exception_handler(ValueError)
async def _value_error(_, exc: ValueError):
    return JSONResponse(status_code=422, content={"error": str(exc)})


@app.exception_handler(FileNotFoundError)
async def _not_found(_, exc: FileNotFoundError):
    return JSONResponse(status_code=404, content={"error": str(exc)})


# ---------------------------------------------------------------- custom API


class TTSRequest(BaseModel):
    text: str = Field(description="Text to speak. Supports tags like [laughter].")
    instruct: str | None = Field(
        None, description='Voice design, e.g. "female, low pitch, british accent"'
    )
    ref_audio: str | None = Field(
        None, description="Path to a 3-10s reference clip for voice cloning"
    )
    ref_text: str | None = Field(
        None, description="Transcript of ref_audio (required with ref_audio)"
    )
    language: str | None = Field(None, description='e.g. "english", "chinese"')
    duration_s: float | None = Field(None, description="Force total duration (seconds)")
    speed: float = Field(1.0, description="Playback speed 0.5-2.0 (pitch-preserving)")
    num_steps: int = Field(32, description="Diffusion steps; 16 = faster, 32 = better")
    output: str | None = Field(None, description="Output wav path; auto-generated if omitted")
    align: bool = Field(False, description="Also return word-level timestamps")
    align_language: str | None = Field(
        None, description='Language for alignment, e.g. "English" (default: language)'
    )


@app.post("/tts")
def tts_endpoint(req: TTSRequest):
    result = engine.tts(
        req.text,
        instruct=req.instruct,
        ref_audio=req.ref_audio,
        ref_text=req.ref_text,
        language=req.language,
        duration_s=req.duration_s,
        speed=req.speed,
        num_steps=req.num_steps,
        output=req.output,
    )
    if req.align:
        clean = engine.strip_tags(req.text)
        if clean:
            alignment = engine.align(
                result["path"],
                clean,
                language=req.align_language or req.language,
            )
            result["items"] = alignment["items"]
    return result


class ASRRequest(BaseModel):
    audio: str = Field(description="Path to an audio file")
    language: str | None = Field(None, description='e.g. "Chinese", "en" (default: auto)')
    context: str | None = Field(
        None, description="Hotwords / domain text for context biasing"
    )


@app.post("/asr")
def asr_endpoint(req: ASRRequest):
    return engine.asr(req.audio, language=req.language, context=req.context)


class AlignRequest(BaseModel):
    audio: str = Field(description="Path to an audio file (<= 5 minutes)")
    text: str = Field(description="Transcript to align")
    language: str | None = Field("English", description='e.g. "English", "Chinese"')


@app.post("/align")
def align_endpoint(req: AlignRequest):
    return engine.align(req.audio, req.text, language=req.language)


@app.get("/health")
def health():
    return {
        "status": "ok",
        "models": {
            "tts": config.TTS_MODEL,
            "asr": config.ASR_MODEL,
            "align": config.ALIGN_MODEL,
        },
        "loaded": engine.loaded_models(),
    }


# ------------------------------------------------------- OpenAI-compatible


class SpeechRequest(BaseModel):
    model: str = "omnivoice"
    input: str
    voice: str | None = Field(
        None, description='"ref:<path>" clones a voice; anything else is an instruct description'
    )
    instructions: str | None = None
    duration_s: float | None = Field(None, description="Force total duration (seconds)")
    speed: float = 1.0
    response_format: str = Field("wav", description="wav | mp3 | flac")
    ref_text: str | None = Field(None, description="Transcript for ref: voice cloning")


_MEDIA_TYPES = {"wav": "audio/wav", "mp3": "audio/mpeg", "flac": "audio/flac"}


@app.post("/v1/audio/speech")
def openai_speech(req: SpeechRequest):
    fmt = req.response_format.lower()
    if fmt not in _MEDIA_TYPES:
        raise HTTPException(422, f"unsupported response_format: {fmt}")

    ref_audio = ref_text = None
    instruct = req.instructions
    if req.voice and req.voice.startswith("ref:"):
        ref_audio = req.voice[4:]
        ref_text = req.ref_text
        if not ref_text:
            sidecar = Path(ref_audio).with_suffix(".txt")
            if sidecar.exists():
                ref_text = sidecar.read_text().strip()
    elif req.voice and not instruct:
        instruct = req.voice

    result = engine.tts(
        req.input,
        instruct=instruct,
        ref_audio=ref_audio,
        ref_text=ref_text,
        duration_s=req.duration_s,
        speed=req.speed,
    )
    wav_path = Path(result["path"])

    if fmt == "wav":
        data = wav_path.read_bytes()
    else:
        with tempfile.NamedTemporaryFile(suffix=f".{fmt}", delete=False) as tmp:
            tmp_path = Path(tmp.name)
        subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-i", str(wav_path), str(tmp_path)],
            check=True,
        )
        data = tmp_path.read_bytes()
        tmp_path.unlink()

    return Response(content=data, media_type=_MEDIA_TYPES[fmt])


@app.post("/v1/audio/transcriptions")
def openai_transcriptions(
    file: UploadFile = File(...),
    model: str = Form("qwen3-asr"),
    language: str | None = Form(None),
    prompt: str | None = Form(None),
    response_format: str = Form("json"),
    timestamp_granularities: list[str] | None = Form(None),
):
    suffix = Path(file.filename or "audio.wav").suffix or ".wav"
    with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as tmp:
        shutil.copyfileobj(file.file, tmp)
        tmp_path = Path(tmp.name)

    try:
        result = engine.asr(str(tmp_path), language=language, context=prompt)

        if response_format == "text":
            return PlainTextResponse(result["text"])

        body: dict = {"text": result["text"]}
        if response_format == "verbose_json":
            import soundfile as sf

            body["language"] = result["language"]
            body["duration"] = round(sf.info(str(tmp_path)).duration, 3)
            if timestamp_granularities and "word" in timestamp_granularities:
                alignment = engine.align(
                    str(tmp_path), result["text"], language=result["language"]
                )
                body["words"] = [
                    {"word": it["text"], "start": it["start"], "end": it["end"]}
                    for it in alignment["items"]
                ]
        return body
    finally:
        tmp_path.unlink(missing_ok=True)
