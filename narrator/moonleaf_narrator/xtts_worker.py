"""Isolated GPU worker. Only the server's pinned model is deserialized."""

import contextlib
import hashlib
import json
import os
import sys
import textwrap
from pathlib import Path

MODEL_HASHES = {
    "model.pth": "c7ea20001c6a0a841c77e252d8409f6a74fb423e79b3206a0771ba5989776187",
    "speakers_xtts.pth": "f0f6137c19a4eab0cbbe4c99b5babacf68b1746e50da90807708c10e645b943b",
}


def text_chunks(text, model):
    """Keep a long sentence inside the acoustic model's text and duration windows."""
    for chunk in textwrap.wrap(text, width=250, break_on_hyphens=False):
        pending = [chunk]
        while pending:
            part = pending.pop()
            if (
                len(model.tokenizer.encode(part.lower(), lang="en"))
                < model.args.gpt_max_text_tokens
            ):
                yield part
                continue
            mid = len(part) // 2
            if mid == 0:
                raise ValueError("Text cannot fit in XTTS token window")
            split = part.rfind(" ", 1, mid + 1)
            cut = split if split > 0 else mid
            pending.extend([part[cut:].lstrip(), part[:cut]])


def run(models, output, replies):
    for name, expected in MODEL_HASHES.items():
        with (models / name).open("rb") as f:
            if hashlib.file_digest(f, "sha256").hexdigest() != expected:
                raise ValueError(f"Wrong XTTS checkpoint: {name}")
    os.environ["TORCH_FORCE_NO_WEIGHTS_ONLY_LOAD"] = "1"
    import numpy as np
    import torch
    from TTS.tts.configs.xtts_config import XttsConfig
    from TTS.tts.models.xtts import Xtts

    config = XttsConfig()
    config.load_json(str(models / "config.json"))
    model = Xtts.init_from_config(config)
    model.load_checkpoint(config, checkpoint_dir=str(models), eval=True)
    model.cuda()
    print("ready", file=replies, flush=True)
    with torch.inference_mode():
        for line in sys.stdin:
            text, preset = json.loads(line)
            speaker = model.speaker_manager.speakers[preset]
            torch.manual_seed(
                int.from_bytes(hashlib.sha256(line.encode()).digest()[:4])
            )
            if any(c.isalnum() for c in text):
                chunks = []
                for chunk in text_chunks(text, model):
                    result = model.inference(
                        chunk,
                        "en",
                        speaker["gpt_cond_latent"],
                        speaker["speaker_embedding"],
                    )
                    chunks.append(np.asarray(result["wav"], dtype="<f4").reshape(-1))
                audio = np.concatenate(chunks)
            else:
                audio = np.zeros(2000, dtype="<f4")
            if not audio.size or not np.isfinite(audio).all():
                raise ValueError("Invalid XTTS audio")
            audio.tofile(output)
            print("done", file=replies, flush=True)


if __name__ == "__main__":
    replies = sys.stdout
    with contextlib.redirect_stdout(sys.stderr):
        run(Path(sys.argv[1]), Path(sys.argv[2]), replies)
