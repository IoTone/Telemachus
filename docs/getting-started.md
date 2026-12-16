# Getting started

From a fresh machine to a working TMach instance with a local model, on the two
setups most people start with: **a Mac with Apple Silicon**, and **a Linux box
with one NVIDIA GPU**. Everything runs on your own machine; no prompt leaves it.

If you want several GPU machines, a container, or a cloud model, start here
anyway and then read the [deployment blueprints](ops/deployment-blueprints.md).

## What you need

- **[Nix](https://nixos.org/download)**, with flakes enabled. It is the only
  build toolchain: it pins Racket, the database tools and everything else, so
  you install nothing else by hand. Do not use a Racket from Homebrew or your
  distribution (see [When something is wrong](#when-something-is-wrong)).
- **A model server** that speaks the OpenAI-compatible API. These instructions
  use [Ollama](https://ollama.com); llama.cpp's `llama-server`, vLLM and LM
  Studio work the same way.
- About **10 GB of free disk** for the Nix closure and one model.

## Pick a model for your memory

TMach needs a chat model that can call tools. The Qwen 2.5 instruct models do
this well at every size. The sizes below are ollama's 4-bit downloads; the model
also needs some memory for its context window on top.

| Memory for the model | Model | Download |
|---|---|---|
| 8 GB (GPU) / 16 GB (Mac) | `qwen2.5:7b` | about 4.7 GB |
| 12–16 GB (GPU) / 32 GB (Mac) | `qwen2.5:14b` | about 9 GB |
| 24 GB (GPU) / 64 GB (Mac) | `qwen2.5:32b` | about 20 GB |

Avoid "reasoning" models such as `qwen3.5` for now: they put their answer in a
separate `reasoning` field, and the reply TMach reads comes back empty.

On a Mac, "memory" is the unified memory, shared with everything else you run,
so stay a size below the limit if you use the machine for other work.

## The context window: set it, or the agent loses tools

Ollama serves **4,096 tokens** of context unless told otherwise, and requests
cannot raise it. At 4,096 the agent cannot fit every tool description into the
window and says which ones it left out on every run, and long translations are
split into many small sections.

Set **8,192** on the model server, and tell TMach the same number:

- the server: `OLLAMA_CONTEXT_LENGTH=8192` (how, per platform, is below);
- TMach: `TMACH_MODEL_CONTEXT=8192`.

The two must agree. If TMach is told a larger window than the server really
serves, a long prompt is cut by the server without any error. Check what the
server is serving with `curl -s localhost:11434/api/ps`, which reports
`context_length` for each loaded model.

## macOS with Apple Silicon

1. **Install Ollama** from <https://ollama.com/download> and start it once. It
   runs on the GPU through Metal with no further setup.
2. **Set the context window.** The Ollama app reads its environment from
   `launchctl`:

   ```sh
   launchctl setenv OLLAMA_CONTEXT_LENGTH 8192
   ```

   Then quit Ollama from the menu bar and start it again. This setting does not
   survive a reboot; to make it permanent, add the same line to a login item or
   run `ollama serve` yourself with the variable set.
3. **Pull a model** from the table above, and note its exact name:

   ```sh
   ollama pull qwen2.5:7b
   ollama list
   ```

   `TMACH_MODEL` must match a name that `ollama list` shows, character for
   character. `qwen2.5:7b` and `qwen2.5:7b-instruct` are different names even
   when they are the same weights.
4. **Install Nix** with the installer from <https://nixos.org/download>, and
   enable flakes (`experimental-features = nix-command flakes` in
   `~/.config/nix/nix.conf`).
5. Continue with [Start TMach](#start-tmach).

## Linux with one NVIDIA GPU

1. **Install the NVIDIA driver** from your distribution. `nvidia-smi` must list
   the card before anything else will use it.
2. **Install Ollama** with its install script from <https://ollama.com/download>.
   It installs a `systemd` service called `ollama`.
3. **Set the context window** on that service:

   ```sh
   sudo systemctl edit ollama
   ```

   and add:

   ```ini
   [Service]
   Environment="OLLAMA_CONTEXT_LENGTH=8192"
   ```

   then `sudo systemctl restart ollama`.
4. **Pull a model** that fits the card (see the table) and check its exact
   name with `ollama list`.
5. **Check that the model runs on the GPU.** Ask it one question
   (`ollama run qwen2.5:7b "hello"`), then run `ollama ps`. The `PROCESSOR`
   column must say `100% GPU`. If it says CPU, ollama could not use the card;
   its log (`journalctl -u ollama`) says why. On older cards such as the
   GTX 10 series, nixpkgs' `ollama-cuda` package is built without support for
   them, and its Vulkan build (`ollama-vulkan`) is the one that works; the
   [GPU fleet runbook](ops/gpu-fleet-runbook.md) has the details.
6. **Install Nix** from <https://nixos.org/download> with flakes enabled, unless
   the machine runs NixOS already.
7. Continue with [Start TMach](#start-tmach).

One GPU needs no TMach worker: the server calls the model directly. Workers are
for spreading work across several cards or machines, which the
[GPU fleet runbook](ops/gpu-fleet-runbook.md) covers.

## Linux with one Intel Arc GPU

Verified on an Arc A770M with Ubuntu 24.10; the
[voice engines guide](ops/voice-engines.md#on-linux-with-an-intel-arc-card)
has the measurements.

1. **Check the driver.**
   - **Kernel:** 6.8 or later, with the card on the `i915` or `xe` driver
     (`lspci -k`).
   - **Resizable BAR:** on in the BIOS. Arc cards run badly without it.
   - **Compute runtime:** install Intel's with
     `sudo apt install intel-opencl-icd libze-intel-gpu1 libze1`.
2. **Do not use ollama for chat on this card.** As of ollama 0.19 its Vulkan
   build answers with garbage on an Alchemist card, while the server reports
   healthy. Use [inferzero](https://github.com/rizagp/inferzero) for chat (and
   speech to text), set up with
   [`deploy/voice/inferzero.service`](../deploy/voice/inferzero.service).
   llama.cpp's Vulkan build is a slower fallback that works. ollama's
   embeddings are fine, so bge-m3 can stay on ollama
   (`OLLAMA_VULKAN=1`, `GGML_VK_VISIBLE_DEVICES=<the Arc card's Vulkan index>`).
3. **Read a real answer** before relying on any engine. A server that is up
   can still be answering with garbage.
4. **Install Nix** with flakes enabled, and continue with
   [Start TMach](#start-tmach), pointing `TMACH_MODEL_URL` at inferzero's
   `http://127.0.0.1:8971/v1/chat/completions` and `TMACH_MODEL` at `qwen`.

## Start TMach

From a clone of the repository:

```sh
git clone https://github.com/IoTone/Telemachus && cd Telemachus
nix develop                       # the first run downloads the toolchain
cd refimpl/racketmaximus
raco make server/main.rkt         # compile once; later starts are fast

export TMACH_MODEL_URL=http://127.0.0.1:11434/v1/chat/completions
export TMACH_MODEL=qwen2.5:7b     # exactly as `ollama list` shows it
export TMACH_MODEL_CONTEXT=8192   # the same number the server serves
racket server/main.rkt
```

`TMACH_MODEL_URL` is the **full** URL, ending in `/v1/chat/completions`. The
server's base address alone (`http://127.0.0.1:11434`) is refused.

The database is SQLite in `refimpl/racketmaximus/data/`, created and migrated on
the first start. Nothing else needs setting up. For PostgreSQL, set
`DATABASE_URL=postgres://user:password@host:port/database` before starting.

To keep these settings, put the `export` lines in `.env.local` at the
repository root. `nix develop` reads it when it starts there, and git ignores
it; `.env.local.example` shows the format.

## First sign-in

Open <http://127.0.0.1:8835>. A new instance shows a form to create the first
account, which is the operator: it can manage the instance, its users and its
settings. This works only from the same machine, and only once.

If you forget that password, there is no reset by mail on a local instance.
From the repository root:

```sh
nix develop --command bash -c 'cd refimpl/racketmaximus && racket cli/telemachus-reset-login.rkt list'
nix develop --command bash -c 'cd refimpl/racketmaximus && racket cli/telemachus-reset-login.rkt reset <username>'
```

The second command prints a new password once, ends that account's sessions,
and records the reset in the audit log.

## Check that it works

1. **Chat.** Ask something in the Chat tab. A reply marked *simulated* means
   `TMACH_MODEL_URL` was not set when the server started.
2. **Agent.** Ask the Agent tab "list my notes". It should call the
   `list_notes` tool and answer. A note above the run saying some tools were
   not offered means the context window is still 4,096 (see above).
3. **Translate.** Translate a paragraph into another language.

## Optional: documentation answers and meaning-based search

The in-product help (the `Docs` button) and semantic search need a second,
embedding model. With ollama:

```sh
ollama pull bge-m3
export TMACH_EMBED_URL=http://127.0.0.1:11434/v1/embeddings
export TMACH_EMBED_MODEL=bge-m3
```

Restart the server, then load the documentation into the help index once,
inside `nix develop` and from `refimpl/racketmaximus`:

```sh
racket cli/telemachus-help.rkt ingest
```

Choose the embedding model before you index anything: changing it later means
indexing everything again. [Configuration](ops/configuration.md) explains why
`bge-m3` is the recommendation, especially for Japanese.

## When something is wrong

| What you see | What it means | What to do |
|---|---|---|
| Replies are your own prompt in capitals, marked *simulated* | No model is configured | Set `TMACH_MODEL_URL` and restart |
| "TMACH_MODEL is not set, so the placeholder name "local" was sent" | The URL is set, the model name is not | Set `TMACH_MODEL` to a name from `ollama list` |
| "The server has no model named …" | The name does not match an installed model | Compare with `ollama list` exactly, or `ollama pull` it |
| "Nothing answered at that path" | `TMACH_MODEL_URL` is the base address | Use the full URL ending in `/v1/chat/completions` |
| "could not get an answer from the model endpoint" | The model server is not running or not reachable | Start ollama; check the port in `TMACH_MODEL_URL` |
| "N tool(s) were not offered to the model …" | The context window is too small for every tool | Raise it to 8,192 on both sides (see above) |
| `only-in: identifier … not included in nested require spec` when starting | A Racket outside Nix found an older copy of TMach's own packages | Run inside `nix develop`; remove stale links with `raco pkg remove --scope user cli-kit db-kit web-kit` using that other Racket |
| "internal error" with a request id | A fault in TMach itself | The server's log has the same request id with the detail; please report it |

Every setting is listed in [configuration](ops/configuration.md).

## Next

- [Using the console](ui/README.md), screen by screen.
- [Deployment blueprints](ops/deployment-blueprints.md): more machines, a
  tailnet, or a cloud model for some of the work.
- [Containers](ops/container.md) for running it under Docker or Podman with
  PostgreSQL.
- [The integrator's guide](integrators-guide.md) for building your own product
  on TMach.
