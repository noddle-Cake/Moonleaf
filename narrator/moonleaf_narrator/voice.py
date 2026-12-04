import hashlib
import json
import subprocess
import time
from typing import Protocol

import numpy as np
import soundfile as sf

RATE = 24000


class Voice(Protocol):
    identity: str

    def speak(self, text: str, preset: str) -> np.ndarray: ...


def wait_for_gpu():
    while True:
        apps = subprocess.check_output(
            [
                "nvidia-smi",
                "--query-compute-apps=process_name",
                "--format=csv,noheader",
            ],
            text=True,
        ).lower()
        if "ffmpeg" not in apps and "jellyfin" not in apps:
            return
        print("Waiting for the transcode to finish", flush=True)
        time.sleep(30)


class KokoroVoice:
    def __init__(self, models):
        import onnxruntime as ort
        from kokoro_onnx import Kokoro

        model = models / "kokoro-v1.0.fp16-gpu.onnx"
        voices = models / "voices-v1.0.bin"
        hashes = []
        for path in (model, voices):
            with path.open("rb") as f:
                hashes.append(hashlib.file_digest(f, "sha256").hexdigest())
        self.identity = "/".join(["kokoro-onnx-0.4.9", *hashes])
        options = ort.SessionOptions()
        options.intra_op_num_threads = 3
        options.log_severity_level = 3
        session = ort.InferenceSession(
            str(model),
            options,
            providers=[
                (
                    "CUDAExecutionProvider",
                    {
                        "gpu_mem_limit": 3 * 1024**3,
                        "arena_extend_strategy": "kSameAsRequested",
                        "cudnn_conv_algo_search": "HEURISTIC",
                    },
                )
            ],
        )
        if "CUDAExecutionProvider" not in session.get_providers():
            raise RuntimeError("Kokoro needs ONNX Runtime with CUDA enabled")
        self.model = Kokoro.from_session(session, str(voices))

    def speak(self, text, preset):
        lang = "en-gb" if preset.startswith("b") else "en-us"
        phonemes = self.model.tokenizer.phonemize(text, lang)
        if not phonemes.strip():
            return np.zeros(RATE // 12, dtype=np.float32)
        # Keep long unpunctuated text below the model's 510-token window.
        words = phonemes.split(" ")
        chunks = [""]
        for word in words:
            if len(chunks[-1]) + len(word) >= 490:
                chunks.append("")
            chunks[-1] = (chunks[-1] + " " + word).strip()
        samples = []
        for chunk in chunks:
            for start in range(0, len(chunk), 490):
                audio, rate = self.model.create(
                    chunk[start : start + 490],
                    preset,
                    lang=lang,
                    is_phonemes=True,
                    trim=False,
                )
                if rate != RATE or not np.isfinite(audio).all():
                    raise ValueError("Invalid synthesized audio")
                audible = np.flatnonzero(abs(audio) > 0.003)
                if audible.size:
                    audio = audio[max(0, audible[0] - 480) : audible[-1] + 1200]
                samples.append(audio)
        return np.concatenate(samples)


def cached_clip(cache, voice: Voice, text, preset, kind):
    settings = [voice.identity, preset, text, kind, "trim2-thought1"]
    key = hashlib.sha256(json.dumps(settings).encode()).hexdigest()
    path = cache / (key + ".flac")
    if not path.exists():
        audio = voice.speak(text, preset)
        if kind == "thought":
            # Short early reflection, 24 ms, with a quieter dry voice.
            delay = 576
            audio = 0.68 * np.pad(audio, (0, delay)) + 0.065 * np.pad(audio, (delay, 0))
        temp = path.with_suffix(".tmp")
        sf.write(temp, np.clip(audio, -1, 1), RATE, format="FLAC", subtype="PCM_16")
        temp.replace(path)
    audio, rate = sf.read(path, dtype="int16")
    if rate != RATE:
        raise ValueError("Unexpected clip sample rate")
    return key, audio


class XttsVoice:
    identity = "xtts-v2/6c2b0d7/coqui-0.27.5/en-seed1"

    def __init__(self, data, work):
        from pathlib import Path

        self.pcm = work / "xtts.pcm"
        self.process = subprocess.Popen(
            [
                str(data / "xtts-env/bin/python"),
                str(Path(__file__).with_name("xtts_worker.py")),
                str(data / "models/xtts-v2"),
                str(self.pcm),
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
        )
        if self.process.stdout.readline().strip() != "ready":
            self.close()
            raise RuntimeError("XTTS could not load. Check the model and runtime.")

    def speak(self, text, preset):
        self.process.stdin.write(json.dumps([text, preset]) + "\n")
        self.process.stdin.flush()
        if self.process.stdout.readline().strip() != "done":
            raise RuntimeError("XTTS synthesis failed")
        return np.fromfile(self.pcm, dtype="<f4")

    def close(self):
        self.process.stdin.close()
        self.process.wait()
        self.process.stdout.close()
