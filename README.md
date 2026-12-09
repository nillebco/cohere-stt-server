# cohere-stt-server

Local, offline, OpenAI-compatible speech-to-text: `POST /v1/audio/transcriptions` on `127.0.0.1:8179`, backed by [Cohere Transcribe 2](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) (Apache 2.0). Point any dictation app that accepts a custom OpenAI transcription URL at it (FreeFlow, Redcast, the ESP32 assistant).

## Install (recommended): CrispASR, macOS / Linux / Windows

A one-command installer downloads a pinned [CrispASR](https://github.com/CrispStrobe/CrispASR) build (single native binary, no Python) and the GGUF weights, verifies their SHA-256, and starts the server at login.

```sh
# macOS / Linux
curl -fsSL https://raw.githubusercontent.com/nillebco/cohere-stt-server/main/install.sh | sh
# options: sh install.sh --model nano | --cpu | --port N | --uninstall
```

```powershell
# Windows (PowerShell)
irm https://raw.githubusercontent.com/nillebco/cohere-stt-server/main/install.ps1 -OutFile install.ps1
powershell -ExecutionPolicy Bypass -File install.ps1   # -Model nano | -Cpu | -Port N | -Uninstall
```

- Models: `2b` (default, q8_0, 2.3 GB download) or `nano` (450M, 0.5 GB; faster, weaker on mixed languages and short English).
- GPU: Metal on Apple silicon, CUDA on Windows when `nvidia-smi` is present; otherwise CPU. On an M4 Max CPU the 2B model transcribes a ~3 s utterance in ~0.2 s.
- Runs as launchd `co.nillebco.cohere-stt` (macOS), systemd user unit `cohere-stt` (Linux), or scheduled task `cohere-stt` (Windows). Files and logs: `~/Library/Application Support/cohere-stt`, `~/.local/share/cohere-stt`, `%LOCALAPPDATA%\cohere-stt`.
- Transcript mode is `clean` (no "uh/um"). Any API key is accepted; the `model` field is ignored. WAV, M4A, MP3, AIFF uploads work.
- The Windows installer has not been tested on a real machine yet.

## Client setup

**FreeFlow** — Settings: Transcription API URL `http://127.0.0.1:8179/v1`, Transcription API key `local`, model `cohere-transcribe-2.0`. Fully offline (no Groq): also set the main API URL to the same server with key `local`, turn on *Preserve exact wording* and turn off context capture.

**Redcast** — Settings → AI → OpenAI-compatible connection `http://127.0.0.1:8179/v1`, model `cohere-transcribe-2.0`; Settings → Dictation → cloud transcription on that route.

**ESP32 assistant** — `stt_provider = "local"`, `stt_base_url = "http://127.0.0.1:8179/v1"`.

## Alternative: Python server (Apple silicon, transformers)

The original implementation in `server.py` (transformers + MPS, bf16). Same API, plus per-request `transcript_mode`; ~5 GB RAM; needs Python 3.12, uv and ffmpeg.

- Form fields: `file` (any container ffmpeg reads), `language` or `languages[]` (one supported code → explicit, else auto-detect), `transcript_mode` (`clean` default, or `verbatim`), `response_format` (`json`, `text`, `verbose_json`). `model`, `prompt`, `temperature` are accepted and ignored.
- Env: `COHERE_STT_MODEL` (default `CohereLabs/cohere-transcribe-2.0`; `-nano` for the 450M), `COHERE_STT_MODE`.

### Run

```sh
uv sync
uv run uvicorn server:app --host 127.0.0.1 --port 8179
```

As a launchd agent (port 8179):

```sh
mkdir -p logs
cp deploy/co.nillebco.cohere-stt.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/co.nillebco.cohere-stt.plist
curl -s localhost:8179/health
```

The plist sets `HF_HUB_OFFLINE=1`: download the weights once with a manual run first.

### Test

```sh
uv run pytest -q
```
