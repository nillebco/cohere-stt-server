"""OpenAI-compatible /v1/audio/transcriptions for Cohere Transcribe 2, on this Mac.

Loopback only, no auth: clients on this machine (ESP32 assistant server, Redcast)
post multipart audio and get {"text": ...} back. prompt/keywords/temperature are
accepted and ignored — the model takes no free-form prompt.
"""
import asyncio
import logging
import os
import subprocess
import threading
import time
from typing import Annotated, Protocol

import numpy as np
from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.responses import PlainTextResponse

MODEL_ID = os.environ.get("COHERE_STT_MODEL", "CohereLabs/cohere-transcribe-2.0")
DEFAULT_MODE = os.environ.get("COHERE_STT_MODE", "clean")
SAMPLE_RATE = 16_000
MAX_BYTES = 25 * 1024 * 1024
LANGUAGES = {"ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"}
MODES = {"verbatim", "clean"}

log = logging.getLogger("cohere-stt")


class Transcriber(Protocol):
    model_id: str

    def transcribe(self, audio: np.ndarray, language: str | None, mode: str) -> str: ...


class CohereTranscriber:
    def __init__(self, model_id: str = MODEL_ID):
        import torch
        from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

        self.model_id = model_id
        self._torch = torch
        device = "mps" if torch.backends.mps.is_available() else "cpu"
        self.processor = AutoProcessor.from_pretrained(model_id)
        self.model = AutoModelForSpeechSeq2Seq.from_pretrained(model_id, dtype=torch.bfloat16).to(device)
        # MPS is not safe to drive from several threads at once.
        self._lock = threading.Lock()
        self.transcribe(np.zeros(SAMPLE_RATE, dtype=np.float32), "en", DEFAULT_MODE)

    def transcribe(self, audio, language, mode):
        with self._lock, self._torch.inference_mode():
            inputs = self.processor.apply_transcription_request(
                audio, language=language, transcript_mode=mode, sampling_rate=SAMPLE_RATE)
            inputs = inputs.to(self.model.device, dtype=self.model.dtype)
            out = self.model.generate(**inputs)
            return self.processor.decode(
                out, skip_special_tokens=True, audio_chunk_index=inputs["audio_chunk_index"])[0].strip()


def decode(data: bytes) -> np.ndarray:
    """Any container ffmpeg reads → 16 kHz mono float32."""
    proc = subprocess.run(
        ["ffmpeg", "-nostdin", "-loglevel", "error", "-i", "pipe:0",
         "-f", "f32le", "-ac", "1", "-ar", str(SAMPLE_RATE), "pipe:1"],
        input=data, capture_output=True, timeout=60)
    if proc.returncode:
        raise HTTPException(400, f"could not decode audio: {proc.stderr.decode(errors='replace')[:200]}")
    return np.frombuffer(proc.stdout, dtype=np.float32)


def pick_language(language: str | None, languages: list[str] | None) -> str | None:
    """An explicit single language helps short clips; several or none → auto-detect."""
    candidates = [language] if language else (languages or [])
    codes = {c.strip().lower()[:2] for c in candidates if c and c.strip()}
    return codes.pop() if len(codes) == 1 and codes <= LANGUAGES else None


def create_app(load=CohereTranscriber) -> FastAPI:
    app = FastAPI(title="cohere-stt-server")
    state: dict = {}

    @app.on_event("startup")
    def _load():
        started = time.perf_counter()
        state["t"] = load()
        log.info("loaded %s in %.1fs", state["t"].model_id, time.perf_counter() - started)

    @app.get("/health")
    def health():
        return {"status": "ok" if "t" in state else "loading", "model": MODEL_ID}

    @app.get("/v1/models")
    def models():
        model_id = state["t"].model_id if "t" in state else MODEL_ID
        return {"object": "list", "data": [{"id": model_id.split("/")[-1], "object": "model"}]}

    @app.post("/v1/audio/transcriptions")
    async def transcriptions(
        file: Annotated[UploadFile, File()],
        model: Annotated[str | None, Form()] = None,
        language: Annotated[str | None, Form()] = None,
        languages: Annotated[list[str] | None, Form(alias="languages[]")] = None,
        response_format: Annotated[str, Form()] = "json",
        transcript_mode: Annotated[str | None, Form()] = None,
        prompt: Annotated[str | None, Form()] = None,
        temperature: Annotated[float | None, Form()] = None,
    ):
        if "t" not in state:
            raise HTTPException(503, "model is loading")
        data = await file.read(MAX_BYTES + 1)
        if len(data) > MAX_BYTES:
            raise HTTPException(413, "audio exceeds 25 MB")
        mode = transcript_mode if transcript_mode in MODES else DEFAULT_MODE
        audio = await asyncio.to_thread(decode, data)
        lang = pick_language(language, languages)
        started = time.perf_counter()
        text = await asyncio.to_thread(state["t"].transcribe, audio, lang, mode) if audio.size else ""
        log.info("%.2fs audio, lang=%s mode=%s → %.3fs", audio.size / SAMPLE_RATE, lang, mode,
                 time.perf_counter() - started)
        if response_format == "text":
            return PlainTextResponse(text)
        if response_format == "verbose_json":
            return {"text": text, "language": lang, "duration": audio.size / SAMPLE_RATE}
        return {"text": text}

    return app


logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
app = create_app() if os.environ.get("COHERE_STT_LAZY") != "1" else None
