# Render a listening copy

On the 5820, start in `narrator/`. The renderer uses the system CUDA 12 and cuDNN 9 libraries, ffmpeg, and the local Ollama service. Its Python environment lives in this directory.

```sh
uv sync --locked --python 3.11
models="$HOME/.local/share/narrator/models"
mkdir -p "$models"
gh release download model-files-v1.0 --repo thewh1teagle/kokoro-onnx \
  --pattern kokoro-v1.0.fp16-gpu.onnx --pattern voices-v1.0.bin --dir "$models"
tools="$HOME/.local/share/narrator/tools"
mkdir -p "$tools"
gh release download v5.3.0 --repo w3c/epubcheck --pattern epubcheck-5.3.0.zip --dir "$tools"
unzip "$tools/epubcheck-5.3.0.zip" -d "$tools"
source .venv/bin/activate
narrator render novel.epub novel-audio.epub
```

Supply an English EPUB 3 book and a separate output path. Existing publisher overlays stay in place. After EPUBCheck validates the result, the renderer atomically replaces the output. Use `--epubcheck PATH` for another JAR location. The renderer waits for other renders and checks for active GPU transcodes between chapters. Local attribution defaults to the installed `llama3:latest` (8B). Use `--model` to select another installed Ollama model.

For a book you choose to send to Anthropic, add `--attribution haiku`. Store the key in `~/.config/narrator/anthropic.key` with mode 0600, or supply its location with `--key-file`. This option sends spans of text, emphasis information and character names to Anthropic.

Model files and cached render inputs live under `~/.local/share/narrator/`. A retry reuses completed attribution batches and lossless voice clips. Retain the clip cache for selective corrections. See [FORMAT.md](FORMAT.md) for the contents of the EPUB.

To verify a listening copy against EPUB 3.3, run EPUBCheck 5.3.0 and open it in Thorium. In Thorium, start read-aloud with the speaker button and leave “Ignore pre-recorded audio, use TTS” unchecked. [EPUBCheck releases](https://github.com/w3c/epubcheck/releases/tag/v5.3.0)

## Optional XTTS-v2 voices

For personal, noncommercial listening, install the [XTTS-v2 model](https://huggingface.co/coqui/XTTS-v2) under its [Coqui Public Model License](https://huggingface.co/coqui/XTTS-v2/blob/main/LICENSE.txt). The RTX 2080 Ti uses a separate Python 3.11 environment with CUDA 12.4 PyTorch wheels. Start in `narrator/`.

```sh
base="$HOME/.local/share/narrator"
xtts="$base/models/xtts-v2"
mkdir -p "$xtts"
for file in LICENSE.txt config.json vocab.json speakers_xtts.pth model.pth; do
  curl -fL --retry 3 "https://huggingface.co/coqui/XTTS-v2/resolve/6c2b0d7/$file" -o "$xtts/$file" || exit 1
done
uv venv --python 3.11 "$base/xtts-env"
uv pip install --python "$base/xtts-env/bin/python" --index-url https://download.pytorch.org/whl/cu124 \
  --extra-index-url https://pypi.org/simple --index-strategy unsafe-best-match \
  'torch==2.6.0+cu124' 'torchaudio==2.6.0+cu124'
uv pip install --python "$base/xtts-env/bin/python" 'coqui-tts==0.27.5' 'transformers==4.57.1' 'six==1.17.0'
uv run narrator render novel.epub novel-xtts.epub --voice-engine xtts-v2
```

The first successful XTTS render makes it available to the app. XTTS uses its bundled English speakers and verifies both PyTorch checkpoints before loading them. Kokoro remains the default.

## Request a recording on Android

Connect the phone to Tailscale and enter the HTTPS address of the renderer in **Settings → Audiobook Server**. In a downloaded book’s **Details**, tap **Make audiobook**, choose the voice engine and speaker attribution, then tap **Send book**. Ollama runs on the server. Choosing Haiku sends text to Anthropic and requires the server’s API key.

Progress appears in Details and the Android download notification. The phone resumes the request after a network interruption or app restart. Once the recording arrives, open the book and select **Read aloud**. **Remove audio** in Details restores the plain EPUB and keeps the reading position.

Install the queue on the renderer host after setting up ffmpeg, Ollama, Kokoro and EPUBCheck as above. Start in `narrator/` and use a durable source directory for the editable install.

```sh
base="$HOME/.local/share/narrator"
mkdir -p "$base/service-src" "$HOME/.config/systemd/user"
rsync -a --exclude=.venv --exclude=__pycache__ ./ "$base/service-src/"
(cd "$base/service-src" && UV_PROJECT_ENVIRONMENT="$base/service-env" uv sync --locked --python 3.11)
install -m644 deploy/moonleaf-narrator.service "$HOME/.config/systemd/user/"
systemctl --user daemon-reload
systemctl --user enable --now moonleaf-narrator
tailscale serve --bg --https=8445 http://127.0.0.1:8772
```

The service listens on loopback. Tailscale Serve prints the HTTPS address to use on the phone. Job status, uploaded books, validated results and logs are stored in `~/.local/share/narrator/jobs/<job-id>/`. Restarted jobs reuse cached attribution and clips. The phone verifies the download before switching the library entry to the recorded EPUB.
