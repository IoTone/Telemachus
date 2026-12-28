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

Which engine to choose for a given machine, with the measurements from each
box side by side, is in [voice-deployment-guide.md](voice-deployment-guide.md).

**An engine not listed here has not been tried.** Speech in the browser is
the `browser-worker` plugin's page; what it measures is in the guide's
"In the browser" section.

## The shell

```sh
nix develop .#voice     # whisper.cpp, Piper, Kokoro, and on Apple Silicon MLX Whisper
```

It is separate from the default shell, and nothing in the build, the unit suite
or the image depends on it.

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

### On Linux with an NVIDIA card

Verified 9 Dec 2026 on red5buntu: Ubuntu 22.04, one RTX 3080 Ti (12 GB),
driver 595, whisper.cpp 1.9.5 from nixpkgs.

- **On Linux the shell takes `whisper-cpp-vulkan`.** nixpkgs' plain
  `whisper-cpp` is CPU-only there. The Vulkan build is in the binary cache and
  needs no unfree licence. CUDA would need both a local compile and
  `allowUnfree`, and buys nothing measurable at this size.
- **On a host that is not NixOS, the Nix Vulkan loader cannot find the
  distribution's driver.** Putting `/usr/lib/x86_64-linux-gnu` on
  `LD_LIBRARY_PATH` does not work: it loads the distribution's older glibc into
  a Nix process, and the program fails to start. `scripts/stage-voice.sh`
  instead builds `$STAGE_DIR/gpu`, which holds:
  - the NVIDIA libraries;
  - their dependencies other than libc;
  - an ICD manifest that names **`libEGL_nvidia.so.0`**.

  Only whisper-server is given this directory. The distribution's own manifest
  names the GLX library, which loads and then refuses to create an instance on
  a host with no display.
- **`stage-voice.sh start` prints the device whisper.cpp chose**, read from its
  own log (`whisper.cpp is running on: GPU (Vulkan0)`), and `status` repeats
  it. A run that falls back to the CPU says so: it is about ten times slower and
  otherwise looks healthy. `STAGE_WHISPER_GPU=off` stops the attempt.
- **Measured:** a 5-second clip took 0.85 s on the GPU, model load included,
  against 9 s on the 8-core CPU. A spoken question took 250–570 ms to transcribe.
- **Piper and Kokoro run on the CPU there.** nixpkgs' torch has no CUDA.
  Kokoro took 0.6–2.1 s for a one-sentence answer, which is acceptable for a
  spoken reply. Piper took 0.15–0.31 s for the same first piece (20 Dec), which
  brought a public kendo answer from 3.4–4.0 s to 1.9–2.8 s;
  `STAGE_SPEECH=piper` selects it.
- **Nothing else may hold the card.** With another service holding 6.9 GB,
  ollama put 8 of qwen2.5:7b's 29 layers on the GPU and answers took 15–18 s
  instead of 3.5 s, with every check green.
- **The chat model is ollama's**, on the GPU through ollama's own CUDA. With
  `qwen2.5:7b` and bge-m3 on the same card, a spoken Pickleball question took
  1.7–3.8 s end to end.

### On Linux with an Intel Arc card

Verified 15 Dec 2026 on an Intel NUC with an Arc **A770M** (16 GB, the
laptop part) beside an Iris Xe iGPU: Ubuntu 24.10, kernel 6.11, `i915`,
Mesa 24.2.8, Intel compute runtime 24.45, Resizable BAR on. Issue #303 has
the full runs.

- **Do not use ollama for chat on this card.** ollama 0.19's Vulkan build
  loaded every layer on the GPU and answered garbage: a repeated phrase from
  `qwen2.5:14b`, brackets and digits from `qwen2.5:7b`. The same models are
  correct on the CPU, and llama.cpp's own Vulkan build is correct on the same
  driver, so the fault is ollama's. **Its bge-m3 embeddings are correct**:
  GPU and CPU vectors for the same text agree to 0.9999. So ollama stays, for
  embeddings only. A check that the server is up does not catch this; read an
  answer.
- **Chat and speech to text: inferzero**, a C++ engine for Intel Arc
  ([rizagp/inferzero](https://github.com/rizagp/inferzero), Apache-2.0), with
  [`deploy/voice/inferzero.service`](../../deploy/voice/inferzero.service).
  Read that unit's notes before starting it by hand. It serves a shell-command
  tool unless given `--no-terminal`. It aborts on SIGTERM. And it needs
  `--think-budget 0` for Qwen3.5.
- **Speech to text is Qwen3-ASR 1.7B inside inferzero, not Whisper.**
  Qwen3-ASR takes about 3.7 GB of card memory; Whisper there takes about
  9.8 GB and does not fit beside the chat model and bge-m3. whisper.cpp on an
  Intel card has not been tried: `stage-voice.sh` does not hand it Intel's
  driver, and says so.
- **Stage it with `STAGE_TRANSCRIBE_URL`**, so the script starts Piper,
  Kokoro and TMach and leaves transcription to inferzero:

  ```sh
  STAGE_MODEL_URL=http://127.0.0.1:8971/v1/chat/completions STAGE_MODEL=qwen \
  STAGE_TRANSCRIBE_URL=http://127.0.0.1:8971/v1/audio/transcriptions \
  STAGE_TRANSCRIBE_MODEL=qwen3-asr scripts/stage-voice.sh start
  ```

  `STAGE_TRANSCRIBE_MODEL` must not contain "whisper", which inferzero routes
  to Whisper.
- **Pin the card.** With an iGPU present, every engine sees two devices:
  - `GGML_VK_VISIBLE_DEVICES` for a Vulkan build;
  - `ONEAPI_DEVICE_SELECTOR=level_zero:0` for SYCL;
  - inferzero chooses the discrete card by itself.

The engines compared, all running Qwen3.5 9B (`UD-Q4_K_XL`, the same file). A
prompt of Diana's size is about 1,930 tokens; the last column is the time to
read it:

| Engine | Answers, EN and JA | Generation | Prompt | Diana's prompt |
|---|---|---|---|---|
| inferzero (`186e904da621`) | correct | 46 tok/s | 1,379 tok/s | ~1.4 s |
| llama.cpp b13304, SYCL | correct | 29 tok/s | 989 tok/s | ~2.0 s |
| llama.cpp b13304, Vulkan | correct | 30 tok/s | 384 tok/s | ~5 s |
| ollama 0.19, Vulkan (qwen2.5) | garbage | 8 tok/s | 59 tok/s | ~33 s |

The SYCL build is the official prebuilt one. It needs Intel's oneAPI runtime,
which installs without sudo from Intel's Python wheels into a venv (about
3 GB). Its log says flash attention falls back to the CPU for this model.

The whole loop, measured with `calibrate-voice.rkt`:
- **Recognition:** Qwen3-ASR in inferzero.
- **Chat:** Qwen3.5 9B in inferzero.
- **Speech:** Kokoro on the CPU (`af_heart`, `jf_alpha`).
- **Utterances:** eight per language, spoken by Kokoro.

| Language | Error rate | Transcribe | First sentence | Speak it | Loop, mean | Loop, worst |
|---|---|---|---|---|---|---|
| English | 0.0% of words | 0.28 s | 0.56 s | 1.33 s | 2.17 s | 4.91 s |
| Japanese | 1.0% of characters | 0.35 s | 0.59 s | 1.26 s | 2.21 s | 3.33 s |

The two Japanese misses were 二つ written as 2つ, and 四号棟 heard as 四号胸.

Through TMach's own `/ask` on the kendo corpus (`kendo-ja/`), ten Japanese
questions were answered:
- in Japanese, with the expected fact and a citation, 10 of 10 (twice);
- in a median of 2.1–2.3 s.

A 15-minute soak of chat, streamed Japanese, transcription and embeddings
together finished 1,571 requests without a failure.

**Not measured:** a person speaking into a microphone. The recordings above
were synthetic, so the error rates are a floor.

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

## Kokoro (text to speech)

Verified 7 Dec 2026, Apple M5 Pro, 48 GB, Kokoro-82M from nixpkgs
(`kokoro` 0-unstable-2025-06-16). English and Japanese.

Kokoro is a Python library, so the repository carries an adapter with the same
contract as Piper's, `deploy/voice/kokoro-openai.py`. The model and voices are
downloaded from Hugging Face on first use.

```sh
HF_HOME=~/.cache/tmach-voice/hf KOKORO_PORT=8963 \
  python3 deploy/voice/kokoro-openai.py
```

A voice's first letter is its language: `af_heart` (American English, the
default), `jf_alpha` (Japanese). Only English and Japanese have their text front
end in the voice shell; other languages are refused by name. `response_format`
is `wav` or `pcm`, and `pcm` is sent one sentence at a time at 24 kHz.

Notes:

- **Leave it on the CPU.** `KOKORO_DEVICE=mps` (with
  `PYTORCH_ENABLE_MPS_FALLBACK=1`) was measured at about twice the CPU's time on
  this box.
- It is slower than Piper: about a tenth of real time against Piper's
  thirtieth. A first sentence takes 0.6 to 1 s to speak, against 0.15 to 0.25 s.
- Japanese readings are not always right: 四号棟 was read *yon gō mune*.
  Listen with `--keep` before choosing it for Japanese.
- Its Japanese needs `mojimoji`, which is not in nixpkgs; the shell builds it
  from PyPI (`nix/voice/mojimoji.nix`, the hash checked against PyPI's).

## MLX Whisper (speech to text, Apple Silicon only)

Verified 7 Dec 2026, same box, `mlx-whisper` 0.4.3 with MLX 0.32.5.

```sh
HF_HOME=~/.cache/tmach-voice/hf MLX_WHISPER_PORT=8964 \
  python3 deploy/voice/mlx-whisper-openai.py
export TMACH_TRANSCRIBE_URL=http://127.0.0.1:8964/v1/audio/transcriptions
```

The model is `MLX_WHISPER_MODEL`, default `mlx-community/whisper-large-v3-turbo`,
fixed when the server starts. The request's `language` is passed through; the
request's `model` is ignored. Any audio `ffmpeg` can read is accepted.

Notes:

- **MLX here comes from Apple's wheels, not nixpkgs.** nixpkgs' `mlx` is built
  without Metal and runs on the CPU, where the same clip took 7.7 s against
  0.8 s. `GET /health` reports the device; it should say `gpu`.
- On this box it is no faster than whisper.cpp, which also uses the GPU. It is
  here because it is the engine some Apple Silicon deployments already run.
- Transcriptions run one at a time: two at once on one GPU are slower together
  than one after the other.

## Staging the whole audio path

`scripts/stage-voice.sh start` starts the engines above and a TMach instance
that uses them, from the checkout it is run in:

| | Default |
|---|---|
| TMach | `127.0.0.1:8965`, its own database and data directory |
| Engines | whisper.cpp `8961`, Piper `8962`, Kokoro `8963`, MLX Whisper `8964` (Apple Silicon only) |
| State | `~/tmach-stage/`: pidfiles, logs, `credentials`, `token`, both files mode 600 |

`status` reports what is up and `stop` stops what the script started.

**Scratch files go in `~/tmach-stage/tmp`.** An engine started by an earlier version of the script still
uses a folder under `/tmp`, which macOS empties every few days; transcription then
fails with `FileNotFoundError`. Run `stop` and then `start` once to move it.

**TMach speaks with Kokoro unless `STAGE_SPEECH=piper`.** Both engines start
either way, so switching is a restart of TMach. `STAGE_SPEECH_VOICE` and
`STAGE_SPEECH_VOICE_JA` change the voices; the defaults follow the engine
(`af_heart` and `jf_alpha` for Kokoro, `en_US-lessac-medium` and
`ja_JP-hi_fi_captain-medium` for Piper).

**Transcription can come from an engine the script does not start.** Set
`STAGE_TRANSCRIBE_URL` to its `/v1/audio/transcriptions` and
`STAGE_TRANSCRIBE_MODEL` to the model name it expects. The script then neither
needs, starts nor warms whisper.cpp. That is how an Intel Arc box is staged
(above).

**The staged instance is a second TMach, not your existing one.** It starts
from an empty database and bootstraps one operator, `stage-admin`, whose
password is generated and written to `~/tmach-stage/credentials`. That account
exists nowhere else. A TMach already running on the same box (on `8835`, say)
keeps its own accounts, its own code and its own configuration, and gets no
voice features from the stage. Each box that runs the script gets a different
password, so read the file on the box whose instance you are signing in to.

### Reaching it

Everything binds to `127.0.0.1`, so the stage is reachable only from the box it
runs on. From another machine, pick one:

- **An SSH tunnel**, for a browser. A different local port avoids a clash with
  a stage on your own machine:

  ```sh
  ssh -L 8966:127.0.0.1:8965 <host>
  ```

  Then open `http://localhost:8966` and sign in as `stage-admin`.

- **ngrok**, for a device outside your network. HTTPS on a domain you have
  reserved:

  ```sh
  ngrok http --url <your-domain> 8965
  ```

  A device that cannot do TLS can use a plain TCP endpoint instead, and speak
  HTTP to the `tcp://host:port` ngrok prints. **Everything on that endpoint
  travels unencrypted**, the sign-in password and every bearer token included,
  so use it only for a stage with nothing in it worth protecting, and stop it
  when the test is over. On a free ngrok plan the TCP address changes every
  time ngrok restarts.

  A plan with one agent session cannot run two `ngrok` processes, so to have
  both endpoints at once, put them in one config file:

  ```yaml
  version: "3"
  endpoints:
    - name: stage-https
      url: https://<your-domain>
      upstream:
        url: 8965
    - name: stage-tcp
      url: tcp://
      upstream:
        url: 8965
  ```

  and start them together, naming your main config first so its auth token is
  read:

  ```sh
  ngrok start --all --config "<your ngrok.yml>" --config <this file>
  ```

A wrong password three times blocks sign-in for up to a minute, the right
password included, so wait a minute rather than retrying.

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

### 7 Dec 2026: Kokoro and MLX Whisper beside them

Same box, same eight utterances per language, whisper large-v3-turbo in both
recognisers, one run of each combination. Two runs of the same combination
differed by up to 0.3 s in transcription time, so read these to compare
engines, not to the hundredth of a second.

| Recogniser | Synthesiser | Language | Error rate | Transcribe | Speak first sentence | Loop, mean | Loop, worst |
|---|---|---|---|---|---|---|---|
| whisper.cpp | Piper | English | 2.3% of words | 0.77 s | 0.15 s | 1.48 s | 2.17 s |
| whisper.cpp | Piper | Japanese | 2.1% of characters | 0.84 s | 0.24 s | 1.78 s | 2.65 s |
| MLX Whisper | Piper | English | 1.1% of words | 0.54 s | 0.14 s | 1.17 s | 1.36 s |
| MLX Whisper | Piper | Japanese | 2.1% of characters | 0.56 s | 0.21 s | 1.38 s | 2.08 s |
| whisper.cpp | Kokoro (CPU) | English | 2.3% of words | 0.48 s | 0.62 s | 1.58 s | 1.89 s |
| whisper.cpp | Kokoro (CPU) | Japanese | 1.6% of characters | 0.50 s | 1.02 s | 2.26 s | 3.94 s |
| MLX Whisper | Kokoro (CPU) | English | 2.3% of words | 0.51 s | 0.67 s | 1.65 s | 2.29 s |
| MLX Whisper | Kokoro (CPU) | Japanese | 1.6% of characters | 0.50 s | 0.85 s | 1.94 s | 3.03 s |

The error rate is the recogniser's on speech the synthesiser made, so a
different synthesiser changes it too. Kokoro's lower Japanese rate means its
speech was easier to recognise, not that the recogniser improved. Neither
number says how the speech sounds.

