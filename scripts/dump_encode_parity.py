"""Dump HiggsAudioTokenizer.encode() intermediates for Swift parity testing.

Mirrors mlx_audio.codec.models.higgs_audio.higgs_audio.HiggsAudioTokenizer.encode
stage by stage so the Swift port (vendor/mlx-audio-swift OmniVoiceSemantic) can
be compared at any point in the pipeline.

Usage:
    uv run python scripts/dump_encode_parity.py <ref.wav> <out.safetensors> [--seconds N]
"""

import argparse
import os
import sys

import mlx.core as mx
import numpy as np

from mlx_audio.audio_io import read as audio_read
from mlx_audio.codec.models.higgs_audio.higgs_audio import (
    HiggsAudioTokenizer,
    _sinc_resample,
)

MODEL_DIR = os.path.expanduser(
    "~/.cache/huggingface/hub/mlx-audio/mlx-community_OmniVoice"
)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("wav")
    parser.add_argument("out")
    parser.add_argument("--seconds", type=float, default=8.0)
    args = parser.parse_args()

    audio, sr = audio_read(args.wav, dtype="float32", always_2d=True)
    mono = audio.mean(axis=1).astype(np.float32)
    if sr != 24000:
        mono = _sinc_resample(mono, sr, 24000)
        sr = 24000
    limit = int(args.seconds * sr)
    mono = mono[:limit]
    print(f"input: {len(mono)} samples @ {sr} Hz ({len(mono)/sr:.2f}s)")

    tok = HiggsAudioTokenizer.from_pretrained(MODEL_DIR)
    cfg = tok.config

    waveform = mx.array(mono)[None, :, None]  # [1, T, 1]

    # === Mirror of HiggsAudioTokenizer.encode ===
    audio_16k_np = _sinc_resample(mono, cfg.sample_rate, cfg.semantic_sample_rate)
    hubert_pad = cfg.downsample_factor // 2
    audio_16k_padded = np.pad(audio_16k_np[None], ((0, 0), (hubert_pad, hubert_pad)))
    audio_16k = mx.array(audio_16k_padded)

    semantic_outputs = tok.semantic_model(
        audio_16k, output_hidden_states=True, return_dict=True
    )
    hidden_states = mx.stack(list(semantic_outputs.hidden_states), axis=0)
    print(f"hubert hidden states: {hidden_states.shape}")
    hubert_mean = mx.mean(hidden_states, axis=0)

    dsf = cfg.semantic_downsample_factor
    semantic_sliced = hubert_mean[:, ::dsf, :] if dsf > 1 else hubert_mean
    semantic_features = tok.encoder_semantic(semantic_sliced)

    acoustic_features = tok.acoustic_encoder(waveform.astype(mx.float32))

    t = min(semantic_features.shape[1], acoustic_features.shape[1])
    fused_pre_fc = mx.concatenate(
        [acoustic_features[:, :t, :], semantic_features[:, :t, :]], axis=-1
    )
    fused = tok.fc(fused_pre_fc)
    codes = tok.quantizer.encode(fused).astype(mx.int32)

    # Cross-check against the canonical entry point
    codes_direct = tok.encode(waveform)
    assert mx.array_equal(codes, codes_direct).item(), "mirror diverged from encode()"

    mx.eval(codes)
    dump = {
        "audio_24k": mx.array(mono),
        "audio_16k_padded": audio_16k[0],
        "hubert_mean": hubert_mean[0],
        "semantic_features": semantic_features[0],
        "acoustic_features": acoustic_features[0],
        "fused_post_fc": fused[0],
        "codes": codes[0],  # [T, 8]
    }
    mx.save_safetensors(args.out, dump)
    for k, v in dump.items():
        print(f"  {k}: {v.shape} {v.dtype}")
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
