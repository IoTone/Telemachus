#!/usr/bin/env bash
# Stage the audio path on one machine: the four speech engines from
# docs/ops/voice-engines.md and a TMach instance on its own port, database and
# data directory, bootstrapped once.
#
#   scripts/stage-voice.sh start     start whatever is not running, wait for health, bootstrap
#   scripts/stage-voice.sh status    what is up
#   scripts/stage-voice.sh stop      stop what this script started (by pidfile)
#   scripts/stage-voice.sh device-token
#                                    mint an API token for a device such as
#                                    DianaCardputer and write it to
#                                    $STAGE_DIR/device-token (mode 600, not printed)
#
# Settings (environment, all optional):
#   STAGE_DIR           where pidfiles, logs, the database and the token live
#                       (default ~/tmach-stage)
#   STAGE_VOICE_CACHE   models and voices (default ~/.cache/tmach-voice)
#   STAGE_APP_PORT      TMach's port (default 8965; 8835 is left for your own server)
#   STAGE_ENGINE_BASE   first engine port (default 8961): whisper.cpp, Piper,
#                       Kokoro, MLX Whisper take base, +1, +2, +3
#   STAGE_RECOGNISER    mlx | whispercpp | url — which one TMach transcribes with
#                       (default mlx on Apple Silicon, whispercpp elsewhere, url
#                       when STAGE_TRANSCRIBE_URL is set)
#   STAGE_TRANSCRIBE_URL  a transcription endpoint this script does not start
#                       (OpenAI's /v1/audio/transcriptions), e.g. a GPU engine on
#                       the same box. whisper.cpp is then not required, started or warmed.
#   STAGE_TRANSCRIBE_MODEL  the model name sent to it (default whisper-large-v3-turbo).
#                       Some servers route on it: inferzero sends a name containing
#                       "whisper" to Whisper, anything else to Qwen3-ASR.
#   STAGE_MODEL_URL     chat model endpoint (default ollama on 127.0.0.1:11434)
#   STAGE_MODEL         chat model name (default qwen2.5:7b-instruct)
#   STAGE_EMBED_URL     embedding endpoint, for Diana's /ask and search by meaning
#                       (default ollama's /v1/embeddings on 127.0.0.1:11434)
#   STAGE_EMBED_MODEL   embedding model (default bge-m3; `ollama pull bge-m3` once).
#                       Changing it later means re-embedding every document.
#   STAGE_BIND          TMach's listen address (default 127.0.0.1). 0.0.0.0 lets
#                       a device on the LAN reach it, over plain HTTP: the
#                       token crosses the network in the clear.
#   STAGE_WHISPER_GPU   auto | off — on Linux, give whisper.cpp the NVIDIA driver
#                       through Vulkan (default auto; see prepare_gpu below)
#   STAGE_SPEECH        kokoro | piper — the engine TMach speaks with (default
#                       kokoro). Piper is several times faster on a CPU and
#                       sounds plainer; both engines run either way.
#   STAGE_SPEECH_VOICE  the voice TMach speaks with (Kokoro: default af_heart,
#                       24 kHz; Piper: default en_US-lessac-medium, 22.05 kHz)
#   STAGE_SPEECH_VOICE_JA  the voice for an answer in Japanese (Kokoro: default
#                       jf_alpha; Piper: default ja_JP-hi_fi_captain-medium)
#
# The operator's password is generated and written to $STAGE_DIR/credentials
# and the session token to $STAGE_DIR/token, both mode 600. Neither is printed.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SELF="$ROOT/scripts/stage-voice.sh"
STAGE=${STAGE_DIR:-$HOME/tmach-stage}
VOICE=${STAGE_VOICE_CACHE:-$HOME/.cache/tmach-voice}
APP_PORT=${STAGE_APP_PORT:-8965}
BASE=${STAGE_ENGINE_BASE:-8961}
P_WCPP=$BASE; P_PIPER=$((BASE + 1)); P_KOKORO=$((BASE + 2)); P_MLX=$((BASE + 3))
MODEL_URL=${STAGE_MODEL_URL:-http://127.0.0.1:11434/v1/chat/completions}
MODEL=${STAGE_MODEL:-qwen2.5:7b-instruct}
EMBED_URL=${STAGE_EMBED_URL:-http://127.0.0.1:11434/v1/embeddings}
EMBED_MODEL=${STAGE_EMBED_MODEL:-bge-m3}
BIND=${STAGE_BIND:-127.0.0.1}
WCPP_MODEL="$VOICE/models/ggml-large-v3-turbo.bin"
USERNAME=stage-admin

apple_silicon() { [ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ]; }
TRANSCRIBE_URL=${STAGE_TRANSCRIBE_URL:-}
TRANSCRIBE_MODEL=${STAGE_TRANSCRIBE_MODEL:-whisper-large-v3-turbo}
if [ -n "$TRANSCRIBE_URL" ]; then RECOGNISER=${STAGE_RECOGNISER:-url}
elif apple_silicon; then RECOGNISER=${STAGE_RECOGNISER:-mlx}; else RECOGNISER=${STAGE_RECOGNISER:-whispercpp}; fi

log() { printf '%s\n' "$*" >&2; }

# Which engine TMach and the warm-up speak with: the one place this is decided.
SPEECH=${STAGE_SPEECH:-kokoro}
case $SPEECH in
  kokoro) P_SPEECH=$P_KOKORO; SPEECH_VOICE_DEF=af_heart; SPEECH_VOICE_JA_DEF=jf_alpha ;;
  piper) P_SPEECH=$P_PIPER; SPEECH_VOICE_DEF=en_US-lessac-medium; SPEECH_VOICE_JA_DEF=ja_JP-hi_fi_captain-medium ;;
  *) log "stage-voice: STAGE_SPEECH must be kokoro or piper, not '$SPEECH'"; exit 2 ;;
esac
SPEECH_URL="http://127.0.0.1:$P_SPEECH/v1/audio/speech"

# Where TMach and the warm-up send audio: the one place this is decided.
transcribe_url() {
  case $RECOGNISER in
    mlx) echo "http://127.0.0.1:$P_MLX/v1/audio/transcriptions" ;;
    url) echo "$TRANSCRIBE_URL" ;;
    *) echo "http://127.0.0.1:$P_WCPP/v1/audio/transcriptions" ;;
  esac
}
die() { log "stage-voice: $*"; exit 1; }

# name, port, and what its command line must contain (so a reused pid is never killed)
SERVICES="piper:$P_PIPER:piper-openai.py kokoro:$P_KOKORO:kokoro-openai.py"
[ "$RECOGNISER" = whispercpp ] && SERVICES="wcpp:$P_WCPP:whisper-server $SERVICES"
apple_silicon && SERVICES="$SERVICES mlx:$P_MLX:mlx-whisper-openai.py"
APP="tmach:$APP_PORT:server/main.rkt"

pid_of() {  # name marker -> the pid if that process is ours and alive
  local f="$STAGE/$1.pid" p
  [ -f "$f" ] || return 1
  p=$(cat "$f")
  ps -p "$p" -o command= 2>/dev/null | grep -qF "$2" || return 1
  echo "$p"
}

healthy() { curl -s -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$1/health" 2>/dev/null | grep -q '^200$'; }

port_taken() { lsof -nP -iTCP:"$1" -sTCP:LISTEN -t >/dev/null 2>&1; }

wait_healthy() {  # name port seconds
  local i=0
  while [ "$i" -lt "$3" ]; do
    healthy "$2" && { log "  $1 :$2 healthy"; return 0; }
    sleep 1; i=$((i + 1))
  done
  die "$1 did not answer /health on :$2 within $3 s — see $STAGE/$1.log"
}

# The nix shell's own temporary folder is under /tmp, which macOS empties every few
# days. A server that outlives it then fails on every request that needs a scratch
# file, so each one gets a folder that stays.
launch() {  # name cmd... ; runs inside a nix shell
  local name=$1 tmp="$STAGE/tmp"; shift
  mkdir -p "$tmp"; chmod 700 "$tmp"
  nohup env TMPDIR="$tmp" TMP="$tmp" TEMP="$tmp" TEMPDIR="$tmp" "$@" >"$STAGE/$name.log" 2>&1 &
  echo $! >"$STAGE/$name.pid"
}

# ---- inside `nix develop .#voice` ------------------------------------------------
engines_inside() {
  cd "$ROOT"
  local want=" $1 "
  local gpuenv=()
  [ -f "$STAGE/gpu/nvidia_icd.json" ] &&
    gpuenv=(LD_LIBRARY_PATH="$STAGE/gpu" VK_ICD_FILENAMES="$STAGE/gpu/nvidia_icd.json")
  case $want in *" wcpp "*)
    launch wcpp env ${gpuenv[@]+"${gpuenv[@]}"} whisper-server -m "$WCPP_MODEL" --host 127.0.0.1 --port "$P_WCPP" \
      --inference-path /v1/audio/transcriptions -l auto --convert ;; esac
  case $want in *" piper "*)
    launch piper env PIPER_VOICES="$VOICE/piper" PIPER_PORT="$P_PIPER" \
      python3 deploy/voice/piper-openai.py ;; esac
  case $want in *" kokoro "*)
    launch kokoro env HF_HOME="$VOICE/hf" KOKORO_PORT="$P_KOKORO" \
      python3 deploy/voice/kokoro-openai.py ;; esac
  case $want in *" mlx "*)
    launch mlx env HF_HOME="$VOICE/hf" MLX_WHISPER_PORT="$P_MLX" \
      python3 deploy/voice/mlx-whisper-openai.py ;; esac
}

# ---- inside `nix develop` ----------------------------------------------------------
app_inside() {
  cd "$ROOT/refimpl/racketmaximus"
  raco make server/main.rkt
  # A developer's own plugin settings would load their plugins into the stage.
  unset TMACH_PLUGINS TMACH_PLUGINS_LINKS
  local turl
  turl=$(transcribe_url)
  launch tmach env PORT="$APP_PORT" TMACH_BIND="$BIND" TMACH_HOME=login \
    TMACH_DATA_DIR="$STAGE/data" DATABASE_URL="sqlite:///$STAGE/data/telemachus.db" \
    TMACH_MODEL_URL="$MODEL_URL" TMACH_MODEL="$MODEL" \
    TMACH_EMBED_URL="$EMBED_URL" TMACH_EMBED_MODEL="$EMBED_MODEL" \
    TMACH_TRANSCRIBE_URL="$turl" TMACH_TRANSCRIBE_MODEL="$TRANSCRIBE_MODEL" \
    TMACH_SPEECH_URL="$SPEECH_URL" TMACH_SPEECH_MODEL="$SPEECH" \
    TMACH_SPEECH_VOICE="${STAGE_SPEECH_VOICE:-$SPEECH_VOICE_DEF}" \
    TMACH_SPEECH_VOICE_JA="${STAGE_SPEECH_VOICE_JA:-$SPEECH_VOICE_JA_DEF}" \
    racket server/main.rkt
}

# ---- outside -------------------------------------------------------------------------
precheck() {
  for c in nix curl openssl lsof; do command -v "$c" >/dev/null || die "needs '$c' on PATH"; done
  [ "$RECOGNISER" != whispercpp ] || [ -f "$WCPP_MODEL" ] || die "no whisper.cpp model at $WCPP_MODEL — see 'whisper.cpp' in docs/ops/voice-engines.md"
  [ -f "$VOICE/piper/en_US-lessac-medium.onnx" ] && [ -f "$VOICE/piper/ja_JP-hi_fi_captain-medium.onnx" ] \
    || die "Piper voices missing from $VOICE/piper — see 'Piper' in docs/ops/voice-engines.md"
  [ "$RECOGNISER" = mlx ] && ! apple_silicon && die "STAGE_RECOGNISER=mlx needs Apple Silicon"
  case $RECOGNISER in mlx|whispercpp|url) ;; *) die "STAGE_RECOGNISER must be mlx, whispercpp or url" ;; esac
  [ "$RECOGNISER" = url ] && [ -z "$TRANSCRIBE_URL" ] && die "STAGE_RECOGNISER=url needs STAGE_TRANSCRIBE_URL"
  if [ "$(uname -s)" = Linux ] && ! command -v ldd >/dev/null; then
    die "ldd is needed to find the GPU driver's libraries"
  fi
  # Kokoro and MLX fetch their models into $VOICE/hf on first start; that needs the network once.
}

# whisper.cpp on Linux is the Vulkan build. On NixOS the loader finds the driver
# through /run/opengl-driver. Elsewhere (Ubuntu, say) Nix's Vulkan loader cannot
# see the distribution's NVIDIA driver, and putting the distribution's library
# directory on LD_LIBRARY_PATH would load its older glibc into a Nix process and
# break it. So: a directory holding the NVIDIA driver's own libraries and their
# non-libc dependencies, and an ICD manifest naming the driver's EGL entry point.
# The GLX entry point, which the distribution's manifest names, loads and then
# refuses to create an instance (measured on red5buntu, driver 595, no display).
# Only whisper-server is given this environment.
prepare_gpu() {
  local d="${STAGE:?}/gpu" icd="" f egl n p
  case $d in */gpu) [ -L "$d" ] || rm -rf "$d" ;; esac
  [ "$(uname -s)" = Linux ] || return 0
  [ "${STAGE_WHISPER_GPU:-auto}" = off ] && { log "  whisper.cpp: GPU off (STAGE_WHISPER_GPU=off)"; return 0; }
  [ -d /run/opengl-driver ] && return 0
  for f in /etc/vulkan/icd.d/nvidia_icd.json /usr/share/vulkan/icd.d/nvidia_icd.json; do
    [ -f "$f" ] && { icd=$f; break; }
  done
  egl=$( (command -v ldconfig >/dev/null && ldconfig -p || /sbin/ldconfig -p) 2>/dev/null |
    awk '/libEGL_nvidia\.so\.0 / && /x86-64|AArch64/ {print $NF; exit}')
  if [ -z "$icd" ] || [ -z "$egl" ]; then
    if ls /usr/share/vulkan/icd.d/intel_icd.*.json >/dev/null 2>&1; then
      # Intel's driver is Mesa's, and handing it to a Nix whisper.cpp has not been
      # tried; what has been measured on an Arc card is a GPU engine of its own.
      log "  whisper.cpp: found Intel's Vulkan driver, which this script does not hand to whisper.cpp;"
      log "               it will transcribe on the CPU (about ten times slower). On an Intel Arc card,"
      log "               set STAGE_TRANSCRIBE_URL to a GPU engine instead (docs/ops/voice-engines.md)"
    else
      log "  whisper.cpp: no NVIDIA Vulkan driver found; it will transcribe on the CPU"
    fi
    return 0
  fi
  mkdir -p "$d"
  ln -s "$egl" "$d/"
  for p in "$(dirname "$egl")"/libnvidia-*.so.*; do [ -e "$p" ] && ln -sf "$p" "$d/"; done
  ldd "$egl" | awk '/=> \// {print $1, $3}' | while read -r n p; do
    case $n in
      libc.so*|libm.so*|libdl.so*|libpthread.so*|librt.so*|ld-linux*|libstdc++*|libgcc_s*) ;;
      *) [ -e "$d/$n" ] || ln -s "$p" "$d/$n" ;;
    esac
  done
  sed "s#\"library_path\": *\"[^\"]*\"#\"library_path\": \"$d/libEGL_nvidia.so.0\"#" "$icd" >"$d/nvidia_icd.json"
}

# What whisper.cpp itself said it is running on, read from its log.
wcpp_device() {
  local line
  line=$(grep -oE 'found GPU device [0-9]+: [^ ]+|no GPU found' "$STAGE/wcpp.log" 2>/dev/null | head -1)
  case $line in
    "found GPU device"*) echo "GPU (${line##*: })" ;;
    "no GPU found") echo "CPU" ;;
    *) echo "unknown" ;;
  esac
}

WANT=""
to_start() {  # sets WANT to the services not already ours and running; refuses a port somebody else holds
  local s name port mark
  WANT=""
  for s in "$@"; do
    IFS=: read -r name port mark <<<"$s"
    if pid_of "$name" "$mark" >/dev/null; then log "  $name already running"; continue; fi
    port_taken "$port" && die "port $port is in use by something this script did not start (lsof -nP -iTCP:$port)"
    WANT="$WANT $name"
  done
}

bootstrap() {
  local tok="$STAGE/token" cred="$STAGE/credentials" auth="$STAGE/.auth-header" resp code
  umask 077
  if [ -s "$tok" ]; then
    printf 'Authorization: Bearer %s\n' "$(cat "$tok")" >"$auth"
    code=$(curl -s -o /dev/null -w '%{http_code}' -H @"$auth" "http://127.0.0.1:$APP_PORT/api/whoami")
    [ "$code" = 200 ] && { log "  token in $tok is valid"; return 0; }
    # A session lapses after 30 idle minutes; sign in again with the stored password.
    [ -s "$cred" ] || die "the stored token is refused ($code) and $cred is missing; stop and remove $STAGE to start fresh"
    resp=$(mktemp "$STAGE/.login.XXXXXX")
    code=$(printf '{"username":"%s","password":"%s"}' "$USERNAME" "$(sed -n 's/^password=//p' "$cred")" |
      curl -s -o "$resp" -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
        --data-binary @- "http://127.0.0.1:$APP_PORT/api/login")
    grep -o '"token":"[^"]*"' "$resp" | cut -d'"' -f4 >"$tok"
    rm -f "$resp"
    [ "$code" = 200 ] && [ -s "$tok" ] || die "signing in again answered $code — see $STAGE/tmach.log"
    log "  the stored session had lapsed; signed in again, token in $tok"
    return 0
  fi
  local pw; pw=$(openssl rand -hex 16)
  printf 'username=%s\npassword=%s\n' "$USERNAME" "$pw" >"$cred"
  resp=$(mktemp "$STAGE/.boot.XXXXXX")
  # The body goes in on stdin, so the password is never on a command line.
  code=$(printf '{"username":"%s","password":"%s"}' "$USERNAME" "$pw" |
    curl -s -o "$resp" -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
      --data-binary @- "http://127.0.0.1:$APP_PORT/api/bootstrap")
  if [ "$code" != 201 ]; then
    rm -f "$resp"
    [ "$code" = 409 ] && die "this database is already bootstrapped but $tok is missing; stop and remove $STAGE to start fresh"
    die "bootstrap answered $code — see $STAGE/tmach.log"
  fi
  grep -o '"token":"[^"]*"' "$resp" | cut -d'"' -f4 >"$tok"
  rm -f "$resp"
  [ -s "$tok" ] || die "bootstrap answered 201 with no token"
  log "  bootstrapped $USERNAME; password in $cred, token in $tok"
  printf 'Authorization: Bearer %s\n' "$(cat "$tok")" >"$auth"
  # The shipped budgets (2,000 tokens, 200 requests a day) stop a test run partway.
  local d
  for d in ai.tokens.total ai.requests; do
    code=$(printf '{"dimension":"%s","limit":1000000,"window":"day"}' "$d" |
      curl -s -o /dev/null -w '%{http_code}' -X POST -H @"$auth" \
        -H 'Content-Type: application/json' --data-binary @- "http://127.0.0.1:$APP_PORT/api/quota")
    [ "$code" = 200 ] || die "raising $d answered $code"
  done
  log "  raised ai.tokens.total and ai.requests to 1,000,000 a day"
}

# A first request pays for loading: measured on an M-series Mac, MLX transcription
# 1.0 s cold against 0.8 s warm, and the chat model 2.9 s cold (0.9 s to load, 1.5 s
# to read a 1,930-token prompt) against 0.6 s. Each step here is best-effort: a
# failure is a note, never a reason to stop a stage that is otherwise up.
warm_engines() {
  local turl wav ollama tags m warmed=""
  turl=$(transcribe_url)
  # half a second of silence, 16 kHz mono 16-bit, written byte for byte
  wav="$STAGE/warm.wav"
  { printf 'RIFF\xa4\x3e\x00\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x80\x3e\x00\x00\x00\x7d\x00\x00\x02\x00\x10\x00data\x80\x3e\x00\x00'
    head -c 16000 /dev/zero; } >"$wav"
  if curl -s -o /dev/null -f -m 120 -F "model=$TRANSCRIBE_MODEL" -F "file=@$wav;type=audio/wav" "$turl"; then
    warmed="transcriber"
  else log "  note: the transcriber did not answer a warm-up request"; fi
  if curl -s -o /dev/null -f -m 120 -H 'Content-Type: application/json' \
       -d "{\"model\":\"$SPEECH\",\"input\":\"Ready.\",\"voice\":\"${STAGE_SPEECH_VOICE:-$SPEECH_VOICE_DEF}\",\"response_format\":\"wav\"}" \
       "$SPEECH_URL"; then
    warmed="$warmed speech"
  else log "  note: $SPEECH did not answer a warm-up request"; fi
  # Loading the chat model is ollama's native API; another server is left alone.
  ollama="${MODEL_URL%/v1/*}"
  if tags=$(curl -s -f -m 3 "$ollama/api/tags"); then
    # A model ollama does not have fails later and vaguely (a turn's error, or /ask
    # finding nothing), so name it here. qwen2.5:7b-instruct, the default, is not
    # on every box; red5buntu has qwen2.5:7b.
    for m in "$MODEL" $([ "${EMBED_URL%/v1/*}" = "$ollama" ] && echo "$EMBED_MODEL"); do
      case $tags in
        *"\"name\":\"$m\""*|*"\"name\":\"$m:latest\""*) ;;
        *) log "  note: ollama has no model called $m — ollama pull $m, or set STAGE_MODEL / STAGE_EMBED_MODEL" ;;
      esac
    done
    if curl -s -o /dev/null -f -m 180 -H 'Content-Type: application/json' \
         -d "{\"model\":\"$MODEL\",\"keep_alive\":\"5m\"}" "$ollama/api/generate"; then
      warmed="$warmed model"
    else log "  note: ollama did not load $MODEL"; fi
    # ollama unloads an idle model after five minutes, and its OpenAI endpoint (the
    # one TMach calls) ignores a per-request keep_alive, so only the server setting
    # keeps it loaded between conversations.
    if [ "$(uname -s)" = Darwin ] && [ -z "$(launchctl getenv OLLAMA_KEEP_ALIVE 2>/dev/null)" ]; then
      log "  note: ollama unloads $MODEL after 5 idle minutes, and the next turn then takes ~2 s longer."
      log "        To keep it loaded: launchctl setenv OLLAMA_KEEP_ALIVE 2h, then quit and reopen Ollama."
    elif [ "$(uname -s)" = Linux ] && command -v systemctl >/dev/null &&
         systemctl show ollama -p LoadState 2>/dev/null | grep -q '=loaded' &&
         ! systemctl show ollama -p Environment 2>/dev/null | grep -q OLLAMA_KEEP_ALIVE; then
      log "  note: ollama unloads $MODEL after 5 idle minutes, and the next turn then takes longer."
      log "        To keep it loaded: sudo systemctl edit ollama, add Environment=OLLAMA_KEEP_ALIVE=2h, restart it."
    fi
  fi
  [ -n "$warmed" ] && log "  warmed: ${warmed# }"
  rm -f "$wav"
}

cmd_start() {
  precheck
  mkdir -p "$STAGE/data"; chmod 700 "$STAGE"
  local s name port mark
  log "engines:"
  to_start $SERVICES
  if [ -n "$WANT" ]; then
    case $WANT in *" wcpp"*) prepare_gpu ;; esac
    (cd "$ROOT" && STAGE_INNER=1 nix develop .#voice --command bash "$SELF" _engines "$WANT") >"$STAGE/nix-voice.log" 2>&1 \
      || die "the voice shell failed — see $STAGE/nix-voice.log"
  fi
  for s in $SERVICES; do IFS=: read -r name port mark <<<"$s"; wait_healthy "$name" "$port" 300; done
  [ "$RECOGNISER" = whispercpp ] && log "  whisper.cpp is running on: $(wcpp_device)"
  if [ "$RECOGNISER" = whispercpp ] && [ -d "$STAGE/gpu" ] && [ "$(wcpp_device)" = CPU ]; then
    log "  note: an NVIDIA driver was found but whisper.cpp fell back to the CPU (about ten times"
    log "        slower); see $STAGE/wcpp.log, or set STAGE_WHISPER_GPU=off to stop trying"
  fi
  log "TMach:"
  to_start "$APP"
  if [ -n "$WANT" ]; then
    log "  compiling (slow the first time)"
    (cd "$ROOT" && nix develop --command bash "$SELF" _app) >"$STAGE/nix-app.log" 2>&1 \
      || die "the app shell failed — see $STAGE/nix-app.log"
  fi
  wait_healthy tmach "$APP_PORT" 180
  bootstrap
  curl -s -o /dev/null -m 3 "${MODEL_URL%/v1/*}/api/tags" \
    || log "  note: no chat model answering at $MODEL_URL — transcription works without it, chat does not"
  warm_engines
  log ""
  log "up: http://127.0.0.1:$APP_PORT (transcribing with $RECOGNISER); logs in $STAGE"
}

cmd_device_token() {
  local tok="$STAGE/token" auth="$STAGE/.auth-header" out="$STAGE/device-token" resp code
  [ -s "$tok" ] || die "no operator token in $STAGE; run start first"
  healthy "$APP_PORT" || die "TMach is not answering on :$APP_PORT; run start first"
  umask 077
  printf 'Authorization: Bearer %s\n' "$(cat "$tok")" >"$auth"
  resp=$(mktemp "$STAGE/.devtok.XXXXXX")
  # An API token, not a session: a session lapses after 30 idle minutes. The
  # scopes are what the diana plugin's routes need: chat:use for the routes,
  # files:read and files:write to keep and transcribe a recording.
  code=$(printf '{"name":"device","scopes":["chat:use","files:read","files:write"]}' |
    curl -s -o "$resp" -w '%{http_code}' -X POST -H @"$auth" -H 'Content-Type: application/json' \
      --data-binary @- "http://127.0.0.1:$APP_PORT/api/tokens")
  grep -o '"token":"[^"]*"' "$resp" | cut -d'"' -f4 >"$out"
  rm -f "$resp"
  [ "$code" = 201 ] || [ "$code" = 200 ] || die "minting the token answered $code"
  [ -s "$out" ] || die "the token response carried no token"
  log "device token written to $out (90 days, chat:use files:read files:write)."
  log "Put it in the device's diana/config.json as \"tmach_token\"; revoke it in Team > API tokens."
}

cmd_status() {
  local s name port mark p
  for s in $SERVICES $APP; do
    IFS=: read -r name port mark <<<"$s"
    if p=$(pid_of "$name" "$mark"); then
      if healthy "$port"; then echo "$name :$port pid $p healthy"; else echo "$name :$port pid $p NOT answering"; fi
      [ "$name" = wcpp ] && echo "  whisper.cpp device: $(wcpp_device)"
    else
      echo "$name :$port not running"
    fi
  done
}

cmd_stop() {
  local s name port mark p i
  for s in $APP $SERVICES; do
    IFS=: read -r name port mark <<<"$s"
    if p=$(pid_of "$name" "$mark"); then
      kill "$p"
      i=0; while kill -0 "$p" 2>/dev/null && [ "$i" -lt 15 ]; do sleep 1; i=$((i + 1)); done
      kill -0 "$p" 2>/dev/null && log "$name (pid $p) did not stop within 15 s" || log "stopped $name"
    fi
    rm -f "$STAGE/$name.pid"
  done
}

case ${1:-} in
  start) cmd_start ;;
  stop) cmd_stop ;;
  status) cmd_status ;;
  device-token) cmd_device_token ;;
  _engines) [ -n "${STAGE_INNER:-}" ] || die "internal"; engines_inside "${2:-}" ;;
  _app) app_inside ;;
  *) log "usage: scripts/stage-voice.sh start|status|stop|device-token"; exit 2 ;;
esac
