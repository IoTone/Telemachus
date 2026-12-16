# Voice: asking your documents out loud


A team loads a folder of its own documents, opens a page, and asks a question by speaking. The answer comes back spoken, with the documents it came from listed underneath, and a picture of the part of the knowledge graph the conversation is about. "What is that connected to?" moves the picture; "go back" returns. The same page takes typed questions.

None of this needed a new subsystem. It is a plugin, `diana`, built on the retrieval of the previous chapter, the knowledge graph's reads, and two model calls this chapter introduces: speech to text and text to speech. Read it to see how far the existing pieces go, and where they stop.

## Four model endpoints

The platform calls four kinds of model, each configured on its own, because each is a different model and often a different server:

| Purpose | Variables | Protocol |
|---|---|---|
| Chat | `TMACH_MODEL_URL`, `TMACH_MODEL` | OpenAI `/v1/chat/completions` |
| Embeddings | `TMACH_EMBED_URL`, `TMACH_EMBED_MODEL` | OpenAI `/v1/embeddings` |
| Speech to text | `TMACH_TRANSCRIBE_URL`, `TMACH_TRANSCRIBE_MODEL` | OpenAI `/v1/audio/transcriptions` |
| Text to speech | `TMACH_SPEECH_URL`, `TMACH_SPEECH_MODEL`, `TMACH_SPEECH_VOICE`, `TMACH_SPEECH_VOICE_JA` | OpenAI `/v1/audio/speech` |

Each has a `_KEY` variable for a hosted service. Because every one speaks the OpenAI shape, any engine that does is supported by configuration alone: whisper.cpp, MLX Whisper, Piper, Kokoro, ollama, a hosted API. `docs/ops/voice-engines.md` has a recipe for each engine that has been run, with the date and machine it was checked on.

All four go through the same code in `domain/ai/executor.rkt`: one function per kind (`model-exchange`, `embed-exchange`, `transcribe-exchange`, `speak-exchange`), sharing the deadline, the retry rule, the egress policy and the request log. Each is metered on its own budget: `ai.tokens.total` for chat, `ai.embeddings.total`, `ai.transcriptions.total` (one per recording) and `ai.speech.total` (characters spoken). A transcription returns no tokens, so it could not share the chat budget.

The request log records that a recording was sent, its file name and its size. It does not record the audio or the transcript.

## Running it on one machine

`scripts/stage-voice.sh` starts the speech engines and a TMach instance on its own port, database and data directory:

```sh
scripts/stage-voice.sh start          # engines + TMach on 127.0.0.1:8965
scripts/stage-voice.sh status
scripts/stage-voice.sh stop
```

It needs ollama with a chat model and `bge-m3` for embeddings (`ollama pull bge-m3`). The operator password is written to `~/tmach-stage/credentials` and a session token to `~/tmach-stage/token`, both readable only by you. The script's header lists every setting.

Then load a corpus. Two ship in the repository, about kendo (English and Japanese) and pickleball:

```sh
python3 -I scripts/load-corpus.py --token-file ~/tmach-stage/token \
  --dir refimpl/racketmaximus/examples/corpora/kendo --prefix kendo/ --raise-budget
```

The script uploads each file and runs *Index Documents* and *Embed Documents* until both find nothing left to do. For the graph, run *Index Knowledge* from the Workflows tab afterwards; it makes one model call per window of text, so it takes longer. `--publish <slug>` also opens the corpus to the public page described below. A corpus is only a key prefix: `kendo/` is every document whose key starts with it.

## The voice page

Sign in, open the Usage tab, and open **Diana** from the plugin list. The page offers a folder list, a text box, a microphone button, and an area for the answer and the graph.

What happens when you ask:

1. The page records raw samples and sends a 16 kHz WAV. It does not use the browser's `MediaRecorder`, which records a different format in each browser. A recording whose loudest moment is below speech level is not sent: Whisper answers silence with "Thank you.", which would then be asked of the documents.
2. `POST /api/x/diana/ask` transcribes the recording.
3. The question is embedded and the nearest passages are found under the chosen prefix, **as the signed-in user**, so a private document of a colleague's is never quoted. This is `passages-for`, the same read search uses.
4. The model answers from those passages under the in-product help's citation rules: a similarity floor before any model call, every citation checked against what was offered, and an answer that cites everything it was shown counted as citing nothing.
5. The answer is spoken with its citation markers removed, and returned with the passages it cited.

The folder list comes from `GET /api/x/diana/corpora`: the top-level folders the user can read that hold embedded text, with a count each. Diana's own recordings, kept under `voice/diana/`, are not offered. Changing folder starts a new conversation.

## The graph in the conversation

Each answer also carries a small graph: the neighbourhood of one entity, as nodes and edges, drawn with the knowledge graph's d3 code. Which entity is the server's choice, in this order:

1. one the user clicked;
2. one the question names, among the entities on the retrieved documents;
3. the previous one;
4. the first one the answer names.

The facts about that entity are added to the model's context as extra numbered passages, at most 12 facts from at most 3 documents, each keyed by a real document so its citation can be checked. The documents still decide the answer; graph-first retrieval was measured as worse than plain retrieval and is not used.

Some short utterances are commands, answered from the graph without retrieval or a model call:

| Say | Effect |
|---|---|
| "go back" | the previous entity |
| "two hops" | a wider picture |
| "one hop" | a narrower one |
| "what is X connected to?" | X's relations, read out as sentences |

Each has a Japanese form; the full list is in `graph-command` in `plugins/diana/graph.rkt`.

A command is matched by a fixed phrase list, not by asking the model: the chat model on a small context window is unreliable at choosing a tool, and a wrong choice draws the wrong picture with nothing to say so. Commands are kept out of the conversation history the model sees.

Names in speech rarely match names in text. A transcript of "Itto-ryu" has no macrons, so matching ignores case and accents, accepts the first two words of a longer Latin name, and accepts either half of "Name (alias)". Among entities sharing a name, the one with the most relations wins.

The answer also links each entity it names to that entity's page on the Knowledge tab.

## Japanese

A question containing kana gets a sentence appended asking for the answer in Japanese, and the graph facts for a Japanese entity are written as the two names and the document's own words, with no English predicate. Without both, a 7B model answered some Japanese questions in Chinese; with both, 10 of 10 test questions came back in Japanese. The speech voice switches to `TMACH_SPEECH_VOICE_JA` for a Japanese answer.

## A public door

The `public-diana` plugin publishes one corpus to people with no account, at `/beta/bundle/public-diana/?c=<slug>`. A team publishes a prefix; a stranger's question runs **as the person who published it**, through the same code, with that prefix and never a private document. If the publisher leaves the team the door closes. Questions spend the publishing team's budgets, behind a limit of 20 questions per address and 300 per corpus in ten minutes.

Loading the plugin is the decision to have a public door. An instance that does not want one does not load it.

## A device of its own

Diana is also the name of a pocket ESP32 device, DianaCardputer, which this plugin serves in place of a hosted model. The device runs its own conversation and its own tools (infrared, timers, music), so `POST /api/x/diana/turn` takes the device's history and tool list, and hands the model's tool calls back for the device to run. The `/gemini/*` routes answer in Gemini's request and reply shapes, because the firmware already keeps its history in that shape; the device changes the address it connects to, not what it says. `POST /api/x/diana/warm` loads the model and has it read the device's prompt ahead of the first turn, which takes a cold first answer from about 3 seconds to under 1.

## How fast

Measured on one Apple M5 Pro with every engine local, from the end of speech to the first word heard:

| Recogniser | Speaker | English | Japanese |
|---|---|---|---|
| MLX Whisper | Piper | 1.2 s | 1.4 s |
| whisper.cpp | Piper | 1.5 s | 1.8 s |
| MLX Whisper | Kokoro (CPU) | 1.7 s | 1.9 s |

These are one machine's numbers, not a recommendation. `docs/ops/voice-engines.md` has the full table and the harness to repeat it on your own hardware and languages.

## Hearing the first sentence sooner

On the stage, synthesising speech took longer than writing the answer: about 0.8 s for the model, then 1 to 4.5 s to turn a whole answer into audio. So the signed-in page sends `speak_first: true`. The server cuts the spoken text into sentences (`plugins/diana/speech.rkt`), synthesises only the first, and returns the others as text in `spoken_rest`, with the voice it used. The page plays the first piece and fetches each later one from `POST /api/x/diana/speak` while the one before it plays, so the speech engine stays one sentence ahead of the listener.

A sentence shorter than 25 characters is joined to the next, so the engine is never asked for a single word. Abbreviations such as "e.g.", initials and decimals do not end a sentence; Japanese ends at its own full stop, exclamation and question marks. Measured on the stage, a three-sentence answer was first heard after 1.9 s instead of 6.0 s. A one-sentence answer is unchanged.

The public page does this too, in a way that never lets a stranger choose what is spoken. A `/speak` route that took text would let anyone spend the team's speech budget on anything. So the public `/ask` keeps the rest of the answer on the server under a random one-time token and returns only the token and the number of pieces. The page then asks `POST /api/x/public-diana/speak` for piece n of that token. Each piece is spoken once, for the address that asked, within ten minutes, and only while the corpus is still published. Through an SSH tunnel to the Intel Arc stage, the first word came after about 5.4 s instead of 9 to 18 s.

## What is not built yet

The design in `docs/design/voice-agents.md` goes further than the code. Not built:

- **A conversation resource** with an id, its turns and a way to cancel a reply part-way and record how much was heard. Today each `/ask` stands alone and the page carries the history.
- **Streaming replies.** Speech starts once the model has written the whole answer. The signed-in page then hears the first sentence while the rest are synthesised (below), but speaking while the model is still writing needs the agent loop and the pull worker wire to carry partial output.
- **Speech in the browser.** Running recognition and synthesis in the page (WebGPU or WASM) would keep audio on the device and allow interrupting by voice.
- **Full duplex.** An open microphone while Diana speaks needs a WebSocket or WebRTC and a separate media process, which the platform does not have.

## Adapting it to your own data

The page and routes are not about kendo. To use them for another subject:

1. Put the documents under one prefix and run `load-corpus.py` on it, or upload them and run *Index Documents* and *Embed Documents* from the Workflows tab. Then run *Index Knowledge* for the graph.
2. Write the documents so each rule is stated outright. On a local model, rewording a passage fixed answers that changing the temperature did not.
3. Give the knowledge graph extractor a few lines of guidance on the Knowledge tab naming the entity and relation types that matter to the subject.
4. Choose the folder on the voice page.

## Files to open

`plugins/diana/main.rkt` and `plugins/diana/graph.rkt`; `plugins/diana/landing/voice.js`, the page's script, shared with the public page; `plugins/public-diana/main.rkt`; `domain/ai/executor.rkt`; `domain/repo/voice-tools.rkt`; `scripts/stage-voice.sh` and `scripts/load-corpus.py`; `docs/design/voice-agents.md`, `docs/design/voice-notes.md` and `docs/ops/voice-engines.md`; `test/diana-plugin-tests.rkt` and `test/diana-graph-tests.rkt`.
