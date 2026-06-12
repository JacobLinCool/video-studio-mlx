"""Configuration via environment variables."""

import os
from pathlib import Path

TTS_MODEL = os.environ.get("VSM_TTS_MODEL", "mlx-community/OmniVoice-bf16")
ASR_MODEL = os.environ.get("VSM_ASR_MODEL", "mlx-community/Qwen3-ASR-1.7B-8bit")
ALIGN_MODEL = os.environ.get(
    "VSM_ALIGN_MODEL", "mlx-community/Qwen3-ForcedAligner-0.6B-8bit"
)

OUTPUT_DIR = Path(os.environ.get("VSM_OUTPUT_DIR", "output"))

HOST = os.environ.get("VSM_HOST", "127.0.0.1")
PORT = int(os.environ.get("VSM_PORT", "8100"))

# OpenAI-style ISO-639-1 codes -> Qwen language names
LANGUAGE_CODES = {
    "en": "English",
    "zh": "Chinese",
    "yue": "Cantonese",
    "ja": "Japanese",
    "ko": "Korean",
    "fr": "French",
    "de": "German",
    "es": "Spanish",
    "it": "Italian",
    "pt": "Portuguese",
    "ru": "Russian",
    "ar": "Arabic",
    "th": "Thai",
    "vi": "Vietnamese",
    "id": "Indonesian",
    "nl": "Dutch",
    "tr": "Turkish",
}


def normalize_language(language: str | None) -> str | None:
    """Map ISO codes ("en") to Qwen language names ("English"); pass names through."""
    if not language:
        return None
    return LANGUAGE_CODES.get(language.lower(), language.capitalize())
