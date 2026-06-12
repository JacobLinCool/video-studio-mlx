"""Traced deterministic OmniVoice generation for parity debugging.

Replicates mlx_audio's iterative_unmask with per-step token dumps so the
trajectory can be diffed against the Swift implementation
(OMNIVOICE_TRACE=1 vsm-debug generate).
"""

import math
import os

import mlx.core as mx
import mlx.nn as nn
import numpy as np
import soundfile as sf
from mlx_audio.tts.models.omnivoice.generation import _get_time_steps
from mlx_audio.tts.utils import load_model

TEXT = "Hello! Deterministic parity run."
INSTRUCT = "female, warm, clear voice"
T = 128
NUM_STEPS = 32
OUT_DIR = "/tmp/ov-trace-py"

os.makedirs(OUT_DIR, exist_ok=True)
m = load_model("mlx-community/OmniVoice")

style_ids, text_ids = m._tokenize_style_and_text(
    TEXT, language="None", instruct=INSTRUCT, text_tokenizer=m.text_tokenizer
)
inp = m._prepare_inference_inputs(style_ids, text_ids, T=T)
cond_input_ids, cond_audio_mask = inp["input_ids"], inp["audio_mask"]

C = m.config.num_audio_codebook
mask_id = m.config.audio_mask_id
V = m.config.audio_vocab_size
c_len = cond_input_ids.shape[1]
guidance_scale = 2.0
layer_penalty_factor = 5.0

uncond_input_ids = cond_input_ids[:, -T:, :]
uncond_audio_mask = cond_audio_mask[:, -T:]
layer_ids = mx.arange(C, dtype=mx.float32)
timesteps = _get_time_steps(NUM_STEPS, 0.1)
total_mask = T * C
mask_token_mask = mx.arange(V) == mask_id

for step in range(NUM_STEPS):
    logits_cond = m(cond_input_ids, cond_audio_mask)[:, c_len - T :, :, :]
    logits_uncond = m(uncond_input_ids, uncond_audio_mask)[:, :T, :, :]
    c_lp = nn.log_softmax(logits_cond, axis=-1)
    u_lp = nn.log_softmax(logits_uncond, axis=-1)
    log_probs = nn.log_softmax(c_lp + guidance_scale * (c_lp - u_lp), axis=-1)
    log_probs = mx.where(mask_token_mask, -float("inf"), log_probs)[0]

    new_tokens = mx.argmax(log_probs, axis=-1)  # position_temperature = 0
    confidence = mx.max(log_probs, axis=-1) - layer_ids * layer_penalty_factor

    dt = timesteps[step + 1] - timesteps[step]
    k = max(1, math.ceil(total_mask * dt))
    if step == NUM_STEPS - 1:
        k = total_mask

    current = cond_input_ids[0, c_len - T :, :]
    still_masked = current == mask_id
    score = mx.where(still_masked, confidence, mx.array(-float("inf")))
    rank = mx.argsort(mx.argsort(-score.reshape(-1)))
    reveal = (rank < k).reshape(T, C) & still_masked

    updated = mx.where(reveal, new_tokens, current)
    mx.eval(updated)
    cond_input_ids = mx.concatenate(
        [cond_input_ids[:, : c_len - T, :], updated[None]], axis=1
    )
    uncond_input_ids = updated[None]

    mx.save_safetensors(
        f"{OUT_DIR}/step{step:02d}.safetensors",
        {"tokens": updated.astype(mx.int32), "k": mx.array([k], dtype=mx.int32)},
    )

tokens = cond_input_ids[0, c_len - T :, :]
tokens = mx.where(tokens == mask_id, mx.zeros_like(tokens), tokens)
audio = np.array(m.audio_tokenizer.decode(tokens)).flatten()
sf.write("/tmp/py-det2.wav", audio, 24000)
print(f"done: {len(audio)} samples, rms={np.sqrt((audio**2).mean()):.4f}")
