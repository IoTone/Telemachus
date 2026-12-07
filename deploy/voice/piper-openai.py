#!/usr/bin/env python3
"""An OpenAI-compatible /v1/audio/speech endpoint over Piper.

Piper has no such endpoint of its own. TMach's speech seam speaks that wire and
nothing engine-specific (VAG-5), so this adapter is the whole of what Piper
needs to be usable. Standard library plus `piper`; nothing else.

    PIPER_VOICES=/path/to/voices PIPER_PORT=8962 python3 piper-openai.py

Request:  POST /v1/audio/speech  {"input": "...", "voice": "en_US-lessac-medium",
                                  "response_format": "wav" | "pcm"}
Response: audio/wav, or raw 16-bit little-endian mono PCM sent sentence by
          sentence (chunked), with the sample rate in X-Sample-Rate.
Health:   GET /health

A voice is a `<name>.onnx` file (with its `.onnx.json`) in PIPER_VOICES. The
name is matched against the directory listing, never joined into a path, so a
request cannot name a file outside it.
"""
import io
import json
import os
import sys
import threading
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from piper import PiperVoice

HOST = os.environ.get("PIPER_HOST", "127.0.0.1")
PORT = int(os.environ.get("PIPER_PORT", "8962"))
VOICES_DIR = os.environ.get("PIPER_VOICES", "")
DEFAULT_VOICE = os.environ.get("PIPER_DEFAULT_VOICE", "")
MAX_INPUT = int(os.environ.get("PIPER_MAX_INPUT", "4096"))  # OpenAI's own limit

_voices = {}
_lock = threading.Lock()


def available():
    return sorted(f[:-5] for f in os.listdir(VOICES_DIR) if f.endswith(".onnx"))


def voice_for(name):
    names = available()
    if not names:
        raise LookupError("no voices in PIPER_VOICES")
    if not name or name not in names:
        if name and name not in ("alloy", "default"):
            raise LookupError("unknown voice; available: " + ", ".join(names))
        name = DEFAULT_VOICE if DEFAULT_VOICE in names else names[0]
    with _lock:
        if name not in _voices:
            _voices[name] = PiperVoice.load(os.path.join(VOICES_DIR, name + ".onnx"))
        return _voices[name]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # one line per request, no body
        sys.stderr.write("piper-openai: " + (fmt % args) + "\n")

    def _json(self, status, obj):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            self._json(200, {"ok": True, "voices": available()})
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
            voice = voice_for(req.get("voice"))
        except LookupError as e:
            return self._json(400, {"error": {"message": str(e)}})
        except (ValueError, json.JSONDecodeError):
            return self._json(400, {"error": {"message": "the body is not JSON"}})

        if fmt == "wav":
            buf = io.BytesIO()
            with wave.open(buf, "wb") as w:
                voice.synthesize_wav(text, w)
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
        self.send_header("X-Sample-Rate", str(voice.config.sample_rate))
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        for chunk in voice.synthesize(text):
            data = chunk.audio_int16_bytes
            self.wfile.write(b"%x\r\n" % len(data) + data + b"\r\n")
            self.wfile.flush()
        self.wfile.write(b"0\r\n\r\n")


if __name__ == "__main__":
    if not VOICES_DIR or not os.path.isdir(VOICES_DIR):
        sys.exit("piper-openai: set PIPER_VOICES to a directory of .onnx voices")
    if not available():
        sys.exit("piper-openai: no .onnx voices in " + VOICES_DIR)
    print("piper-openai: http://%s:%d/v1/audio/speech  voices: %s"
          % (HOST, PORT, ", ".join(available())), flush=True)
    ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
