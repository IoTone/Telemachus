# Speech engines for voice agents

TMach does not pick a speech engine (decisions VAG‑5 and VAG‑15 in
`docs/design/decisions.md`; the design is
[`docs/design/voice-agents.md`](../design/voice-agents.md)). It speaks two
OpenAI-compatible paths and nothing engine-specific:

- speech to text: `POST /v1/audio/transcriptions` (built, the voice-notes seam);
- text to speech: `POST /v1/audio/speech` (the seam is designed, not built yet).

Any engine with those paths is usable by configuration. This page holds a
recipe for each engine **that has been run**, with the date and the box, and
the tool for measuring your own.

**An engine not listed here has not been tried.** Kokoro, MLX Whisper and
speech in the browser are named in the design and have no recipe yet.

## The shell

```sh
nix develop .#voice     # whisper.cpp and Piper; separate from the default shell
```

Models and voices are not in the Nix store. The recipes keep them in
`~/.cache/tmach-voice/`; any directory works.

## whisper.cpp (speech to text)

Verified 5 Dec 2026, Apple M5 Pro, 48 GB, whisper.cpp 1.9.2 from nixpkgs.

```sh
mkdir -p ~/.cache/tmach-voice/models
whisper-cpp-download-ggml-model large-v3-turbo ~/.cache/tmach-voice/models
whisper-server -m ~/.cache/tmach-voice/models/ggml-large-v3-turbo.bin \
  --host 127.0.0.1 --port 8961 \
  --inference-path /v1/audio/transcriptions -l auto
```

`--inference-path` is what makes it answer on the OpenAI path; its default is
`/inference`. The platform's existing seam then works unchanged:

```sh
export TMACH_TRANSCRIBE_URL=http://127.0.0.1:8961/v1/audio/transcriptions
export TMACH_TRANSCRIBE_MODEL=whisper-large-v3-turbo
```

Notes:

- The transcript carries a newline at each segment break. Treat whitespace as
  whitespace when comparing or displaying it.
- It expects 16-bit WAV. Add `--convert` (needs `ffmpeg` on the server's PATH)
  to accept other formats.
- It writes digits for spoken numbers ("building 4" for "building four"), in
  both languages.

## Piper (text to speech)

Verified 5 Dec 2026, same box, piper-tts 1.8.0 from nixpkgs. Runs on the CPU.

Piper has no OpenAI-compatible endpoint, so the repository carries a small
adapter, `deploy/voice/piper-openai.py` (standard library plus `piper`).

```sh
mkdir -p ~/.cache/tmach-voice/piper && cd ~/.cache/tmach-voice/piper
base=https://huggingface.co/rhasspy/piper-voices/resolve/main
for f in en/en_US/lessac/medium/en_US-lessac-medium \
         ja/ja_JP/hi_fi_captain/medium/ja_JP-hi_fi_captain-medium; do
  curl -sLO "$base/$f.onnx"; curl -sLO "$base/$f.onnx.json"
done
cd -    # back to the repository root

PIPER_VOICES=~/.cache/tmach-voice/piper PIPER_PORT=8962 \
  python3 deploy/voice/piper-openai.py
```

The request's `voice` is the file name without `.onnx`. `response_format` is
`wav` (the default) or `pcm`, which is sent one sentence at a time so playback
can start before the whole text is synthesised. `GET /health` lists the voices.
It binds to loopback unless `PIPER_HOST` says otherwise, and it has no
authentication of its own: keep it on loopback or behind something that has.

Each voice has its own licence; read the voice's model card before shipping it.

## Measuring your own

`refimpl/racketmaximus/test/calibrate-voice.rkt` runs a fixed set of utterances
through the engines you point it at. From `refimpl/racketmaximus/` inside
`nix develop`:

```sh
racket test/calibrate-voice.rkt \
  --stt-url  http://127.0.0.1:8961/v1/audio/transcriptions \
  --tts-url  http://127.0.0.1:8962/v1/audio/speech \
  --voice-en en_US-lessac-medium --voice-ja ja_JP-hi_fi_captain-medium \
  --chat-url http://127.0.0.1:11434/v1/chat/completions \
  --chat-model qwen2.5:7b-instruct --show
```

It reports, per language: the time and real-time factor of each engine, the
transcription error rate (by word for English, by character for Japanese), and
the whole loop from the end of speech to the first audible word of the reply.

Useful options: `--recordings <dir>` to use real recordings named
`<id>.<lang>.wav`, `--keep <dir>` to save the synthesised audio so a person can
listen to it, `--out <file>` for JSON, `--langs en` for one language, and
`--fixtures <file>` for your own utterances.

Read its results with three limits in mind:

- **Without `--recordings` the error rate is a floor.** The speech the
  recogniser hears was made by the synthesiser under test, which is cleaner
  than a person in a room.
- **The error rate is strict about spelling.** A digit for a spelled-out
  number, and a homophone written with different characters, both count.
  `--show` prints every mismatch.
- **It does not judge how the speech sounds.** Use `--keep` and listen.

## Reference numbers from one box

5 Dec 2026, Apple M5 Pro, 48 GB. Eight utterances per language, speech made by
Piper, chat model `qwen2.5:7b-instruct` on ollama, everything on loopback.
These are one machine's measurements for comparing engines, not a
recommendation and not a benchmark.

| Whisper model | Language | Error rate | Transcribe | Loop, mean | Loop, worst |
|---|---|---|---|---|---|
| large-v3-turbo | English | 2.3% of words | 0.49 s | 1.09 s | 1.36 s |
| large-v3-turbo | Japanese | 2.1% of characters | 0.50 s | 1.32 s | 1.99 s |
| base | English | 11.5% of words | 0.12 s | 0.87 s | 1.25 s |
| base | Japanese | 17.7% of characters | 0.10 s | 1.14 s | 1.57 s |

The loop is transcription, then the chat model's first sentence (0.5–0.8 s),
then Piper speaking that sentence (0.1–0.25 s). Piper synthesised about forty
times faster than real time.

Two things these numbers do not include: recording and playback on a client,
and any network between the client and the server.
