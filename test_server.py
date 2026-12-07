import io
import os
import wave

os.environ["COHERE_STT_LAZY"] = "1"

import numpy as np
from fastapi.testclient import TestClient

import server


class Fake:
    model_id = "CohereLabs/cohere-transcribe-2.0"

    def __init__(self):
        self.calls = []

    def transcribe(self, audio, language, mode):
        self.calls.append((audio.size, language, mode))
        return "bonjour"


def wav(seconds=1.0):
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(8000)
        w.writeframes((np.sin(np.arange(int(8000 * seconds)) / 5) * 8000).astype("<i2").tobytes())
    return buf.getvalue()


def client():
    fake = Fake()
    return TestClient(server.create_app(load=lambda: fake)), fake


def test_json_transcription_resamples_and_defaults_to_clean_auto():
    c, fake = client()
    with c:
        r = c.post("/v1/audio/transcriptions", files={"file": ("a.wav", wav(), "audio/wav")},
                   data={"model": "whatever", "prompt": "ignored", "temperature": "0"})
    assert r.status_code == 200 and r.json() == {"text": "bonjour"}
    assert fake.calls == [(16000, None, "clean")]


def test_single_language_from_redcast_list_and_text_format():
    c, fake = client()
    with c:
        r = c.post("/v1/audio/transcriptions", files={"file": ("a.wav", wav(), "audio/wav")},
                   data={"languages[]": ["fr"], "response_format": "text", "transcript_mode": "verbatim"})
    assert r.text == "bonjour" and fake.calls[0][1:] == ("fr", "verbatim")


def test_several_or_unknown_languages_fall_back_to_auto():
    assert server.pick_language(None, ["fr", "it"]) is None
    assert server.pick_language("xx", None) is None
    assert server.pick_language("it-IT", None) == "it"


def test_undecodable_audio_is_400():
    c, _ = client()
    with c:
        r = c.post("/v1/audio/transcriptions", files={"file": ("a.wav", b"nope", "audio/wav")})
    assert r.status_code == 400


def test_models_lists_loaded_model():
    c, _ = client()
    with c:
        assert c.get("/v1/models").json()["data"][0]["id"] == "cohere-transcribe-2.0"
