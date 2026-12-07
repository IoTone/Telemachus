#!/usr/bin/env python3
"""An OpenAI-compatible /v1/audio/speech endpoint over Kokoro.

Kokoro (hexgrad/Kokoro-82M) is a Python library with no server of its own.
TMach's speech seam speaks the OpenAI wire and nothing engine-specific (VAG-5),
so this adapter is the whole of what Kokoro needs. It has the same contract as
piper-openai.py, so a deployer can swap one for the other by changing a URL.

    KOKORO_PORT=8963 python3 kokoro-openai.py

Request:  POST /v1/audio/speech  {"input": "...", "voice": "af_heart",
                                  "response_format": "wav" | "pcm"}
Response: audio/wav, or raw 16-bit little-endian mono PCM at 24 kHz sent one
          sentence at a time (chunked), with the sample rate in X-Sample-Rate.
Health:   GET /health

A voice's first letter is its language (a: American English, b: British
English, j: Japanese). Only English and Japanese have their dependencies in
`nix develop .#voice`; other languages are refused here rather than failing
inside Kokoro. The model and the voices are downloaded from Hugging Face on
first use into HF_HOME, so set that to a directory you keep.
"""
import io
import json
import os
import re
import sys
import threading
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np
from kokoro import KPipeline

HOST = os.environ.get("KOKORO_HOST", "127.0.0.1")
PORT = int(os.environ.get("KOKORO_PORT", "8963"))
DEFAULT_VOICE = os.environ.get("KOKORO_DEFAULT_VOICE", "af_heart")
DEVICE = os.environ.get("KOKORO_DEVICE") or None  # cpu, mps; None lets Kokoro choose
MAX_INPUT = int(os.environ.get("KOKORO_MAX_INPUT", "4096"))  # OpenAI's own limit
REPO = "hexgrad/Kokoro-82M"
SAMPLE_RATE = 24000

# The language codes whose text front end is installed by the voice shell.
LANGS = {"a": "American English", "b": "British English", "j": "Japanese"}
VOICE_NAME = re.compile(r"^[a-z][fm]_[a-z0-9]+$")
# A sentence end in either script, so pcm can stream one sentence at a time.
SENTENCES = r"(?<=[.!?。！？])\s*"

_pipelines = {}
_lock = threading.Lock()


def pipeline_for(voice):
    if not voice or voice in ("alloy", "default"):
        voice = DEFAULT_VOICE
    if not VOICE_NAME.match(voice):
        raise LookupError("voice must look like af_heart or jf_alpha")
    lang = voice[0]
    if lang not in LANGS:
        raise LookupError("voice language must be one of: "
                          + ", ".join("%s (%s)" % kv for kv in LANGS.items()))
    with _lock:
        if lang not in _pipelines:
            _pipelines[lang] = KPipeline(lang_code=lang, repo_id=REPO, device=DEVICE)
        return voice, _pipelines[lang]


def pcm16(audio):
    a = audio.detach().cpu().numpy() if hasattr(audio, "detach") else np.asarray(audio)
    return (np.clip(a, -1.0, 1.0) * 32767).astype("<i2").tobytes()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # one line per request, no body
        sys.stderr.write("kokoro-openai: " + (fmt % args) + "\n")

    def _json(self, status, obj):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            self._json(200, {"ok": True, "languages": sorted(LANGS),
                             "loaded": sorted(_pipelines), "default_voice": DEFAULT_VOICE})
        else:
            self._json(404, {"error": {"message": "not found"}})

    def do_POST(self):
        if self.path != "/v1/audio/speech":
            return self._json(404, {"error": {"message": "not found"}})
        try:
            n = int(self.headers.get("Content-Length", "0"))
            req = json.loads(self.rfile.read(n) or b"{}")
            text = req.get("input")
            if not isinstance(text, str) or not text.strip():
                return self._json(400, {"error": {"message": "input is required"}})
            if len(text) > MAX_INPUT:
                return self._json(400, {"error": {"message": "input is longer than %d characters" % MAX_INPUT}})
            fmt = req.get("response_format") or "wav"
            if fmt not in ("wav", "pcm"):
                return self._json(400, {"error": {"message": "response_format must be wav or pcm"}})
            voice, pipe = pipeline_for(req.get("voice"))
            chunks = pipe(text, voice=voice, split_pattern=SENTENCES)
            first = next(chunks, None)  # an unknown voice fails here, before any 200
        except LookupError as e:
            return self._json(400, {"error": {"message": str(e)}})
        except (ValueError, json.JSONDecodeError):
            return self._json(400, {"error": {"message": "the body is not JSON"}})
        except Exception as e:  # Kokoro could not load the voice or the model
            sys.stderr.write("kokoro-openai: %s\n" % e)
            return self._json(400, {"error": {"message": "the voice could not be loaded"}})

        parts = [] if first is None else [first]

        if fmt == "wav":
            audio = b"".join(pcm16(c.audio) for c in parts + list(chunks) if c.audio is not None)
            buf = io.BytesIO()
            with wave.open(buf, "wb") as w:
                w.setnchannels(1)
                w.setsampwidth(2)
                w.setframerate(SAMPLE_RATE)
                w.writeframes(audio)
            body = buf.getvalue()
            self.send_response(200)
            self.send_header("Content-Type", "audio/wav")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        # pcm: one chunk per sentence, so the caller hears the first sentence
        # while the rest is still being made.
        self.send_response(200)
        self.send_header("Content-Type", "audio/pcm")
        self.send_header("X-Sample-Rate", str(SAMPLE_RATE))
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        for c in _chain(parts, chunks):
            if c.audio is None:
                continue
            data = pcm16(c.audio)
            self.wfile.write(b"%x\r\n" % len(data) + data + b"\r\n")
            self.wfile.flush()
        self.wfile.write(b"0\r\n\r\n")


def _chain(head, rest):
    yield from head
    yield from rest


if __name__ == "__main__":
    print("kokoro-openai: http://%s:%d/v1/audio/speech  default voice: %s"
          % (HOST, PORT, DEFAULT_VOICE), flush=True)
    ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
