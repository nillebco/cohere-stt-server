# cohere-stt-server

Local OpenAI-compatible `POST /v1/audio/transcriptions` for [Cohere Transcribe 2](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) (2B, Apache 2.0) on Apple silicon (MPS, bf16). Loopback only, no auth. Used by the ESP32 assistant server and Redcast dictation.

- Form fields: `file` (any container ffmpeg reads), `language` or `languages[]` (one supported code → explicit, else auto-detect), `transcript_mode` (`clean` default, or `verbatim`), `response_format` (`json`, `text`, `verbose_json`). `model`, `prompt`, `temperature` are accepted and ignored.
- `GET /health`, `GET /v1/models`.
- Env: `COHERE_STT_MODEL` (default `CohereLabs/cohere-transcribe-2.0`; `-nano` for the 450M), `COHERE_STT_MODE`.
- ~0.15 s p50 per short utterance on an M4 Max; ~5 GB RAM.

## Run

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

## Test

```sh
uv run pytest -q
```
