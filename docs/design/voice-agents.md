# Voice agents

Status: **DESIGNED, NOT BUILT.** Decisions **VAG‑1…14** are in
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
| Text to speech | — | **None.** |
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

## The two open questions, and how to answer them

### Question 2: which speech engines, and are recordings kept?

**The engines are a measurement, not a choice made on paper.** The Mac is the
right place to make it: Apple Silicon's unified memory runs Whisper-class STT,
a small TTS model and the chat model side by side, which is the configuration a
customer will actually run.

The bake-off:

1. Stand up candidate servers behind **OpenAI-compatible endpoints only**, so
   the platform's seams need no engine-specific code and a later swap is a
   configuration change (EMB‑1's and VOICE‑1's rule):
   - STT: whisper.cpp's server (Metal) and an MLX Whisper server, each with
     `large-v3` and a turbo variant.
   - TTS: Kokoro (through a server exposing `/v1/audio/speech`) and Piper.
   Which of these expose the OpenAI paths unmodified, and on which flags, is
   to be checked during the bake-off — not assumed from this list.
2. Measure, per engine, in **English and Japanese** (#189's calibration showed
   the two languages diverge, and this console ships `ja`):
   - STT: word error rate on a fixed set of recordings, and seconds of audio
     processed per second.
   - TTS: time to the first byte of a sentence, and a listening check by a
     person, recorded as pass/fail per sentence.
   - The whole loop: from the end of speech to the first audible word of the
     reply, with `qwen2.5:7b` as the chat model. This number decides whether
     slice 1 feels like a conversation.
3. Keep the harness as `test/calibrate-voice.rkt`, not a suite, as
   `calibrate-retrieval.rkt` is. Record the results under VAG‑5 with the date
   and the box.

**Recordings** are a policy question, and the recommendation is: keep the
transcript, drop the audio, by default (VAG‑2). The transcript is what the
conversation record, search and the knowledge graph read; the audio is a
biometric of whoever spoke. A team that needs the audio — a training set, a
compliance requirement — turns it on per profile, and it is stored as an
ordinary repository document so #86's retention rules and #83's sealing apply
to it with no new mechanism.

### Question 3: must clients on other websites be able to call the platform?

**Answer it by who the first client team is.** Two shapes:

- **A page the platform serves** (a Tier B plugin bundle). Same origin, so no
  CORS, and the ticket path already exists. A team writes its client as a
  bundle and gets the console's authentication for free. Native mobile apps
  are also unaffected by CORS, which only browsers enforce.
- **A web app on the team's own domain.** Needs CORS with `Authorization`
  allowed, per origin, configured by an operator. A wildcard with credentials
  is not allowed by browsers and would be wrong here anyway.

The recommendation is **same origin first, cross-origin as a later slice**
(VAG‑12): prototype on the Mac as a plugin bundle, and add the per-origin
allowlist when a real team needs its own domain. The allowlist is a small,
well-understood change; the turn contract is the part worth getting right
first.

## Slices

| Slice | Contents | Depends on |
|---|---|---|
| 0 | The bake-off on the Mac; VAG‑5's numbers | Nothing. Answers question 2. |
| 1 | `speak-exchange` and `ai.speech.total`; agent profiles; the session resource and its SSE stream; turns from text or a whole recording; push-to-interrupt; session clocks; a reference client as a plugin bundle | Slice 0 for the defaults |
| 2 | Incremental agent output end to end: the model call, the agent loop, and a streaming remote kind on the pull wire; sentence-sized TTS | Slice 1 |
| 3 | The media worker: WebSocket or WebRTC, VAD, streaming STT, voice-activated barge-in on the same contract | Slice 2 |
| — | Per-origin CORS | A team with its own domain |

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
