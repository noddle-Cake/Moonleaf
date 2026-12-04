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
