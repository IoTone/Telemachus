# Voice agents

Status: **DESIGNED, NOT BUILT.** Decisions **VAG‑1…18** are in
`docs/design/decisions.md`. Read this before building any of it.

## What is being asked for

A team builds its own client — a kiosk, a phone app, a headset tool for a
field crew — and that client talks to a TMach agent by voice. The platform
supplies the conversation, the tools, the record of what was said, speech to
text and text to speech. The client supplies the microphone, the speaker and
its own screens.

This is an agent with a voice, not a voice product. Everything the agent does
today — tools, permissions, quotas, the audit trail, the per-row `can?` — must
apply unchanged to a turn that arrived as audio.

## What already exists

| Piece | Where | State |
|---|---|---|
| Speech to text | `transcribe-exchange` in `domain/ai/executor.rkt`, VOICE‑1…14 | Built. Whole recordings, multipart, OpenAI-compatible `/v1/audio/transcriptions`. Metered as `ai.transcriptions.total`. |
| Uploading audio while it is recorded | `/api/uploads`, STG‑1…6 | Built. Numbered parts, resumable. |
| The agent | `/api/agent`, `run-agent-flow` | Built. Tools, routing, metering. Its SSE events carry WHOLE messages. |
| Server-to-client streaming | `sse-response` in `server/kit.rkt` | Built. One user: the chat endpoint. |
| A page served by the platform for a team's own client | Tier B plugin bundles, `/api/x/<id>/bundle/` | Built, with tickets (#43, TICKET‑1…3). |
| Cross-origin access | `server/kit.rkt` | Beta endpoints only, `Allow-Headers: Content-Type`. No `Authorization`. |
| Text to speech | `speak-exchange` in `domain/ai/executor.rkt`, VAG‑19 | Built 8 Dec 2026. OpenAI-compatible `/v1/audio/speech`, WAV, metered as `ai.speech.total`. |
| A bidirectional connection | — | **None.** Neither `serve/servlet` nor `web-kit/http1` handles `Upgrade`. |
| Partial output from a GPU worker | pull wire, `infer.chat` | **None.** The wire carries a whole reply. |

## The gap list

Grouped by the kind of conversation each one is needed for. Half duplex is
"the client listens to an SSE stream and POSTs what it has to say". Full duplex
is "the microphone stays open while the agent talks".

### Needed for half duplex (slice 1 and 2)

1. **A session resource.** A conversation has an id, its turns, and the turn
   currently speaking. Today each chat call stands alone, so there is nothing a
   cancel or a playback position can name. (VAG‑3)
2. **Incremental agent output.** The agent emits a message when it is
   finished, and the pull wire to a GPU worker cannot carry partial tokens.
   Until both stream, the first sentence of a reply arrives when the last one
   does, and no transport fixes that. **This is the hardest prerequisite and it
   blocks everything else that is meant to feel live.** (VAG‑6)
3. **A text-to-speech seam.** `speak-exchange` beside the other three, with its
   own URL, model and voice, OpenAI-compatible `/v1/audio/speech`, metered by
   characters as `ai.speech.total`. (VAG‑5)
4. **Sentence-sized audio.** TTS runs per sentence as the text arrives, so the
   client hears the first sentence while the model writes the third.
5. **Interruption in the contract.** Cancel a turn by id and report how far
   playback got; the server stores only what was heard. Tool actions already
   taken stand (SCHED‑8's cooperative cancel). (VAG‑7, VAG‑8)
6. **A session's own clocks.** An open SSE stream holds #38's idle clock open
   (QVIZ‑6), so a voice session needs a silence timeout and a maximum length of
   its own, plus a cap on concurrent sessions per team. (VAG‑9)
7. **Authentication for a long-lived stream.** `EventSource` cannot send an
   `Authorization` header. The console's chat stream uses `fetch`, which can; a
   third-party client may not. A short-lived ticket bound to the session, as
   #43 does for bundles. (VAG‑10)
8. **Cross-origin access.** Per-origin allowlist with `Authorization` allowed,
   if clients on other websites are wanted at all. (VAG‑12)
9. **Shutdown and replicas.** The drain hands back jobs and does not close open
   streams; with several replicas a session's POSTs must reach the replica
   holding its stream, or the session state must live in the database. The
   database is the platform's answer everywhere else. (VAG‑11)
10. **An agent profile.** One system prompt and every enabled tool is what the
    agent has today. A voice client for a field crew wants its own prompt, a
    tool allowlist, a voice and a language. (VAG‑4)

### Needed only for full duplex (slice 3)

11. **A bidirectional transport.** WebSocket, which `web-kit/http1` could grow
    because it owns its socket, or WebRTC, which brings the browser's echo
    cancellation and needs a media process and probably TURN. (VAG‑13)
12. **Streaming speech to text and voice-activity detection.** The current seam
    takes a whole recording. False triggers fail quietly — the agent just keeps
    stopping.
13. **Framing and backpressure for audio.** Nothing in the tree moves
    continuous binary frames.
14. **Metering live audio.** `ai.transcriptions.total` counts recordings, not
    seconds.

Items 11–14 are why full duplex belongs in a **separate media worker**: a
process that terminates the audio connection, does VAD and streaming STT, and
talks to the platform through the same turn contract as any other client. The
Racket server keeps doing turns, tools and the record, and never carries live
audio. (VAG‑14)

A client that runs speech itself needs none of these four: see placement B
below, which gets voice-activated barge-in on the half-duplex contract.

## Every approach is supported, and the deployer chooses

Decided 3 Dec 2026 (VAG‑15). The platform does not pick an engine, a place for
speech to run, or a way of hosting the client. It builds each seam once,
engine-neutral, and ships the means to measure. What works best depends on the
hardware, the languages and the latency a deployment can live with, and those
are the deployer's facts.

### Where speech runs: three placements

| Placement | Speech to text | Text to speech | What the platform sees |
|---|---|---|---|
| **A. Server-side** | `transcribe-exchange` to any OpenAI-compatible endpoint | `speak-exchange`, the same | Audio in, audio out. Metered. The default for thin clients: a kiosk, a phone line, an embedded device. |
| **B. In the client** (WASM / WebGPU, or the device's own speech APIs) | In the page or app | In the page or app | **Text turns only.** Audio never leaves the device. Nothing to meter for speech. |
| **C. A browser tab as a pull worker** | A tab claims `speech.transcribe` jobs | A tab claims `speech.speak` jobs | An ordinary executor on the fleet view, whose hardware happens to be somebody's GPU behind a browser. |

All three use the same turn contract. A turn arrives as audio (A, C) or as
`{text}` (B); a reply's `audio` events are sent only when the session asked
for them.

### Placement B changes the plan for interruption

Speech recognition, voice-activity detection and synthesis all run in a
browser today on WebGPU with a WASM fallback (Whisper-class models through
transformers.js, a small VAD model, Kokoro-class TTS). With those in the
client:

- the microphone stays open **locally**, with the browser's own echo
  cancellation on the capture;
- the client detects speech and POSTs the cancel itself.

So **voice-activated barge-in works on the half-duplex contract, with no
WebSocket and no media worker** (VAG‑16). The media worker of slice 3 is then
needed only by clients that cannot run models: telephony, embedded devices,
old hardware. It stops being on the critical path.

What placement B costs, stated:

- a model download on first use (tens to hundreds of megabytes, cached);
- WebGPU is not on every browser and device, so the WASM path must work and
  is slower;
- the platform cannot verify a transcript the client produced. That is the
  same trust as typed text: it is the user's own input either way;
- whether a browser's echo cancellation removes the page's own playback well
  enough, without a WebRTC connection, is **to be measured per browser**, not
  assumed.

### Placement C: a WASM / WebGPU worker on the pull wire

The worker wire is plain HTTP with a bearer token — claim, heartbeat,
complete, release — so a page can speak it. A browser worker is a page the
platform serves (same origin, so no CORS) that loads a model, long-polls
`POST /api/workers/claim` and posts results. It can serve any remote kind it
has a model for: speech, and `infer.chat` through an in-browser LLM runtime.

It is built as the deployer's option (VAG‑17): the `browser-worker` plugin's
page, which claims `infer.chat` today; the `speech.*` kinds are not remote kinds
yet. Its page is served under the `models` policy, which adds the hosts the
in-browser runtimes load from. Its limits:

- **A worker receives job payloads.** A browser worker moves a team's content
  onto whatever device opened the tab. The sensitivity policy (RED‑24) treats
  a pull executor as hosted, which is the right reading here too.
- **The worker token lives in a browser.** It is held in memory for the tab's
  life, never in `localStorage`, so it cannot rotate itself (PULL‑15: a worker
  that cannot persist a token must not rotate). The operator mints a
  short-lived one per session.
- **A background tab is throttled.** Heartbeats slow or stop and the lease
  expires. The page must hold a wake lock and report `paused` when hidden;
  PULL‑11 and PULL‑12 already give it the vocabulary.
- **It is slower than native on the same machine.** On a Mac, a native server
  behind placement A wins. Placement C is for capacity nobody has to install
  anything to lend.

A WASM runtime on the **server** side (wasmtime with a neural-network
extension) is possible and declined: on any box where a native engine runs,
it is the slower way to run the same model.

### Engines: every candidate, behind one wire

The seams speak OpenAI-compatible `/v1/audio/transcriptions` and
`/v1/audio/speech` and nothing engine-specific, so every engine with those
paths is supported by configuration. The platform ships:

- `docs/ops/voice-engines.md`, a recipe per engine that has been run
  (whisper.cpp, MLX Whisper, Kokoro, Piper to begin with), each marked with
  the date and box it was verified on. An engine nobody ran is not listed;
- `test/calibrate-voice.rkt`, the measuring harness, for the deployer to run
  on their own hardware in their own languages. It reports word error rate,
  processing speed, time to first audio, and the whole loop from end of
  speech to first audible word;
- per-profile engine selection, so one instance can run a fast engine for a
  kiosk and an accurate one for dictation.

The Mac prototype is where the recipes and the first reference numbers come
from. Those numbers are published as one box's measurement, not as a
recommendation.

**First measurement, 5 Dec 2026** (Apple M5 Pro, whisper.cpp large-v3-turbo,
Piper, `qwen2.5:7b-instruct`, all on loopback): from the end of speech to the
first audible word took **1.1 s in English and 1.3 s in Japanese** on average,
2.0 s at worst. That is with the chat model streaming and only its first
sentence spoken, which is what slice 2 has to deliver through the agent and
the pull wire. The table is in `docs/ops/voice-engines.md`.

### Client hosting: both

Same-origin clients (a plugin bundle, or a native app) need nothing new.
Cross-origin web clients get a per-origin allowlist that permits
`Authorization`, off unless an operator names an origin (VAG‑12). Both are
built; neither is the default over the other.

## The turn contract

One contract for every tier, so a client written against slice 1 keeps
working when the trigger for interrupting changes from a tap to detected
speech.

```
POST /api/voice/sessions                    {profile}            -> {session_id, ticket}
GET  /api/voice/sessions/:id/events?ticket=  (SSE, the session's stream)
POST /api/voice/sessions/:id/turns          audio body, or {text} -> {turn_id}
POST /api/voice/sessions/:id/turns/:t/cancel {played_chars}      -> {stored_chars}
DELETE /api/voice/sessions/:id
```

Events on the stream, in order for one turn:

```
transcript  {turn_id, text}                  what the platform heard
tool        {turn_id, name}                  as the agent does today
tool_result {turn_id, ...}
text        {turn_id, seq, text}             a sentence of the reply
audio       {turn_id, seq, url | base64}     that sentence, spoken
done        {turn_id, tokens, characters}
canceled    {turn_id, stored_chars}
```

`text` and `audio` share `seq`, so a client that shows captions and plays
audio can keep them in step, and a cancel's `played_chars` is counted in the
same units the server stored.

## The two questions put to the owner

Both were answered on 3 Dec 2026 with "support every approach".

- **Speech engines:** all of them, behind one wire, with a harness the
  deployer runs (VAG‑5, above).
- **Recordings:** still the owner's to confirm. The recommendation stands:
  keep the transcript, drop the audio by default, and let a profile turn audio
  retention on, stored as a repository document so #86's retention and #83's
  sealing apply (VAG‑2). Under placement B there is no audio to keep.
- **Clients on other websites:** both hostings are built (VAG‑12).

## Slices

| Slice | Contents | Depends on |
|---|---|---|
| 0 | Engine recipes and `calibrate-voice.rkt`, run on the Mac — **done 5 Dec 2026 for whisper.cpp and Piper** (`docs/ops/voice-engines.md`). Still to do: Kokoro and MLX Whisper recipes, and a browser spike for placement B measuring in-page STT, VAD, TTS and echo cancellation | Nothing |
| 1 | `speak-exchange` and `ai.speech.total`; agent profiles with per-profile engines; the session resource and its SSE stream; turns from text or a whole recording; cancel with playback position; session clocks; a reference client as a plugin bundle with **both** placement A and placement B, the second with voice-activated barge-in | Slice 0 |
| 2 | Incremental agent output end to end: the model call, the agent loop, and a streaming remote kind on the pull wire; sentence-sized TTS | Slice 1 |
| 3 | Remote kinds `speech.transcribe` and `speech.speak`; the native worker serving them; the browser worker page (placement C) | Slice 1 |
| 4 | Per-origin CORS for cross-origin web clients | Slice 1 |
| 5 | The media worker for clients that cannot run models: WebSocket and WebRTC, VAD, streaming STT, on the same contract | Slice 2 |

**A device that runs its own conversation** (VAG‑20…22, built 8 Dec 2026) is
served without the session resource: the `diana` plugin takes the device's
history and tool list with each turn and hands tool calls back for the device
to run. It is the first user of the speech seam. See `plugins/diana/`.

Slice 2 is the one most likely to be underestimated. It touches the agent
loop's parsing (`parse-agent-response` reads a whole reply), the request log
(RED‑16's `stream` transport exists only for chat), and the pull wire, where it
is the same piece of work #175 left for distributing the agent.

## Not designed here

- Telephony (SIP, PSTN). A gateway is a client of the turn contract like any
  other.
- Speaker identification and diarization.
- Wake words. The client's business.
- Translation between speakers in different languages. The Translation app
  and a profile's language are the starting point if it is wanted.
