#!/usr/bin/env python3
"""An OpenAI-compatible /v1/audio/transcriptions endpoint over MLX Whisper.

MLX Whisper runs Whisper on the Apple GPU through MLX and has no server of its
own. TMach's transcription seam (TMACH_TRANSCRIBE_URL) speaks the OpenAI wire
and nothing engine-specific (VAG-5), so this adapter is the whole of what it
needs. Apple Silicon only.

    MLX_WHISPER_PORT=8964 python3 mlx-whisper-openai.py

Request:  POST /v1/audio/transcriptions, multipart/form-data with
          file (the audio), and optionally language ("en", "ja", ...),
          response_format ("json", the default, "text" or "verbose_json"),
          model (ignored: the model is MLX_WHISPER_MODEL, chosen when the
          server starts).
Response: {"text": "..."}, the text alone, or for verbose_json the text with
          the detected language, the duration in seconds and the segments.
          TMach's seam asks for verbose_json, because it records the duration
          and the language on the recording.
Health:   GET /health

Any audio ffmpeg can read is accepted; ffmpeg must be on PATH, which the voice
shell provides. The model is downloaded from Hugging Face on first use into
HF_HOME, so set that to a directory you keep.
"""
import email.parser
import email.policy
import json
import os
import re
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import mlx.core as mx
import mlx_whisper

HOST = os.environ.get("MLX_WHISPER_HOST", "127.0.0.1")
PORT = int(os.environ.get("MLX_WHISPER_PORT", "8964"))
MODEL = os.environ.get("MLX_WHISPER_MODEL", "mlx-community/whisper-large-v3-turbo")
MAX_BYTES = int(os.environ.get("MLX_WHISPER_MAX_BYTES", str(25 * 1024 * 1024)))  # OpenAI's limit
LANGUAGE = re.compile(r"^[a-z]{2,3}$")

# One transcription at a time: MLX runs on one GPU, and two concurrent
# transcriptions are slower together than one after the other.
_gpu = threading.Lock()


def parse_multipart(content_type, body):
    msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
        b"Content-Type: " + content_type.encode("latin-1") + b"\r\n\r\n" + body)
    if not msg.is_multipart():
        raise ValueError("the body is not multipart/form-data")
    fields, audio = {}, None
    for part in msg.iter_parts():
        name = part.get_param("name", header="content-disposition")
        if name == "file":
            audio = part.get_payload(decode=True)
        elif name:
            fields[name] = (part.get_payload(decode=True) or b"").decode("utf-8", "replace").strip()
    return fields, audio


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # one line per request, no body
        sys.stderr.write("mlx-whisper-openai: " + (fmt % args) + "\n")

    def _send(self, status, body, ctype):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _json(self, status, obj):
        self._send(status, json.dumps(obj, ensure_ascii=False).encode(), "application/json")

    def _error(self, status, message):
        self._json(status, {"error": {"message": message}})

    def do_GET(self):
        if self.path == "/health":
            self._json(200, {"ok": True, "model": MODEL, "device": str(mx.default_device())})
        else:
            self._error(404, "not found")

    def do_POST(self):
        if self.path != "/v1/audio/transcriptions":
            return self._error(404, "not found")
        n = int(self.headers.get("Content-Length", "0"))
        if n > MAX_BYTES:
            return self._error(413, "the audio is larger than %d bytes" % MAX_BYTES)
        try:
            fields, audio = parse_multipart(self.headers.get("Content-Type", ""), self.rfile.read(n))
        except ValueError as e:
            return self._error(400, str(e))
        if not audio:
            return self._error(400, "file is required")
        fmt = fields.get("response_format") or "json"
        if fmt not in ("json", "text", "verbose_json"):
            return self._error(400, "response_format must be json, text or verbose_json")
        lang = fields.get("language") or None
        if lang is not None and not LANGUAGE.match(lang):
            return self._error(400, "language must be a language code such as en or ja")

        with tempfile.NamedTemporaryFile(prefix="mlx-whisper-", suffix=".audio") as f:
            f.write(audio)
            f.flush()
            try:
                with _gpu:
                    result = mlx_whisper.transcribe(f.name, path_or_hf_repo=MODEL, language=lang)
            except Exception as e:  # ffmpeg could not read it, or the model failed
                sys.stderr.write("mlx-whisper-openai: %s\n" % e)
                return self._error(400, "the audio could not be transcribed")
        text = (result.get("text") or "").strip()
        if fmt == "text":
            return self._send(200, text.encode(), "text/plain; charset=utf-8")
        if fmt == "verbose_json":
            return self._json(200, verbose(result, text, lang))
        self._json(200, {"text": text})


def verbose(result, text, asked):
    """OpenAI's verbose_json shape. The duration is the end of the last segment:
    MLX Whisper does not report the audio's length, and a recording that ends
    in silence is reported a little short rather than not at all."""
    segs = [{"id": i, "start": float(s.get("start", 0.0)), "end": float(s.get("end", 0.0)),
             "text": (s.get("text") or "").strip()}
            for i, s in enumerate(result.get("segments") or [])]
    out = {"task": "transcribe", "language": result.get("language") or asked,
           "text": text, "segments": segs}
    if segs:
        out["duration"] = segs[-1]["end"]
    return out


if __name__ == "__main__":
    print("mlx-whisper-openai: http://%s:%d/v1/audio/transcriptions  model: %s  device: %s"
          % (HOST, PORT, MODEL, mx.default_device()), flush=True)
    ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
