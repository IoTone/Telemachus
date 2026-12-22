# Choosing hardware and engines for voice

This guide is for deciding how to lay out a voice deployment: which machine
runs which engine, and what that costs in speed and in sound. It is built
from three machines we have measured, not from vendor figures. How to install
each engine is in [voice-engines.md](voice-engines.md); this page says which
one to pick.

Every figure here is one machine's measurement on one day. Use them to compare
choices, not as a promise for your hardware.

## The short answer

| You have | Chat model | Speech to text | Speech out | A spoken answer starts in |
|---|---|---|---|---|
| An Apple Silicon Mac | ollama (or the Ollama app), MLX build of the voice model | MLX Whisper or whisper.cpp | Piper for speed, Kokoro for sound | 1.1–1.8 s (loop on loopback) |
| An NVIDIA card, 12 GB or more | ollama, CUDA | whisper.cpp, Vulkan | Piper for speed, Kokoro for sound | 1.9–2.8 s with Piper, 3.4–4.0 s with Kokoro (through an SSH tunnel) |
| An Intel Arc card | **inferzero**, not ollama | Qwen3-ASR inside inferzero | Piper or Kokoro on the CPU | 2.1–2.3 s median (Kokoro) |
| A browser with WebGPU (the visitor's own device) | Qwen 3.5 through WebLLM; 4B for accuracy | Whisper base | Kokoro on WebGPU (not on WebAssembly: slower than real time) | not measured end to end yet; on a Mac, first token 0.17 s with 4B, a sentence synthesised at 0.09× real time |
| A phone (Galaxy A25 and iPhone 14 Pro, measured) | none in the browser: 0.86 tok/s with 0.8B | the server's | the server's (WebGPU speech ran out of memory on both; WebAssembly too slow or hung) | use it as a thin client |

The two choices that matter most:

1. **The chat model must fit on the GPU, every layer of it.** A model that
   spills to the CPU is several times slower and still answers correctly, so
   nothing reports it. See [Things that cost speed silently](#things-that-cost-speed-silently).
2. **Piper or Kokoro.** On a machine whose speech runs on the CPU (every Linux
   box we have), Kokoro takes 1–2 s to speak a first sentence and Piper
   0.15–0.3 s. Kokoro sounds noticeably more natural. This is a choice about
   your audience, and the stage lets you switch with one setting.

## The three machines

| | Mac | red5buntu | whatthenuc |
|---|---|---|---|
| Hardware | Apple M5 Pro, 48 GB unified memory | RTX 3080 Ti 12 GB, 8 cores, 31 GB RAM | Intel NUC 12, Arc A770M 16 GB (Resizable BAR on) plus Iris Xe, 30 GB RAM |
| OS | macOS | Ubuntu 22.04, driver 595 | Ubuntu 24.10, kernel 6.11, `i915`, Mesa 24.2.8 |
| Chat engine | ollama | ollama 0.30.7, CUDA | inferzero `186e904da621` |
| Chat model | qwen2.5:7b-instruct; qwen3.5:4b-mlx for Diana's device | qwen2.5:7b (4.4 GiB) | Qwen3.5 9B `UD-Q4_K_XL` (6.1 GB) |
| Embeddings | bge-m3 on ollama | bge-m3 on ollama (0.6 GiB) | bge-m3 on ollama, Vulkan |
| Speech to text | whisper.cpp or MLX Whisper, large-v3-turbo | whisper.cpp, Vulkan (1.8 GB of the card) | Qwen3-ASR 1.7B in inferzero (3.7 GB) |
| Speech out | Piper or Kokoro, CPU | Piper or Kokoro, CPU | Kokoro, CPU (Piper not measured there) |

## Speech out: Piper or Kokoro

Both run on the CPU on every machine we have. nixpkgs' torch has no CUDA
build, and on the Mac Kokoro on the GPU (`KOKORO_DEVICE=mps`) was about twice
as slow as on the CPU.

| | Piper | Kokoro |
|---|---|---|
| Speed | about 1/30–1/40 of real time | about 1/10 of real time |
| First sentence, Mac | 0.14–0.24 s | 0.62–1.02 s |
| First piece, red5buntu | 0.15–0.31 s | 1.0–2.0 s, 6 s cold |
| First sentence, Arc box | not measured | 1.26–1.33 s |
| Sound | plainer, more mechanical | more natural |
| Sample rate | 22.05 kHz | 24 kHz |
| Default voices | `en_US-lessac-medium`, `ja_JP-hi_fi_captain-medium` | `af_heart`, `jf_alpha` |
| Japanese readings | | not always right: 四号棟 read *yon gō mune* |

**Pick Piper** when the delay matters more than the voice: a demo where
people are waiting, a slow CPU, or many people asking at once. **Pick Kokoro**
when the voice is the product and a second more is acceptable. Listen to both
in your own languages before choosing: `calibrate-voice.rkt --keep <dir>`
saves what each one said.

On the stage the choice is one setting, and both engines run whichever you
pick, so switching is a restart of TMach only:

```sh
STAGE_SPEECH=piper scripts/stage-voice.sh start    # or kokoro, the default
```

`STAGE_SPEECH_VOICE` and `STAGE_SPEECH_VOICE_JA` change the voices. Outside
the stage, set `TMACH_SPEECH_URL`, `TMACH_SPEECH_MODEL`, `TMACH_SPEECH_VOICE`
and `TMACH_SPEECH_VOICE_JA` to the engine you chose.

## Chat: what decides the wait

A spoken answer cannot start until the model has read the whole prompt, so
**prompt speed** sets the delay more than generation speed does. Diana's
prompt is about 1,930 tokens; a corpus question with its passages is of the
same order.

| Machine and engine | Generation | Prompt | Reading Diana's prompt |
|---|---|---|---|
| Arc A770M, inferzero, Qwen3.5 9B | 46 tok/s | 1,379 tok/s | ~1.4 s |
| Arc A770M, llama.cpp SYCL | 29 tok/s | 989 tok/s | ~2.0 s |
| Arc A770M, llama.cpp Vulkan | 30 tok/s | 384 tok/s | ~5 s |
| Arc A770M, ollama 0.19 Vulkan | 8 tok/s, **wrong answers** | 59 tok/s | ~33 s |
| Mac, ollama, qwen3.5:4b-mlx | 71 tok/s | | first word 0.04 s (text), 0.43 s (tool call) |
| Mac, ollama, qwen3.5:9b | 49 tok/s | | first word 0.9 s (text), 1.18 s (tool call) |
| red5buntu, ollama CUDA, qwen2.5:7b, all layers on the GPU | | | a corpus answer written in 0.7–1.1 s |

A cold model costs about 2 s more: 2.9 s for a model call with Diana's prompt
cold against 0.6 s warm (0.9 s loading, 1.5 s reading the prompt). ollama
unloads a model after five idle minutes. Its OpenAI endpoint ignores
`keep_alive`, so only `OLLAMA_KEEP_ALIVE` on the ollama server keeps it loaded;
on a Linux service that is `sudo systemctl edit ollama`.

Which model answers best is a separate question from which is fastest
(VAG‑25): qwen2.5:7b sometimes answers an English question in another
language, and 14b is right in English at about 1 s more per warm turn. On the
Mac, qwen3.5:9b-mlx narrated instead of calling tools and was dropped.

## Speech to text

| Machine and engine | Transcribe a spoken question | Error rate on synthetic speech |
|---|---|---|
| Mac, MLX Whisper large-v3-turbo | 0.50–0.56 s | 1.1% of words (EN), 1.6–2.1% of characters (JA) |
| Mac, whisper.cpp large-v3-turbo | 0.48–0.84 s | 2.3% (EN), 1.6–2.1% (JA) |
| red5buntu, whisper.cpp Vulkan | 0.25–0.57 s; a 5 s clip in 0.85 s, against 9 s on the CPU | not measured |
| Arc A770M, Qwen3-ASR in inferzero | 0.28–0.35 s | 0.0% (EN), 1.0% (JA) |

All error rates are on speech a synthesiser made, so they are a floor; nobody
has measured a person speaking into a microphone yet.

On the Arc box Whisper takes about 9.8 GB of card memory and does not fit
beside the chat model and bge-m3; Qwen3-ASR takes about 3.7 GB.

## Measurements, whole answer

### Mac (Apple M5 Pro, 5 and 7 Dec 2026)

From the end of speech to the first audible word, eight utterances per
language, everything on loopback (`calibrate-voice.rkt`):

| Recogniser | Speech out | English, mean / worst | Japanese, mean / worst |
|---|---|---|---|
| MLX Whisper | Piper | 1.17 / 1.36 s | 1.38 / 2.08 s |
| whisper.cpp | Piper | 1.09–1.48 / 1.36–2.17 s | 1.32–1.78 / 1.99–2.65 s |
| MLX Whisper | Kokoro | 1.65 / 2.29 s | 1.94 / 3.03 s |
| whisper.cpp | Kokoro | 1.58 / 1.89 s | 2.26 / 3.94 s |

A whole device turn for Diana was 3.9 s cold and 1.9 s after `/warm`.

### red5buntu (RTX 3080 Ti, 9 and 20 Dec 2026)

A Pickleball question spoken end to end took 1.7–3.8 s (9 Dec).

On 20 Dec, a typed question to the public kendo page (`/ask` with
`speak_first`), timed from a Mac through an SSH tunnel, so every figure
includes the round trip to the box:

| | Before the GPU fix | After, Kokoro | After, Piper |
|---|---|---|---|
| Find the passages | 2–5 s | ~0.22 s | 0.21–0.26 s (one cold 1.9 s) |
| Write the answer | ~10 s | 0.7–1.0 s | 0.73–1.1 s |
| Speak the first piece | 1.4–1.9 s | 1.0–2.0 s | 0.15–0.31 s |
| Total | 15–18 s | 3.4–4.0 s | 1.9–2.8 s (first question 4.0 s) |

With Piper, three English answers took 3.97, 1.93 and 2.07 s and three
Japanese answers 2.20, 2.48 and 2.77 s. "Before the GPU fix" is the box with a
3D-generation service holding 6.9 GB of the card, so only 8 of qwen2.5:7b's
29 layers fitted on the GPU; stopping that service is the whole difference.

### whatthenuc (Arc A770M, 15 Dec 2026)

`calibrate-voice.rkt`, Qwen3-ASR and Qwen3.5 9B in inferzero, Kokoro:

| Language | Transcribe | First sentence | Speak it | Loop, mean | Loop, worst |
|---|---|---|---|---|---|
| English | 0.28 s | 0.56 s | 1.33 s | 2.17 s | 4.91 s |
| Japanese | 0.35 s | 0.59 s | 1.26 s | 2.21 s | 3.33 s |

Ten Japanese kendo questions through `/ask` on the box: 10 of 10 answered in
Japanese with the expected fact and a citation, twice, median 2.1–2.3 s. A
15-minute soak of chat, streamed Japanese, transcription and embeddings
finished 1,571 requests with no failure.

Speaking took more than half of that loop. Piper on the same box would
probably bring it under 1.5 s; that has not been measured.

### Comparing them fairly

- The red5buntu figures include an SSH tunnel and the Arc and Mac figures do
  not.
- The Arc box runs a 9B model and red5buntu a 7B one.
- Kokoro is the slowest step on both Linux boxes. Compare like with like:
  Kokoro on red5buntu (3.4–4.0 s) against Kokoro on the Arc box (2.1–2.3 s).

The Arc box is faster mainly because inferzero reads a prompt about three
times faster than llama.cpp's best build on the same card, and because one
engine holds chat and speech to text with nothing else on the card.

## Things that cost speed silently

Each of these left a box answering correctly and several times slower, with
every health check green.

- **Something else on the GPU.** red5buntu went from 3.5 s to 15–18 s because
  another service held 6.9 GB of the card. ollama then loads only some layers
  on the GPU and runs the rest on the CPU. Check that every layer is on the
  GPU: ollama's log says `offloaded 29/29 layers to GPU` for qwen2.5:7b, and
  `nvidia-smi --query-compute-apps=pid,used_memory --format=csv` shows what
  else holds memory.
- **A model unloaded after five idle minutes.** The first question after a
  pause costs 2–3 s more. Set `OLLAMA_KEEP_ALIVE` on the ollama service.
- **whisper.cpp falling back to the CPU.** About ten times slower.
  `stage-voice.sh status` prints the device whisper.cpp chose.
- **ollama on an Intel Arc card.** Its Vulkan build answers garbage there, and
  slowly. A server-is-up check passes; read an answer.
- **The iGPU instead of the discrete card.** With an Iris Xe beside the Arc,
  pin the card (`GGML_VK_VISIBLE_DEVICES`, `ONEAPI_DEVICE_SELECTOR`).

## Higher-quality speech engines (not yet measured)

Kokoro is the best of the small CPU voices. The step up is a GPU speech model
of 0.5 to 3 billion parameters. None of these has been run on our machines;
this is the list to trial, not a result.

| Model | Licence | Languages | Notes |
|---|---|---|---|
| Chatterbox (Resemble AI) | MIT | English; a newer multilingual release | Natural prosody, an emotion control, voice cloning. The cleanest licence for an MIT product. |
| CosyVoice 2 (Alibaba) | Apache-2.0 | Many, Japanese included | Built for streaming. The one candidate that covers our `ja` voice as well. |
| Orpheus (Canopy Labs) | Llama licence (built on Llama 3.2 3B) | English mainly | Very expressive. Needs a good GPU to keep pace with real time. |
| Dia (Nari Labs) | Apache-2.0 | English | Strong at dialogue, less steady as a single assistant voice. |
| Style-Bert-VITS2 | AGPL-3.0 code; weights vary by voice | Japanese mainly | Known for good Japanese voices. Check each voice's licence. |
| XTTS-v2, Fish Speech / OpenAudio, F5-TTS | Non-commercial weights | Several | Ruled out by licence. |

What changes if we move up:

- **They need the GPU.** On a 12 GB card a speech model competes with the chat
  model for memory, which is the modly lesson again. The Mac (48 GB) and the
  A770M (16 GB) have room; on red5buntu, speech belongs on another card or box.
- **They are slower than Kokoro.** Sending the answer a sentence at a time
  (VAG‑37) hides most of it, so the figure to measure is time to the first
  spoken word, as everywhere else in this guide.
- **TMach needs OpenAI's `/v1/audio/speech` returning WAV.** Community
  servers with that API exist for Chatterbox and Orpheus; their upkeep has not
  been checked. A passing engine becomes a third `STAGE_SPEECH` option.

The first trial is Chatterbox (English) and CosyVoice 2 (both languages) on
the Mac, timed with `calibrate-voice.rkt` and scored as in "Accuracy" below.

## In the browser

Speech and chat can run in the page, on WebGPU with a WebAssembly fallback.
Audio then never leaves the device and costs the server nothing.

**What exists.** TMach's **browser worker** plugin (VAG‑17) is a public page
at `/beta/bundle/browser-worker/`. It runs Diana-ai-core's three WebGPU workers
(WebLLM for chat, Whisper base through transformers.js, Kokoro-82M through
kokoro-js) and has two tabs:

- **Bench** runs the fixed set in `plugins/browser-worker/landing/bench-set.json`
  on the device: chat, speech out (scored by round trip through Whisper), and a
  listening test where a person reads ten sentences aloud. It ends with one
  results record (JSON) to copy into this guide.
- **Worker** takes `infer.chat` jobs from the fleet over the ordinary worker
  wire, with a worker token pasted into the tab and held in memory only. It
  declares its WebLLM model id, reports `paused` when the tab is hidden, and
  hands a held job back when the tab closes. Speech jobs (`speech.transcribe`,
  `speech.speak`) are not remote kinds yet, so a browser worker serves chat only.

The page is served under the `models` policy (`surface/csp.rkt`): the strict
plugin policy plus WebAssembly and five named hosts (jsDelivr for the
libraries, Hugging Face for the weights, GitHub raw for WebLLM's compiled
model libraries). A manifest names the mode and never a host.

The same set scores a server too: `test/calibrate-accuracy.py` sends the chat
items and the speech-out sentences to any OpenAI-compatible endpoints, with the
same four rules, so a box and a phone are compared on the same items.

The two other browser pages are **Diana-ai-core** (`site/`, a standalone
static site: the same three models, answering from a library) and
**langpop-server**, which runs, through transformers.js:

| Part | Model | WebGPU download | WASM download |
|---|---|---|---|
| Speech to text | Whisper base (`whisper-base.en` for English) | about 206 MB (fp32 encoder, q4 decoder) | about 77 MB (q8) |
| Speech out | Kokoro-82M | | |

Its workers are in `priv/static/workers/` and its pinned revisions in
`LangpopWeb.VoicePack`. No timings were recorded for either.

**Chat in the browser** means a small model: Qwen2.5 or Qwen3 at 0.5 to 3B,
Llama 3.2 1B or 3B, through WebLLM or transformers.js. Quality falls with
size, so a browser answer has to be scored, not only timed.

**Devices to measure**, which are the ones our users carry:

| Device | Browser | Notes |
|---|---|---|
| iPhone (recent model) | Safari, and Chrome (both are WebKit on iOS) | WebGPU is new in Safari; a tab's memory limit is the likely ceiling on model size. |
| Samsung Galaxy (recent model) | Chrome | WebGPU on Android depends on the GPU driver. |
| MacBook (Apple Silicon) | Chrome | The upper bound for a browser; compare it with the native figures for the same Mac above. |

For each device record: the model and its download size, first-load time,
whether WebGPU or WASM ran, speech-to-text time per second of audio, chat
time to first token and tokens per second, speech-out time to first audio,
and the accuracy figures below. The page must be served over https (or
`localhost`): browsers allow the microphone, WebGPU and the model cache only
there.

## Accuracy

Every figure above is a time. The only quality check so far is reading the
ten kendo-ja answers by eye. These are the scores to add, the same set on
every box and every browser:

- **Speech to text: word error rate** (character error rate for Japanese)
  over a fixed set of recorded questions with reference transcripts, in both
  languages, including the corpus's own terms.
- **Chat: answer score.** A fixed question set where each answer has the
  facts it must contain and the language it must be in; scored as the share
  answered correctly. For corpus questions, also whether the citations name a
  passage that holds the answer.
- **Speech out: intelligibility by round trip.** Synthesise each answer,
  transcribe it with Whisper large-v3 on a server, and take the word error
  rate against the text. This catches mispronounced names and dropped words.
- **Speech out: naturalness.** No automatic score stands in for listeners. A
  short blind listening test (each voice rated 1 to 5 by a few people) is the
  honest measure, and is what separates Kokoro from Piper.

A result row is then: box or device, engines, time to first spoken word,
word error rate, answer score, round-trip error rate, and listening score.

### Measured: desktop Chrome on the Mac (21 Dec 2026)

Chrome 159 (headless) on the M5 Pro, WebGPU on Metal with half precision,
bench set version 1, models already in the browser's cache unless stated.

**Chat** (16 items; first token and speeds are medians):

| Model in the browser | Correct | First token | Prompt | Reply | Load, cached / first download |
|---|---|---|---|---|---|
| Qwen 3.5 0.8B | 10/16 | 0.058 s | 1,235 tok/s | 86 tok/s | 0.8 s / 16 s |
| Qwen 3.5 2B | 12/16 | 0.085 s | 843 tok/s | 68 tok/s | 1.2 s / 33 s |
| Qwen 3.5 4B | **16/16** | 0.168 s | 423 tok/s | 39 tok/s | 2.0 s / 79 s |

**Speech** (Kokoro af_heart; round trip judged as noted):

| Where | Synthesis, × real time | First sentence | Round-trip error | Whisper base, × real time |
|---|---|---|---|---|
| Chrome, WebGPU | 0.09× | 3.0 s | 2.1% (judged by Whisper base) | 0.05× |
| Chrome, WebAssembly | 1.16× | 4.4 s | 2.1% (Whisper base) | 0.53× |
| The same Mac, server (kokoro-openai, MLX Whisper) | 0.085× | 0.53 s | 1.3% (judged by large-v3-turbo) | |

What these say:

- **On WebGPU a browser keeps pace with this Mac's server for speech**, apart
  from the first sentence: 3.0 s is the GPU compiling its shaders on Kokoro's
  first call. A page that speaks should synthesise a short phrase when it loads,
  so a person never waits for that.
- **On WebAssembly, Kokoro is slower than real time** (1.16×), so speech would
  stall between sentences. A device without WebGPU should use the server's
  speech (placement A), or its own built-in voice.
- **The 4B model is the one that gets everything right**, at 39 tok/s, which is
  still faster than speech. The 0.8B and 2B miss the two-step, time and
  ordering questions.
- The one error in every round trip is *levee* heard as *levy*.

**The Worker tab**, checked end to end on the same Mac: a `/api/ai/chat` with
`"executor": "@fleet"` was claimed by the tab, answered by Qwen 3.5 2B in
1.3 s, reported as `@fleet`, and the job's executor was the browser's. Stop
left the executor `paused`. With the 0.8B model the same check answered
"Aniko" for "Aiko": a wiring check needs the 2B model or larger.

### Measured: a low-end Android phone (21 Dec 2026)

Samsung Galaxy A25 5G (SM-A253Z): MediaTek Dimensity 6100+, Mali-G57 (Arm
Valhall), about 4 GB of memory, Android 15, Chrome 159. WebGPU is present,
with half precision and a 2 GB buffer limit. Reached over USB with
`adb reverse`, so `localhost` made the page a secure context with no tunnel.

| Test | Result |
|---|---|
| Chat, Qwen 3.5 0.8B, WebGPU | 11/16 correct; first token 5.8 s; prompt 12 tok/s; reply **0.86 tok/s**; load 27 s from cache |
| Speech, WebGPU (Kokoro fp32 + Whisper base) | **the tab was killed for memory** while loading both, twice |
| Speech, WebAssembly (q8) | Kokoro **7.7×** real time, 31 s for the first sentence; Whisper 3.3× real time; round-trip error 2.1% |

So on a phone of this class nothing runs in the browser at a usable speed:
a one-sentence answer takes over ten seconds to write, and a sentence takes
eight times its own length to speak. **Such a phone should be a thin client**
(placement A, the server's speech and chat). The models are as accurate here
as on the Mac; only the speed differs.

Two operational findings from getting there: Chrome on the phone cached a
failed lookup of `huggingface.co` for several minutes while the phone itself
resolved it (a reload in a fresh tab cleared it), and a failed model load
used to leave its worker running, so retries piled up workers holding GPU
memory; the page now ends the worker when a load fails.

#### The Galaxy again, one model at a time (22 Dec 2026)

Page 0.2.0 speaks every sentence with Kokoro, unloads it, and only then loads
Whisper to judge them. The page is also cross-origin isolated now, so
WebAssembly gets threads. Same phone, same Chrome.

| Speech | Before (0.1.0) | Now (0.2.0) |
|---|---|---|
| WebGPU, Kokoro fp32 | tab killed for memory while loading both models | **loads (40 s) and speaks, at about 25× real time**: 95 s and 115 s for the first two sentences; stopped there, so the audio was not scored |
| WebAssembly, q8: Kokoro | 7.7× real time, first sentence 31 s | **5.5×**, first sentence 21 s |
| WebAssembly, q8: Whisper base | 3.3× real time | 1.8× |
| Round-trip error, WebAssembly | 2.1% | 2.1% |

Loading one model at a time fixed the memory failure and not the speed. This
phone's GPU is slower than its CPU at speech, so on a phone like this
WebAssembly is the better of the two, and neither is usable. **It is still a
thin client.** While Kokoro was on the GPU, Android closed other apps to find
memory, including one running a foreground service.

**Which weights can be made smaller**, scored on the Mac in Chrome:

| Weights on WebGPU | Download | Round-trip error |
|---|---|---|
| Kokoro fp32 | 326 MB | 2.1% |
| Kokoro q4 | 305 MB | 1.3% |
| Kokoro fp16, q4f16 | 163, 155 MB | **256%, 357%: the speech is garbage** |
| Kokoro q8f16 | 86 MB | refused by the library |
| Whisper fp32 encoder, q4 decoder | 206 MB | 2.1% |
| Whisper q4 | 143 MB | 2.1% |
| Whisper fp16 | 146 MB | the published file does not load |

So on WebGPU we found no small Kokoro that works: the half-precision files load
without an error and speak nonsense. The page offers only the weights that
scored. Threads took WebAssembly speech on the Mac from 1.16× to 0.70× real
time, which is faster than the audio plays.

### Measured: an iPhone (21 Dec 2026)

iPhone 14 Pro (A16, 6 GB), iOS 26.7, Safari 26.6. WebGPU is present, with
half precision and a **1 GB** buffer limit. Driven from the Mac with
`safaridriver` (Web Inspector and Remote Automation on, Auto-Lock off) over a
Cloudflare quick tunnel, because iOS has no `adb reverse`.

| Test | Result |
|---|---|
| Chat, Qwen 3.5 0.8B, WebGPU | the model loads; the run then ends at the first answer, three times out of three. The phone wrote no memory kill for these, so the cause is not established. |
| Speech, WebGPU (Kokoro fp32 + Whisper base) | **iOS killed the tab for memory** ("highwater") at 116,386 pages, about **1.8 GB**, while loading both |
| Speech, WebAssembly (q8) | both models load, then the first sentence did not finish in 13 minutes; stopped as hung. The page is not cross-origin isolated, so the runtime has one thread. |

The ceiling that matters on an iPhone is **Safari's memory limit per tab**,
about 1.8 GB on this phone, and on Apple hardware the GPU's buffers count
against it. A page that loads a speech engine and a recogniser together goes
over it, as the 4 GB Galaxy did.

What the two phones say together: **today a phone is a thin client.** Chat and
speech in the browser work on a laptop-class GPU (the Mac above) and not on
either phone. Loading one model at a time has since been built and measured on
the Galaxy (above), where it fits and is far too slow, and on the iPhone (below),
where Kokoro does not load even alone.

The first iPhone failure was different and is worth knowing: with Auto-Lock on,
Safari was suspended when the screen locked, and the remote session ended.
The phone's jetsam log showed the page `suspended`, not killed.

#### The iPhone again, one model at a time (22 Dec 2026)

The same phone on iOS 26.7.3, Safari 26.6.3, over a Cloudflare quick tunnel that
passed the bench page's files and nothing else.

| Test | Result |
|---|---|
| Speech, WebGPU, Kokoro fp32 | the tab died 29 s in, while Kokoro was still loading and before Whisper was |
| Speech, WebGPU, Kokoro q4 | the tab died 47 s in, at the same point |
| Speech, WebAssembly (q8), with threads | loads in 10 s; the first sentence had not finished about two minutes later; stopped |
| Chat, Qwen 3.5 0.8B, WebGPU | loads in 37 s; the tab died at the first answer, as on 21 Dec |

So one model at a time is not enough on this phone: Kokoro does not fit by
itself, where the 4 GB Galaxy holds it. We did not establish why the tab died:
the WebAssembly session outlived all three, so it was not the remote session
timing out. **It is a thin client**, more firmly than the Galaxy.

It also found a fault in page 0.2.0: once the page was cross-origin isolated,
Safari refused the two speech libraries as static imports of a worker, with an
error event that carries no message, so no speech ran in Safari at all. The same
files load through `import()`, which 0.2.1 uses.

### Measured: this Mac's server models on the same set

`test/calibrate-accuracy.py`, ollama on the M5 Pro, Qwen 3.5 with thinking
off (`--no-think`). Time is the median for the whole answer.

| Model (server) | Correct | Median answer |
|---|---|---|
| qwen2.5 1.5B | 11/16 | 0.07 s |
| qwen2.5 3B | 12/16 | 0.15 s |
| qwen2.5 7B instruct | 11/16 | 0.19 s |
| qwen3.5 4B | 16/16 | 0.24 s |
| qwen3.5 9B | 16/16 | 0.40 s |
| qwen2.5 14B | 16/16 | 0.55 s |

**qwen2.5 7B, the stage's default chat model, scores below qwen3.5 4B**: it
answered one English question in Arabic and another in Chinese (VAG‑25's
wrong-language fault), and missed three of the harder items. On this set the
same 4B model scores 16/16 on the server and in the browser.

### Still to measure

- A recent high-end Android phone: the Galaxy measured here is a low-end one.
- red5buntu and whatthenuc: `calibrate-accuracy.py` against their chat and
  speech endpoints.
- The listening test with a real voice, on every device: so far only the
  round trip, a synthetic voice, has been scored.

## Deciding for a new machine

1. **Count the card's memory.** Chat model + bge-m3 (0.6–1.2 GB) + speech to
   text (whisper.cpp large-v3-turbo about 1.6–1.8 GB on the card, Qwen3-ASR
   about 3.7 GB) must all fit, with nothing else on the card. 12 GB holds a 7B
   model with all three; 16 GB holds a 9B or a 4-bit 14B.
2. **Choose the chat engine by vendor.** NVIDIA: ollama with CUDA. Apple: ollama
   or MLX. Intel Arc: inferzero, with llama.cpp SYCL as the fallback; never
   ollama for chat.
3. **Measure prompt speed**, not only generation. Below about 1,000 tok/s a
   spoken answer waits more than two seconds for the model alone.
4. **Choose Piper or Kokoro** by how the voice must sound, then confirm the
   figure with `calibrate-voice.rkt` on that box.
5. **Run the corpus check** in each language you will serve (for example the
   ten kendo-ja questions) and read the answers.
