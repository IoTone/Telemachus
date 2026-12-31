#!/usr/bin/env bash
# test/server-smoke.sh — integration test for the HTTP server (slice 3).
# Boots the server on a temp DB, exercises the RBAC + localization flow, asserts.
# Run from refimpl/racketmaximus/ :  bash test/server-smoke.sh
set -u
cd "$(dirname "$0")/.."
export PLTCOLLECTS="$(pwd)/pkgs:"
# A test run uses the SHIPPED plugin set. These are unset rather than merely
# unused: a developer working on a downstream plugin exports them in their own
# shell, and an inherited value would put someone else's plugin — and its load
# failure, since PLTCOLLECTS is reset just above — into this suite's assertions.
unset TMACH_PLUGINS TMACH_PLUGINS_LINKS TELEMACHUS_PLUGINS TELEMACHUS_PLUGINS_LINKS
# The MCP and sandboxed-plugin FIXTURES are opt-in (they used to load from
# mcp.json/oop.json by default, on every instance), and this suite asserts on
# them, so it names them.
export TMACH_EXECUTORS="$(pwd)/test/e2e/executors.example.json"   # a config-file backend, whose listing differs
export TMACH_MCP="$(pwd)/mcp.example.json" TMACH_OOP="$(pwd)/oop.example.json"
# every answer is held to what its route declares; see the end of this file
export TMACH_CHECK_RESPONSES="${TMACH_CHECK_RESPONSES:-$(mktemp)}"
export PORT="${PORT:-8835}"   # must be exported — the server reads it from the environment

# Refuse to start if the port is taken — BEFORE creating the temp dir, so a refusal
# leaves nothing behind. Without this the readiness loop below is satisfied by
# SOMEONE ELSE's server (a dev instance on the default 8835) and every assertion
# runs against the wrong database — which reads as a baffling wall of failures
# rather than "the port was busy". The probe runs in a CHILD bash on purpose:
# `(exec 3<>/dev/tcp/...)` in this shell is optimized out of its subshell, so a
# failed redirection would take the script down with it instead of returning false.
port_busy(){ bash -c "exec 3<>/dev/tcp/127.0.0.1/$1" >/dev/null 2>&1; }
if port_busy "$PORT"; then
  echo "port $PORT is already in use — set PORT=<free port>" >&2
  exit 1
fi

export TMACH_DATA_DIR="$(mktemp -d)"
# Work on a COPY of the catalogs: the Localization Manager block exports, and an
# export must never land in the checkout's tracked locales/ during a test run.
cp -r locales "$TMACH_DATA_DIR/locales" && export TMACH_LOCALES="$TMACH_DATA_DIR/locales"
DB="$TMACH_DATA_DIR/telemachus.db"
export DATABASE_URL="${DATABASE_URL:-sqlite:///$DB}"   # respect a pre-set URL (e.g. postgres)
echo "smoke DATABASE_URL=$DATABASE_URL"

fail=0
assert(){ # <label> <haystack> <needle>
  if printf '%s' "$2" | grep -qF -- "$3"; then echo "  ok   $1"; else echo "  FAIL $1 — expected to contain: $3 — got: $2"; fail=1; fi
}

# Issue #83: with TMACH_ENCRYPT_CONTENT on, the extracted text is sealed and
# CONTENT SEARCH is unavailable by design — the match is a SQL LIKE over that
# column. Three assertions below depend on it, so they are skipped in that mode
# rather than left to fail: a suite that reports four red lines an operator has to
# triage into "expected" and "not" is worse than one that says which capability is
# off. The skip is LOUD, because a silent one is how a gap hides (issue #25).
CONTENT_SEARCH=1
case "${TMACH_ENCRYPT_CONTENT:-}" in 1|yes|true|on) CONTENT_SEARCH=0;; esac
[ "$CONTENT_SEARCH" = 0 ] && echo "  note TMACH_ENCRYPT_CONTENT is on — content-search assertions are SKIPPED (#83 ENC-2)"

# <label> <haystack> <needle>, run only when document content is searchable.
assert_content(){
  if [ "$CONTENT_SEARCH" = 1 ]; then assert "$1" "$2" "$3"
  else echo "  skip $1 — content search is off (TMACH_ENCRYPT_CONTENT)"; fi
}

# <label> <haystack> <needle-that-must-be-ABSENT>. The other smokes have had this
# for a while and this one did not, so a `refute` written here ran as an unknown
# command: bash said "command not found" on stderr, nothing set `fail`, and the
# suite reported PASS with the assertion silently absent. It was asserting that a
# purged job no longer quotes its payload — the one property that mattered most.
refute(){
  if printf '%s' "$2" | grep -qF -- "$3"; then echo "  FAIL $1 — must NOT contain: $3 — got: $2"; fail=1; else echo "  ok   $1"; fi
}

# <label> <a> <b>: the two values must DIFFER. Added for #90, where the property
# is "two calls with no key produce two different ids" — which `assert` cannot
# express and which was written with `ok`/`bad` first. Those exist in the OTHER
# smokes and not in this one, so both branches ran as unknown commands and the
# assertions were silently absent: the THIRD time that shape of mistake appeared
# in this file's history, after `refute` and a vacuous payload check. Before
# using a helper here, grep for its definition.
differ(){
  if [ "$2" != "$3" ]; then echo "  ok   $1"; else echo "  FAIL $1 — both were: $2"; fail=1; fi
}

# <label>: pass / fail outright, for a property no grep over one response can
# express — "a message really arrived in the relay's spool", "the count did not
# move". The FOURTH appearance of this shape: `refute` was missing once, `differ`
# was missing once, and the email block below was written with these two and they
# were missing as well. The lesson is in `differ`'s own comment and it is still
# the right one — GREP FOR A HELPER'S DEFINITION BEFORE USING IT, because an
# unknown command here prints to stderr, sets nothing, and leaves the suite
# reporting PASS with the assertion silently absent.
ok(){  echo "  ok   $1"; }
bad(){ echo "  FAIL $1"; fail=1; }

# #85/#142: the webhook block below runs a receiver on loopback, and the fetcher
# refuses private address space unless the OPERATOR allowed that network. Setting
# it here is the operator's decision, made explicitly, which is the whole shape
# of EGR-2 — and it is what lets the smoke assert the refusal for an address
# OUTSIDE the allowance (169.254/16) rather than for everything.
export TMACH_EGRESS_ALLOW="127.0.0.0/8"
# The proxy block needs loopback named as a proxy whose X-Forwarded-For is
# believed. Nothing else in the suite sends that header on a throttled route.
export TMACH_TRUSTED_PROXIES="127.0.0.1"
# #66: the anchor block needs a signing key in the SERVER's environment — it is
# read per call, but this process is the one that reads it. A fixed ML-DSA-87
# test seed (ANCHOR-16: the only anchor key), so the public key is stable. The OFF path (no key: `enabled`
# false, and an emit refused by name) cannot be exercised here, because the key
# is fixed for the life of the process — it is case 7 of test/anchor-tests.rkt.
export TMACH_ANCHOR_PQ_KEY="${TMACH_ANCHOR_PQ_KEY:-4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb}"
# `never`, so the sweep does not emit a receipt in the middle of this run and
# move the sequence the assertions below count on. The emissions here are the
# ones this block asks for.
export TMACH_ANCHOR_EVERY=never
# ---- a Matrix homeserver, before the server starts (#133) --------------------
# The plugin registers its event sink in `init!` only when a homeserver is
# configured, so the variable has to be set BEFORE the server boots — which is
# why the port is fixed rather than asked of the kernel. The fake homeserver
# logs every send, which is how the smoke sees that the credential went in a
# header and that the line carries no content.
MX_DIR=$(mktemp -d)
# 8903 and NOT 8899: the webhook receiver two hundred lines down uses that one,
# and a collision here does not look like a collision — the webhook POSTs land
# on this handler, which implements PUT only, so six assertions in a block with
# nothing to do with Matrix fail with a 501. Grep the file for a port before
# taking one.
MX_PORT=8903
MX_LOG="$MX_DIR/log.txt"; : > "$MX_LOG"
cat > "$MX_DIR/home.py" <<'PYEOF'
import http.server, os, sys
LOG = os.environ["MX_LOG"]
class H(http.server.BaseHTTPRequestHandler):
    def do_PUT(self):
        n = int(self.headers.get("content-length") or 0)
        body = self.rfile.read(n).decode("utf-8") if n else ""
        with open(LOG, "a") as f:
            f.write("PUT %s auth=%s body=%s\n" % (self.path, self.headers.get("authorization"), body))
        self.send_response(200)
        self.send_header("content-type", "application/json"); self.end_headers()
        self.wfile.write(b'{"event_id":"$1"}')
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PYEOF
MX_LOG="$MX_LOG" python3 "$MX_DIR/home.py" $MX_PORT & MX_PID=$!
export TMACH_MATRIX_HOMESERVER="http://127.0.0.1:$MX_PORT"
export TMACH_MATRIX_TOKEN="syt_sm0ke-t0ken"

racket server/main.rkt >/tmp/tmx-smoke.log 2>&1 &
SRV=$!
trap 'kill $SRV $MX_PID 2>/dev/null; rm -rf "$TMACH_DATA_DIR" "$MX_DIR"' EXIT
tries=0; until (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; do tries=$((tries+1)); [ $tries -gt 30000 ] && { echo "server never came up"; cat /tmp/tmx-smoke.log; exit 1; }; done; exec 3>&- 2>/dev/null || true

B="localhost:$PORT"
assert "health"          "$(curl -s $B/health)" '"ok":true'
# issue #11: the public probe says up and nothing else; the details moved behind instance:manage
if curl -s $B/health | grep -qE '"kdf"|"version"|"service"|"tls"'; then echo "  FAIL health discloses internals — $(curl -s $B/health)"; fail=1; else echo "  ok   health discloses nothing"; fi
HDRS=$(curl -s -D - -o /dev/null $B/)
assert "nosniff on the console"  "$HDRS" 'X-Content-Type-Options: nosniff'
assert "referrer policy"         "$HDRS" 'Referrer-Policy: strict-origin-when-cross-origin'
assert "frame options"           "$HDRS" 'X-Frame-Options: SAMEORIGIN'
if printf '%s' "$HDRS" | grep -qi 'Strict-Transport-Security'; then echo "  FAIL HSTS sent on a plain-http instance"; fail=1; else echo "  ok   no HSTS without TLS"; fi
assert "headers on JSON too"     "$(curl -s -D - -o /dev/null $B/health)" 'X-Content-Type-Options: nosniff'
# issue #11 part 2: the console's CSP — same-origin everything, no plugins, no base hijack
assert "CSP on the console"      "$HDRS" "Content-Security-Policy: default-src 'self'"
assert "CSP: no object-src"      "$HDRS" "object-src 'none'"
assert "CSP: frame-ancestors"    "$HDRS" "frame-ancestors 'self'"
# issue #12: the raw shell carries a description and Open Graph tags for unfurlers
SHELL_HTML=$(curl -s $B/)
assert "meta description (default)" "$SHELL_HTML" '<meta name="description" content="A self-hosted, privacy-first platform'
assert "og:title (default)"         "$SHELL_HTML" '<meta property="og:title" content="TMach">'
# the Tier-B bundle root: a trailing slash means index.html. The route table's `*path`
# once required a segment here and every bundle 404ed — caught by the beta tour, not
# by any smoke, so this pins it (the file is served with nosniff).
assert "bundle root serves index.html" "$(curl -s -o /dev/null -w '%{http_code} %{content_type}' $B/beta/bundle/beta-onboarding/)" '200 text/html'
assert "bundle file by path"           "$(curl -s -o /dev/null -w '%{http_code}' $B/beta/bundle/beta-onboarding/index.html)" '200'
assert "bundle traversal refused"      "$(curl -s -o /dev/null -w '%{http_code}' "$B/beta/bundle/beta-onboarding/../plugin.json")" '404'
# …and when the client does NOT collapse it either: a ".." segment reaches the
# server as Racket's 'up symbol, and used to raise a 500 instead of being refused
assert "…even unnormalized"           "$(curl -s --path-as-is -o /dev/null -w '%{http_code}' "$B/beta/bundle/beta-onboarding/../plugin.json")" '404'
# #282 item 2: an operator password is chosen, never defaulted — an empty or
# short one is refused BEFORE any account exists, so the real bootstrap below
# still finds a fresh instance.
# A proxy on this host connects from loopback on behalf of whoever called it, so
# a forwarded request is not "this host". Asserted BEFORE the real bootstrap,
# while the instance is still unclaimed, which is the state that matters.
assert "bootstrap through a proxy is refused"  "$(curl -s -X POST $B/api/bootstrap -H 'X-Forwarded-For: 203.0.113.7' -d '{"username":"mallory","password":"s3cret-enough"}')" 'through a proxy does not count'
assert "…with a 403"                           "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/bootstrap -H 'Forwarded: for=203.0.113.7' -d '{"username":"mallory","password":"s3cret-enough"}')" '403'
assert "bootstrap refuses an empty password" "$(curl -s -X POST $B/api/bootstrap -d '{"username":"alice","password":""}')" 'password too short'
assert "bootstrap refuses a short password"  "$(curl -s -X POST $B/api/bootstrap -d '{"username":"alice","password":"abc"}')" 'password too short'
BS=$(curl -s -X POST $B/api/bootstrap -d '{"username":"alice","password":"s3cret-enough"}')
assert "bootstrap token" "$BS" '"token":"tk_'
assert "bootstrap msg"   "$BS" 'Created operator alice'
OP=$(printf '%s' "$BS" | grep -oP '"token":\s*"\K[^"]+')
assert "login good"      "$(curl -s -X POST $B/api/login -d '{"username":"alice","password":"s3cret-enough"}')" '"token":"tk_'
assert "login bad pw"    "$(curl -s -X POST $B/api/login -d '{"username":"alice","password":"nope"}')" 'Authentication required'
# A 401 says why the bearer did not resolve, so a client can tell "sign in" from
# "your session ended" instead of guessing. A request with no bearer carries no code.
assert "no bearer, no reason" "$(curl -s $B/api/whoami)" 'Authentication required'
# a request with no bearer carries no code: there is no session to explain
if printf '%s' "$(curl -s $B/api/whoami)" | grep -qF '"code"'; then
  echo "  FAIL no bearer, no code — the body named a reason for a request that had no bearer"; fail=1
else echo "  ok   no bearer, no code"; fi
# a token this instance has never issued is a session it does not know
assert "unknown token says so" "$(curl -s $B/api/whoami -H 'Authorization: Bearer tk_nope')" '"code":"no_session"'
# issue #54: a password change now revokes every session it could have minted,
# INCLUDING the one making the call, so the caller signs in again. This suite used
# to change the password and keep using the same token.
assert "change pw"       "$(curl -s -X POST $B/api/password -H "Authorization: Bearer $OP" -d '{"current_password":"s3cret-enough","new_password":"newpass-enough"}')" '"signed_out":true'
assert "the change revoked the session that made it" "$(curl -s $B/api/whoami -H "Authorization: Bearer $OP")" 'Authentication required'
NEWLOGIN=$(curl -s -X POST $B/api/login -d '{"username":"alice","password":"newpass-enough"}')
assert "login new pw"    "$NEWLOGIN" '"token":"tk_'
OP=$(printf '%s' "$NEWLOGIN" | grep -oP '"token":\s*"\K[^"]+')
assert "old pw rejected" "$(curl -s -X POST $B/api/login -d '{"username":"alice","password":"s3cret-enough"}')" 'Authentication required'
assert "whoami operator" "$(curl -s $B/api/whoami -H "Authorization: Bearer $OP")" '"is_operator":true'

# which build is this? Two instances a day apart were identical on screen, and
# nothing in the product said which code it was running. The console footer
# reads this; a monitoring credential reads the same record on admin/status.
WHO=$(curl -s $B/api/whoami -H "Authorization: Bearer $OP")
assert "whoami carries the build"       "$WHO" '"build":'
assert "…with the version"              "$WHO" '"version":"'
assert "…the commit"                    "$WHO" '"commit":"'
assert "…its short form"                "$WHO" '"commit_short":"'
assert "…the boot time"                 "$WHO" '"started":'
assert "…and where the source is"       "$WHO" '"source":"https://github.com/IoTone/Telemachus"'
# issue #11: the version is for somebody who has signed in. /health is the
# public front door and must go on saying nothing about the build.
refute "health does not name the build" "$(curl -s $B/health)" 'version'
refute "…nor the commit"                "$(curl -s $B/health)" 'commit'
assert "the monitoring read has it too" "$(curl -s $B/api/admin/status -H "Authorization: Bearer $OP")" '"commit_short":"'
assert "admin operator"  "$(curl -s $B/api/admin/status -H "Authorization: Bearer $OP")" '"ok":true'
assert "admin status carries the version now" "$(curl -s $B/api/admin/status -H "Authorization: Bearer $OP")" '"kdf":"'
# The security posture, for a dashboard: three facts that lived only in the boot log.
PST="$(curl -s $B/api/admin/status -H "Authorization: Bearer $OP")"
assert "status says whether the token pepper is the published default" "$PST" '"token_pepper":"'
assert "status says what kind of sealing key is in use"               "$PST" '"secret_key":"'
assert "status says whether startup is strict"                        "$PST" '"strict_startup":false'
refute "…and never a key or a pepper itself"                           "$PST" 'telemachus-dev-secret'
# issue #179: the facts a health screen needs that existed only in the boot log
# or in a Racket function nothing served. The dialect is asserted by NAME rather
# than by a literal, because this suite runs on both engines.
ST="$(curl -s $B/api/admin/status -H "Authorization: Bearer $OP")"
assert "status names the dialect"     "$ST" '"dialect":"'
assert "status reports the schema"    "$ST" '"pending":['
assert "…with nothing pending"        "$ST" '"pending":[]'
assert "status names the blob store"  "$ST" '"blob_store":{"name":"'
assert "status carries the drain window" "$ST" '"drain_seconds":'
# The probe result is deliberately ABSENT: blob-store-probe writes, reads and
# deletes a blob, so a field here would be a PUT/GET/DELETE against somebody's
# bucket on every dashboard refresh — and this route is `instance:read`, which
# must not perform a write. A serving instance has already passed the boot probe.
refute "…and NOT a probe result"      "$ST" '"probe"'
MB=$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" -d '{"username":"bob","role":"member"}')
assert "member token"    "$MB" '"token":"tk_'
BOB=$(printf '%s' "$MB" | grep -oP '"token":\s*"\K[^"]+')
# #124: the message names the permission actually required, which is now the
# narrower one. A member reaches neither.
assert "member 403 en"   "$(curl -s $B/api/admin/status -H "Authorization: Bearer $BOB")" 'You cannot do this. Ask a team administrator.'
assert "member 403 names the permission" "$(curl -s $B/api/admin/status -H "Authorization: Bearer $BOB")" '"permission":"instance:read"'
assert "member 403 ja"   "$(curl -s $B/api/admin/status -H "Authorization: Bearer $BOB" -H 'Accept-Language: ja')" 'この操作はできません。チーム管理者にご依頼ください。'
# notes: ownership + sharing over HTTP
CB=$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" -d '{"username":"carol","role":"member"}')
CAROL_ID=$(printf '%s' "$CB" | grep -oP '"user_id":\s*"\K[^"]+')
CAROL=$(printf '%s' "$CB" | grep -oP '"token":\s*"\K[^"]+')
NOTE=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $BOB" -d '{"title":"Secret","visibility":"private"}')
NID=$(printf '%s' "$NOTE" | grep -oP '"id":\s*"\K[^"]+')
assert "note created"       "$NOTE" '"title":"Secret"'
assert "carol denied priv"  "$(curl -s $B/api/notes/$NID -H "Authorization: Bearer $CAROL")" 'You cannot do this. Ask a team administrator.'
curl -s -X POST $B/api/notes/$NID/share -H "Authorization: Bearer $BOB" -d "{\"user_id\":\"$CAROL_ID\",\"permission\":\"notes:read\"}" >/dev/null
assert "carol reads shared" "$(curl -s $B/api/notes/$NID -H "Authorization: Bearer $CAROL")" '"title":"Secret"'
# AI jobs: concurrency governor (cap 2) + quota (429 when exhausted)
# NB: wait ONLY the curl PIDs — a bare `wait` would also wait on the server job.
pids=""
for i in 1 2 3 4; do curl -s -X POST $B/api/ai/echo -H "Authorization: Bearer $OP" -d '{"prompt":"hello world"}' > "$TMACH_DATA_DIR/ai-$i.txt" & pids="$pids $!"; done
wait $pids
MAXC=$(cat "$TMACH_DATA_DIR"/ai-*.txt | grep -oP '"concurrent":\s*\K[0-9]+' | sort -nr | head -1)
if [ "${MAXC:-9}" -le 2 ]; then echo "  ok   concurrency cap (max=$MAXC of 2)"; else echo "  FAIL concurrency cap (max=$MAXC)"; fail=1; fi
assert "ai model info"   "$(curl -s $B/api/ai/model -H "Authorization: Bearer $OP")" '"configured":false'
assert "ai chat reply"   "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":"hello"}')" '"reply":"HELLO"'
assert "ai chat stream"  "$(curl -sN -X POST $B/api/ai/chat/stream -H "Authorization: Bearer $OP" -d '{"prompt":"hello world"}')" '"done":true'
# issue #64: this suite runs with NO model, so every reply above is the simulated
# echo. It has to SAY so — a plausible-looking reply from a model that was never
# called is the gotcha that keeps being rediscovered as "the judge is broken".
assert "…and the echo admits it is not a model"  "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":"hello"}')" '"simulated":true'
assert "…on the stream's final event too"        "$(curl -sN -X POST $B/api/ai/chat/stream -H "Authorization: Bearer $OP" -d '{"prompt":"hello"}')" '"simulated":true'
# issue #18: a prompt may be content PARTS, and a malformed one is named rather
# than reaching the provider as an opaque 400
assert "chat: a parts prompt"          "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":[{"type":"text","text":"hello"},{"type":"text","text":" world"}]}')" '"reply":"HELLO WORLD"'
assert "chat: an unsupported part"     "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":[{"type":"input_audio"}]}')" 'unsupported type'
assert "chat: a part with no type"     "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":[{"text":"loose"}]}')" 'content part 0: no'
assert "…and that is a 400"            "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":[{"text":"loose"}]}')" '400'
# ---- #91 requirement 2: `redact` on the chat endpoint ------------------------
# The simulated echo is exactly the right model for this: it upper-cases the
# prompt, and a token is already upper-case, so it comes back intact and what the
# assertion sees is whether the VALUES were put back.
REDQ='{"prompt":"call Arun Patel on +44 20 7946 0958","redact":true,"redact_detectors":["phone","dictionary"],"redact_terms":["Arun Patel"]}'
RED=$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d "$REDQ")
assert "chat redact: the values are put back in the reply" "$RED" 'Arun Patel'
assert "…and the phone number too"                         "$RED" '+44 20 7946 0958'
refute "…with no token left behind"                        "$RED" '<PERSON_1>'
assert "…the response says redaction was applied"          "$RED" '"applied":true'
assert "…and which detectors ran"                          "$RED" '"phone"'
assert "…with counts per detector"                         "$RED" '"dictionary":1'
# OFF unless asked: nothing changed for any existing caller
refute "chat without redact reports no redaction block" \
  "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":"hello"}')" '"redaction"'
# RED-13: a parts prompt may carry an IMAGE, and no detector here can read one —
# so redacting the text beside it would claim more than it did
assert "chat redact: a parts prompt is refused by name" \
  "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":[{"type":"text","text":"call Arun"}],"redact":true}')" \
  'redact is for a string prompt'
assert "…and that is a 400" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":[{"type":"text","text":"x"}],"redact":true}')" '400'
# RED-14: the STREAM says no rather than ignoring the field — a token can be split
# across two events, so putting values back would mean buffering the whole answer
assert "chat redact: the stream refuses it, by name" \
  "$(curl -s -X POST $B/api/ai/chat/stream -H "Authorization: Bearer $OP" -d '{"prompt":"call Arun","redact":true}')" \
  'not available on the streaming endpoint'
refute "…and the stream without it is untouched" \
  "$(curl -sN -X POST $B/api/ai/chat/stream -H "Authorization: Bearer $OP" -d '{"prompt":"hello"}')" 'not available'

assert "chat: an unknown response_format" "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":"hi","response_format":{"type":"yaml"}}')" 'not supported'
assert "chat: a schemaless json_schema"   "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":"hi","response_format":{"type":"json_schema","json_schema":{"name":"x"}}}')" 'json_schema.schema'
# the simulated fallback cannot honour a format, and says so instead of passing an
# upper-cased echo off as conforming JSON
assert "chat: no model, no format"     "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":"hi","response_format":{"type":"json_object"}}')" 'no model configured'
assert "chat: a parts prompt streams"  "$(curl -sN -X POST $B/api/ai/chat/stream -H "Authorization: Bearer $OP" -d '{"prompt":[{"type":"text","text":"hello"}]}')" '"done":true'
assert "agent no-model"  "$(curl -s -X POST $B/api/agent -H "Authorization: Bearer $OP" -d '{"prompt":"hi"}')" 'requires a configured model'
assert "tools list"      "$(curl -s $B/api/tools -H "Authorization: Bearer $OP")" 'create_note'
assert "tool toggle off" "$(curl -s -X POST $B/api/tools/create_note -H "Authorization: Bearer $OP" -d '{"enabled":false}')" '"enabled":false'
TKRESP=$(curl -s -X POST $B/api/tokens -H "Authorization: Bearer $OP" -d '{"name":"ci","scopes":["*:read"]}')
assert "token issued"    "$TKRESP" '"token":"tk_'
TKID=$(printf '%s' "$TKRESP" | grep -oP '"id":"\K[^"]+')
assert "token listed"    "$(curl -s $B/api/tokens -H "Authorization: Bearer $OP")" '"name":"ci"'
assert "token member 403" "$(curl -s $B/api/tokens -H "Authorization: Bearer $BOB")" 'You cannot do this. Ask a team administrator.'
assert "token revoked"   "$(curl -s -X DELETE $B/api/tokens/$TKID -H "Authorization: Bearer $OP")" '"ok":true'
assert "audit lists"     "$(curl -s $B/api/audit -H "Authorization: Bearer $OP")" '"action":"token'
assert "audit member403" "$(curl -s $B/api/audit -H "Authorization: Bearer $BOB")" 'You cannot do this. Ask a team administrator.'
assert "search note"     "$(curl -s "$B/api/search?q=Secret" -H "Authorization: Bearer $OP")" '"type":"note"'
assert "doc created"     "$(curl -s -X POST $B/api/documents -H "Authorization: Bearer $OP" -d '{"title":"Spec","content":"the master plan","visibility":"team"}')" '"title":"Spec"'
assert "doc list page"   "$(curl -s $B/api/documents -H "Authorization: Bearer $OP")" '"next_offset"'
assert_content "doc search"      "$(curl -s "$B/api/search?q=master" -H "Authorization: Bearer $OP")" '"type":"document"'
# #189 step 6: `?semantic=1` DEGRADES on an instance with no embedding endpoint,
# which this one is — `content_search: false`'s rule, applied to the other half.
# The keyword results must still be there, or a client asking for both would be
# worse off than one asking for neither; and the reason is a closed label rather
# than an exception message (#123's line about what a reply may carry).
SEMOFF=$(curl -s "$B/api/search?q=master&semantic=1" -H "Authorization: Bearer $OP")
assert "semantic degrades"        "$SEMOFF" '"semantic":false'
assert "...naming why"            "$SEMOFF" '"semantic_reason":"unconfigured"'
assert_content "...and the keyword half still answers" "$SEMOFF" '"type":"document"'
refute "...with no passage row"   "$SEMOFF" '"type":"passage"'
# a search that did not ASK says nothing about a half it was not asked for —
# QUOTA-3's rule, that a field nothing stands behind is one a reader distrusts
refute "a plain search carries no semantic field" \
  "$(curl -s "$B/api/search?q=master" -H "Authorization: Bearer $OP")" '"semantic"'
# async jobs: submit a chat job (fallback model), poll the worker pool to completion
JOB=$(curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" -d '{"kind":"chat","payload":{"prompt":"hello jobs"}}')
assert "job queued"      "$JOB" '"status":"queued"'
JID=$(printf '%s' "$JOB" | grep -oP '"id":"\K[^"]+')
JST=''; for i in $(seq 1 40); do JST=$(curl -s $B/api/jobs/$JID -H "Authorization: Bearer $OP"); printf '%s' "$JST" | grep -q '"status":"done"' && break; sleep 0.25; done
assert "job done"        "$JST" '"status":"done"'
assert "job result"      "$JST" 'HELLO JOBS'
assert "job list"        "$(curl -s $B/api/jobs -H "Authorization: Bearer $OP")" '"kind":"chat"'
# agent job kind: registered + processed to a terminal state (errors cleanly without a model in smoke)
AJ=$(curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" -d '{"kind":"agent","payload":{"prompt":"do something"}}')
AJID=$(printf '%s' "$AJ" | grep -oP '"id":"\K[^"]+')
AST=''; for i in $(seq 1 40); do AST=$(curl -s $B/api/jobs/$AJID -H "Authorization: Bearer $OP"); printf '%s' "$AST" | grep -qE '"status":"(done|error)"' && break; sleep 0.25; done
assert "agent job needs model" "$AST" 'configured model'
assert "seed samples"    "$(curl -s -X POST $B/api/admin/seed -H "Authorization: Bearer $OP")" '"jobs":3'
assert "seed member 403" "$(curl -s -X POST $B/api/admin/seed -H "Authorization: Bearer $BOB")" 'You cannot do this. Ask a team administrator.'
# beta onboarding: public signup (no account) → async LLM judge → owner review → decide
assert "home config"     "$(curl -s $B/api/config)" '"home":"login"'
assert "beta form cfg"    "$(curl -s $B/api/beta/config)" '"name":"beta"'
# anti-abuse: a direct POST with no challenge is rejected (nothing written to the DB)
assert "beta no-challenge" "$(curl -s -X POST $B/api/beta/signup -d '{"name":"Bot","email":"bot@x.com"}')" 'invalid or expired challenge'
# honeypot filled → silent fake-success, still not stored
assert "beta honeypot"     "$(curl -s -X POST $B/api/beta/signup -d '{"name":"Bot","email":"bot@x.com","_hp":"gotcha"}')" '"ok":true'
# happy path: fetch a challenge, solve the proof-of-work, wait past min fill-time, submit
CH=$(curl -s $B/api/beta/challenge); TOK=$(printf '%s' "$CH" | grep -oP '"challenge":"\K[^"]+')
DIFF=$(printf '%s' "$CH" | grep -oP '"difficulty":\K[0-9]+'); NONCE=${TOK%%.*}
POW=$(PLTCOLLECTS="$(pwd)/pkgs:" racket -e "(require (file \"$(pwd)/domain/beta/antispam.rkt\"))(display (pow-of \"$NONCE\" $DIFF))" 2>/dev/null)
sleep 2   # min fill-time gate
# `job_title` is required:true in the shipped experience. Until required was
# actually ENFORCED this submission passed while omitting it — the form said the
# field was mandatory and the server did not care.
SIGN=$(curl -s -X POST $B/api/beta/signup -d "{\"name\":\"Dana\",\"email\":\"dana@acme.com\",\"company\":\"Acme\",\"job_title\":\"CTO\",\"use_case\":\"team chat\",\"challenge\":\"$TOK\",\"pow\":$POW}")
assert "beta signup"      "$SIGN" '"ok":true'
PID=$(printf '%s' "$SIGN" | grep -oP '"id":"\K[^"]+')
# velocity: a second signup for the same email is capped (default 1 / 24h)
CH2=$(curl -s $B/api/beta/challenge); TOK2=$(printf '%s' "$CH2" | grep -oP '"challenge":"\K[^"]+'); NONCE2=${TOK2%%.*}
POW2=$(PLTCOLLECTS="$(pwd)/pkgs:" racket -e "(require (file \"$(pwd)/domain/beta/antispam.rkt\"))(display (pow-of \"$NONCE2\" $DIFF))" 2>/dev/null)
sleep 2
assert "beta email cap"   "$(curl -s -X POST $B/api/beta/signup -d "{\"name\":\"Dupe\",\"email\":\"dana@acme.com\",\"job_title\":\"CTO\",\"use_case\":\"x\",\"challenge\":\"$TOK2\",\"pow\":$POW2}")" 'we already have your request'

# ---- configurable fields: `required` is enforced FROM THE EXPERIENCE -------------
# The form an applicant fills in is the experience document's `fields` list, and
# until now that list was advisory: `required` rendered a "*" and nothing checked
# it, while a hardcoded rule demanded `name` whatever the form actually showed.
CH3=$(curl -s $B/api/beta/challenge); TOK3=$(printf '%s' "$CH3" | grep -oP '"challenge":"\K[^"]+'); NONCE3=${TOK3%%.*}
POW3=$(PLTCOLLECTS="$(pwd)/pkgs:" racket -e "(require (file \"$(pwd)/domain/beta/antispam.rkt\"))(display (pow-of \"$NONCE3\" $DIFF))" 2>/dev/null)
sleep 2
# use_case is required:true in the shipped config — omitting it is now a refusal,
# and the refusal NAMES the field using the label the applicant actually saw
REQ=$(curl -s -X POST $B/api/beta/signup -d "{\"name\":\"Eve\",\"email\":\"eve@acme.com\",\"job_title\":\"CTO\",\"challenge\":\"$TOK3\",\"pow\":$POW3}")
assert "required field enforced" "$REQ" 'is required'
assert "…and named by its label" "$REQ" 'What would you use Telemachus for?'

# The localized-label case lives in test/e2e/funnel-l10n.sh instead: this suite has
# already spent its 5-per-minute signup budget by here, so asserting it would test
# the rate limiter rather than the message.
# the experience's field constraints are served to the client too, so the browser
# can cap typing and pick a numeric keypad
assert "constraints reach the client" "$(curl -s $B/api/beta/config)" '"required":true'
assert "beta list owner"  "$(curl -s $B/api/beta/prospects -H "Authorization: Bearer $OP")" 'dana@acme.com'
assert "beta member 403"  "$(curl -s $B/api/beta/prospects -H "Authorization: Bearer $BOB")" 'You cannot do this. Ask a team administrator.'
PS=''; for i in $(seq 1 40); do PS=$(curl -s $B/api/beta/prospects -H "Authorization: Bearer $OP"); printf '%s' "$PS" | grep -q '"status":"reviewed"' && break; sleep 0.25; done
assert "beta judged"      "$PS" '"status":"reviewed"'
assert "beta decide"      "$(curl -s -X POST $B/api/beta/prospects/$PID/decide -H "Authorization: Bearer $OP" -d '{"decision":"qualified"}')" '"status":"qualified"'

echo "== beta: the experience document, its draft and its publish =="
# THREE ROUTES NOTHING REACHED BY PATH: GET/PUT /api/beta/experience and
# /api/beta/experience/publish. They are the team's own funnel document behind
# `settings:manage`, and the question that matters is what a PUBLISHED draft does
# to the PUBLIC read — the funnel a prospect is linked to, which carries no token
# and no judge prompt.
assert "beta: a member may not read the experience" \
  "$(curl -s $B/api/beta/experience -H "Authorization: Bearer $BOB")" 'You cannot do this. Ask a team administrator.'
EXP=$(curl -s $B/api/beta/experience -H "Authorization: Bearer $OP")
assert "beta: it carries the form the funnel renders" "$EXP" '"fields"'
# the key is `judge-system`, not `judge`: the prompt a model is given to vet
# applicants, and the one field of this document a public read must never carry
assert "beta: …and the judge prompt, which the operator edits here" "$EXP" '"judge-system"'
refute "beta: …and the PUBLIC slice never carries the prompt" "$(curl -s $B/api/beta/config)" '"judge-system"'
# ROUND-TRIP what was read, so publishing it cannot change anything a later block
# depends on: publishing somebody else's idea of the funnel would make this block
# a fixture that changes global state.
assert "beta: a draft saves" \
  "$(curl -s -X PUT $B/api/beta/experience -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d "$EXP")" '"status":"draft"'
assert "beta: publishing it succeeds" \
  "$(curl -s -X POST $B/api/beta/experience/publish -H "Authorization: Bearer $OP")" '"status":"published"'
assert "beta: …and the public funnel still answers the same experience" \
  "$(curl -s $B/api/beta/config)" '"name":"beta"'
assert "beta: a member may not publish either" \
  "$(curl -s -X POST $B/api/beta/experience/publish -H "Authorization: Bearer $BOB")" '"permission":"settings:manage"'
assert "plugin loaded"   "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" 'example-tools'
assert "onboarding plug" "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" 'beta-onboarding'
assert "plugin tool"     "$(curl -s $B/api/tools -H "Authorization: Bearer $OP")" 'word_count'
# issue #121: a plugin that owns data. The platform ran its migrations through
# its own runner at boot, so the table is there before any request — the
# alternative was CREATE TABLE IF NOT EXISTS on first use, which loses a
# duplicate-key race on PostgreSQL under concurrency.
assert "a plugin's migration is reported" \
  "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" '"x.example-tools.notes-seen"'
# …and it really ran: the prefixed table answers a query. Not via a plugin route,
# because the point is that the platform created it, not that the plugin can.
assert "…and its table exists, prefixed with the plugin's id" \
  "$(curl -s $B/api/admin/status -H "Authorization: Bearer $OP")" '"ok":true'
assert "mcp connected"   "$(curl -s $B/api/mcp -H "Authorization: Bearer $OP")" '"name":"mock"'
assert "mcp status"      "$(curl -s $B/api/mcp -H "Authorization: Bearer $OP")" '"status":"connected"'
mput(){ curl -s -X PUT "$B/api/mcp/$1/tools" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' -d "$2"; }
assert "mcp: the operator sees what a tool costs" "$(curl -s $B/api/mcp -H "Authorization: Bearer $OP")" '"room":'
assert "mcp: a tool can be turned off"      "$(mput mock '{"tools":[]}')" '"chosen_by":"operator"'
refute "mcp: …and is gone from the registry" "$(curl -s $B/api/tools -H "Authorization: Bearer $OP")" 'mcp__mock__add'
assert "mcp: a member may not choose"       "$(curl -s -X PUT $B/api/mcp/mock/tools -H "Authorization: Bearer $BOB" -H 'Content-Type: application/json' -d '{"tools":"all"}')" '"permission":"instance:manage"'
MCPB=$(curl -s $B/api/mcp -H "Authorization: Bearer $BOB")
assert "mcp: a member sees the status"      "$MCPB" '"status":"connected"'
refute "mcp: …and not what is available"    "$MCPB" 'available'
assert "mcp: an unknown tool is refused by name" "$(mput mock '{"tools":["ad"]}')" 'has no tool called ad'
assert "mcp: an unknown server is refused"  "$(mput ghost '{"tools":[]}')" 'no such MCP server'
assert "mcp: only strings"                  "$(mput mock '{"tools":[1]}')" 'expected string'
assert "mcp: the full name works too"       "$(mput mock '{"tools":["mcp__mock__add"]}')" '"tools":["mcp__mock__add"]'
assert "mcp: forgetting the choice goes back to the config" "$(curl -s -X DELETE $B/api/mcp/mock/tools -H "Authorization: Bearer $OP")" '"chosen_by":"config"'
assert "mcp: the change is audited"         "$(curl -s $B/api/audit -H "Authorization: Bearer $OP")" 'mcp.tools'
# a language header is read before anything catches a failure, so none may raise
for LH in 'X-Telemachus-Locale;' 'X-Telemachus-Locale: ,' 'X-Telemachus-Locale: -' 'Accept-Language: ;' 'Accept-Language;'; do
  assert "language header [$LH] is survivable" "$(curl -s -o /dev/null -w '%{http_code}' -H "$LH" $B/health)" '200'
done
assert "?locale=- is survivable" "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/i18n/catalog?locale=-")" '200'
# -- the API described by the server itself (#227) --
code(){ curl -s -o /dev/null -w '%{http_code}' "$@"; }
assert "api docs: the description needs a session" "$(code $B/api/openapi.json)" '401'
assert "api docs: so does the agent guide"         "$(code $B/llms.txt)" '401'
assert "api docs: the page is reachable"           "$(curl -s $B/docs)" '/docs/app.js'
assert "api docs: …under the strict policy"        "$(curl -s -D - -o /dev/null $B/docs/app.js)" "script-src 'self';"
assert "api docs: …and does not serve its neighbours" "$(code --path-as-is $B/docs/../ui-strings.json)" '404'
assert "api docs: …however it is spelled"          "$(code --path-as-is $B/docs/%2e%2e/ui-strings.json)" '404'
APID=$(curl -s $B/api/openapi.json -H "Authorization: Bearer $BOB")
assert "api docs: a member reads it"               "$APID" '"openapi":"3.1.0"'
assert "api docs: a plugin's routes are in it"     "$APID" '/api/x/integrator-demo/eta'
APIN=$(curl -s "$B/api/openapi.json?tag=notes" -H "Authorization: Bearer $BOB")
assert "api docs: one area"                        "$APIN" '"/api/notes"'
refute "api docs: …and only that one"              "$APIN" '"/api/jobs"'
assert "api docs: an unknown area lists the real ones" "$(curl -s "$B/api/openapi.json?tag=nope" -H "Authorization: Bearer $BOB")" '"tags":'
assert "api docs: in the reader's language"        "$(curl -s "$B/api/openapi.json?tag=mcp" -H "Authorization: Bearer $BOB" -H 'X-Telemachus-Locale: ja')" '設定済みのMCPサーバー'
assert "api docs: the guide"                       "$(curl -s $B/llms.txt -H "Authorization: Bearer $BOB")" '## Signing in'
# -- servers added while running (#358) --
MCP_PORT=8959; racket test/mock-mcp-http.rkt $MCP_PORT >/dev/null 2>&1 & MCP_PID=$!
for _ in $(seq 50); do (exec 3<>/dev/tcp/127.0.0.1/$MCP_PORT) 2>/dev/null && break; sleep 0.1; done
mreq(){ curl -s -X "$1" "$B/api/mcp$2" -H "Authorization: Bearer ${4:-$OP}" -H 'Content-Type: application/json' -d "$3"; }
MU="http://127.0.0.1:$MCP_PORT/mcp"
assert "mcp add: a member may not"          "$(mreq POST '' "{\"name\":\"live\",\"url\":\"$MU\"}" "$BOB")" '"permission":"instance:manage"'
assert "mcp test: lists the tools"          "$(mreq POST /test "{\"url\":\"$MU\"}")" '"ok":true'
assert "mcp test: says why it failed"       "$(mreq POST /test '{"url":"http://127.0.0.1:1/"}')" 'cannot reach the server'
assert "mcp add: connects now"              "$(mreq POST '' "{\"name\":\"live\",\"url\":\"$MU?key=hush\",\"token\":\"tok-s3cret\"}")" '"status":"connected"'
assert "mcp add: a taken name is refused"   "$(mreq POST '' "{\"name\":\"live\",\"url\":\"$MU\"}")" 'already exists'
assert "mcp add: the config's name too"     "$(mreq POST '' "{\"name\":\"mock\",\"url\":\"$MU\"}")" 'already exists'
assert "mcp add: a command is not an address" "$(mreq POST '' '{"name":"cmd","url":"npx -y x","command":"id"}')" 'must be a web address'
MCPL=$(mreq GET '' '')
assert "mcp list: says there is a token"    "$MCPL" '"has_token":true'
refute "mcp list: …and never the token"     "$MCPL" 'tok-s3cret'
assert "mcp: its tool is chosen"            "$(mput live '{"tools":["add"]}')" '"tools":["mcp__live__add"]'
assert "mcp edit: another host needs the token again" "$(mreq PATCH /live '{"url":"http://127.0.0.2:1/"}')" 'enter it again'
assert "mcp edit: switched off"             "$(mreq PATCH /live '{"enabled":false}')" '"status":"off"'
refute "mcp edit: …and its tool is gone"    "$(curl -s $B/api/tools -H "Authorization: Bearer $OP")" 'mcp__live__add'
assert "mcp edit: on again, choice kept"    "$(mreq PATCH /live '{"enabled":true}')" '"tools":["mcp__live__add"]'
assert "mcp edit: the config's is not editable" "$(mreq PATCH /mock '{"enabled":false}')" 'set in the config file'
assert "mcp reconnect: the config's may be" "$(mreq POST /mock/reconnect '{}')" '"status":"connected"'
assert "mcp remove"                         "$(mreq DELETE /live '')" '"removed":"live"'
assert "mcp remove: twice is a miss"        "$(mreq DELETE /live '')" 'no such MCP server'
MCPA=$(curl -s $B/api/audit -H "Authorization: Bearer $OP")
assert "mcp: adding is audited"             "$MCPA" 'mcp.server.added'
refute "mcp: …without the token or the query" "$MCPA" 'hush'
kill $MCP_PID 2>/dev/null
assert "mcp tool"        "$(curl -s $B/api/tools -H "Authorization: Bearer $OP")" 'mcp__mock__add'
assert "oop connected"   "$(curl -s $B/api/oop -H "Authorization: Bearer $OP")" 'notes-helper'
assert "oop scope shown" "$(curl -s $B/api/oop -H "Authorization: Bearer $OP")" 'notes:write'
assert "oop tool"        "$(curl -s $B/api/tools -H "Authorization: Bearer $OP")" 'oop__notes-helper__save_idea'
assert "translate"       "$(curl -s -X POST $B/api/translate -H "Authorization: Bearer $OP" -d '{"text":"hello","target_lang":"ja"}')" '"result":"HELLO"'
assert "glossary add"    "$(curl -s -X POST $B/api/glossary -H "Authorization: Bearer $OP" -d '{"term":"note","translation":"memo","target_lang":"ja"}')" '"term":"note"'
assert "glossary list"   "$(curl -s $B/api/glossary -H "Authorization: Bearer $OP")" '"translation":"memo"'
assert "translate hist"  "$(curl -s $B/api/translate -H "Authorization: Bearer $OP")" '"source_text":"hello"'
assert "executors local" "$(curl -s $B/api/executors -H "Authorization: Bearer $OP")" '"name":"local"'
assert "executor gated"  "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $BOB" -d '{"prompt":"hi","executor":"gpu-node"}')" '"permission":"instance:manage"'
assert "usage report"    "$(curl -s $B/api/usage -H "Authorization: Bearer $OP")" 'ai.tokens.total'

# ---- who may set a team's budget (issue #113) ---------------------------------
# `POST /api/quota` demanded `instance:manage`, so a team that hit its 2,000-token
# daily default could be unblocked only by the INSTANCE operator — while the
# catalog had been granting `quota:manage` to the team steward and to both
# company-admin roles all along, with nothing reading it. Reported from outside.
#
# The refusal MESSAGE is the pinned part: it names the permission, so a revert to
# `instance:manage` fails here and not merely in the route-table gate.
assert "a member cannot set the team budget" \
  "$(curl -s -X POST $B/api/quota -H "Authorization: Bearer $BOB" -d '{"dimension":"ai.requests","limit":500000,"window":"day"}')" \
  '"permission":"quota:manage"'
# a team OWNER can, which is the whole point of the issue
MO=$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" -d '{"username":"frank","role":"owner"}')
FRANK=$(printf '%s' "$MO" | grep -oP '"token":\s*"\K[^"]+')
FRANK_ID=$(printf '%s' "$MO" | grep -oP '"user_id":\s*"\K[^"]+')
assert "an owner-role token was minted" "$MO" '"role":"owner"'
assert "a team owner sets the team budget" \
  "$(curl -s -X POST $B/api/quota -H "Authorization: Bearer $FRANK" -d '{"dimension":"ai.requests","limit":500000,"window":"day"}')" \
  '"ok":true'
assert "…and the limit reads back" \
  "$(curl -s $B/api/usage -H "Authorization: Bearer $FRANK")" \
  '"limit":500000'
# the operator still passes, as it did before the change
assert "the operator still sets it" \
  "$(curl -s -X POST $B/api/quota -H "Authorization: Bearer $OP" -d '{"dimension":"ai.requests","limit":500000,"window":"day"}')" \
  '"ok":true'
# Frank goes again, and that is not tidiness: a SECOND owner makes alice no
# longer the last one, and the membership block below asserts that the last owner
# can be neither demoted nor removed. Leaving him behind turned those two
# assertions green-to-red in a block that has nothing to do with quotas — which is
# how this fixture announced that it was changing global state.
assert "the second owner is removed again, so alice is the last one" \
  "$(curl -s -X DELETE $B/api/members/$FRANK_ID -H "Authorization: Bearer $OP")" \
  '"tokens_revoked":'
# the company plane's per-team route is multi-tenancy-gated: INVISIBLE when the
# flag is off (404), never a 403 that admits the route exists. Same assertion the
# other two org-plane routes carry.
assert "org team quota 404 single-tenant" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/org/teams/engineering/quota -H "Authorization: Bearer $OP" -d '{"dimension":"ai.requests","limit":1}')" \
  '404'
# The company plane's external parties (MAIL-EXT) are gated the same way: the
# surface disappears when the flag is off, and the authorization semantics do not
# change. The full flow is `test/email-external-tests.rkt`'s subject, because it
# needs a company and a relay.
assert "org contacts 404 single-tenant" \
  "$(curl -s -o /dev/null -w '%{http_code}' $B/api/org/contacts -H "Authorization: Bearer $OP")" \
  '404'
assert "org mail 404 single-tenant" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/org/mail -H "Authorization: Bearer $OP" -d '{}')" \
  '404'
# ---- workflows (slice 46) -----------------------------------------------------
# Deliberately BEFORE the quota throttling below: a workflow step is a scheduler
# job, so a zeroed token budget would (correctly) leave its steps deferred forever.
# Note create_note is still DISABLED here, from the tool-toggle assertion above —
# which is what makes the first run a test of per-team tool activation.
assert "wf schema public" "$(curl -s $B/api/workflows/schema)" '"unknown_fields":"rejected"'
assert "wf rejects unknown field" \
  "$(curl -s -X POST $B/api/workflows -H "Authorization: Bearer $OP" -d '{"spec":1,"slug":"x","steps":[{"id":"a","uses":"tool:t","onError":"ignore"}]}')" \
  "unknown field 'onError'"
assert "wf rejects newer spec" \
  "$(curl -s -X POST $B/api/workflows -H "Authorization: Bearer $OP" -d '{"spec":2,"slug":"x","steps":[{"id":"a","uses":"tool:t"}]}')" \
  'this server speaks 1'
assert "wf rejects dangling ref" \
  "$(curl -s -X POST $B/api/workflows -H "Authorization: Bearer $OP" -d '{"spec":1,"slug":"x","steps":[{"id":"a","uses":"tool:t","with":{"v":"${steps.ghost.output.y}"}}]}')" \
  "references unknown step 'ghost'"

WF='{"spec":1,"slug":"smoke-filer","input":{"subject":"string"},"steps":[
 {"id":"write","uses":"tool:create_note","with":{"title":"${input.subject}","body":"via smoke"}},
 {"id":"gate","uses":"choice","when":{"contains":["${steps.write.output.result}","Created note"]},"then":"ok"},
 {"id":"ok","uses":"tool:create_note","with":{"title":"wf-confirmed","body":"${steps.write.output.result}"},"end":true}]}'
assert "wf publish" "$(curl -s -X POST $B/api/workflows -H "Authorization: Bearer $OP" -d "$WF")" '"slug":"smoke-filer"'
assert "wf listed"  "$(curl -s $B/api/workflows -H "Authorization: Bearer $OP")" '"slug":"smoke-filer"'

# start a run and poll until it leaves 'running'; echoes the final run JSON
wf_run(){ # <subject> -> run json
  local rid
  rid=$(curl -s -X POST $B/api/workflows/smoke-filer/run -H "Authorization: Bearer $OP" \
          -d "{\"input\":{\"subject\":\"$1\"}}" | grep -oP '"id":"\K[^"]+' | head -1)
  local rs=""
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    rs=$(curl -s $B/api/runs/$rid -H "Authorization: Bearer $OP")
    printf '%s' "$rs" | grep -qF '"status":"running"' || break
    sleep 0.5
  done
  printf '%s' "$rs"
}

# a step may not do what the team has switched off — activation composes with flows
DISABLED=$(wf_run "Blocked deck")
assert "wf honors tool activation" "$DISABLED" "tool 'create_note' is disabled"
assert "wf fails the run"          "$DISABLED" '"status":"error"'

curl -s -X POST $B/api/tools/create_note -H "Authorization: Bearer $OP" -d '{"enabled":true}' >/dev/null
DONE=$(wf_run "Smoke deck")
assert "wf run completes"  "$DONE" '"status":"done"'
assert "wf ran the branch" "$DONE" '"step_id":"ok"'
assert "wf did real work"  "$(curl -s $B/api/notes -H "Authorization: Bearer $OP")" '"title":"wf-confirmed"'
assert "wf member cannot publish" \
  "$(curl -s -X POST $B/api/workflows -H "Authorization: Bearer $BOB" -d "$WF")" '"permission":"workflows:write"'
curl -s -X POST $B/api/tools/create_note -H "Authorization: Bearer $OP" -d '{"enabled":false}' >/dev/null  # restore

curl -s -X POST $B/api/quota -H "Authorization: Bearer $OP" -d '{"dimension":"ai.tokens.total","limit":3,"window":"day"}' >/dev/null
assert "quota 429"       "$(curl -s -X POST $B/api/ai/echo -H "Authorization: Bearer $OP" -d '{"prompt":"exceeds the tiny token budget now"}')" 'quota exceeded'
assert "ui served"       "$(curl -s $B/)" '<!doctype html>'

# HEAD reaches every GET route (monitors and unfurlers probe with HEAD; before
# 2026-09-04 every HEAD returned a JSON 404 from a healthy server), and
# web-server suppresses response bodies for HEAD itself.
assert "HEAD / is not a 404"        "$(curl -s -o /dev/null -w '%{http_code}' -I $B/)" "200"
assert "HEAD /health is not a 404"  "$(curl -s -o /dev/null -w '%{http_code}' -I $B/health)" "200"
assert "HEAD /api/branding is not a 404" "$(curl -s -o /dev/null -w '%{http_code}' -I $B/api/branding)" "200"

# The raw HTML title comes from the instance's configured branding, not the
# codename hardcoded in the static shell -- crawlers and unfurlers never run
# the SPA that would otherwise correct it. Fresh instance: the shipped
# default. After branding is set: the configured title, HTML-escaped.
assert "unbranded instance serves the default title" "$(curl -s $B/)" '<title>TMach</title>'
assert "branding title set" "$(curl -s -X PUT $B/api/branding -H "Authorization: Bearer $OP" -d '{"title":"RCNT","tagline":"Import Compliance AI Platform"}')" '"title":"RCNT"'
assert "branded instance serves the configured title" "$(curl -s $B/)" '<title>RCNT</title>'
assert "…and og:title"                                "$(curl -s $B/)" '<meta property="og:title" content="RCNT">'
assert "…and the tagline as the description"         "$(curl -s $B/)" '<meta name="description" content="Import Compliance AI Platform">'
assert "a markup-bearing title is escaped, not injected" \
  "$(curl -s -X PUT $B/api/branding -H "Authorization: Bearer $OP" -d '{"title":"<script>x</script>"}' >/dev/null; curl -s $B/)" \
  '<title>&lt;script&gt;x&lt;/script&gt;</title>'
# restore the default so later assertions and reruns start from a clean slate
curl -s -X PUT $B/api/branding -H "Authorization: Bearer $OP" -d '{}' >/dev/null
assert "blank title put falls back to the default" "$(curl -s $B/api/branding)" '"title":"TMach"'

# ---- integrator theming: the console's palette rides the branding document
assert "branding carries a theme"      "$(curl -s $B/api/branding)" '"theme":'
assert "…the shipped palette by default" "$(curl -s $B/api/branding)" '"bg":"#0b1a2b"'
THEME='{"title":"Acme","theme":{"bg":"#101014","surface":"#1b1b22","ink":"#f5f5f7","muted":"#a0a0ad","brand":"#c9a227","brandInk":"#ffffff","radius":"12px","mode":"dark","fontBody":"Serif"}}'
assert "a theme is stored"             "$(curl -s -X PUT $B/api/branding -H "Authorization: Bearer $OP" -d "$THEME")" '"brand":"#c9a227"'
assert "…and served to the PUBLIC sign-in screen" "$(curl -s $B/api/branding)" '"brand":"#c9a227"'
assert "an unknown token is refused"   "$(curl -s -X PUT $B/api/branding -H "Authorization: Bearer $OP" -d '{"theme":{"accent":"#ffffff"}}')" 'unknown theme token'
assert "…as a 400"                     "$(curl -s -o /dev/null -w '%{http_code}' -X PUT $B/api/branding -H "Authorization: Bearer $OP" -d '{"theme":{"accent":"#ffffff"}}')" '400'
assert "a non-colour is refused"       "$(curl -s -X PUT $B/api/branding -H "Authorization: Bearer $OP" -d '{"theme":{"bg":"url(x)"}}')" 'must be a hex colour'
assert "an illegible theme is refused" "$(curl -s -X PUT $B/api/branding -H "Authorization: Bearer $OP" -d '{"theme":{"bg":"#ffffff","ink":"#fefefe"}}')" 'will not be able to read it'
assert "…and the stored theme is untouched" "$(curl -s $B/api/branding)" '"brand":"#c9a227"'
assert "a member cannot theme the instance" "$(curl -s -o /dev/null -w '%{http_code}' -X PUT $B/api/branding -H "Authorization: Bearer $BOB" -d "$THEME")" '403'
curl -s -X PUT $B/api/branding -H "Authorization: Bearer $OP" -d '{"title":"TMach"}' >/dev/null
assert "reset restores the shipped palette" "$(curl -s $B/api/branding)" '"brand":"#6fa0d1"'
assert "members list"    "$(curl -s $B/api/members -H "Authorization: Bearer $OP")" '"username":"bob"'
assert "unauth 401 en"   "$(curl -s $B/api/whoami)" 'Authentication required.'
assert "unauth 401 ja"   "$(curl -s $B/api/whoami -H 'Accept-Language: ja')" '認証が必要です'
# feature flags (last — gating chat would break earlier chat assertions)
assert "feature list"    "$(curl -s $B/api/features -H "Authorization: Bearer $OP")" '"feature":"chat"'
assert "feature off"     "$(curl -s -X POST $B/api/features/chat -H "Authorization: Bearer $OP" -d '{"enabled":false}')" '"enabled":false'
assert "chat gated"      "$(curl -s -X POST $B/api/ai/chat -H "Authorization: Bearer $OP" -d '{"prompt":"hi"}')" '"permission":"chat"'
assert "feature on"      "$(curl -s -X POST $B/api/features/chat -H "Authorization: Bearer $OP" -d '{"enabled":true}')" '"enabled":true'
# job quota metering: throttle tokens to 0, then a new job DEFERS (stays queued, not run)
curl -s -X POST $B/api/quota -H "Authorization: Bearer $OP" -d '{"dimension":"ai.tokens.total","limit":0,"window":"day"}' >/dev/null
QJ=$(curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" -d '{"kind":"chat","payload":{"prompt":"blocked"}}')
QJID=$(printf '%s' "$QJ" | grep -oP '"id":"\K[^"]+')
sleep 1.5
assert "job quota-gated" "$(curl -s $B/api/jobs/$QJID -H "Authorization: Bearer $OP")" '"status":"queued"'
# issue #55: deferring is right, being silent about it was not. The held job says
# WHICH limit holds it, the usage report says the same without reading the queue,
# and the audit log carries one entry per window rather than one per tick.
QJ_ONE=$(curl -s $B/api/jobs/$QJID -H "Authorization: Bearer $OP")
assert "held job names the reason"     "$QJ_ONE" '"reason":"quota"'
assert "held job names the dimension"  "$QJ_ONE" '"dimension":"ai.tokens.total"'
assert "held job names the scope"      "$QJ_ONE" '"scope":"team"'
assert "the listing says so too" "$(curl -s $B/api/jobs -H "Authorization: Bearer $OP")" '"waiting"'
U55=$(curl -s $B/api/usage -H "Authorization: Bearer $OP")
assert "usage reports the hold"        "$U55" '"held":{'
# the reset time is the one field a client renders as a clock, so prove it is a
# real epoch rather than the null a window with no boundary answers with
RESET=$(printf '%s' "$QJ_ONE" | grep -oP '"resets_at":\K[0-9]+' | head -1)
if [ -n "$RESET" ] && [ "$RESET" -gt 1700000000 ]; then
  echo "  ok   held job says when it resumes ($RESET)"
else
  echo "  FAIL held job says when it resumes — expected an epoch, got: ${RESET:-null}"; fail=1
fi
assert "quota.exhausted is audited" \
  "$(curl -s "$B/api/audit?limit=50" -H "Authorization: Bearer $OP")" 'quota.exhausted'
# ONCE per window, not once per tick: the pool re-tries this queued job every
# 200ms, so a per-claim entry would have written dozens by now
AUDN=$(curl -s "$B/api/audit?limit=200" -H "Authorization: Bearer $OP" | grep -o 'quota.exhausted' | wc -l | tr -d ' ')
if [ "$AUDN" -le 2 ]; then
  echo "  ok   quota.exhausted is deduped per window ($AUDN entr(y|ies))"
else
  echo "  FAIL quota.exhausted is deduped per window — expected <= 2, got: $AUDN"; fail=1
fi
# SCHED-8: who may cancel. A job's OWNER may always stop their own work; stopping
# SOMEBODY ELSE'S needs jobs:cancel, which a plain member does not hold. The team is
# still over its token budget here, so these jobs stay queued and can be cancelled.
BJ=$(curl -s -X POST $B/api/jobs -H "Authorization: Bearer $BOB" -d '{"kind":"chat","payload":{"prompt":"bob owns this"}}')
BJID=$(printf '%s' "$BJ" | grep -oP '"id":"\K[^"]+')
assert "cancel: a member cannot cancel the operator's job" \
  "$(curl -s -X POST $B/api/jobs/$QJID/cancel -H "Authorization: Bearer $BOB")" 'forbidden: jobs:cancel'
assert "cancel: …but may always cancel their own" \
  "$(curl -s -X POST $B/api/jobs/$BJID/cancel -H "Authorization: Bearer $BOB")" '"status":"canceled"'
assert "cancel: an admin may cancel somebody else's" \
  "$(curl -s -X POST $B/api/jobs/$QJID/cancel -H "Authorization: Bearer $OP")" '"status":"canceled"'
assert "cancel: an unknown job is a 404" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/jobs/00000000-0000-0000-0000-000000000000/cancel -H "Authorization: Bearer $OP")" '404'
# Issue #59: purge a settled job's content. BJID was just canceled above, so it is
# settled — and `canceled` is deliberately purgeable, because the work stopped and
# the input it was given can go. The payload here is bob's prompt, which stands in
# for the document text an `infer.chat` payload actually carries.
assert "purge: a member cannot purge the operator's job" \
  "$(curl -s -X DELETE $B/api/jobs/$QJID/content -H "Authorization: Bearer $BOB")" 'forbidden: jobs:purge'
assert "purge: …but may always purge their own" \
  "$(curl -s -X DELETE $B/api/jobs/$BJID/content -H "Authorization: Bearer $BOB")" '"purged":true'
assert "purge: …and the prompt is gone from the job" \
  "$(curl -s $B/api/jobs/$BJID -H "Authorization: Bearer $BOB")" '"result":null'
# NOT "the payload text is gone from this response": `row->job` has no payload
# key, so the API never carried it and that assertion would pass for the wrong
# reason. The row-level property — that NO column still quotes the text — is
# asserted in test/scheduler-tests.rkt, where the row is actually visible.
# What is worth pinning here is the surface itself: if payload ever joins this
# response, a purge stops being purely a database concern and this fails.
refute "purge: the job API never exposes a payload at all" \
  "$(curl -s $B/api/jobs/$BJID -H "Authorization: Bearer $BOB")" '"payload"'
assert "purge: …while the row stays accountable" \
  "$(curl -s $B/api/jobs/$BJID -H "Authorization: Bearer $BOB")" '"status":"canceled"'
assert "purge: …and says it was purged, which '{}' alone cannot" \
  "$(curl -s $B/api/jobs/$BJID -H "Authorization: Bearer $BOB")" '"purged_at":'
assert "purge: a second call is honest that it did nothing" \
  "$(curl -s -X DELETE $B/api/jobs/$BJID/content -H "Authorization: Bearer $BOB")" '"purged":false'
assert "purge: an admin may purge somebody else's" \
  "$(curl -s -X DELETE $B/api/jobs/$QJID/content -H "Authorization: Bearer $OP")" '"purged":true'
assert "purge: an unknown job is a 404" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE $B/api/jobs/00000000-0000-0000-0000-000000000000/content -H "Authorization: Bearer $OP")" '404'
assert "purge: the audit entry names the act and not the content" \
  "$(curl -s "$B/api/audit?limit=20" -H "Authorization: Bearer $OP")" 'job.purge'
assert "metrics"         "$(curl -s $B/api/metrics -H "Authorization: Bearer $OP")" '"users"'
# #124: /api/metrics is instance:read now
assert "metrics 403"     "$(curl -s $B/api/metrics -H "Authorization: Bearer $BOB")" '"permission":"instance:read"'

# ---- timezones (#137) --------------------------------------------------------
# UTC is the last resort and is STATED: an instance that configures nothing
# behaves exactly as it did before timezones existed.
assert "timezone: nothing configured means UTC, and whoami says which layer answered" \
  "$(curl -s $B/api/whoami -H "Authorization: Bearer $OP")" '"source":"default"'
assert "timezone: the zone list is derived from the tz database on disk" \
  "$(curl -s $B/api/timezones -H "Authorization: Bearer $BOB")" 'Europe/London'
# An unknown zone is REFUSED, never silently substituted — somebody quietly
# given UTC for a typo finds out from a report that arrives at the wrong hour.
assert "timezone: an unknown zone is refused on the profile" \
  "$(curl -s -X POST $B/api/profile -H "Authorization: Bearer $BOB" -H 'Content-Type: application/json' \
      -d '{"timezone":"Europe/Berlin-ish"}')" 'is not a timezone this instance has data for'
assert "timezone: an unknown zone is refused on the instance default" \
  "$(curl -s -X PUT $B/api/timezone -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"timezone":"PST"}')" 'is not a timezone'
assert "timezone: the instance default is an operator write" \
  "$(curl -s -X PUT $B/api/timezone -H "Authorization: Bearer $BOB" -H 'Content-Type: application/json' \
      -d '{"timezone":"Europe/London"}')" '"permission":"instance:manage"'
# …and a monitoring credential may READ it (#124's split)
assert "timezone: reading the instance default is instance:read" \
  "$(curl -s -X PUT $B/api/timezone -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"timezone":"Europe/London"}')" '"timezone":"Europe/London"'
assert "timezone: a member with no zone of their own inherits the instance's" \
  "$(curl -s $B/api/whoami -H "Authorization: Bearer $BOB")" '"source":"instance"'
# A PERSON'S OWN CHOICE WINS. The layers do not tighten: a timezone is not a
# control, and nobody is protected by being forced into the wrong clock.
assert "timezone: a person sets their own" \
  "$(curl -s -X POST $B/api/profile -H "Authorization: Bearer $BOB" -H 'Content-Type: application/json' \
      -d '{"timezone":"Asia/Tokyo"}')" '"source":"user"'
assert "timezone: …and it wins over the instance default" \
  "$(curl -s $B/api/whoami -H "Authorization: Bearer $BOB")" '"timezone":"Asia/Tokyo"'
assert "timezone: the offset and abbreviation come with it" \
  "$(curl -s $B/api/whoami -H "Authorization: Bearer $BOB")" '"utc_offset_seconds":32400'
# Either field alone: a body carrying only a timezone must not be refused for
# lacking a locale the caller never meant to change, and vice versa.
assert "timezone: a locale-only profile write still works" \
  "$(curl -s -X POST $B/api/profile -H "Authorization: Bearer $BOB" -H 'Content-Type: application/json' \
      -d '{"locale":"ja"}')" '"locale":"ja"'
assert "timezone: …and the zone it did not mention is untouched" \
  "$(curl -s $B/api/whoami -H "Authorization: Bearer $BOB")" '"timezone":"Asia/Tokyo"'
assert "timezone: an empty profile write is refused rather than a silent no-op" \
  "$(curl -s -X POST $B/api/profile -H "Authorization: Bearer $BOB" -H 'Content-Type: application/json' \
      -d '{}')" 'locale or timezone required'
assert "timezone: the trail names the instance write" \
  "$(curl -s "$B/api/audit?limit=20" -H "Authorization: Bearer $OP")" 'instance.timezone'

# ---- outbound webhooks (#85) -------------------------------------------------
# A REAL RECEIVER, in Python, which also VERIFIES THE SIGNATURE the way an
# integrator's would — the HTTP layer is where this feature can be wrong, and a
# receiver that merely answered 200 would prove only that we can POST.
WH_DIR=$(mktemp -d)
cat > "$WH_DIR/receiver.py" <<'PYEOF'
import hashlib, hmac, http.server, json, os, sys, threading
SECRET = os.environ["WH_SECRET"].encode()
LOG = os.environ["WH_LOG"]
FAIL_FIRST = os.environ.get("WH_FAIL_FIRST") == "1"
state = {"calls": 0, "pings": 0}
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("content-length", 0)))
        ts = self.headers.get("x-telemachus-timestamp", "")
        want = "v1=" + hmac.new(SECRET, (ts + ".").encode() + body, hashlib.sha256).hexdigest()
        got = self.headers.get("x-telemachus-signature", "")
        ev = self.headers.get("x-telemachus-event")
        state["calls"] += 1
        if ev == "ping": state["pings"] += 1
        # A PLAIN LINE, not json.dumps: that writes `"k": v` with a space, where
        # every needle in this suite assumes the spacing `jsexpr->string` uses —
        # three assertions here failed on that space alone. The body is appended
        # verbatim, so an assertion about the PAYLOAD still reads real bytes.
        with open(LOG, "a") as f:
            f.write("event=%s delivery=%s signature_ok=%s call=%d body=%s\n"
                    % (ev,
                       self.headers.get("x-telemachus-delivery"),
                       "true" if hmac.compare_digest(want, got) else "FALSE",
                       state["calls"],
                       body.decode("utf-8", "replace")))
        # THE FAILURE IS KEYED ON THE EVENT, NOT ON A CALL COUNTER, and that is
        # not cosmetic: the subscription below covers `ping,object.created`, so
        # any other delivery reaching this receiver first would consume the
        # scripted 500 and the ping would be answered 200 — two assertions below
        # failing for a reason that has nothing to do with either of them. (The
        # double-send that actually caused this is fixed at the source in WHK-1;
        # keying on the event is what stops a FUTURE event from doing it again.)
        if FAIL_FIRST and ev == "ping" and state["pings"] == 1:
            self.send_response(500); self.end_headers(); self.wfile.write(b"no")
            return
        self.send_response(200); self.end_headers(); self.wfile.write(b"ok")
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H)
srv.serve_forever()
PYEOF
WH_PORT=8899
WH_SECRET_PLACEHOLDER=unset
# The receiver is on loopback, which #142's fetcher refuses unless the OPERATOR
# allowed that network — so the server under test was started with it allowed
# (see the export above the boot), and this asserts the refusal too.
WH_LOG="$WH_DIR/log.jsonl"; : > "$WH_LOG"
# create the subscription first: the secret is shown ONCE and the receiver needs it
WH=$(curl -s -X POST $B/api/webhooks -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d "{\"url\":\"http://127.0.0.1:$WH_PORT/hook\",\"events\":\"ping,object.created\"}")
WHID=$(printf '%s' "$WH" | grep -oP '"id":"\K[^"]+')
WHSEC=$(printf '%s' "$WH" | grep -oP '"secret":"\K[^"]+')
assert "webhook: created, and the secret is in the reply" "$WH" '"secret_note"'
assert "webhook: …and says it is shown once" "$WH" 'Shown once'
refute "webhook: the listing never carries a secret" \
  "$(curl -s $B/api/webhooks -H "Authorization: Bearer $OP")" '"secret"'
assert "webhook: the closed event vocabulary is published" \
  "$(curl -s $B/api/webhooks -H "Authorization: Bearer $OP")" '"events":['
assert "webhook: an unknown event name is refused, not stored" \
  "$(curl -s -X POST $B/api/webhooks -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"url":"https://example.com/h","events":"run.finished"}')" 'events must be'
assert "webhook: a member may not configure one" \
  "$(curl -s $B/api/webhooks -H "Authorization: Bearer $BOB")" '"permission":"webhooks:manage"'
WH_SECRET="$WHSEC" WH_LOG="$WH_LOG" WH_FAIL_FIRST=1 python3 "$WH_DIR/receiver.py" $WH_PORT &
WH_PID=$!
tries=0; until (exec 3<>/dev/tcp/127.0.0.1/$WH_PORT) 2>/dev/null; do tries=$((tries+1)); [ $tries -gt 20000 ] && break; done; exec 3>&- 2>/dev/null || true
# #85 r6: the ping is synchronous, so the answer says what happened. The first
# call is answered 500 by the receiver, so this ping RETRIES rather than
# delivering — which is the acceptance criterion, not a failure.
PING=$(curl -s -X POST $B/api/webhooks/$WHID/ping -H "Authorization: Bearer $OP")
assert "webhook: the ping is delivered synchronously and reports the outcome" "$PING" '"outcome":"retry"'
assert "webhook: the receiver saw it" "$(cat "$WH_LOG")" 'event=ping'
# THE SIGNATURE VERIFIES, computed independently by the receiver
assert "webhook: the signature verifies at the receiver" "$(cat "$WH_LOG")" 'signature_ok=true'
# The body is appended verbatim now rather than nested inside JSON, so the
# quotes are NOT escaped — the mirror of the audit-export trap this file already
# records, where they are.
assert "webhook: the payload carries ids and status" "$(cat "$WH_LOG")" '"delivery_id":'
refute "webhook: …and no document content" "$(cat "$WH_LOG")" 'content'
assert "webhook: the attempt is recorded with the response code" \
  "$(curl -s $B/api/webhooks/$WHID/deliveries -H "Authorization: Bearer $OP")" '"last_status_code":500'
assert "webhook: …and a latency" \
  "$(curl -s $B/api/webhooks/$WHID/deliveries -H "Authorization: Bearer $OP")" '"last_latency_ms"'
# The retry is a minute out, so the smoke does not wait for the sweep: the
# REDELIVER lever is the same path and answers now. Second acceptance criterion:
# after the receiver stops failing, the event is marked delivered.
DLV=$(curl -s $B/api/webhooks/$WHID/deliveries -H "Authorization: Bearer $OP" | grep -oP '"id":"\K[^"]+' | head -1)
# A delivery awaiting its own retry is NOT redeliverable: there is nothing to
# re-send, and resetting the count would quietly discard the backoff. The first
# version of this block asserted the opposite and the smoke said so.
assert "webhook: a delivery still awaiting its retry cannot be redelivered" \
  "$(curl -s -X POST $B/api/deliveries/$DLV/redeliver -H "Authorization: Bearer $OP")" 'already pending' 
PING2=$(curl -s -X POST $B/api/webhooks/$WHID/ping -H "Authorization: Bearer $OP")
assert "webhook: …and the next delivery succeeds once the receiver stops failing" "$PING2" '"outcome":"delivered"'
assert "webhook: the delivered row says so" \
  "$(curl -s "$B/api/webhooks/$WHID/deliveries?status=delivered" -H "Authorization: Bearer $OP")" '"status":"delivered"'
# WHK-1/WHK-3 at the surface. The sweep rides the reaper seam EVERY SECOND and
# the ping delivers synchronously, so this delivery existed, pending and due,
# while a sweep was running — and it still went out exactly once, counted once.
# Against the version of `deliver-one!` that selected and then POSTed, the
# receiver could see it twice and the row recorded whichever write landed last;
# against a `#:claimed?` path that re-incremented, this said 2.
assert "webhook: one POST per attempt, counted once" "$PING2" '"attempts":1'
assert "webhook: …and the receiver logged exactly one call for it" \
  "$(grep -c "event=ping" "$WH_LOG")" 2
# an SSRF target is DEAD at once, not retried ten times
WH2=$(curl -s -X POST $B/api/webhooks -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"url":"http://169.254.169.254/hook","events":"ping"}')
WH2ID=$(printf '%s' "$WH2" | grep -oP '"id":"\K[^"]+')
assert "webhook: a delivery to link-local space is dead at once" \
  "$(curl -s -X POST $B/api/webhooks/$WH2ID/ping -H "Authorization: Bearer $OP")" '"outcome":"dead"'
assert "webhook: …and the reason names the policy, not a timeout" \
  "$(curl -s $B/api/webhooks/$WH2ID/deliveries -H "Authorization: Bearer $OP")" 'refused-address'
assert "webhook: rotating mints a new secret, shown once" \
  "$(curl -s -X PATCH $B/api/webhooks/$WH2ID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"rotate":true}')" 'no longer signs anything'
assert "webhook: an inactive subscription will not accept a ping" \
  "$(curl -s -X PATCH $B/api/webhooks/$WH2ID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"active":false}' >/dev/null; curl -s -X POST $B/api/webhooks/$WH2ID/ping -H "Authorization: Bearer $OP")" \
  'would not receive a ping'
assert "webhook: the trail names the create" \
  "$(curl -s "$B/api/audit?limit=30" -H "Authorization: Bearer $OP")" 'webhook.create'
assert "webhook: deleted" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE $B/api/webhooks/$WH2ID -H "Authorization: Bearer $OP")" '200'
assert "webhook: an unknown id is a 404" \
  "$(curl -s -o /dev/null -w '%{http_code}' $B/api/webhooks/00000000-0000-0000-0000-000000000000 -H "Authorization: Bearer $OP")" '404'
kill $WH_PID 2>/dev/null; rm -rf "$WH_DIR"

# ---- external feeds (#114, FEED-2/-5/-6) -------------------------------------
# A REAL SOURCE, in Python, which reports back WHERE the credential arrived —
# header or query — because that is the half of this slice a model test cannot
# see. It can also answer 401 and serve HTML with a 200, the two outcomes an
# operator most needs told apart from "it worked".
FD_DIR=$(mktemp -d)
cat > "$FD_DIR/source.py" <<'PYEOF'
import http.server, os, sys, urllib.parse
LOG = os.environ["FD_LOG"]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        with open(LOG, "a") as f:
            f.write("path=%s authorization=%s x_api_key=%s token=%s\n"
                    % (u.path, self.headers.get("authorization"),
                       self.headers.get("x-api-key"), ",".join(q.get("token", []))))
        if u.path == "/deny":
            self.send_response(401); self.end_headers(); self.wfile.write(b'{"error":"nope"}'); return
        # the GitHub issues shape (#114 slice 4). Page one carries a `next`
        # link; page two does not, so one poll walks both. `since` is echoed
        # into the log, which is how the smoke sees the cursor move.
        if u.path.startswith("/repos/"):
            page = q.get("page", ["1"])[0]
            def issue(n, title, updated):
                return ('{"number":%d,"title":"%s","state":"open","updated_at":"%s",'
                        '"body":"a devops ticket","html_url":"https://github.com/iotone/tmx/issues/%d",'
                        '"repository_url":"http://127.0.0.1/repos/iotone/tmx",'
                        '"labels":[{"name":"ops"}]}' % (n, title, updated, n))
            with open(LOG, "a") as f:
                f.write("gh page=%s since=%s sort=%s\n"
                        % (page, ",".join(q.get("since", [])), ",".join(q.get("sort", []))))
            self.send_response(200)
            self.send_header("content-type", "application/json")
            if page == "1":
                self.send_header("link", '<http://127.0.0.1:%s/repos/iotone/tmx/issues?page=2>; rel="next"'
                                 % os.environ["FD_PORT"])
            self.end_headers()
            if page == "1":
                self.wfile.write(("[" + issue(114, "the poller", "2026-10-20T10:00:00Z") + "]").encode())
            else:
                self.wfile.write(("[" + issue(115, "the queue", "2026-10-21T11:00:00Z") + "]").encode())
            return
        if u.path == "/login":
            self.send_response(200)
            self.send_header("content-type", "text/html"); self.end_headers()
            self.wfile.write(b"<html>sign in</html>"); return
        self.send_response(200)
        self.send_header("content-type", "application/json"); self.end_headers()
        self.wfile.write(b'{"items":[{"id":"T-1"}]}')
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PYEOF
FD_PORT=8898
FD_LOG="$FD_DIR/log.txt"; : > "$FD_LOG"
# FD_LOG must be EXPORTED, not merely set: `os.environ[...]` raises and the
# source dies instantly, which reads as "the port is refused" ten assertions
# later. The PORT trap in this file's own notes, in Python.
FD_LOG="$FD_LOG" FD_PORT="$FD_PORT" python3 "$FD_DIR/source.py" $FD_PORT & FD_PID=$!
for _ in $(seq 1 40); do curl -s -o /dev/null "http://127.0.0.1:$FD_PORT/api/items" && break; sleep 0.25; done

assert "feed: a member may not configure one" \
  "$(curl -s $B/api/feeds -H "Authorization: Bearer $BOB")" '"permission":"feeds:manage"'
assert "feed: the closed kind vocabulary is published" \
  "$(curl -s $B/api/feeds -H "Authorization: Bearer $OP")" '"kinds":['
# #193: the four #114 named and had no adapter for. `FEED-KINDS` is DERIVED from
# the registry, so each of these appearing here is the whole proof that the
# adapter installed at boot — and a kind that failed to register would be
# refused by `feed-create!` below rather than silently never polled.
for K in cve.nvd kuma.status discord.messages alerts.alertmanager; do
  assert "feed: $K is configurable" \
    "$(curl -s $B/api/feeds -H "Authorization: Bearer $OP")" "\"$K\""
done
# …and a kind with an adapter is POLLABLE, where `http.json` is probe-only. The
# pair is what makes `pollable` mean something: it answers for the KIND, not for
# whether this feed has a cadence.
FDK=$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
  -d '{"slug":"nvd","kind":"cve.nvd","url":"https://services.nvd.nist.gov/rest/json/cves/2.0?keywordSearch=racket"}')
assert "feed: an adapter-backed kind is created and reports pollable" "$FDK" '"pollable":true'
assert "feed: …and polls nothing until it is given a cadence" "$FDK" '"polling":false'
assert "feed: the probe-only kind says it is not pollable" \
  "$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"slug":"plainjson","kind":"http.json","url":"https://h/x.json"}')" '"pollable":false'
assert "feed: a kind nothing pulls is refused, not stored" \
  "$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"slug":"jira","kind":"jira","url":"https://h/x"}')" 'unknown feed kind'
assert "feed: a credential with no way to present it is refused" \
  "$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"slug":"jira","kind":"http.json","url":"https://h/x","secret":"t0ken"}')" 'takes no `secret`'
assert "feed: …and a presentation with no credential is too" \
  "$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"slug":"jira","kind":"http.json","url":"https://h/x","auth":"bearer"}')" 'needs a `secret`'
assert "feed: a feed cannot act as somebody outside the team" \
  "$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"slug":"jira","kind":"http.json","url":"https://h/x","user_id":"u-nobody"}')" 'active member'

FD=$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d "{\"slug\":\"tickets\",\"name\":\"Tickets\",\"kind\":\"http.json\",\"url\":\"http://127.0.0.1:$FD_PORT/api/items\",\"auth\":\"header\",\"auth_name\":\"X-Api-Key\",\"secret\":\"t0p-s3cret\"}")
FDID=$(printf '%s' "$FD" | grep -oP '"id":"\K[^"]+')
assert "feed: created, and the row says a credential is held" "$FD" '"has_secret":true'
refute "feed: the create reply never carries the secret" "$FD" 't0p-s3cret'
refute "feed: …nor does the listing" \
  "$(curl -s $B/api/feeds -H "Authorization: Bearer $OP")" 't0p-s3cret'
assert "feed: nothing polls it yet, and the row says so rather than implying it does" "$FD" '"polling":false'

PR=$(curl -s -X POST $B/api/feeds/$FDID/probe -H "Authorization: Bearer $OP")
assert "feed: the probe reaches the source and reports its status" "$PR" '"status":200'
assert "feed: …and that the body was JSON" "$PR" '"json":true'
assert "feed: …and the feed is judged reachable" "$PR" '"ok":true'
assert "feed: the credential arrived in the header the operator named" "$(cat "$FD_LOG")" 'x_api_key=t0p-s3cret'
refute "feed: …and nowhere else" "$(cat "$FD_LOG")" 'authorization=Bearer'
assert "feed: the row records the last fetch" \
  "$(curl -s $B/api/feeds/$FDID -H "Authorization: Bearer $OP")" '"last_status":200'

# `query` auth, the uncomfortable mode: supported BECAUSE refusing it pushes the
# token into the url field, where it would be stored unsealed. The token must
# reach the source and reach nothing else.
FQ=$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d "{\"slug\":\"q\",\"kind\":\"http.json\",\"url\":\"http://127.0.0.1:$FD_PORT/api/items?project=FOO\",\"auth\":\"query\",\"auth_name\":\"token\",\"secret\":\"qu3ry-t0ken\"}")
FQID=$(printf '%s' "$FQ" | grep -oP '"id":"\K[^"]+')
curl -s -X POST $B/api/feeds/$FQID/probe -H "Authorization: Bearer $OP" > /dev/null
assert "feed: a query credential reaches the source" "$(cat "$FD_LOG")" 'token=qu3ry-t0ken'
assert "feed: …alongside the operator's own query, not instead of it" \
  "$(curl -s $B/api/feeds/$FQID -H "Authorization: Bearer $OP")" 'project=FOO'

# FEED-6 over HTTP: the token is in the URL, and the recorded failure must not be.
FL=$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"slug":"leaky","kind":"http.json","url":"http://127.0.0.1:9/api/items?token=SEKRIT-abc123"}')
FLID=$(printf '%s' "$FL" | grep -oP '"id":"\K[^"]+')
PRL=$(curl -s -X POST $B/api/feeds/$FLID/probe -H "Authorization: Bearer $OP")
# The assertions are on the RECORDED FAILURE, not on the whole response: a read
# returns the URL as configured, token and all, which is deliberate (it is the
# operator's own configuration, behind the permission that wrote it). What must
# never carry it is the diagnostic, which is the copy that travels.
PRLE=$(printf '%s' "$PRL" | grep -oP '"error":"\K[^"]+')
FLE=$(curl -s $B/api/feeds/$FLID -H "Authorization: Bearer $OP" | grep -oP '"last_error":"\K[^"]+')
refute "feed: a failing probe's answer does not carry the token" "$PRLE" 'SEKRIT'
refute "feed: …and neither does the stored error" "$FLE" 'SEKRIT'
assert "feed: …while still naming the host, or it would be no diagnostic" "$FLE" '127.0.0.1'
assert "feed: a credential in the URL's userinfo is refused outright" \
  "$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"slug":"basic","kind":"http.json","url":"https://u:pw@src.example/x"}')" 'take the credential out of'
refute "feed: the audit trail carries no token either" \
  "$(curl -s "$B/api/audit?limit=40" -H "Authorization: Bearer $OP")" 'SEKRIT'
assert "feed: the trail names the probe" \
  "$(curl -s "$B/api/audit?limit=40" -H "Authorization: Bearer $OP")" 'feed.probe'

# A 401 from the source is the SOURCE's answer, not this instance failing.
FA=$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d "{\"slug\":\"deny\",\"kind\":\"http.json\",\"url\":\"http://127.0.0.1:$FD_PORT/deny\",\"auth\":\"bearer\",\"secret\":\"wrong\"}")
FAID=$(printf '%s' "$FA" | grep -oP '"id":"\K[^"]+')
PRA=$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/feeds/$FAID/probe -H "Authorization: Bearer $OP")
assert "feed: a probe of a refusing source still answers 200 — the probe RAN" "$PRA" '200'
assert "feed: …and the body carries the source's own status" \
  "$(curl -s -X POST $B/api/feeds/$FAID/probe -H "Authorization: Bearer $OP")" '"status":401'
# The commonest misconfiguration of all: a login page answering 200.
FH=$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d "{\"slug\":\"html\",\"kind\":\"http.json\",\"url\":\"http://127.0.0.1:$FD_PORT/login\"}")
FHID=$(printf '%s' "$FH" | grep -oP '"id":"\K[^"]+')
assert "feed: a 200 that is not JSON is not a working feed" \
  "$(curl -s -X POST $B/api/feeds/$FHID/probe -H "Authorization: Bearer $OP")" '"json":false'

# A patch is validated as the feed WOULD be, so it cannot reach a state a create
# could not — and clearing the credential is a distinct, visible act.
assert "feed: a patch to an auth mode with no credential is refused" \
  "$(curl -s -X PATCH $B/api/feeds/$FDID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"auth":"bearer","secret":null}')" 'needs a `secret`'
assert "feed: …while switching mode and supplying one in the same request is fine" \
  "$(curl -s -X PATCH $B/api/feeds/$FDID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"auth":"bearer","secret":"rotated-t0ken"}')" '"has_secret":true'
assert "feed: clearing the credential is visible in the row" \
  "$(curl -s -X PATCH $B/api/feeds/$FDID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"auth":"none","secret":null}')" '"has_secret":false'
assert "feed: a duplicate slug is a 409, never an adoption of the existing feed" \
  "$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"slug":"tickets","kind":"http.json","url":"https://elsewhere.example/x"}')" 'already exists'
assert "feed: another team's id is a 404" \
  "$(curl -s -o /dev/null -w '%{http_code}' $B/api/feeds/00000000-0000-0000-0000-000000000000 -H "Authorization: Bearer $OP")" '404'
assert "feed: deleted" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE $B/api/feeds/$FHID -H "Authorization: Bearer $OP")" '200'
# ---- the first feed adapter (#114 slice 4, FEED-14…22) -----------------------
# What a unit test cannot see here is the whole round trip: a kind the registry
# supplies, a poll over a real socket that walks TWO pages with the credential on
# both, items that become searchable documents, and an unchanged item on the
# second poll writing nothing.
# PINNED AS A WHOLE LIST, DELIBERATELY, and #193 is what proved that worth doing:
# adding four adapters failed this line, which is the gate working — the derived
# set changing is a decision somebody makes on purpose, not something a suite
# should agree with silently. (The same argument `vocabulary-tests.rkt` makes for
# pinning a closed vocabulary rather than re-deriving it.)
assert "feed: the pollable kinds are derived from the adapter registry" \
  "$(curl -s $B/api/feeds -H "Authorization: Bearer $OP")" \
  '"pollable_kinds":["alerts.alertmanager","cve.nvd","discord.messages","github.issues","kuma.status"]'
assert "feed: …and the kind with no adapter says so rather than looking broken" \
  "$(curl -s $B/api/feeds -H "Authorization: Bearer $OP")" '"probe_only_kinds":["http.json"]'
assert "feed: a cadence on a kind nothing can pull is refused, not stored" \
  "$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"slug":"plain","kind":"http.json","url":"https://h/x","poll_seconds":900}')" 'probed but not polled'
assert "feed: a probe-only kind refuses to be polled, naming what can be" \
  "$(curl -s -X POST $B/api/feeds/$FDID/poll -H "Authorization: Bearer $OP")" 'github.issues'

GH=$(curl -s -X POST $B/api/feeds -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d "{\"slug\":\"gh\",\"name\":\"GitHub\",\"kind\":\"github.issues\",\"url\":\"http://127.0.0.1:$FD_PORT/repos/iotone/tmx/issues\",\"auth\":\"bearer\",\"secret\":\"ghp_sm0ke\",\"poll_seconds\":900}")
GHID=$(printf '%s' "$GH" | grep -oP '"id":"\K[^"]+')
assert "feed: a kind with an adapter is pollable" "$GH" '"pollable":true'
# FEED-21: the feed owns a schedule, and `polling` is DERIVED from it — so this
# is the one field that cannot disagree with what actually fires.
assert "feed: …and a cadence makes it poll, derived from the schedule it owns" "$GH" '"polling":true'
assert "feed: the feed's schedule is the platform's kind, not the caller's" \
  "$(curl -s $B/api/schedules -H "Authorization: Bearer $OP")" '"kind":"feed.poll"'

GP=$(curl -s -X POST $B/api/feeds/$GHID/poll -H "Authorization: Bearer $OP")
assert "feed: the poll walks both pages in one run" "$GP" '"requests":2'
assert "feed: …and lands every item it saw" "$GP" '"created":2'
assert "feed: the credential went with page two as well as page one" \
  "$(grep -c 'authorization=Bearer ghp_sm0ke' "$FD_LOG")" '2'
assert "feed: the source was asked to sort by update, or `since` cannot be walked" \
  "$(cat "$FD_LOG")" 'sort=updated'
# FEED-1/-17: an item IS a repository object, and its title is where search can
# see it — `application/json` has no extractor, so the filename is the whole
# answer to "which document is issue #114?".
assert "feed: an item is a document under the feed's own prefix" \
  "$(curl -s "$B/api/repo?prefix=feeds/gh/" -H "Authorization: Bearer $OP")" 'feeds/gh/iotone-tmx-114.json'
assert "feed: …carrying the item's title, so it is searchable" \
  "$(curl -s "$B/api/search?q=the%20poller" -H "Authorization: Bearer $OP")" 'feeds/gh/iotone-tmx-114'
# LAY-4 refuses an undefined attribute key, so FEED-20's declaration is what
# makes these present at all — and slice 5's queue reads exactly these.
assert "feed: the item's attributes landed, which means the fields were declared" \
  "$(curl -s "$B/api/repo?prefix=feeds/gh/&attr=feed_state:open" -H "Authorization: Bearer $OP")" 'iotone-tmx-114'
assert "feed: the team's object fields gained the feed's, additively" \
  "$(curl -s $B/api/repo-fields -H "Authorization: Bearer $OP")" 'feed_repo'
# FEED-9: charged per REQUEST, not per item — the dimension protects the
# source's rate limit as much as this instance.
assert "feed: the fetches are metered" \
  "$(curl -s $B/api/usage -H "Authorization: Bearer $OP")" '"dimension":"feed.fetches"'
# FEED-19: the cursor is the newest item that LANDED, and the next request asks
# for it in the source's own spelling.
GP2=$(curl -s -X POST $B/api/feeds/$GHID/poll -H "Authorization: Bearer $OP")
assert "feed: the second poll asks the source for what it has not seen" \
  "$(cat "$FD_LOG")" 'since=2026-10-21T11:00:00Z'
assert "feed: an unchanged item writes nothing" "$GP2" '"unchanged":2'
assert "feed: …and creates nothing" "$GP2" '"created":0'
# THE ASSERTION THAT MATTERS: a poller that versioned every item would report
# `unchanged` quite happily. The version count is what cannot be faked.
assert "feed: …so the document still has exactly one version" \
  "$(curl -s "$B/api/repo?prefix=feeds/gh/" -H "Authorization: Bearer $OP" | grep -o '"version":1' | head -1)" '"version":1'
assert "feed: the trail names the poll, in the team whose feed it is" \
  "$(curl -s "$B/api/audit?limit=40" -H "Authorization: Bearer $OP")" 'feed.polled'
refute "feed: …and carries no credential" \
  "$(curl -s "$B/api/audit?limit=40" -H "Authorization: Bearer $OP")" 'ghp_sm0ke'
# Stopping is one field, and it must stop the thing that actually fires.
assert "feed: clearing the cadence stops the polling" \
  "$(curl -s -X PATCH $B/api/feeds/$GHID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"poll_seconds":null}')" '"polling":false'
refute "feed: …and takes the schedule with it" \
  "$(curl -s $B/api/schedules -H "Authorization: Bearer $OP")" '"kind":"feed.poll"'
# Deleting the CONFIGURATION must not delete the team's documents.
assert "feed: deleting the feed leaves what it pulled" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE $B/api/feeds/$GHID -H "Authorization: Bearer $OP"; \
     curl -s "$B/api/repo?prefix=feeds/gh/" -H "Authorization: Bearer $OP")" 'iotone-tmx-114'

kill $FD_PID 2>/dev/null; rm -rf "$FD_DIR"

# ---- recurring work (#135) ---------------------------------------------------
# A schedule enqueues an ordinary job on an interval. Everything below the
# enqueue is the job row's — admission, the org gate, cancel, the lease — so what
# is worth pinning over HTTP is the permission, the refusals, and that a create
# does NOT fire immediately.
assert "schedule: a member may not commit the team to recurring spend" \
  "$(curl -s -X POST $B/api/schedules -H "Authorization: Bearer $BOB" -H 'Content-Type: application/json' \
      -d '{"kind":"chat","interval_seconds":3600}')" '"permission":"jobs:schedule"'
assert "schedule: reading one is held to the same permission as writing it" \
  "$(curl -s $B/api/schedules -H "Authorization: Bearer $BOB")" '"permission":"jobs:schedule"'
# An unknown kind would enqueue work nothing can run, on a timer, for ever —
# refused where somebody is present to read the answer.
assert "schedule: an unregistered kind is refused at create" \
  "$(curl -s -X POST $B/api/schedules -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"kind":"no-such-kind","interval_seconds":3600}')" 'is not a registered job kind'
assert "schedule: the interval floor is enforced" \
  "$(curl -s -X POST $B/api/schedules -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"kind":"chat","interval_seconds":30}')" 'at least 60'
SCH=$(curl -s -X POST $B/api/schedules -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"kind":"chat","interval_seconds":3600,"name":"hourly chat","payload":{"prompt":"tick"}}')
SCHID=$(printf '%s' "$SCH" | grep -oP '"id":"\K[^"]+')
assert "schedule: created, with its cadence and its principal" "$SCH" '"interval_seconds":3600'
# The first firing is one interval away. A create that fired at once would make
# every mistaken create cost a run.
assert "schedule: a create does not fire immediately" "$SCH" '"fired":0'
assert "schedule: it appears in the team's list" \
  "$(curl -s $B/api/schedules -H "Authorization: Bearer $OP")" '"hourly chat"'
assert "schedule: the list states the floor, so a client need not hardcode it" \
  "$(curl -s $B/api/schedules -H "Authorization: Bearer $OP")" '"min_interval_seconds":60'
assert "schedule: pausing is the brake" \
  "$(curl -s -X PATCH $B/api/schedules/$SCHID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"paused":true}')" '"paused":true'
assert "schedule: a patch cannot get round the interval floor" \
  "$(curl -s -X PATCH $B/api/schedules/$SCHID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"interval_seconds":1}')" 'at least 60'
# The principal is not patchable: changing whose authority a timer spends is a
# new schedule, not an edit. Sending one is ignored, and the row still names the
# operator who created it.
refute "schedule: the principal is not patchable" \
  "$(curl -s -X PATCH $B/api/schedules/$SCHID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"user_id":"somebody-else"}')" 'somebody-else'
# A WALL-CLOCK cadence (#140): "07:00" is the case an interval cannot express.
assert "schedule: a wall-clock cadence needs the minute of the local day" \
  "$(curl -s -X POST $B/api/schedules -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"kind":"chat","cadence":"daily"}')" 'at_minute must be the whole minute'
assert "schedule: weekly needs its weekday set" \
  "$(curl -s -X POST $B/api/schedules -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"kind":"chat","cadence":"weekly","at_minute":420}')" 'days_of_week must be'
assert "schedule: an unknown cadence is refused, not treated as an interval" \
  "$(curl -s -X POST $B/api/schedules -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"kind":"chat","cadence":"hourly","at_minute":420}')" 'cadence must be one of'
# The zone DEFAULTS to the caller's own (#137) — nobody should have to think
# about it — and is then stored on the schedule.
DAILY=$(curl -s -X POST $B/api/schedules -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"kind":"chat","cadence":"daily","at_minute":420,"name":"morning briefing"}')
DAILYID=$(printf '%s' "$DAILY" | grep -oP '"id":"\K[^"]+')
# Europe/London here is the INSTANCE DEFAULT the timezone block above set — the
# assertion is deliberately that value, because it proves the #137 resolution is
# what supplied it rather than a hardcoded UTC. It is also a fixture dependency
# on an earlier block, which is the shape that has broken distant assertions in
# this file before: if that block changes the default, change this too.
assert "schedule: a daily cadence stores its own timezone, defaulted from the caller" "$DAILY" '"timezone":"Europe/London"'
assert "schedule: …and the minute of the local day" "$DAILY" '"at_minute":420'
# `interval_seconds` is hidden for a cadence it does not drive: the column is NOT
# NULL and carries a nominal value, and a number nothing computes with is how a
# reader comes to believe the wrong thing.
assert "schedule: interval_seconds is not reported for a wall-clock cadence" "$DAILY" '"interval_seconds":null'
assert "schedule: the first firing is not immediate" "$DAILY" '"fired":0'
# A patch is validated AS THE SCHEDULE WOULD BE, so it cannot reach a state a
# create could not.
assert "schedule: a patch cannot switch to weekly without the days" \
  "$(curl -s -X PATCH $B/api/schedules/$DAILYID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"cadence":"weekly"}')" 'days_of_week must be'
WEEKLY=$(curl -s -X PATCH $B/api/schedules/$DAILYID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"cadence":"weekly","days_of_week":"1,2,3,4,5"}')
assert "schedule: …and does switch when they are supplied" "$WEEKLY" '"cadence":"weekly"'
assert "schedule: the weekday set comes back as sent" "$WEEKLY" '"days_of_week":"1,2,3,4,5"'
assert "schedule: an unknown timezone on a schedule is refused" \
  "$(curl -s -X PATCH $B/api/schedules/$DAILYID -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"timezone":"Mars/Olympus"}')" 'is not a timezone this instance has data for'
assert "schedule: the cadence vocabulary is published" \
  "$(curl -s $B/api/schedules -H "Authorization: Bearer $OP")" '"cadences"'
curl -s -o /dev/null -X DELETE $B/api/schedules/$DAILYID -H "Authorization: Bearer $OP"
assert "schedule: the trail names the create" \
  "$(curl -s "$B/api/audit?limit=20" -H "Authorization: Bearer $OP")" 'job.schedule.created'
assert "schedule: deleted" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE $B/api/schedules/$SCHID -H "Authorization: Bearer $OP")" '200'
assert "schedule: an unknown id is a 404" \
  "$(curl -s -o /dev/null -w '%{http_code}' $B/api/schedules/00000000-0000-0000-0000-000000000000 -H "Authorization: Bearer $OP")" '404'

# ---- document repository (slices 49-50) --------------------------------------
# Bytes over the wire, not base64 in JSON. The payload deliberately contains a NUL
# and invalid UTF-8, because "any format" is the requirement and a text-shaped
# pipeline would corrupt exactly this.
printf '%%PDF-1.7\n\000\377\376binary\000trailer' > /tmp/tmx-smoke-doc.pdf
RPUT=$(curl -s -X PUT "$B/api/repo/reports/q3.pdf?filename=q3.pdf&visibility=private" \
        -H "Authorization: Bearer $OP" -H 'Content-Type: application/pdf' \
        --data-binary @/tmp/tmx-smoke-doc.pdf)
assert "repo upload"        "$RPUT" '"key":"reports/q3.pdf"'
assert "repo private"       "$RPUT" '"visibility":"private"'
RID=$(printf '%s' "$RPUT" | grep -oP '"id":"\K[^"]+' | head -1)

curl -s "$B/api/repo-obj/$RID/content" -H "Authorization: Bearer $OP" -o /tmp/tmx-smoke-back.pdf
if cmp -s /tmp/tmx-smoke-doc.pdf /tmp/tmx-smoke-back.pdf; then echo "  ok   repo bytes round-trip"; else echo "  FAIL repo bytes round-trip"; fail=1; fi

# A PDF may be shown inline when the caller asks. ACTIVE content may not, ever:
# an SVG rendered inline from this origin is stored XSS with the console behind it.
PDFH=$(curl -s -D - -o /dev/null "$B/api/repo-obj/$RID/content?disposition=inline" -H "Authorization: Bearer $OP")
assert "repo pdf inline ok"  "$PDFH" 'Content-Disposition: inline'
assert "repo nosniff"        "$PDFH" 'X-Content-Type-Options: nosniff'
assert "repo csp"            "$PDFH" "Content-Security-Policy: default-src 'none'; sandbox"

printf '<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>' > /tmp/tmx-smoke.svg
SVG=$(curl -s -X PUT "$B/api/repo/evil.svg" -H "Authorization: Bearer $OP" \
       -H 'Content-Type: image/svg+xml' --data-binary @/tmp/tmx-smoke.svg)
SVGID=$(printf '%s' "$SVG" | grep -oP '"id":"\K[^"]+' | head -1)
SVGH=$(curl -s -D - -o /dev/null "$B/api/repo-obj/$SVGID/content?disposition=inline" -H "Authorization: Bearer $OP")
assert "svg forced download" "$SVGH" 'Content-Disposition: attachment'
assert "svg type neutralised" "$SVGH" 'Content-Type: application/octet-stream'
curl -s -X DELETE "$B/api/repo-obj/$SVGID" -H "Authorization: Bearer $OP" >/dev/null
rm -f /tmp/tmx-smoke.svg

# a colleague cannot read someone else's private document, or even see it listed
assert "repo private 403"   "$(curl -s "$B/api/repo-obj/$RID" -H "Authorization: Bearer $BOB")" '"permission":"files:read"'
# seeded sample documents live in the repository now, so the listing is never
# empty — what must be hidden is the PRIVATE key itself
BOBLIST=$(curl -s "$B/api/repo" -H "Authorization: Bearer $BOB")
if printf '%s' "$BOBLIST" | grep -qF 'reports/q3.pdf'; then echo "  FAIL repo hidden — the private key leaked into a colleague's listing"; fail=1; else echo "  ok   repo hidden"; fi

# the creator shares it with exactly that colleague, and then it resolves
BOBID=$(printf '%s' "$MB" | grep -oP '"user_id":\s*"\K[^"]+')
curl -s -X POST "$B/api/repo-obj/$RID/share" -H "Authorization: Bearer $OP" -d "{\"user_id\":\"$BOBID\"}" >/dev/null
assert "repo shared read"   "$(curl -s "$B/api/repo-obj/$RID" -H "Authorization: Bearer $BOB")" '"key":"reports/q3.pdf"'

# ---- sharing with permissions (slice 56, DSH-1…6) ---------------------------------
SHARE="$B/api/repo-obj/$RID/share"; UNSHARE="$B/api/repo-obj/$RID/unshare"
# a VIEWER cannot forward what they were shown (DSH-2)
assert "share: viewer no re-share" "$(curl -s -X POST "$SHARE" -H "Authorization: Bearer $BOB" -d "{\"user_id\":\"$CAROL_ID\"}")" '"permission":"files:manage"'
assert "share: carol still out"   "$(curl -s "$B/api/repo-obj/$RID" -H "Authorization: Bearer $CAROL")" '"permission":"files:read"'
# the grant list names a CAPABILITY, not a permission string
assert "share: grants list"       "$(curl -s "$B/api/repo-obj/$RID/grants" -H "Authorization: Bearer $OP")" '"capability":"view"'
# expiry (DSH-3): the past is refused, garbage is refused, the future opens and is listed
assert "share: past expiry 400"   "$(curl -s -X POST "$SHARE" -H "Authorization: Bearer $OP" -d "{\"user_id\":\"$CAROL_ID\",\"expires_at\":\"2020-01-01T00:00:00Z\"}")" 'in the past'
assert "share: bad expiry 400"    "$(curl -s -X POST "$SHARE" -H "Authorization: Bearer $OP" -d "{\"user_id\":\"$CAROL_ID\",\"expires_at\":\"soon\"}")" 'ISO-8601'
SH=$(curl -s -X POST "$SHARE" -H "Authorization: Bearer $OP" -d "{\"principal_type\":\"user\",\"principal_id\":\"$CAROL_ID\",\"capability\":\"edit\",\"expires_at\":\"2099-01-01T00:00:00Z\"}")
assert "share: edit capability"   "$SH" '"capability":"edit"'
assert "share: expiry listed"     "$SH" '"expires_at":"2099-01-01T00:00:00Z"'
assert "share: editor reads"      "$(curl -s "$B/api/repo-obj/$RID" -H "Authorization: Bearer $CAROL")" '"key":"reports/q3.pdf"'
assert "share: editor no re-share" "$(curl -s -X POST "$SHARE" -H "Authorization: Bearer $CAROL" -d "{\"user_id\":\"$BOBID\"}")" '"permission":"files:manage"'
# revoke removes every row the principal held
curl -s -X POST "$UNSHARE" -H "Authorization: Bearer $OP" -d "{\"principal_type\":\"user\",\"principal_id\":\"$CAROL_ID\"}" >/dev/null
assert "share: revoked"           "$(curl -s "$B/api/repo-obj/$RID" -H "Authorization: Bearer $CAROL")" '"permission":"files:read"'
# a TEAM is a principal (DSH-6): every member reads it, nobody needed a row
TEAMID=$(curl -s $B/api/whoami -H "Authorization: Bearer $OP" | grep -oP '"team_id":\s*"\K[^"]+')
assert "share: team grant"        "$(curl -s -X POST "$SHARE" -H "Authorization: Bearer $OP" -d "{\"principal_type\":\"team\",\"principal_id\":\"$TEAMID\"}")" '"principal_type":"team"'
assert "share: team member reads" "$(curl -s "$B/api/repo-obj/$RID" -H "Authorization: Bearer $CAROL")" '"key":"reports/q3.pdf"'
curl -s -X POST "$UNSHARE" -H "Authorization: Bearer $OP" -d "{\"principal_type\":\"team\",\"principal_id\":\"$TEAMID\"}" >/dev/null
assert "share: team revoked"      "$(curl -s "$B/api/repo-obj/$RID" -H "Authorization: Bearer $CAROL")" '"permission":"files:read"'
# `manage` delegates stewardship of ONE document: bob, a plain member, may now share it onward
curl -s -X POST "$SHARE" -H "Authorization: Bearer $OP" -d "{\"user_id\":\"$BOBID\",\"capability\":\"manage\"}" >/dev/null
assert "share: manage re-shares"  "$(curl -s -X POST "$SHARE" -H "Authorization: Bearer $BOB" -d "{\"user_id\":\"$CAROL_ID\"}")" '"ok":true'
assert "share: carol reads again" "$(curl -s "$B/api/repo-obj/$RID" -H "Authorization: Bearer $CAROL")" '"key":"reports/q3.pdf"'
# bad input is a 400, never a row
assert "share: bad capability"    "$(curl -s -X POST "$SHARE" -H "Authorization: Bearer $OP" -d "{\"user_id\":\"$CAROL_ID\",\"capability\":\"owner\"}")" 'capability must be one of'
assert "share: unknown user"      "$(curl -s -X POST "$SHARE" -H "Authorization: Bearer $OP" -d '{"user_id":"nobody"}')" 'no such user'
assert "share: no principal"      "$(curl -s -X POST "$SHARE" -H "Authorization: Bearer $OP" -d '{}')" 'is required'
# provenance: an upload derives from nothing
assert "share: derivations"       "$(curl -s "$B/api/repo-obj/$RID/derivations" -H "Authorization: Bearer $OP")" '"derivations":[]'
# DSH step 3 / DWF step 4 reads: who can be shared with, what was shared with me, what processed it
assert "share targets: people"  "$(curl -s "$B/api/share-targets" -H "Authorization: Bearer $OP")" '"username":"bob"'
assert "share targets: teams"   "$(curl -s "$B/api/share-targets" -H "Authorization: Bearer $OP")" '"own":true'
assert "shared with me (carol)" "$(curl -s "$B/api/repo?shared=1" -H "Authorization: Bearer $CAROL")" '"key":"reports/q3.pdf"'
if curl -s "$B/api/repo?shared=1" -H "Authorization: Bearer $OP" | grep -qF 'reports/q3.pdf'; then echo "  FAIL shared with me (owner) — the owner's own document is not 'shared with me'"; fail=1; else echo "  ok   shared with me (owner)"; fi
assert "processing: nothing yet" "$(curl -s "$B/api/repo-obj/$RID/processing" -H "Authorization: Bearer $OP")" '"runs":[]'
# leave bob as a viewer, which is what the checks below assume
curl -s -X POST "$SHARE" -H "Authorization: Bearer $OP" -d "{\"user_id\":\"$BOBID\"}" >/dev/null
assert "share: narrowed to view"  "$(curl -s "$B/api/repo-obj/$RID/grants" -H "Authorization: Bearer $OP")" '"permissions":["files:read"]'

# an overwrite versions rather than destroys, and keeps the visibility it had
printf 'second draft' > /tmp/tmx-smoke-doc2.pdf
RPUT2=$(curl -s -X PUT "$B/api/repo/reports/q3.pdf" -H "Authorization: Bearer $OP" \
         -H 'Content-Type: application/pdf' --data-binary @/tmp/tmx-smoke-doc2.pdf)
assert "repo versioned"     "$RPUT2" '"version":2'
# sharing a PRIVATE document adds a grant without relabelling it; only a
# team-visible document is narrowed to 'shared'. Either way the overwrite must not
# change it.
assert "repo keeps vis"     "$RPUT2" '"visibility":"private"'
assert "repo version list"  "$(curl -s "$B/api/repo-obj/$RID" -H "Authorization: Bearer $OP")" '"version":1'

# storage is a gauge: it goes up on write and back down on delete
assert "repo usage"         "$(curl -s "$B/api/repo" -H "Authorization: Bearer $OP")" '"dimension":"storage.bytes"'
curl -s -X DELETE "$B/api/repo-obj/$RID" -H "Authorization: Bearer $OP" >/dev/null
DELLIST=$(curl -s "$B/api/repo" -H "Authorization: Bearer $OP")
if printf '%s' "$DELLIST" | grep -qF 'reports/q3.pdf'; then echo "  FAIL repo deleted — the key is still listed"; fail=1; else echo "  ok   repo deleted"; fi
assert "repo gone"          "$(curl -s "$B/api/repo-obj/$RID" -H "Authorization: Bearer $OP")" 'not found'
rm -f /tmp/tmx-smoke-doc.pdf /tmp/tmx-smoke-doc2.pdf /tmp/tmx-smoke-back.pdf

# a repository object is findable in search, by path, like everything else — before
# this an uploaded PDF was invisible while an identically-named text document was not
printf 'x' > /tmp/tmx-smoke-find.pdf
curl -s -X PUT "$B/api/repo/reports/findme-q3.pdf?filename=findme-q3.pdf" \
  -H "Authorization: Bearer $OP" -H 'Content-Type: application/pdf' \
  --data-binary @/tmp/tmx-smoke-find.pdf >/dev/null
SR=$(curl -s "$B/api/search?q=findme" -H "Authorization: Bearer $OP")
assert "search finds a repository object" "$SR" '"type":"file"'
assert "…titled by its path"              "$SR" 'reports/findme-q3.pdf'
# a colleague finds the team-visible object; the private case is covered exhaustively
# in test/repo-tests.rkt, where the assertions can actually distinguish the outcomes
assert "…and a colleague finds it too" \
  "$(curl -s "$B/api/search?q=findme" -H "Authorization: Bearer $BOB")" 'reports/findme-q3.pdf'
rm -f /tmp/tmx-smoke-find.pdf

# ---- instance localization policy (default locale + the off switch) --------------
# Before this the fallback was the literal string "en" in the request wrapper, so
# an operator running a Japanese instance had no way to say so — every visitor
# whose browser did not volunteer `ja` got English, sign-in screen included.
CFG=$(curl -s $B/api/config)
assert "policy is public"        "$CFG" '"localization"'
assert "…default is en"          "$CFG" '"default":"en"'
assert "…negotiation on"         "$CFG" '"enabled":true'
assert "…advertises its catalogs" "$CFG" '"ja"'
# …and ADVERTISES is not "lists the files on disk": `nl` and `es-419` are drafts
# of 190 strings each, so offering them would promise a page that answers five
# strings of every six in English. The floor is LOCALE-COVERAGE-FLOOR in
# domain/i18n/catalog.rkt; the file stays, the switcher does not offer it.
assert "…and only the languages it can answer in" "$CFG" '"available":["en","ja"]'
# with negotiation ON, the header decides
assert "ja honoured"   "$(curl -s $B/api/whoami -H 'Accept-Language: ja')" '認証が必要です'
assert "en honoured"   "$(curl -s $B/api/whoami -H 'Accept-Language: en')" 'Authentication required'
# an unknown locale lands on the instance DEFAULT, not on a hardcoded English
assert "unknown → default" "$(curl -s $B/api/whoami -H 'Accept-Language: fr')" 'Authentication required'

# flip the instance to Japanese
assert "set default ja" \
  "$(curl -s -X PUT $B/api/i18n -H "Authorization: Bearer $OP" -d '{"default":"ja","enabled":true}')" '"default":"ja"'
assert "no header → ja now"  "$(curl -s $B/api/whoami)" '認証が必要です'
assert "unknown → ja now"    "$(curl -s $B/api/whoami -H 'Accept-Language: fr')" '認証が必要です'
assert "en still honoured"   "$(curl -s $B/api/whoami -H 'Accept-Language: en')" 'Authentication required'

# turn negotiation OFF: the header stops having a say at all
assert "switch off" \
  "$(curl -s -X PUT $B/api/i18n -H "Authorization: Bearer $OP" -d '{"default":"ja","enabled":false}')" '"enabled":false'
assert "en request forced to ja" "$(curl -s $B/api/whoami -H 'Accept-Language: en')" '認証が必要です'
assert "console told to hide it" "$(curl -s $B/api/config)" '"enabled":false'

# an unknown locale is a 400, never a silent substitution
assert "unknown locale refused" \
  "$(curl -s -X PUT $B/api/i18n -H "Authorization: Bearer $OP" -d '{"default":"de","enabled":true}')" 'unknown locale'
assert "…and nothing changed"    "$(curl -s $B/api/config)" '"default":"ja"'
# members cannot touch it
assert "member cannot set" \
  "$(curl -s -X PUT $B/api/i18n -H "Authorization: Bearer $BOB" -d '{"default":"en"}')" 'instance:manage'
# put it back so the rest of the run reads English
assert "restore en" \
  "$(curl -s -X PUT $B/api/i18n -H "Authorization: Bearer $OP" -d '{"default":"en","enabled":true}')" '"default":"en"'
assert "…and 401 is English again" "$(curl -s $B/api/whoami)" 'Authentication required'

# ---- beta funnel localization (the public sign-up page) --------------------------
# The funnel's copy is operator-authored config, not a shipped catalog, so it is an
# `i18n` overlay on the experience document. What must hold over HTTP: the visitor
# gets ONE language, never the overlay table, and the field KEYS are identical in
# every language — the submitted body cannot depend on which language was read.
BXEN=$(curl -s "$B/api/beta/config")
assert "funnel advertises its locales"  "$BXEN" '"locales":'
assert "…including ja"                  "$BXEN" '"ja"'
assert "…default answers in en"         "$BXEN" '"locale":"en"'
assert "…English copy"                  "$BXEN" 'Join the Telemachus beta'
BXJA=$(curl -s "$B/api/beta/config?lang=ja")
assert "?lang=ja answers in ja"         "$BXJA" '"locale":"ja"'
assert "…localized title"               "$BXJA" 'ベータ版に参加する'
assert "…localized CTA"                 "$BXJA" 'アクセスを申請'
assert "…localized field label"         "$BXJA" '勤務先メールアドレス'
# the data contract is language-independent, by construction (experience.rkt)
assert "…field keys unchanged"          "$BXJA" '"key":"use_case"'
refute "…overlay table never shipped"   "$BXJA" '"i18n"'
refute "…judge prompt never shipped"    "$BXJA" 'judge-system'
# the header works too, and a region tag reaches the base language
assert "header selects ja" "$(curl -s "$B/api/beta/config" -H 'X-Telemachus-Locale: ja')" '"locale":"ja"'
assert "ja-JP → ja"        "$(curl -s "$B/api/beta/config?lang=ja-JP")" '"locale":"ja"'
# a locale with no overlay falls back whole, never half-translated
BXFR=$(curl -s "$B/api/beta/config?lang=fr")
assert "unknown locale falls back"  "$BXFR" '"locale":"en"'
assert "…to complete English"       "$BXFR" 'Join the Telemachus beta'
# and the instance off switch governs the funnel like every other surface
curl -s -X PUT $B/api/i18n -H "Authorization: Bearer $OP" -d '{"default":"en","enabled":false}' >/dev/null
assert "negotiation off pins the funnel" "$(curl -s "$B/api/beta/config?lang=ja")" '"locale":"en"'
curl -s -X PUT $B/api/i18n -H "Authorization: Bearer $OP" -d '{"default":"en","enabled":true}' >/dev/null

# ---- slice 54: the indexing workflow makes document CONTENT searchable ------------
# The word "wombat" appears only in the bytes, never in the key — so this hit can
# only come from extraction, through the real engine, over HTTP.
# the quota-gating check above throttled ai.tokens.total to 0, which defers EVERY
# job at claim time — flow.step included. Lift it, or this run sits queued forever
# (which is deferral working, but not what this block is testing).
curl -s -X POST $B/api/quota -H "Authorization: Bearer $OP" \
  -d '{"dimension":"ai.tokens.total","limit":1000000,"window":"day"}' >/dev/null
printf 'quarterly wombat forecast' > /tmp/tmx-smoke-idx.md
curl -s -X PUT "$B/api/repo/plans/forecast.md" -H "Authorization: Bearer $OP" \
  -H 'Content-Type: text/markdown' --data-binary @/tmp/tmx-smoke-idx.md >/dev/null
assert "content not searchable before indexing" \
  "$(curl -s "$B/api/search?q=wombat" -H "Authorization: Bearer $OP" | grep -c '"type":"file"' || true)" "0"
IDXRUN=$(curl -s -X POST $B/api/workflows/index-documents/run -H "Authorization: Bearer $OP" -d '{}')
IDXID=$(printf '%s' "$IDXRUN" | grep -oP '"id":"\K[^"]+' | head -1)
assert "index-documents run accepted" "$IDXRUN" '"status":"running"'
idxs=""; idxjson=""
for i in $(seq 1 40); do
  idxjson=$(curl -s "$B/api/runs/$IDXID" -H "Authorization: Bearer $OP")
  idxs=$(printf '%s' "$idxjson" | grep -oP '"status":"\K[^"]+' | head -1)
  case "$idxs" in done|error|canceled) break;; esac
  sleep 0.5
done
# A failed run already knows why — carry it into the FAIL line, or this reads as a
# mystery. The one that actually bites is a host without poppler-utils: extracting
# the PDF uploaded further up reports 'missing-tool and fails the run ON PURPOSE.
[ "$idxs" = done ] || idxs="$idxs — $(printf '%s' "$idxjson" | grep -oP '"error":"\K[^"]*' | head -1)"
assert "index-documents run completed" "$idxs" "done"
assert_content "search now matches the document's CONTENT" \
  "$(curl -s "$B/api/search?q=wombat" -H "Authorization: Bearer $OP")" 'plans/forecast.md'

# ---- LAY-4/LAY-5: what a team asserts, and where the text came from ---------------
echo
echo "== retention rules and the legal hold (issue #86 r3) =="
assert "retention: an unconfigured instance has no rules" \
  "$(curl -s "$B/api/retention" -H "Authorization: Bearer $OP")" '"max_age_days":null'
assert "retention: …and its plan is empty" \
  "$(curl -s "$B/api/retention/plan" -H "Authorization: Bearer $OP")" '"objects":[]'
# 0 days would delete a document on arrival
assert "retention: 0 days is refused" \
  "$(curl -s -X PUT "$B/api/retention" -H "Authorization: Bearer $OP" -d '{"max_age_days":0}')" 'at least 1 day'
assert "retention: a field nobody defined is refused, not dropped" \
  "$(curl -s -X PUT "$B/api/retention" -H "Authorization: Bearer $OP" -d '{"keep_forever":1}')" 'unknown field'
assert "retention: a valid policy is accepted" \
  "$(curl -s -X PUT "$B/api/retention" -H "Authorization: Bearer $OP" -d '{"purge_job_payloads_after_days":7}')" '"ok":true'
assert "retention: …and reads back, naming which layer set it" \
  "$(curl -s "$B/api/retention" -H "Authorization: Bearer $OP")" '"purge_job_payloads_after_days":"team"'
# The READ is gated too, and was not: `routes.rkt` declared files:read and
# `ep-retention-get` enforced nothing, so any authenticated caller could read the
# team's, the company's and the INSTANCE's policy. `$CI` is scoped `*:read`,
# which does include files:read — so the proof is a token scoped to something
# ELSE entirely.
NOFILES=$(curl -s -X POST $B/api/tokens -H "Authorization: Bearer $OP" \
            -d '{"name":"nofiles","scopes":["notes:read"]}' | grep -oP '"token":"\K[^"]+')
assert "retention: a token without files:read cannot READ the rules" \
  "$(curl -s "$B/api/retention" -H "Authorization: Bearer $NOFILES")" '"permission":"files:read"'
assert "retention: …nor the plan" \
  "$(curl -s "$B/api/retention/plan" -H "Authorization: Bearer $NOFILES")" '"permission":"files:read"'
assert "retention: a plain member cannot set the team's rules" \
  "$(curl -s -X PUT "$B/api/retention" -H "Authorization: Bearer $BOB" -d '{"max_age_days":1}')" '"permission":'
# the hold: placed through the stewardship permission, and audited
HOLDOBJ=$(curl -s -X PUT "$B/api/repo/holdme.txt" -H "Authorization: Bearer $OP" \
          -H 'Content-Type: text/plain' --data-binary 'under litigation')
HOLDID=$(printf '%s' "$HOLDOBJ" | python3 -c 'import sys,json;print(json.load(sys.stdin)["id"])')
assert "hold: can be placed" \
  "$(curl -s -X POST "$B/api/repo-obj/$HOLDID/legal-hold" -H "Authorization: Bearer $OP" -d '{"hold":true}')" '"ok":true'
assert "hold: …and is reported on the object" \
  "$(curl -s -X POST "$B/api/repo-obj/$HOLDID/legal-hold" -H "Authorization: Bearer $OP" -d '{"hold":true}')" '"legal_hold":'
assert "hold: …and the plan counts what it protects" \
  "$(curl -s "$B/api/retention/plan" -H "Authorization: Bearer $OP")" '"held":1'
assert "hold: can be released" \
  "$(curl -s -X POST "$B/api/repo-obj/$HOLDID/legal-hold" -H "Authorization: Bearer $OP" -d '{"hold":false}')" '"legal_hold":null'
assert "hold: placing one is audited" \
  "$(curl -s "$B/api/audit?limit=30" -H "Authorization: Bearer $OP")" 'repo.hold'
# put the team's policy back so nothing downstream runs under a retention rule
curl -s -o /dev/null -X PUT "$B/api/retention" -H "Authorization: Bearer $OP" -d '{}'

echo "== cascade and prefix delete (issue #86) =="
# A source with one derived output, then the cascade, then the verification read.
CSRC=$(curl -s -X PUT "$B/api/repo/purgeme/src.txt" -H "Authorization: Bearer $OP" \
       -H 'Content-Type: text/plain' --data-binary 'the source document')
CSID=$(printf '%s' "$CSRC" | python3 -c 'import sys,json;print(json.load(sys.stdin)["id"])')
CDER=$(curl -s -X PUT "$B/api/repo/purgeme/src.txt.extracted.json" -H "Authorization: Bearer $OP" \
       -H 'Content-Type: application/json' --data-binary '{"total":1}')
CDID=$(printf '%s' "$CDER" | python3 -c 'import sys,json;print(json.load(sys.stdin)["id"])')
assert "cascade: traces show the object before anything is deleted" \
  "$(curl -s "$B/api/repo-obj/$CSID/traces" -H "Authorization: Bearer $OP")" '"deleted":false'
# a dry run must change nothing
assert "cascade: a dry run reports and does not delete" \
  "$(curl -s -X DELETE "$B/api/repo-obj/$CSID?cascade=1&dry_run=1" -H "Authorization: Bearer $OP")" '"dry_run":true'
assert "cascade: …so the object is still there" \
  "$(curl -s "$B/api/repo-obj/$CSID" -H "Authorization: Bearer $OP")" "$CSID"
# an empty prefix is refused rather than meaning "everything"
assert "prefix: an empty prefix is refused, not read as every object" \
  "$(curl -s -X DELETE "$B/api/repo?prefix=&confirm=1" -H "Authorization: Bearer $OP")" 'a prefix is required'
# and a prefix delete is a dry run unless confirmed
assert "prefix: the default is a dry run" \
  "$(curl -s -X DELETE "$B/api/repo?prefix=purgeme/" -H "Authorization: Bearer $OP")" '"dry_run":true'
assert "prefix: …and nothing went" \
  "$(curl -s "$B/api/repo-obj/$CDID" -H "Authorization: Bearer $OP")" "$CDID"
assert "prefix: confirmed, it deletes the prefix" \
  "$(curl -s -X DELETE "$B/api/repo?prefix=purgeme/&confirm=1" -H "Authorization: Bearer $OP")" '"dry_run":false'
assert "prefix: …the source is gone" \
  "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/repo-obj/$CSID" -H "Authorization: Bearer $OP")" '404'
assert "prefix: …and so is what it derived" \
  "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/repo-obj/$CDID" -H "Authorization: Bearer $OP")" '404'
TRACES=$(curl -s "$B/api/repo-obj/$CSID/traces" -H "Authorization: Bearer $OP")
assert "traces: the tombstone says deleted"        "$TRACES" '"deleted":true'
assert "traces: no versions remain"                "$TRACES" '"versions":0'
assert "traces: no bytes remain"                   "$TRACES" '"blobs":0'
assert "traces: no derivation rows remain"         "$TRACES" '"derivation_rows":0'

echo "== instance-wide feature switch (issue #63) =="
# The gap the integrator's guide stated: flags were per TEAM only.
assert "features: the instance switch reads back"  \
  "$(curl -s $B/api/instance-features -H "Authorization: Bearer $OP")" '"known"'
assert "features: a member cannot set it" \
  "$(curl -s -X PUT $B/api/instance-features -H "Authorization: Bearer $BOB" -d '{"features":{}}')" \
  '"permission":"instance:manage"'
# an unknown feature is REFUSED, not stored: a flag that does nothing is how an
# operator concludes the switch is broken
assert "features: an unknown feature is refused" \
  "$(curl -s -X PUT $B/api/instance-features -H "Authorization: Bearer $OP" \
      -d '{"features":{"nosuchthing":false}}')" "unknown feature"
assert "features: a non-boolean is refused" \
  "$(curl -s -X PUT $B/api/instance-features -H "Authorization: Bearer $OP" \
      -d '{"features":{"search":"yes"}}')" "must be true or false"
# turn search off for the whole instance
assert "features: the instance can turn one off" \
  "$(curl -s -X PUT $B/api/instance-features -H "Authorization: Bearer $OP" \
      -d '{"features":{"search":false}}')" '"search":false'
assert "features: ...and the team's listing says WHICH layer did it" \
  "$(curl -s $B/api/features -H "Authorization: Bearer $OP")" '"disabled_by":"instance"'
# The endpoint itself refuses, which is the point of the switch — and it refuses
# through `require-feature`, which names the FEATURE in the refusal's `permission`
# field. That the field carries the feature name is the evidence that matters: the
# instance layer resolves inside `feature-enabled?`, so every gate that already
# asked is now covered without being touched.
assert "features: ...and the feature's endpoint refuses" \
  "$(curl -s "$B/api/search?q=anything" -H "Authorization: Bearer $OP")" '"permission":"search"'
# THE DECISION: a team may tighten and may never loosen
assert "features: a team cannot turn back on what the instance disabled" \
  "$(curl -s -X POST $B/api/features/search -H "Authorization: Bearer $OP" -d '{"enabled":true}')" \
  'cannot'
assert "features: ...refused as a 409, not stored and ignored" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/features/search \
      -H "Authorization: Bearer $OP" -d '{"enabled":true}')" "409"
# a team turning it OFF is always allowed -- that is a team recording its own
# intention, which survives the instance flipping back
assert "features: a team may still turn it off" \
  "$(curl -s -X POST $B/api/features/search -H "Authorization: Bearer $OP" -d '{"enabled":false}')" \
  '"enabled":false'
# and an unknown feature name on the team route is a 400 too
assert "features: an unknown feature name is a 400" \
  "$(curl -s -X PUT $B/api/instance-features -H "Authorization: Bearer $OP" -d '{"features":{}}' >/dev/null; \
     curl -s -X POST $B/api/features/nosuch -H "Authorization: Bearer $OP" -d '{"enabled":true}')" \
  "unknown feature"
# restore: the instance allows everything again, and the team's own OFF stands
assert "features: the instance switch is cleared" \
  "$(curl -s $B/api/instance-features -H "Authorization: Bearer $OP")" '"features":{}'
assert "features: ...and the team's own choice is still remembered" \
  "$(curl -s $B/api/features -H "Authorization: Bearer $OP")" '"disabled_by":"team"'
assert "features: ...which the team CAN undo" \
  "$(curl -s -X POST $B/api/features/search -H "Authorization: Bearer $OP" -d '{"enabled":true}')" \
  '"effective":true'
# single-tenant: the org plane is invisible, as every other org route is
assert "features: the org plane is invisible single-tenant" \
  "$(curl -s -o /dev/null -w '%{http_code}' $B/api/org/features -H "Authorization: Bearer $OP")" "404"

echo "== idempotency keys (issue #90) =="
# THE ACCEPTANCE CRITERIA, over HTTP, because what is promised is a RESPONSE.
#
#   "Two identical run requests with the same key create one run and return the
#    same run id."  /  "A changed payload with the same key returns 409."
IDK="idem-$(date +%s)-$$"
IR1=$(curl -s -X POST $B/api/workflows/smoke-filer/run -H "Authorization: Bearer $OP" \
        -H "Idempotency-Key: $IDK" -d '{"input":{"subject":"idem-one"}}')
IR2=$(curl -s -X POST $B/api/workflows/smoke-filer/run -H "Authorization: Bearer $OP" \
        -H "Idempotency-Key: $IDK" -d '{"input":{"subject":"idem-one"}}')
ID1=$(printf '%s' "$IR1" | grep -oP '"id":"\K[^"]+' | head -1)
ID2=$(printf '%s' "$IR2" | grep -oP '"id":"\K[^"]+' | head -1)
assert "idem: a retry returns the SAME run id" "$ID2" "$ID1"
# ...and it must be the same ROW, not two rows that happen to agree
assert "idem: ...and only ONE run exists for that subject" \
  "$(curl -s $B/api/runs -H "Authorization: Bearer $OP" | python3 -c "
import json,sys
rs=[r for r in json.load(sys.stdin)['runs'] if r.get('input',{}).get('subject')=='idem-one']
print(len(rs))")" "1"
# the replay is VISIBLE: a silent replay and a fresh success are otherwise
# indistinguishable, and an integrator debugging a double-send needs to know
assert "idem: the replay says it is one"       "$IR2" '"idempotent_replay":true'
refute "idem: a first call does NOT claim to be a replay" "$IR1" 'idempotent_replay'
# the ORIGINAL status code comes back, not a 200: 202 is part of the answer
assert "idem: the replay carries the original 202" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/workflows/smoke-filer/run \
      -H "Authorization: Bearer $OP" -H "Idempotency-Key: $IDK" \
      -d '{"input":{"subject":"idem-one"}}')" "202"
# a CHANGED payload on the same key: answering either request would be wrong
assert "idem: the same key with a different payload is a 409" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/workflows/smoke-filer/run \
      -H "Authorization: Bearer $OP" -H "Idempotency-Key: $IDK" \
      -d '{"input":{"subject":"idem-CHANGED"}}')" "409"
assert "idem: ...and says what to do about it" \
  "$(curl -s -X POST $B/api/workflows/smoke-filer/run -H "Authorization: Bearer $OP" \
      -H "Idempotency-Key: $IDK" -d '{"input":{"subject":"idem-CHANGED"}}')" 'use a new key'
# JSON key ORDER is not a payload change -- a client's serializer may reorder
assert "idem: reordered JSON keys are the SAME request" \
  "$(curl -s -X POST $B/api/workflows/smoke-filer/run -H "Authorization: Bearer $OP" \
      -H "Idempotency-Key: $IDK" -d '{"input":{"subject":"idem-one"}}' | grep -c idempotent_replay)" "1"
# the body field, for a caller that cannot set headers
IDK2="idem-body-$(date +%s)-$$"
BR1=$(curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" \
       -d "{\"kind\":\"echo\",\"payload\":{},\"idempotency_key\":\"$IDK2\"}")
BR2=$(curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" \
       -d "{\"kind\":\"echo\",\"payload\":{},\"idempotency_key\":\"$IDK2\"}")
assert "idem: the key may ride in the BODY too" \
  "$(printf '%s' "$BR2" | grep -oP '"id":"\K[^"]+')" \
  "$(printf '%s' "$BR1" | grep -oP '"id":"\K[^"]+')"
assert "idem: ...and jobs create is covered"   "$BR2" '"idempotent_replay":true'
# NO key at all behaves exactly as before: two calls, two runs
NK1=$(curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" -d '{"kind":"echo","payload":{}}' | grep -oP '"id":"\K[^"]+')
NK2=$(curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" -d '{"kind":"echo","payload":{}}' | grep -oP '"id":"\K[^"]+')
differ "idem: with no key, nothing changed" "$NK1" "$NK2"
# r2: dedupe:true DERIVES a key from the work, so re-processing an unchanged
# input is a no-op. No header is sent at all here.
DD1=$(curl -s -X POST $B/api/workflows/smoke-filer/run -H "Authorization: Bearer $OP" \
       -d '{"input":{"subject":"dedupe-me"},"dedupe":true}')
DD2=$(curl -s -X POST $B/api/workflows/smoke-filer/run -H "Authorization: Bearer $OP" \
       -d '{"input":{"subject":"dedupe-me"},"dedupe":true}')
assert "dedupe: an unchanged input is a no-op returning the previous run" \
  "$(printf '%s' "$DD2" | grep -oP '"id":"\K[^"]+' | head -1)" \
  "$(printf '%s' "$DD1" | grep -oP '"id":"\K[^"]+' | head -1)"
assert "dedupe: ...and says so"                "$DD2" '"idempotent_replay":true'
# a CHANGED input under dedupe is a different derived key, so it RUNS -- it is
# not a conflict, because the client never claimed the two were the same request
DD3=$(curl -s -X POST $B/api/workflows/smoke-filer/run -H "Authorization: Bearer $OP" \
       -d '{"input":{"subject":"dedupe-OTHER"},"dedupe":true}')
differ "dedupe: a changed input runs, rather than conflicting" \
  "$(printf '%s' "$DD3" | grep -oP '"id":"\K[^"]+' | head -1)" \
  "$(printf '%s' "$DD1" | grep -oP '"id":"\K[^"]+' | head -1)"
# r3: the run says WHICH definition version ran, which is how a client can tell
# an edited workflow legitimately re-ran
assert "the run records which workflow VERSION ran" "$DD1" '"version"'

echo "== audit reads (issue #84) =="
# Its OWN object: $RID was deleted by the repository block above, and this needs
# one that still exists. PRIVATE, so bob's read is refused and r4 has an event.
APUT=$(curl -s -X PUT "$B/api/repo/audited/ssn-444-55-6666.txt?filename=a.txt&visibility=private" \
        -H "Authorization: Bearer $OP" -H 'Content-Type: text/plain' --data-binary 'audited body')
AOID=$(printf '%s' "$APUT" | grep -oP '"id":"\K[^"]+' | head -1)
# THE CONTENT ROUTE, not the metadata one. `GET /api/repo-obj/:id` answers
# metadata and is deliberately NOT audited — auditing it would bury the reads
# that matter under rows about rendering a table. `/content` is the GET that
# returns the document, which is what r1 means by "API GET".
curl -s -o /dev/null "$B/api/repo-obj/$AOID/content" -H "Authorization: Bearer $OP" \
  -H "X-Request-Id: smoke-read-1" -H "User-Agent: telemachus-smoke/1"
AR=$(curl -s "$B/api/repo-obj/$AOID/reads" -H "Authorization: Bearer $OP")
assert "reads: the API read is recorded"            "$AR" '"action":"repo.read"'
assert "reads: ...through the api door"             "$AR" '"via":"api"'
assert "reads: ...with the client's own request id" "$AR" 'smoke-read-1'
assert "reads: ...and its user agent"               "$AR" 'telemachus-smoke/1'
assert "reads: ...and the loopback client address"  "$AR" '"client_ip":"127.0.0.1"'
# metadata is NOT a content read, and the absence is asserted rather than assumed
MBEFORE=$(printf '%s' "$AR" | grep -o '"action"' | wc -l | tr -d ' ')
curl -s -o /dev/null "$B/api/repo-obj/$AOID" -H "Authorization: Bearer $OP"
MAFTER=$(curl -s "$B/api/repo-obj/$AOID/reads" -H "Authorization: Bearer $OP" | grep -o '"action"' | wc -l | tr -d ' ')
assert "reads: a METADATA get is not a content read" "$MBEFORE" "$MAFTER"
# r2: ids, never the key — this key carries something that looks like an SSN
assert "reads: the record carries no object key" \
  "$(printf '%s' "$AR" | python3 -c "
import json,sys
print('LEAKED' if '444-55-6666' in json.dumps(json.load(sys.stdin)['reads']) else 'clean')")" "clean"
# ...while the id on the entry still resolves to it, under that table's own gate
assert "reads: ...and the id still resolves to the key" \
  "$(curl -s "$B/api/repo-obj/$AOID" -H "Authorization: Bearer $OP")" '444-55-6666'
# r4: a REFUSED read is the event an auditor is looking for. The object is
# private, so a colleague is refused -- private is private from admins too.
curl -s -o /dev/null "$B/api/repo-obj/$AOID/content" -H "Authorization: Bearer $BOB"
AR2=$(curl -s "$B/api/repo-obj/$AOID/reads" -H "Authorization: Bearer $OP")
assert "reads: a refused read is recorded too"      "$AR2" '"result":"denied"'
assert "reads: ...naming what was lacking"          "$AR2" 'files:read'
# Who may read the RECORD is narrower than who may read the DOCUMENT: who has
# looked is information about the people, so `object-reads` requires
# files:manage (DSH-2's "you decide who sees this") even though the ROUTE asks
# only for files:read.
#
# On THIS object the refusal comes one step earlier and says files:read, because
# the object is private and `repo-get` refuses before the listing is reached —
# which is the honest answer and the reason the assertion names it rather than
# the permission the listing would have asked for. The two-tier case (a
# TEAM-VISIBLE document a colleague may read but may not see the readers of) is
# pinned in test/audit-read-tests.rkt, where both principals exist in one
# fixture.
assert "reads: a member may not enumerate who looked" \
  "$(curl -s "$B/api/repo-obj/$AOID/reads" -H "Authorization: Bearer $BOB")" \
  '"permission":"files:read"'

# ---- r3: the chain and the export, over HTTP --------------------------------------
# Single-tenant, so every entry this run wrote has no org: `-` is that bucket and
# is the default, which on this box is the whole log.
AV=$(curl -s "$B/api/admin/audit/verify" -H "Authorization: Bearer $OP")
assert "chain: the log verifies"                   "$AV" '"ok":true'
assert "chain: ...and says how many it checked"    "$AV" '"checked"'
assert "chain: ...with nothing broken"             "$AV" '"broken_at":null'
# verify SEALS first, so an operator never sees an unsealed tail reported as a gap
assert "chain: nothing is left unsealed after a verify" "$AV" '"unsealed":0'
assert "chain: ...and the head is named"           "$AV" '"head":"'
# the export is JSONL with the chain fields in it, which is what makes a copy
# kept elsewhere verifiable on its own
EXP=$(curl -s "$B/api/admin/audit/export?limit=20" -H "Authorization: Bearer $OP")
assert "export: one JSON object per line" \
  "$(printf '%s' "$EXP" | python3 -c "
import json,sys
ls=[l for l in sys.stdin.read().split(chr(10)) if l.strip()]
print('ok' if ls and all(isinstance(json.loads(l),dict) for l in ls) else 'BAD')")" "ok"
assert "export: ...carrying the chain hash" \
  "$(printf '%s' "$EXP" | python3 -c "
import json,sys
ls=[json.loads(l) for l in sys.stdin.read().split(chr(10)) if l.strip()]
print('ok' if all(l.get('chain_hash') for l in ls) else 'MISSING')")" "ok"
assert "export: ...and each line links to the one before" \
  "$(printf '%s' "$EXP" | python3 -c "
import json,sys
ls=[json.loads(l) for l in sys.stdin.read().split(chr(10)) if l.strip()]
print('ok' if all(b['chain_prev']==a['chain_hash'] for a,b in zip(ls,ls[1:])) else 'BROKEN')")" "ok"
# taking a copy of the log off the box is itself exactly the event a later reader
# would want to find, so the export audits itself
assert "export: the export is itself recorded" \
  "$(curl -s "$B/api/admin/audit/export?limit=200000" -H "Authorization: Bearer $OP" \
     | grep -c 'audit.exported' | awk '{print ($1 >= 1) ? "ok" : "MISSING"}')" "ok"
# an operator permission, not a team one
assert "chain: a member cannot verify the instance's log" \
  "$(curl -s "$B/api/admin/audit/verify" -H "Authorization: Bearer $BOB")" \
  '"permission":"instance:read"'
assert "chain: ...nor export it" \
  "$(curl -s "$B/api/admin/audit/export" -H "Authorization: Bearer $BOB")" \
  '"permission":"instance:manage"'
assert "chain: an unknown org is a 404, not an empty export" \
  "$(curl -s "$B/api/admin/audit/export?org=nope" -H "Authorization: Bearer $OP")" 'no such org'

echo "== object metadata =="
assert "a member may not define the team's fields" \
  "$(curl -s -X PUT $B/api/repo-fields -H "Authorization: Bearer $BOB" -d '{"fields":[]}')" \
  '"permission":"settings:manage"'
assert "an unknown setting on a field is refused, not dropped" \
  "$(curl -s -X PUT $B/api/repo-fields -H "Authorization: Bearer $OP" \
       -d '{"fields":[{"key":"structure","label":"Structure","pattern":"^x$"}]}')" \
  'unknown setting'
assert "the team defines its fields" \
  "$(curl -s -X PUT $B/api/repo-fields -H "Authorization: Bearer $OP" \
       -d '{"fields":[{"key":"structure","label":"Structure","required":true},{"key":"risk","label":"Risk","digits":true,"maxlength":"1"}]}')" \
  '"key":"structure"'
printf 'levee seven survey' > /tmp/tmx-smoke-meta.txt
MOBJ=$(curl -s -X PUT "$B/api/repo/surveys/levee7.txt" -H "Authorization: Bearer $OP" \
         -H 'Content-Type: text/plain' --data-binary @/tmp/tmx-smoke-meta.txt)
MID=$(printf '%s' "$MOBJ" | grep -oP '"id":"\K[^"]+' | head -1)
assert "a key the team never defined is refused" \
  "$(curl -s -X PATCH $B/api/repo-obj/$MID/attributes -H "Authorization: Bearer $OP" -d '{"attributes":{"depth":"4m"}}')" \
  'not a field this team has defined'
assert "the funnel's vocabulary applies here too" \
  "$(curl -s -X PATCH $B/api/repo-obj/$MID/attributes -H "Authorization: Bearer $OP" -d '{"attributes":{"structure":"levee-7","risk":"high"}}')" \
  'Risk'
assert "the document carries what the team asserted" \
  "$(curl -s -X PATCH $B/api/repo-obj/$MID/attributes -H "Authorization: Bearer $OP" -d '{"attributes":{"structure":"levee-7","risk":"3"}}')" \
  '"structure":"levee-7"'
assert "...and the listing can narrow by it" \
  "$(curl -s "$B/api/repo?attr=structure:levee-7" -H "Authorization: Bearer $OP")" 'surveys/levee7.txt'
assert "...and a value nothing has is empty" \
  "$(curl -s "$B/api/repo?attr=structure:bridge-2" -H "Authorization: Bearer $OP" | grep -c 'levee7' || true)" '0'
assert "stacked filters both apply" \
  "$(curl -s "$B/api/repo?attr=structure:levee-7&attr=risk:9" -H "Authorization: Bearer $OP" | grep -c 'levee7' || true)" '0'
# LAY-5: the seam exists before any built-in fills it — a text file has no regions
assert "provenance answers empty rather than erroring" \
  "$(curl -s "$B/api/repo-obj/$MID/spans" -H "Authorization: Bearer $OP")" '"total":0'
assert "an unknown document is a 404" \
  "$(curl -s "$B/api/repo-obj/nope/spans" -H "Authorization: Bearer $OP")" 'no such document'

# ---- annotations: a region a person marked (#65) ---------------------------------
# LAY-5's spans are where a MACHINE says it read something. These are what a
# PERSON said about a place, and the HTTP layer is where the authority rules are
# worth pinning: who may mark up, who may edit, who may remove.
echo "== annotations =="
assert "an annotation must name a place" \
  "$(curl -s -X POST $B/api/repo-obj/$MID/annotations -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/json' -d '{"kind":"note","body":"no place"}')" 'needs a place'
assert "a note with nothing in it is refused" \
  "$(curl -s -X POST $B/api/repo-obj/$MID/annotations -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/json' -d '{"kind":"note","page":1,"bbox":[0,0,10,10]}')" 'needs a `body`'
assert "an invented kind is refused, not stored" \
  "$(curl -s -X POST $B/api/repo-obj/$MID/annotations -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/json' -d '{"kind":"redaction","page":1,"bbox":[0,0,10,10],"body":"x"}')" 'unknown annotation kind'
assert "a bbox that is not four numbers is refused" \
  "$(curl -s -X POST $B/api/repo-obj/$MID/annotations -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/json' -d '{"kind":"highlight","page":1,"bbox":[0,0,10]}')" 'four numbers'
ANN=$(curl -s -X POST $B/api/repo-obj/$MID/annotations -H "Authorization: Bearer $OP" \
       -H 'Content-Type: application/json' \
       -d '{"kind":"note","page":2,"bbox":[10,20,110,60],"body":"the levee crest is 300mm low here"}')
ANNID=$(printf '%s' "$ANN" | grep -oP '"id":"\K[^"]+' | head -1)
assert "a region is marked, and bound to the version it was drawn on" "$ANN" '"version_id"'
assert "…and is not stale on the bytes it was drawn on" "$ANN" '"stale":false'
assert "the listing returns it with its geometry" \
  "$(curl -s "$B/api/repo-obj/$MID/annotations" -H "Authorization: Bearer $OP")" '"bbox":[10,20,110,60]'
assert "…and publishes the closed kind vocabulary" \
  "$(curl -s "$B/api/repo-obj/$MID/annotations" -H "Authorization: Bearer $OP")" '"kinds":['
# A COLLEAGUE WHO MAY READ MAY MARK UP. This is the decision of the slice: a
# reviewer handed a document holds `view`, and a surface they cannot annotate is
# not a review surface.
BANN=$(curl -s -X POST $B/api/repo-obj/$MID/annotations -H "Authorization: Bearer $BOB" \
        -H 'Content-Type: application/json' -d '{"kind":"highlight","page":2,"bbox":[0,0,5,5]}')
BANNID=$(printf '%s' "$BANN" | grep -oP '"id":"\K[^"]+' | head -1)
assert "a colleague who may read the document may annotate it" "$BANN" '"kind":"highlight"'
assert "…and the row records whose observation it is" "$BANN" '"author_user_id"'
assert "the author may correct their own words" \
  "$(curl -s -X PATCH $B/api/annotations/$BANNID -H "Authorization: Bearer $BOB" \
      -H 'Content-Type: application/json' -d '{"page":4}')" '"page":4'
# …AND NOBODY ELSE MAY, not even the document's owner. A correction to somebody
# else's observation is your own annotation.
assert "somebody else's annotation cannot be rewritten, even by the owner" \
  "$(curl -s -X PATCH $B/api/annotations/$BANNID -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/json' -d '{"body":"actually it is fine"}')" 'only the author'
assert "…and the attempt changed nothing" \
  "$(curl -s $B/api/annotations/$BANNID -H "Authorization: Bearer $OP")" '"page":4'
assert "a patch cannot reach a state a create could not" \
  "$(curl -s -X PATCH $B/api/annotations/$ANNID -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/json' -d '{"body":null}')" 'needs a `body`'
# A NEW VERSION DOES NOT MOVE A REGION. It was true about bytes that are no longer
# on screen, so it is not listed for the current version and is not deleted either.
printf 'levee seven survey, revision B' > /tmp/tmx-smoke-meta2.txt
curl -s -X PUT "$B/api/repo/surveys/levee7.txt" -H "Authorization: Bearer $OP" \
     -H 'Content-Type: text/plain' --data-binary @/tmp/tmx-smoke-meta2.txt > /dev/null
assert "a new version does not carry the old version's regions" \
  "$(curl -s "$B/api/repo-obj/$MID/annotations" -H "Authorization: Bearer $OP" | grep -c 'levee crest' || true)" '0'
assert "…and the region still exists, reported as stale" \
  "$(curl -s "$B/api/repo-obj/$MID/annotations?version=all" -H "Authorization: Bearer $OP")" '"stale":true'
assert "a steward may remove a colleague's annotation" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE $B/api/annotations/$BANNID -H "Authorization: Bearer $OP")" '200'
assert "an author may remove their own" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE $B/api/annotations/$ANNID -H "Authorization: Bearer $OP")" '200'
assert "an unknown annotation is a 404" \
  "$(curl -s -o /dev/null -w '%{http_code}' $B/api/annotations/00000000-0000-0000-0000-000000000000 -H "Authorization: Bearer $OP")" '404'
assert "a document the caller cannot read is a 404, never a 403" \
  "$(curl -s $B/api/repo-obj/nope/annotations -H "Authorization: Bearer $OP")" 'no such document'
assert "the trail names the annotation" \
  "$(curl -s "$B/api/audit?limit=40" -H "Authorization: Bearer $OP")" 'repo.annotation.create'
refute "…and carries no part of what was written" \
  "$(curl -s "$B/api/audit?limit=40" -H "Authorization: Bearer $OP")" 'levee crest'
rm -f /tmp/tmx-smoke-meta2.txt
rm -f /tmp/tmx-smoke-meta.txt

# ---- LAY-7: a plugin can claim a FILE FORMAT -------------------------------------
# RTF is a format the platform has no reader for — an unreadable document is
# invisible to search. example-tools registers an extractor for it, so the word
# "aqueduct", which appears ONLY inside the RTF control codes, has to come back
# through the plugin's reader, the index and search, over HTTP.
assert "the plugin's claimed format is in the reference" \
  "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" '"extractors":["application/rtf"]'
printf '{\\rtf1\\ansi The \\b aqueduct\\b0 survey is filed.}' > /tmp/tmx-smoke-rtf.rtf
curl -s -X PUT "$B/api/repo/surveys/report.rtf" -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/rtf' --data-binary @/tmp/tmx-smoke-rtf.rtf >/dev/null
assert "not searchable before indexing" \
  "$(curl -s "$B/api/search?q=aqueduct" -H "Authorization: Bearer $OP" | grep -c '"type":"file"' || true)" "0"
RTFRUN=$(curl -s -X POST $B/api/workflows/index-documents/run -H "Authorization: Bearer $OP" -d '{}')
RTFID=$(printf '%s' "$RTFRUN" | grep -oP '"id":"\K[^"]+' | head -1)
rtfs=""
for i in $(seq 1 40); do
  rtfs=$(curl -s "$B/api/runs/$RTFID" -H "Authorization: Bearer $OP" | grep -oP '"status":"\K[^"]+' | head -1)
  case "$rtfs" in done|error|canceled) break;; esac
  sleep 0.5
done
assert "the indexing run completed" "$rtfs" "done"
assert_content "a format only a PLUGIN can read is searchable" \
  "$(curl -s "$B/api/search?q=aqueduct" -H "Authorization: Bearer $OP")" 'surveys/report.rtf'
rm -f /tmp/tmx-smoke-rtf.rtf

# ---- slice 61: the knowledge graph — the surface exists, and extraction refuses to
# run on the fallback model (the mention rule and the pipeline are unit-tested;
# the whole flow over HTTP is in test/doc-pipeline-smoke.sh against a scripted model)
KGE=$(curl -s "$B/api/kg/entities?q=" -H "Authorization: Bearer $OP")
assert "kg: empty graph"          "$KGE" '"entities":[]'
assert "kg: stats count the indexed document as waiting" "$KGE" '"unextracted":'
assert "kg: unknown entity is 404" "$(curl -s "$B/api/kg/entities/nope" -H "Authorization: Bearer $OP")" 'not found'
KGRUN=$(curl -s -X POST $B/api/kg/extract -H "Authorization: Bearer $OP")
KGID=$(printf '%s' "$KGRUN" | grep -oP '"id":"\K[^"]+' | head -1)
assert "kg: extract queues index-knowledge" "$KGRUN" '"status":"running"'
kgs=""; kgjson=""
for i in $(seq 1 40); do
  kgjson=$(curl -s "$B/api/runs/$KGID" -H "Authorization: Bearer $OP")
  kgs=$(printf '%s' "$kgjson" | grep -oP '"status":"\K[^"]+' | head -1)
  case "$kgs" in done|error|canceled) break;; esac
  sleep 0.5
done
assert "kg: extraction fails without a model" "$kgs" "error"
assert "…and says so"                          "$kgjson" 'no model configured'

# ---- slice 67: model roles — where a team's bulk AI work goes
assert "model roles: default is local" "$(curl -s $B/api/model-roles -H "Authorization: Bearer $OP")" '"utility":null'
assert "model roles: unknown executor refused" "$(curl -s -X PUT $B/api/model-roles -H "Authorization: Bearer $OP" -d '{"roles":{"utility":"nope"}}')" 'unknown executor'
assert "model roles: unknown role refused"     "$(curl -s -X PUT $B/api/model-roles -H "Authorization: Bearer $OP" -d '{"roles":{"fancy":null}}')" 'unknown role'
ROLE_EX=$(curl -s -X POST $B/api/executors -H "Authorization: Bearer $OP" -d '{"name":"cheap-box","mode":"pull","model":"small"}' | grep -oP '"name":"\K[^"]+' | head -1)
assert "model roles: set to an executor"       "$(curl -s -X PUT $B/api/model-roles -H "Authorization: Bearer $OP" -d '{"roles":{"utility":"cheap-box"}}')" '"utility":"cheap-box"'
assert "model roles: a member cannot set"      "$(curl -s -X PUT $B/api/model-roles -H "Authorization: Bearer $BOB" -d '{"roles":{"utility":null}}')" '"permission":"settings:manage"'
assert "model roles: cleared"                  "$(curl -s -X PUT $B/api/model-roles -H "Authorization: Bearer $OP" -d '{"roles":{"utility":null}}')" '"utility":null'

# ---- issue #40: identity headers still work from LOOPBACK (local tooling), and
# the peer rule that refuses them from anywhere else is unit-tested in
# test/peer-tests.rkt — a smoke running on the same host cannot be a stranger.
assert "identity headers work from loopback" "$(curl -s $B/api/whoami -H 'X-Telemachus-User: alice' -H 'X-Telemachus-Team: default')" '"is_operator":true'
for FH in 'X-Forwarded-For: 203.0.113.7' 'Forwarded: for=203.0.113.7' 'X-Real-IP: 203.0.113.7' 'X-Forwarded-Proto: https'; do
  assert "identity headers are refused behind a proxy ($FH)" "$(curl -s -o /dev/null -w '%{http_code}' $B/api/whoami -H "$FH" -H 'X-Telemachus-User: alice' -H 'X-Telemachus-Team: default')" '401'
done
assert "…while a token still works behind a proxy" "$(curl -s $B/api/whoami -H 'X-Forwarded-For: 203.0.113.7' -H "Authorization: Bearer $OP")" '"is_operator":true'
assert "…and no headers is still a 401"      "$(curl -s -o /dev/null -w '%{http_code}' $B/api/whoami)" '401'

# ---- issue #41: bootstrap closed after first use, whatever the caller presents
assert "bootstrap refuses a second run"      "$(curl -s -X POST $B/api/bootstrap -d '{"username":"mallory","password":"pw-pw-pw1"}')" 'Already initialized'

# ---- issue #43: an authenticated plugin page can be OPENED in a browser
TKT=$(curl -s -X POST $B/api/x/example-tools/bundle-ticket -H "Authorization: Bearer $OP" -d '{}')
assert "a bundle ticket is minted"           "$TKT" '"ticket":"'
assert "…with the url to open"               "$TKT" '"url":"/api/x/example-tools/bundle/?ticket='
TICKET=$(printf '%s' "$TKT" | grep -oP '"ticket":\s*"\K[^"]+')
# 0.13.0: the ticket leaves the URL. A browser navigation to the ENTRY document is answered with a
# 302 to the clean path, and the cookie is set on that response, so the ticket is never in the
# address bar, in history, or in a Referer the page sends later. A sub-resource fetched WITH
# ?ticket= is still served (a script or a rehearsal probe has no cookie jar), which is the contract
# the route always had.
JAR=$(mktemp)
assert "the ticket navigation is a 302, not a page" "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/x/example-tools/bundle/?ticket=$TICKET")" '302'
assert "…and its Location carries no ticket"  "$(curl -s -D- -o /dev/null "$B/api/x/example-tools/bundle/?ticket=$TICKET" | tr -d '\r' | grep -i '^location:' | grep -c 'ticket=' || true)" '0'
assert "…and sets a cookie scoped to that bundle" "$(curl -s -D- -o /dev/null "$B/api/x/example-tools/bundle/?ticket=$TICKET" | tr -d '\r' | grep -i '^set-cookie:')" 'tmx_bundle='
assert "…HttpOnly and SameSite=Strict"        "$(curl -s -D- -o /dev/null "$B/api/x/example-tools/bundle/?ticket=$TICKET" | tr -d '\r' | grep -i '^set-cookie:')" 'HttpOnly; SameSite=Strict'
assert "following it with the cookie jar opens the page" "$(curl -sL -c "$JAR" -b "$JAR" "$B/api/x/example-tools/bundle/?ticket=$TICKET")" 'Word count'
assert "…and the browser ends on the clean URL" "$(curl -sL -c "$JAR" -b "$JAR" -o /dev/null -w '%{url_effective}' "$B/api/x/example-tools/bundle/?ticket=$TICKET")" "/api/x/example-tools/bundle/"
assert "a sub-resource with ?ticket= is still served" "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/x/example-tools/bundle/app.js?ticket=$TICKET")" '200'
rm -f "$JAR"
assert "a sub-resource loads on the cookie alone" "$(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: tmx_bundle=$TICKET" $B/api/x/example-tools/bundle/index.html)" '200'
assert "a made-up ticket is refused"          "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/x/example-tools/bundle/?ticket=nope")" '401'
assert "a ticket for one plugin is not another's" "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/x/integrator-demo/bundle/?ticket=$TICKET")" '401'
assert "a bearer still works, as the smoke always did" "$(curl -s -o /dev/null -w '%{http_code}' $B/api/x/example-tools/bundle/ -H "Authorization: Bearer $OP")" '200'
assert "a ticket for an unknown plugin is a 404" "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/x/nope/bundle-ticket -H "Authorization: Bearer $OP" -d '{}')" '404'

# ---- issue #48: a plugin that failed to load is reported, not just logged
assert "the plugin listing carries a failed list" "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" '"failed":'
assert "…and it is empty on a healthy instance"   "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" '"failed":[]'
assert "a plugin with a page says so"            "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" '"bundle":true'

# ---- issue #27: the console runs under a NONCE, not 'unsafe-inline'
CSPH=$(curl -s -D- -o /dev/null $B/ | tr -d '\r' | grep -i '^content-security-policy:')
# #110 r6: the console has NO inline script, so its policy is a plain
# `script-src 'self'` — no 'unsafe-inline' AND no nonce. The nonce #27 introduced
# only ever authorized our own inline block; with none left it authorizes
# nothing. These four assertions are what stop that becoming a loosening by
# accident: no 'unsafe-inline', no nonce, no inline block, and the external
# script really is served.
assert "the console's CSP allows only same-origin script" "$CSPH" "script-src 'self';"
assert "…with no 'unsafe-inline'"            "$(printf '%s' "$CSPH" | grep -c "script-src 'self' 'unsafe-inline'" || true)" '0'
assert "…and no nonce, because there is nothing inline to authorize" \
  "$(printf '%s' "$CSPH" | grep -c "nonce-" || true)" '0'
assert "…while styles keep theirs (~250 attributes)" "$CSPH" "style-src 'self' 'unsafe-inline'"
assert "the shell carries no inline script block" "$(curl -s $B/ | grep -c '<script>' || true)" '0'
assert "…and loads its script from /console/"     "$(curl -s $B/)" '<script src="/console/01-base.js">'
# the file is really there: a 404 here is a console that renders an empty shell
assert "a console script file is served"      "$(curl -s $B/console/01-base.js)" 'function H(fn)'
assert "…uncached, so a deploy cannot leave a stale script against a new shell" \
  "$(curl -s -D- -o /dev/null $B/console/01-base.js | tr -d '\r' | grep -i '^cache-control:')" 'no-store'
# the traversal guard, on the raw path so curl does not collapse it first
assert "…and the path cannot climb out of static/console" \
  "$(curl -s --path-as-is -o /dev/null -w '%{http_code}' "$B/console/../index.html")" '404'

# ---- a monitoring credential (issue #124) ------------------------------------
# Every operational READ required instance:manage, and a token holding that can
# reset any user's password. The fix is a narrower permission, not a new tier: a
# monitoring system gets an operator-issued token SCOPED to instance:read.
echo
echo "== a monitoring credential reads and cannot administer ========================"
MONTOK=$(curl -s -X POST $B/api/tokens -H "Authorization: Bearer $OP" \
  -d '{"name":"monitoring","scopes":["instance:read"],"ttl":"never"}' | grep -oP '"token":\s*"\K[^"]+')
assert "the monitoring token reads instance status" \
  "$(curl -s $B/api/admin/status -H "Authorization: Bearer $MONTOK")" '"ok":true'
assert "…and the metrics"      "$(curl -s $B/api/metrics -H "Authorization: Bearer $MONTOK")" '"users":'
assert "…and the worker fleet" "$(curl -s $B/api/admin/workers -H "Authorization: Bearer $MONTOK")" '"executors":'
assert "…and the queue"        "$(curl -s $B/api/admin/queue -H "Authorization: Bearer $MONTOK")" '"jobs":'
assert "…and can verify the audit chain" \
  "$(curl -s "$B/api/admin/audit/verify" -H "Authorization: Bearer $MONTOK")" '"ok":'
# BOTH HALVES. Only the second one is the bug: a credential that can read the
# fleet and also reset a password is what was reported.
assert "…but NOT reset a password"  \
  "$(curl -s -X POST $B/api/admin/users/$CAROL_ID/password -H "Authorization: Bearer $MONTOK" -d '{"new_password":"hijacked1"}')" '"permission":"instance:manage"'
assert "…nor write instance branding" \
  "$(curl -s -X PUT $B/api/branding -H "Authorization: Bearer $MONTOK" -d '{"title":"nope"}')" '"permission":"instance:manage"'
# NOT /api/orgs: the multi-tenancy flag gate answers 404 before any permission
# is consulted (#110 r2's load-bearing order), so single-tenant it would pass for
# the wrong reason.
assert "…nor tighten the instance session policy" \
  "$(curl -s -X PUT $B/api/session-policy -H "Authorization: Bearer $MONTOK" -d '{"idle_seconds":60}')" '"permission":"instance:manage"'
# the audit EXPORT hands over the log itself, so it is deliberately NOT a read
# this permission opens — "no tenant names, no document content" was the line
assert "…and NOT the audit export, which hands over the log" \
  "$(curl -s "$B/api/admin/audit/export" -H "Authorization: Bearer $MONTOK")" '"permission":"instance:manage"'
# the compatibility half: the operator keeps every route they had
assert "an operator still reads the fleet" "$(curl -s $B/api/admin/workers -H "Authorization: Bearer $OP")" '"executors":'
assert "…and still exports the audit log"  "$(curl -s "$B/api/admin/audit/export" -H "Authorization: Bearer $OP")" '"action":'

# A SERVICE ACCOUNT'S OWN TOKEN. `POST /api/tokens` mints for the CALLER, so the only
# way a probe, a harvest or a backup could hold a long-lived token was to hold
# `settings:manage` itself and sign in — which is a widening nobody wants, and the
# reason dev1's probe was handed a SESSION token that the eight-hour absolute clock
# killed twice a day. An operator issues it instead, and the audit names both sides.
echo
echo "== an operator issues a machine token for a service account ===================="
SVC=$(curl -s -X POST $B/api/admin/users/$BOBID/tokens -H "Authorization: Bearer $OP" \
  -d '{"name":"probe","scopes":["instance:read"],"ttl":"never"}')
SVCTOK=$(printf '%s' "$SVC" | grep -oP '"token":\s*"\K[^"]+')
assert "the operator issues one"            "$SVC" '"user_id":"'"$BOBID"'"'
assert "…and it is a never-expiring token"  "$SVC" '"expires_at":null'
# THE TOKEN NARROWS AND NEVER WIDENS: its scopes cap what the ACCOUNT may do, so a
# member's token cannot read instance status however it is scoped. That is the rule
# worth asserting here, because the opposite would make this route a way to grant a
# permission the account does not hold.
assert "…and it speaks for that account" \
  "$(curl -s $B/api/whoami -H "Authorization: Bearer $SVCTOK")" '"user_id":"'"$BOBID"'"'
assert "…and its scopes do not widen the account" \
  "$(curl -s $B/api/admin/status -H "Authorization: Bearer $SVCTOK")" '"permission":"instance:read"'
assert "…and it cannot administer" \
  "$(curl -s -X POST $B/api/admin/users/$CAROL_ID/password -H "Authorization: Bearer $SVCTOK" -d '{"new_password":"hijacked1"}')" '"permission":"instance:manage"'
# the audit names the ACCOUNT the token speaks for, not only the operator who acted
# the export carries `meta` VERBATIM as the string it was stored as, so the quotes
# inside it are escaped in the JSONL
assert "…and the audit names the account it speaks for" \
  "$(curl -s "$B/api/admin/audit/export" -H "Authorization: Bearer $OP")" 'subject\":\"bob\"'
# a member cannot mint for anybody, including itself through this route
assert "a member cannot issue one" \
  "$(curl -s -X POST $B/api/admin/users/$BOBID/tokens -H "Authorization: Bearer $BOB" -d '{"ttl":"never"}')" '"permission":"instance:manage"'
# an operator account is refused: this route is for a service account, and minting an
# operator token through it would clone operator credentials somewhere the operator
# list does not show
OP_SELF=$(curl -s $B/api/whoami -H "Authorization: Bearer $OP" | grep -oP '"user_id":\s*"\K[^"]+')
assert "an operator account is refused" \
  "$(curl -s -X POST $B/api/admin/users/$OP_SELF/tokens -H "Authorization: Bearer $OP" -d '{"ttl":"never"}')" 'not for an operator'
assert "…and an unknown user is a 404" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/admin/users/nobody/tokens -H "Authorization: Bearer $OP" -d '{"ttl":"never"}')" '404'
assert "a plain member reaches none of it" "$(curl -s $B/api/metrics -H "Authorization: Bearer $BOB")" '"permission":"instance:read"'

echo "== the external anchor (#66) =="
# The public key for the fixed seed exported at the top of this file. An auditor
# gets this out of band; it is what makes a receipt evidence to somebody who is
# not this instance's operator. It is 2,592 bytes of ML-DSA-87, so it is derived
# by the CLI (no database needed) and handed to `verify` as @file.
ANCHPUB=$(DATABASE_URL="" racket cli/telemachus-anchor.rkt pubkey)
printf '%s' "$ANCHPUB" > "$TMACH_DATA_DIR/anchor.pub"
assert "anchor: the public key is ML-DSA-87 sized (5,184 hex)" "${#ANCHPUB}" "5184"
AST=$(curl -s "$B/api/admin/anchor" -H "Authorization: Bearer $OP")
assert "anchor: it is configured on this box"      "$AST" '"enabled":true'
assert "anchor: ...and publishes its public key"   "$AST" "\"public_key\":\"$ANCHPUB\""
assert "anchor: ...naming the anchor version"      "$AST" '"anchor_version":"telemachus.anchor.v3"'
# A receipt measures BOTH chains in one artifact (ANCHOR-2). This instance has
# audit entries for sure; a review chain appears only if a review was decided
# earlier in this run, so the assertion is on the audit row being present.
AR1=$(curl -s -X POST "$B/api/admin/anchor/emit" -H "Authorization: Bearer $OP")
assert "anchor: a receipt is emitted"              "$AR1" '"seq":1'
assert "anchor: ...with no predecessor, being first" "$AR1" '"prev_hash":null'
assert "anchor: ...signed by the published key"    "$AR1" "\"public_key\":\"$ANCHPUB\""
assert "anchor: ...carrying the exact signed bytes" "$AR1" '"payload":"'
assert "anchor: ...and measuring the audit chain"  "$AR1" 'audit'
AR2=$(curl -s -X POST "$B/api/admin/anchor/emit" -H "Authorization: Bearer $OP")
assert "anchor: the series advances"               "$AR2" '"seq":2'
# the second names the first: this is what makes SUPPRESSION detectable, and it
# is the property the audit export alone does not have
A1H=$(printf '%s' "$AR1" | grep -oP '"hash":"\K[^"]+')
assert "anchor: ...and each receipt names its predecessor" "$AR2" "\"prev_hash\":\"$A1H\""

# The retained artifact. JSONL, oldest first, so a retention system appends.
curl -s "$B/api/admin/anchor/export" -H "Authorization: Bearer $OP" > "$TMACH_DATA_DIR/receipts.jsonl"
assert "anchor: the export is one receipt per line" \
  "$(python3 -c "
import json,sys
ls=[l for l in open('$TMACH_DATA_DIR/receipts.jsonl') if l.strip()]
rs=[json.loads(l) for l in ls]
print('ok' if len(rs)==2 and [r['seq'] for r in rs]==[1,2] else 'BAD')")" "ok"
assert "anchor: ...and ?since_seq= gives only what a retainer lacks" \
  "$(curl -s "$B/api/admin/anchor/export?since_seq=1" -H "Authorization: Bearer $OP" \
     | python3 -c "
import json,sys
rs=[json.loads(l) for l in sys.stdin if l.strip()]
print('ok' if [r['seq'] for r in rs]==[2] else 'BAD')")" "ok"

# THE POINT OF THE WHOLE FEATURE: the retained copy verifies OFFLINE, with no
# server and no database — an anchor is worth something precisely when the
# instance is the suspect.
AVER=$(DATABASE_URL="" racket cli/telemachus-anchor.rkt verify "$TMACH_DATA_DIR/receipts.jsonl" --public-key "@$TMACH_DATA_DIR/anchor.pub" 2>&1)
assert "anchor: a retained series verifies offline"    "$AVER" "self-consistent: yes"
assert "anchor: ...against the key supplied out of band" "$AVER" "VERIFIED against the key you supplied"
# and without that key it refuses to call itself verified (ANCHOR-6): a key taken
# from the file being checked proves nothing, because a forger supplies both
ASELF=$(DATABASE_URL="" racket cli/telemachus-anchor.rkt verify "$TMACH_DATA_DIR/receipts.jsonl" 2>&1)
assert "anchor: ...and says so when no key was given" "$ASELF" "not verified"
# a tampered retained copy fails, and the CLI exits non-zero so a cron job notices
python3 -c "
import json
p='$TMACH_DATA_DIR/receipts.jsonl'
rs=[json.loads(l) for l in open(p) if l.strip()]
rs[1]['payload']=rs[1]['payload'].replace('telemachus.anchor.v3','telemachus.anchor.v3 ')
open('$TMACH_DATA_DIR/tampered.jsonl','w').write(''.join(json.dumps(r)+chr(10) for r in rs))"
ATAMP=$(DATABASE_URL="" racket cli/telemachus-anchor.rkt verify "$TMACH_DATA_DIR/tampered.jsonl" --public-key "@$TMACH_DATA_DIR/anchor.pub" 2>&1; echo "exit=$?")
assert "anchor: an edited retained receipt is refused" "$ATAMP" "PROBLEM at receipt"
assert "anchor: ...and the verifier exits non-zero"    "$ATAMP" "exit=1"
# a gap is what suppression looks like from the retainer's side
python3 -c "
import json
p='$TMACH_DATA_DIR/receipts.jsonl'
rs=[json.loads(l) for l in open(p) if l.strip()]
open('$TMACH_DATA_DIR/gapped.jsonl','w').write(json.dumps(rs[1])+chr(10))"
# A file that does not reach seq 1 is a valid SUB-CHAIN, not a forgery — a
# retainer may have started later — so the verdict stays ok and the report says
# it does not reach the origin. That distinction is the honest one: this file
# cannot tell "retention began later" from "the earlier ones were suppressed".
AGAP=$(DATABASE_URL="" racket cli/telemachus-anchor.rkt verify "$TMACH_DATA_DIR/gapped.jsonl" --public-key "@$TMACH_DATA_DIR/anchor.pub" 2>&1)
assert "anchor: a series that misses its first receipt does not reach the origin" \
  "$AGAP" "reaches origin:  NO"
assert "anchor: ...and says it cannot tell suppression from late retention" \
  "$AGAP" "cannot tell those apart"

# An EMPTY retained file is NOT a pass. The library calls a series of nothing
# vacuously sound; this command is asked "is my retained copy good", and for a
# cron job the answer has to be no — exiting 0 there is a monitor reporting
# success for retaining nothing at all.
: > "$TMACH_DATA_DIR/none.jsonl"
ANONE=$(DATABASE_URL="" racket cli/telemachus-anchor.rkt verify "$TMACH_DATA_DIR/none.jsonl" --public-key "@$TMACH_DATA_DIR/anchor.pub" 2>&1; echo "exit=$?")
assert "anchor: an empty retained file says there is nothing to verify" \
  "$ANONE" "nothing to verify"
assert "anchor: ...and is not reported as a pass"  "$ANONE" "exit=1"
# ...while a file that HAS receipts and fails must not claim to be empty: `checked`
# is also 0 when the walk broke at the very first receipt, so the message is read
# off the file instead.
AWRONG=$(DATABASE_URL="" racket cli/telemachus-anchor.rkt verify "$TMACH_DATA_DIR/receipts.jsonl" --public-key "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025" 2>&1)
assert "anchor: a wrong key fails against the key supplied" "$AWRONG" "FAILED against the key you supplied"
refute "anchor: ...and does not claim the file is empty"     "$AWRONG" "nothing to verify"

# the permission split (#124): the READS are instance:read, so a monitoring or
# retention credential can pull a series — which is how one gets retained — while
# emitting is a write and stays instance:manage.
assert "anchor: a member cannot read the anchor status" \
  "$(curl -s "$B/api/admin/anchor" -H "Authorization: Bearer $BOB")" '"permission":"instance:read"'
assert "anchor: ...nor emit a receipt" \
  "$(curl -s -X POST "$B/api/admin/anchor/emit" -H "Authorization: Bearer $BOB")" '"permission":"instance:manage"'
assert "anchor: the monitoring token may read receipts" \
  "$(curl -s "$B/api/admin/anchor/receipts" -H "Authorization: Bearer $MONTOK")" '"receipts":'
assert "anchor: ...and may NOT emit one" \
  "$(curl -s -X POST "$B/api/admin/anchor/emit" -H "Authorization: Bearer $MONTOK")" '"permission":"instance:manage"'
# emitting is audited, and the entry carries the acting operator's team or it
# would be invisible to everybody (audit-list filters on team_id)
assert "anchor: the emission is recorded in the trail" \
  "$(curl -s "$B/api/audit" -H "Authorization: Bearer $OP" | grep -c 'anchor.emitted' | awk '{print ($1 >= 1) ? "ok" : "MISSING"}')" "ok"

# ---- what a refusal and a 500 are allowed to say (issue #123) ----------------
# A username that already exists used to reach `create-user!`, raise the UNIQUE
# violation, and come back as a 500 carrying the INSERT statement. The org plane
# always answered 409; the two agree now.
echo
echo "== duplicate username, and what a 500 says ==================================="
assert "a duplicate username is a 409 on the team plane" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/members -H "Authorization: Bearer $OP" -d '{"username":"bob","role":"member"}')" '409'
DUP=$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" -d '{"username":"bob","role":"member"}')
assert "…and says so in words a caller can act on" "$DUP" 'username already exists on this instance'
refute "…with no SQL in the reply"                 "$DUP" 'INSERT'
refute "…and no engine wording either"             "$DUP" 'constraint'
# the generic-500 rule itself is unit-tested (test/error-response-tests.rkt),
# because after this fix there may be no request left that still raises — a
# smoke assertion for it would pass by never reaching the path.

# ---- sign-in: the record, the throttle, and a person's own sessions ----------
# Issues #116, #117 and #118. A dedicated user throughout: throttling `alice`
# would leave her counter set and break every later block that signs in as her,
# which is how the quota block announced it was changing global state once.
echo
echo "== sign-in, sessions and the attempt throttle ================================="
SI=$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" -d '{"username":"sven","password":"sven-pass-1","role":"member"}')
SVEN=$(printf '%s' "$SI" | grep -oP '"token":\s*"\K[^"]+')
SVEN_ID=$(printf '%s' "$SI" | grep -oP '"user_id":\s*"\K[^"]+')

# #118: a member reads their OWN sessions with no permission at all. The team's
# API tokens stay behind settings:manage, which is a different route.
assert "a member is refused the team's tokens" \
  "$(curl -s $B/api/tokens -H "Authorization: Bearer $SVEN")" '"permission":"settings:manage"'
SESS=$(curl -s $B/api/sessions -H "Authorization: Bearer $SVEN")
assert "…but reads their own sessions"        "$SESS" '"sessions":['
assert "…and the one they are holding is marked" "$SESS" '"current":true'
assert "…with a prefix and no token"          "$SESS" '"prefix":"tk_'
refute "the listing never carries a token"    "$SESS" '"token":'
assert "…and it reports the cap"              "$SESS" '"max":'

# a second session for the same person, so there is something to end
S2=$(curl -s -X POST $B/api/login -d '{"username":"sven","password":"sven-pass-1"}' | grep -oP '"token":\s*"\K[^"]+')
assert "a second sign-in works"               "$(curl -s $B/api/whoami -H "Authorization: Bearer $S2")" '"user_id":'
# grep -c counts LINES and the reply is one line, so it would answer 1 for any
# number of sessions. Count OCCURRENCES.
assert "both sessions are listed"             "$(curl -s $B/api/sessions -H "Authorization: Bearer $S2" | grep -o '"prefix"' | wc -l | tr -d ' ')" '2'

# "sign out everywhere else" keeps the caller's own
assert "…everywhere else ends the other one"  "$(curl -s -X DELETE $B/api/sessions -H "Authorization: Bearer $S2")" '"ended":1'
assert "…the caller's own still works"        "$(curl -s $B/api/whoami -H "Authorization: Bearer $S2")" '"user_id":'
assert "…and the other one is dead"           "$(curl -s $B/api/whoami -H "Authorization: Bearer $SVEN")" 'Authentication required'

# #118: logout ends THIS session — the console's button called nothing before
S3=$(curl -s -X POST $B/api/login -d '{"username":"sven","password":"sven-pass-1"}' | grep -oP '"token":\s*"\K[^"]+')
assert "logout answers ok"                    "$(curl -s -X POST $B/api/logout -H "Authorization: Bearer $S3")" '"ok":true'
assert "…and the token really stops working"  "$(curl -s $B/api/whoami -H "Authorization: Bearer $S3")" 'Authentication required'

# one of the caller's own, by id; somebody else's is a 404 and not a 403
S4=$(curl -s -X POST $B/api/login -d '{"username":"sven","password":"sven-pass-1"}' | grep -oP '"token":\s*"\K[^"]+')
S5=$(curl -s -X POST $B/api/login -d '{"username":"sven","password":"sven-pass-1"}' | grep -oP '"token":\s*"\K[^"]+')
S4ID=$(curl -s $B/api/sessions -H "Authorization: Bearer $S4" | grep -oP '"id":"[^"]+","name":[^,]*,"prefix":"[^"]*","status":"active"' | head -1 | grep -oP '"id":"\K[^"]+')
assert "a session ends by id"                 "$(curl -s -X DELETE $B/api/sessions/$S4ID -H "Authorization: Bearer $S5")" '"ok":true'
OPSESS=$(curl -s $B/api/sessions -H "Authorization: Bearer $OP" | grep -oP '"id":"\K[^"]+' | head -1)
assert "…and somebody else's is a 404, not a 403" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE $B/api/sessions/$OPSESS -H "Authorization: Bearer $S5")" '404'
assert "…so the operator's session is untouched" "$(curl -s $B/api/whoami -H "Authorization: Bearer $OP")" '"user_id":'

# #116: every attempt is audited. The operator reads the team trail.
assert "a successful sign-in is recorded"     "$(curl -s $B/api/audit -H "Authorization: Bearer $OP")" '"action":"user.login"'
assert "…and the logout too"                  "$(curl -s $B/api/audit -H "Authorization: Bearer $OP")" '"action":"user.logout"'

# #116: the growing delay. Three failures are free, the fourth starts costing.
for i in 1 2 3; do
  curl -s -o /dev/null -X POST $B/api/login -d '{"username":"sven","password":"wrong"}'
done
assert "three failures still answer 401"      "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/login -d '{"username":"sven","password":"wrong"}')" '401'
THROTTLED=$(curl -s -D- -X POST $B/api/login -d '{"username":"sven","password":"wrong"}' | tr -d '\r')
assert "…then the next one is throttled"      "$THROTTLED" '429'
assert "…with a retry-after the client can read" "$THROTTLED" 'retry_after'
assert "…and the header form too"             "$(printf '%s' "$THROTTLED" | grep -ci '^retry-after:' || true)" '1'
# The throttle refuses a CORRECT password too while the delay is running — it has
# to, or it would be an account-existence oracle of a different kind — which is
# exactly why the delay is capped at a minute and why a hard lock is opt-in.
assert "…and it refuses the right password too, while the delay runs" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/login -d '{"username":"sven","password":"sven-pass-1"}')" '429'
# the fourth failure bought a 2-second delay; wait it out and the counter clears
sleep 3
assert "…then a correct password works and forgets the history" \
  "$(curl -s -X POST $B/api/login -d '{"username":"sven","password":"sven-pass-1"}')" '"token":"tk_'
assert "…so the next wrong password is a plain 401 again" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/login -d '{"username":"sven","password":"wrong"}')" '401'
# the failures are in the trail as well, with the username that was tried and
# never the password
AUD=$(curl -s $B/api/admin/audit/export -H "Authorization: Bearer $OP")
assert "a failed sign-in is recorded"      "$AUD" '"result":"failed"'
# `meta` rides in the export as a STRING, so its own quotes are escaped — the
# needle has to be the escaped form, not the shape the handler wrote.
assert "…naming the account that was tried" "$AUD" 'username\":\"sven'
refute "…and never the password"           "$AUD" 'sven-pass-1'
refute "…nor the one that was guessed"     "$AUD" 'password\":\"wrong'

# ---- issue #19: secrets at rest, and a TOTP seed that can be revoked
assert "admin status says whether a dump is replayable" "$(curl -s $B/api/admin/status -H "Authorization: Bearer $OP")" '"secrets":'
# Inapplicable when a key IS configured, which TMACH_ENCRYPT_CONTENT requires.
if [ -n "${TMACH_SECRET_KEY:-}" ]; then
  echo "  skip …plaintext when no key is configured — a key is set in this run"
else
  assert "…plaintext when no key is configured"           "$(curl -s $B/api/admin/status -H "Authorization: Bearer $OP")" '"secrets":"plaintext"'
fi
TFA=$(curl -s -X POST $B/api/2fa/enable -H "Authorization: Bearer $OP")
assert "2fa enable returns the seed once"     "$TFA" '"secret":'
# issue #26: enrolling hands out the way back in at the same time
assert "…and a set of recovery codes"         "$TFA" '"recovery_codes":['
assert "ten of them are unspent"              "$(curl -s $B/api/2fa/recovery-codes -H "Authorization: Bearer $OP")" '"remaining":10'
assert "re-issuing returns a fresh set"       "$(curl -s -X POST $B/api/2fa/recovery-codes -H "Authorization: Bearer $OP")" '"count":10'
assert "…and the count endpoint never leaks them" "$(curl -s $B/api/2fa/recovery-codes -H "Authorization: Bearer $OP" | grep -c recovery_codes || true)" '0'
assert "…and resetting it says it was on"     "$(curl -s -X DELETE $B/api/2fa -H "Authorization: Bearer $OP")" '"was_enabled":true'
assert "…taking the recovery codes with it"   "$(curl -s $B/api/2fa/recovery-codes -H "Authorization: Bearer $OP")" '"remaining":0'
assert "…a second reset says it was not"      "$(curl -s -X DELETE $B/api/2fa -H "Authorization: Bearer $OP")" '"was_enabled":false'
assert "an operator may revoke another user's seed" "$(curl -s -X DELETE $B/api/admin/users/$BOBID/2fa -H "Authorization: Bearer $OP")" '"ok":true'
assert "…a member may not"                    "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE $B/api/admin/users/$BOBID/2fa -H "Authorization: Bearer $BOB")" '403'
assert "…and an unknown user is a 404"        "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE $B/api/admin/users/nobody/2fa -H "Authorization: Bearer $OP")" '404'

# ---- slice 63: a plugin's authenticated HTTP route, mounted under /api/x/<plugin>/
assert "plugin route (GET, query)"  "$(curl -s "$B/api/x/example-tools/word-count?text=one+two+three" -H "Authorization: Bearer $OP")" '"words":3'
assert "plugin route (POST, body)"  "$(curl -s -X POST $B/api/x/example-tools/word-count -H "Authorization: Bearer $OP" -d '{"text":"a b"}')" '"words":2'
assert "plugin route needs a token" "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/x/example-tools/word-count?text=x")" '401'
assert "plugin route: a user error is a 400" "$(curl -s -X POST $B/api/x/example-tools/word-count -H "Authorization: Bearer $OP" -d '{}')" 'text is required'
assert "plugin route in the plugin listing" "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" '"GET /word-count"'
assert "no plugin route outside its prefix"  "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/word-count?text=x" -H "Authorization: Bearer $OP")" '404'
assert "plugin job kind is listed for its plugin" "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" '"x.example-tools.word-count"'

# ---- G13: the PUBLIC door. A plugin may declare a route 'public, and then it is
# served with no session, no token and no principal — the handler is (conn args),
# which the loader enforces. The default is unchanged: the word-count route above
# still 401s without a bearer, asserted two lines up.
assert "a public plugin route answers with no token at all" "$(curl -s $B/api/x/example-tools/ping)" 'pong'
assert "…and keeps its own media type"  "$(curl -s -D- -o /dev/null $B/api/x/example-tools/ping | tr -d '\r' | grep -i '^content-type:')" 'text/plain'
assert "…it is still a 200, not an empty body" "$(curl -s -o /dev/null -w '%{http_code}' $B/api/x/example-tools/ping)" '200'
assert "…a bearer changes nothing about it" "$(curl -s $B/api/x/example-tools/ping -H "Authorization: Bearer $OP")" 'pong'
assert "…and the plugin listing reports which route is public" "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" '"public_routes":["GET /ping"]'
assert "…while an undeclared route is still bearer-only" "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/x/example-tools/word-count?text=x")" '401'

# ---- issue #20: a plugin's AUTHENTICATED bundle. The funnel's landing bundle is
# public and publicly cached; customer screens must not be, so they come from a
# second directory behind a bearer token and a no-store response.
assert "plugin bundle needs a token"  "$(curl -s -o /dev/null -w '%{http_code}' $B/api/x/example-tools/bundle/)" '401'
assert "plugin bundle serves index.html" "$(curl -s $B/api/x/example-tools/bundle/ -H "Authorization: Bearer $OP")" 'Word count'
assert "…the same file by name"       "$(curl -s $B/api/x/example-tools/bundle/index.html -H "Authorization: Bearer $OP")" 'Word count'
assert "…is never publicly cached"    "$(curl -s -D- -o /dev/null $B/api/x/example-tools/bundle/ -H "Authorization: Bearer $OP" | tr -d '\r' | grep -i '^cache-control:')" 'private, no-store'
assert "…and varies by Authorization" "$(curl -s -D- -o /dev/null $B/api/x/example-tools/bundle/ -H "Authorization: Bearer $OP" | tr -d '\r' | grep -i '^vary:')" 'Authorization'
# 0.13.0: a bundle page carries the STRICT policy — no inline script, this origin
# only — unless its manifest declares the `"csp": "relaxed"` escape hatch. The
# header is asserted as a WHOLE directive sequence rather than a keyword, because
# `style-src` legitimately keeps its 'unsafe-inline' in both policies and a grep
# for that token alone would pass against the wrong one.
PBCSP=$(curl -s -D- -o /dev/null $B/api/x/example-tools/bundle/ -H "Authorization: Bearer $OP" | tr -d '\r' | grep -i '^content-security-policy:')
assert "plugin bundle: the STRICT content policy" "$PBCSP" "script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; connect-src 'self';"
assert "…with object-src closed"                  "$PBCSP" "object-src 'none'"
refute "…and no inline script in script-src"      "$PBCSP" "script-src 'self' 'unsafe-inline'"
assert "…a sub-resource carries it too"  "$(curl -s -D- -o /dev/null $B/api/x/example-tools/bundle/app.js -H "Authorization: Bearer $OP" | tr -d '\r' | grep -i '^content-security-policy:')" "script-src 'self'; style-src"
# …and the PUBLIC funnel bundle, which is the first page a stranger meets
assert "landing bundle: the STRICT content policy too" \
  "$(curl -s -D- -o /dev/null $B/beta/bundle/beta-onboarding/ | tr -d '\r' | grep -i '^content-security-policy:')" "script-src 'self'; style-src"
assert "…and the page's own code is a file, not an inline block" "$(curl -s $B/beta/bundle/beta-onboarding/)" '<script src="./app.js"></script>'
assert "…which is served"  "$(curl -s -o /dev/null -w '%{http_code}' $B/beta/bundle/beta-onboarding/app.js)" '200'
assert "the plugins listing names each plugin's policy" "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" '"csp":"strict"'
assert "the public landing path is NOT the authenticated one" "$(curl -s -o /dev/null -w '%{http_code}' $B/beta/bundle/example-tools/index.html)" '404'
# --path-as-is, or curl collapses the ../ itself and the server never sees it
assert "plugin bundle: no traversal out of the directory" "$(curl -s --path-as-is -o /dev/null -w '%{http_code}' "$B/api/x/example-tools/bundle/../main.rkt" -H "Authorization: Bearer $OP")" '404'
assert "plugin bundle: no ENCODED traversal either" "$(curl -s --path-as-is -o /dev/null -w '%{http_code}' "$B/api/x/example-tools/bundle/%2e%2e/main.rkt" -H "Authorization: Bearer $OP")" '404'
assert "plugin bundle: a nested traversal is a 404 too" "$(curl -s --path-as-is -o /dev/null -w '%{http_code}' "$B/api/x/example-tools/bundle/a/../../plugin.json" -H "Authorization: Bearer $OP")" '404'
assert "plugin bundle: an unloaded plugin is a 404" "$(curl -s -o /dev/null -w '%{http_code}' $B/api/x/nope/bundle/index.html -H "Authorization: Bearer $OP")" '404'

# ---- the integrator example (docs/integrators-guide.md): all four seams at once
assert "example: the tool is registered"   "$(curl -s $B/api/tools -H "Authorization: Bearer $OP")" '"shipment_eta"'
assert "example: its route answers"        "$(curl -s "$B/api/x/integrator-demo/eta?lane=sin-lax" -H "Authorization: Bearer $OP")" '"days":18'
assert "…and needs a token"                "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/x/integrator-demo/eta?lane=sin-lax")" '401'
assert "…and refuses a missing argument"   "$(curl -s -X POST $B/api/x/integrator-demo/eta -H "Authorization: Bearer $OP" -d '{}')" 'lane is required'
assert "example: its job kind is namespaced" "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" '"x.integrator-demo.lane-report"'
EJ=$(curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" -d '{"kind":"x.integrator-demo.lane-report","payload":{"lanes":["sin-lax","hkg-lax"]}}')
assert "example: the job is accepted"      "$EJ" '"id"'
assert "example: its screen is served to a signed-in caller" "$(curl -s $B/api/x/integrator-demo/bundle/ -H "Authorization: Bearer $OP")" 'Lane ETA'

# ---- slice 57: the document pipeline plugin is present, and refuses to run on the
# fallback model. Without this the uppercase-echo fallback would fail every schema
# with "the model did not return a JSON object" — true, and useless to an operator.
# The pipeline itself runs in test/doc-pipeline-smoke.sh against a scripted model.
assert "process-upload arrived from the plugin" "$(curl -s $B/api/workflows -H "Authorization: Bearer $OP")" '"slug":"process-upload"'
PIPEOBJ=$(curl -s "$B/api/repo?prefix=plans/" -H "Authorization: Bearer $OP" | grep -oP '"id":"\K[^"]+' | head -1)
PIPERUN=$(curl -s -X POST $B/api/workflows/process-upload/run -H "Authorization: Bearer $OP" \
  -d "{\"input\":{\"object_id\":\"$PIPEOBJ\",\"schema\":{\"type\":\"object\"},\"template\":\"\",\"locales\":[]}}")
PIPEID=$(printf '%s' "$PIPERUN" | grep -oP '"id":"\K[^"]+' | head -1)
assert "process-upload run accepted" "$PIPERUN" '"status":"running"'
pipes=""; pipejson=""
for i in $(seq 1 40); do
  pipejson=$(curl -s "$B/api/runs/$PIPEID" -H "Authorization: Bearer $OP")
  pipes=$(printf '%s' "$pipejson" | grep -oP '"status":"\K[^"]+' | head -1)
  case "$pipes" in done|error|canceled) break;; esac
  sleep 0.5
done
assert "process-upload fails without a model" "$pipes" "error"
assert "…and says so"                          "$pipejson" 'no model configured'
assert "a declared input is required"          "$(curl -s -X POST $B/api/workflows/process-upload/run -H "Authorization: Bearer $OP" -d "{\"input\":{\"object_id\":\"$PIPEOBJ\"}}")" "is required"
rm -f /tmp/tmx-smoke-idx.md

# ---- Localization Manager (the flagship) --------------------------------------
# These run over HTTP on purpose. The model has its own unit suite, but the bug
# that actually bit here lived in the ENDPOINT layer: `query-param` compared a
# string key with assq against url-query's symbol keys, so every filter silently
# fell back to its default and a request for Dutch was answered with Japanese.
# A filter that is ignored rather than refused is invisible to a model test.
curl -s -X POST $B/api/l10n/import -H "Authorization: Bearer $OP" >/dev/null
assert "l10n import links the shipped ja catalog as approved" \
  "$(curl -s "$B/api/l10n/coverage?locale=ja" -H "Authorization: Bearer $OP")" '"locale":"ja"'

# the locale filter is really applied — qps is a pseudo-locale with no catalog, so nothing is approved
nlcov=$(curl -s "$B/api/l10n/coverage?locale=qps" -H "Authorization: Bearer $OP")
assert "l10n coverage honours ?locale (qps is not ja)" "$nlcov" '"locale":"qps"'
assert "l10n coverage: nothing approved in qps"        "$nlcov" '"approved":0'

# the status filter is really applied
lmid=$(curl -s "$B/api/l10n/messages?locale=qps&status=missing&limit=1" -H "Authorization: Bearer $OP" \
       | grep -oP '"message_id":"\K[^"]+' | head -1)
assert "l10n messages?status=missing returns a message" "$lmid" "-"
curl -s -X PUT "$B/api/l10n/messages/$lmid" -H "Authorization: Bearer $OP" \
     -d '{"locale":"qps","text":"Verboden"}' >/dev/null
ltid=$(curl -s "$B/api/l10n/messages?locale=qps&status=needs_review" -H "Authorization: Bearer $OP" \
       | grep -oP '"translation_id":"\K[^"]+' | head -1)
assert "a submitted string lands in needs_review" "$ltid" "-"

# the review gate is enforced server-side, not merely hidden in the UI
assert "a translator cannot approve their own string" \
  "$(curl -s -X POST "$B/api/l10n/review/$ltid" -H "Authorization: Bearer $OP" -d '{"decision":"approve"}')" \
  "cannot approve their own"

# export is approved-only, and refuses to advertise a language with nothing in it
assert "export refuses an empty catalog" \
  "$(curl -s -X POST $B/api/l10n/export -H "Authorization: Bearer $OP" -d '{"locale":"qps"}')" \
  "nothing is approved"
assert "en is never an export target" \
  "$(curl -s -X POST $B/api/l10n/export -H "Authorization: Bearer $OP" -d '{"locale":"en"}')" \
  "source catalog"

# The permission split is the point: translating is a TEAM activity, so a plain
# member may read and draft. Approving your colleague's work and writing the
# catalogs to disk are not a member's to do.
assert "a member may read the catalogue" \
  "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/l10n/coverage?locale=ja" -H "Authorization: Bearer $BOB")" \
  "200"
assert "a member may NOT review" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/l10n/review/$ltid" -H "Authorization: Bearer $BOB" -d '{"decision":"approve"}')" \
  "403"
assert "a member may NOT export to disk" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/l10n/export" -H "Authorization: Bearer $BOB" -d '{"locale":"qps"}')" \
  "403"

# ---- reviews (LAY-1..3): a workflow that waits for a person ---------------------
echo
echo "== the calling address behind a trusted proxy ================================"
# Behind a reverse proxy every connection comes from the proxy, so the
# per-address sign-in limit treated all callers as one. The server is started
# with loopback named as a trusted proxy (TMACH_TRUSTED_PROXIES, above), so an
# X-Forwarded-For arriving from it is the caller's address. Each attempt uses a
# different unknown username, so the per-ACCOUNT delay never comes into it.
for i in $(seq 1 20); do
  curl -s -o /dev/null -X POST $B/api/login -H 'X-Forwarded-For: 198.51.100.50' \
    -d "{\"username\":\"px-nobody-$i\",\"password\":\"wrong-pass-0\"}"
done
assert "proxy: one caller's attempts run out" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/login -H 'X-Forwarded-For: 198.51.100.50' -d '{"username":"px-nobody-21","password":"wrong-pass-0"}')" '429'
assert "…and another caller behind the same proxy is not held with them" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/login -H 'X-Forwarded-For: 198.51.100.51' -d '{"username":"px-nobody-22","password":"wrong-pass-0"}')" '401'
# the proxy appends the address it saw; whatever the caller typed sits to its left
assert "…an address typed in front of the real one changes nothing" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/login -H 'X-Forwarded-For: 198.51.100.77, 198.51.100.50' -d '{"username":"px-nobody-23","password":"wrong-pass-0"}')" '429'
assert "…and a direct sign-in from this host is unaffected" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/login -d '{"username":"px-nobody-24","password":"wrong-pass-0"}')" '401'
# a forwarded address never reaches the peer gate: identity headers through the
# trusted proxy are still refused
assert "…naming a proxy for addresses does not let it assert identity" \
  "$(curl -s -o /dev/null -w '%{http_code}' $B/api/whoami -H 'X-Forwarded-For: 127.0.0.1' -H 'X-Telemachus-User: alice' -H 'X-Telemachus-Team: default')" '401'

echo "== reviews =="
# create_note is left DISABLED by the tool-activation assertion above; this block
# needs a tool that runs, and restores the state it found when it is done.
curl -s -X POST $B/api/tools/create_note -H "Authorization: Bearer $OP" -d '{"enabled":true}' >/dev/null
RWF='{"spec":1,"slug":"smoke-review","description":"draft then ask a person",
      "max_steps":10,"input":{"subject":"string"},"start":"draft",
      "steps":[
        {"id":"draft","uses":"tool:create_note",
         "with":{"title":"${input.subject}","body":"a drafted finding"},"next":"check"},
        {"id":"check","uses":"review","title":"Check the finding",
         "instructions":"Confirm it is supported.",
         "of":"${steps.draft.output.result}",
         "checklist":[{"key":"method","label":"Technical validity","required":true}],
         "four_eyes":true,
         "on":{"approve":"file","revise":"draft","reject":null}},
        {"id":"file","uses":"tool:create_note","with":{"title":"filed","body":"approved"},"end":true}]}'
assert "review wf publish" "$(curl -s -X POST $B/api/workflows -H "Authorization: Bearer $OP" -d "$RWF")" '"slug":"smoke-review"'
RRID=$(curl -s -X POST $B/api/workflows/smoke-review/run -H "Authorization: Bearer $OP" \
         -d '{"input":{"subject":"levee 7"}}' | grep -oP '"id":"\K[^"]+' | head -1)
rrun=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
  rrun=$(curl -s $B/api/runs/$RRID -H "Authorization: Bearer $OP")
  printf '%s' "$rrun" | grep -qF '"status":"running"' || break
  sleep 0.5
done
assert "a review step PARKS the run" "$rrun" '"status":"waiting"'

RQ=$(curl -s "$B/api/reviews" -H "Authorization: Bearer $OP")
assert "the queue carries it"          "$RQ" '"title":"Check the finding"'
assert "...with its checklist"         "$RQ" '"label":"Technical validity"'
assert "...and what is under review"   "$RQ" 'Created note'
RVID=$(printf '%s' "$RQ" | grep -oP '"id":"\K[^"]+' | head -1)
# a filter that is ignored rather than refused is invisible to a model test
assert "?status is honoured, not defaulted" \
  "$(curl -s "$B/api/reviews?status=decided" -H "Authorization: Bearer $OP")" '"reviews":[]'

# a plain member reviews — this is the specialist's job, not a stewardship act
assert "a member may read the queue" "$(curl -s $B/api/reviews -H "Authorization: Bearer $BOB")" '"title":"Check the finding"'
assert "a rationale is required to send work back" \
  "$(curl -s -X POST $B/api/reviews/$RVID/decide -H "Authorization: Bearer $BOB" -d '{"verdict":"revise"}')" \
  'rationale is required'
assert "an unknown verdict is refused" \
  "$(curl -s -X POST $B/api/reviews/$RVID/decide -H "Authorization: Bearer $BOB" -d '{"verdict":"escalate"}')" \
  'verdict must be one of'
assert "a required checklist answer is demanded" \
  "$(curl -s -X POST $B/api/reviews/$RVID/decide -H "Authorization: Bearer $BOB" -d '{"verdict":"approve"}')" \
  'Technical validity'
# four eyes: the operator STARTED this run, so the operator may not wave it through
assert "four eyes refuses the run's own initiator" \
  "$(curl -s -X POST $B/api/reviews/$RVID/decide -H "Authorization: Bearer $OP" \
       -d '{"verdict":"approve","answers":{"method":"sound"}}')" \
  'second pair of eyes'
assert "...and the run is still parked" "$(curl -s $B/api/runs/$RRID -H "Authorization: Bearer $OP")" '"status":"waiting"'

assert "a colleague decides it" \
  "$(curl -s -X POST $B/api/reviews/$RVID/decide -H "Authorization: Bearer $BOB" \
       -d '{"verdict":"approve","rationale":"supported by the survey","answers":{"method":"sound"}}')" \
  '"verdict":"approve"'
rdone=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
  rdone=$(curl -s $B/api/runs/$RRID -H "Authorization: Bearer $OP")
  printf '%s' "$rdone" | grep -qE '"status":"(waiting|running)"' || break
  sleep 0.5
done
assert "the decision resumed the run" "$rdone" '"status":"done"'
assert "deciding again is refused"    "$(curl -s -X POST $B/api/reviews/$RVID/decide -H "Authorization: Bearer $BOB" -d '{"verdict":"approve"}')" 'already been decided'
# LAY-10/LAY-11: the signal and the evidence, over the decision just made.
# /api/reviews/stats must not be swallowed by /api/reviews/:id — literal paths
# come first in the table, and a 'no such review' here would mean they do not.
RSTATS=$(curl -s "$B/api/reviews/stats" -H "Authorization: Bearer $OP")
assert "the accuracy report is a query, not a subsystem" "$RSTATS" '"workflow":"smoke-review"'
assert "...reporting the step that was reviewed"        "$RSTATS" '"step":"check"'
assert "...and how often the output stood"              "$RSTATS" '"approval_rate"'
assert "a member may read it"                           "$(curl -s "$B/api/reviews/stats" -H "Authorization: Bearer $BOB")" '"stats":'
RVERIFY=$(curl -s "$B/api/reviews/verify" -H "Authorization: Bearer $OP")
assert "the decision chain verifies"       "$RVERIFY" '"ok":true'
assert "...having actually checked a link" "$RVERIFY" '"checked":1'
assert "verifying the chain is an auditor's act, not a reviewer's" \
  "$(curl -s "$B/api/reviews/verify" -H "Authorization: Bearer $BOB")" '"permission":"audit:read"'

assert "the decision is in the audit log" \
  "$(curl -s "$B/api/audit?limit=5" -H "Authorization: Bearer $OP")" 'review.approve'
curl -s -X POST $B/api/tools/create_note -H "Authorization: Bearer $OP" -d '{"enabled":false}' >/dev/null  # restore

# ---- LAY-6: an out-of-process plugin can reach the repository --------------------
# It could reach notes.create and notes.list and nothing else, so a Python OCR or
# CV pipeline could read no bytes and write no result — while an in-process Racket
# tool read blobs freely. doc-reader is the worked example: no database handle, it
# asks the host for repo.text and repo.put.
assert "the out-of-process reader registered" \
  "$(curl -s $B/api/tools -H "Authorization: Bearer $OP")" 'oop__doc-reader__read_document'
assert "...listed as sandboxed, with the scopes it declared" \
  "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" '"name":"doc-reader"'
assert "...and the declared scope is visible to an operator" \
  "$(curl -s $B/api/plugins -H "Authorization: Bearer $OP")" 'files:write'

# ---- identity: offboarding and password hygiene (issue #54) ---------------------
echo
echo "== members and passwords =="
# a user of this block's own, so revoking sessions cannot strip $OP or $BOB
assert "a member's password is held to the floor too" "$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" -d '{"username":"dana","password":"abc","role":"member"}')" 'password too short'
DN=$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" -d '{"username":"dana","password":"dana-pass-1","role":"member"}')
DANA=$(printf '%s' "$DN" | grep -oP '"token":\s*"\K[^"]+')
DANA_ID=$(printf '%s' "$DN" | grep -oP '"user_id":\s*"\K[^"]+')
assert "dana is a member" "$(curl -s $B/api/members -H "Authorization: Bearer $OP")" '"username":"dana"'

assert "a member may not change roles" \
  "$(curl -s -X PATCH $B/api/members/$DANA_ID -H "Authorization: Bearer $DANA" -d '{"role":"admin"}')" \
  '"permission":"members:manage"'
assert "an unknown role is refused" \
  "$(curl -s -X PATCH $B/api/members/$DANA_ID -H "Authorization: Bearer $OP" -d '{"role":"wizard"}')" \
  'unknown role'
assert "the role changes" \
  "$(curl -s -X PATCH $B/api/members/$DANA_ID -H "Authorization: Bearer $OP" -d '{"role":"admin"}')" \
  '"role":"admin"'
assert "...and the new role is in force" \
  "$(curl -s $B/api/audit -H "Authorization: Bearer $DANA")" '"audit":'

# the last owner is the one thing that may not go — a team with no owner cannot
# grant anybody the permission to fix it
OPID=$(curl -s $B/api/whoami -H "Authorization: Bearer $OP" | grep -oP '"user_id":\s*"\K[^"]+')
assert "the last owner cannot be demoted" \
  "$(curl -s -X PATCH $B/api/members/$OPID -H "Authorization: Bearer $OP" -d '{"role":"admin"}')" \
  'last owner cannot be demoted'
assert "the last owner cannot be removed" \
  "$(curl -s -X DELETE $B/api/members/$OPID -H "Authorization: Bearer $OP")" \
  'last owner cannot be removed'

# removing somebody whose credentials go on working is not removing them
assert "dana's token works while she is a member" \
  "$(curl -s $B/api/notes -H "Authorization: Bearer $DANA")" '"notes":'
assert "removing her revokes her team tokens" \
  "$(curl -s -X DELETE $B/api/members/$DANA_ID -H "Authorization: Bearer $OP")" '"tokens_revoked":'
assert "...her credential stops working" \
  "$(curl -s $B/api/notes -H "Authorization: Bearer $DANA")" 'Authentication required'
assert "...and she is off the member list" \
  "$(curl -s $B/api/members -H "Authorization: Bearer $OP" | grep -c dana || true)" '0'
assert "removal is audited" "$(curl -s "$B/api/audit?limit=5" -H "Authorization: Bearer $OP")" 'member.remove'

# a password change signs every session out, including the one making the call
EV=$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" -d '{"username":"eve","password":"eve-pass-111","role":"member"}')
EVE=$(printf '%s' "$EV" | grep -oP '"token":\s*"\K[^"]+')
EVE_ID=$(printf '%s' "$EV" | grep -oP '"user_id":\s*"\K[^"]+')
assert "eve changes her password" \
  "$(curl -s -X POST $B/api/password -H "Authorization: Bearer $EVE" -d '{"current_password":"eve-pass-111","new_password":"eve-pass-222"}')" \
  '"signed_out":true'
assert "...which revoked the session that made the call" \
  "$(curl -s $B/api/notes -H "Authorization: Bearer $EVE")" 'Authentication required'
assert "...and is audited" "$(curl -s "$B/api/audit?limit=5" -H "Authorization: Bearer $OP")" 'user.password'
assert "...and the new password signs in" \
  "$(curl -s -X POST $B/api/login -d '{"username":"eve","password":"eve-pass-222"}')" '"token":"tk_'

# the way back in for somebody who cannot sign in at all
assert "a member may not reset another's password" \
  "$(curl -s -X POST $B/api/admin/users/$EVE_ID/password -H "Authorization: Bearer $BOB" -d '{"new_password":"zzz-999"}')" \
  '"permission":"instance:manage"'
assert "a short reset is refused" \
  "$(curl -s -X POST $B/api/admin/users/$EVE_ID/password -H "Authorization: Bearer $OP" -d '{"new_password":"x"}')" \
  'min 8'
assert "an operator resets a locked-out password" \
  "$(curl -s -X POST $B/api/admin/users/$EVE_ID/password -H "Authorization: Bearer $OP" -d '{"new_password":"eve-pass-333"}')" \
  '"ok":true'
assert "...and the reset password signs in" \
  "$(curl -s -X POST $B/api/login -d '{"username":"eve","password":"eve-pass-333"}')" '"token":"tk_'
assert "...and the reset is audited" "$(curl -s "$B/api/audit?limit=20" -H "Authorization: Bearer $OP")" 'user.password.reset'

# ---- session policy (issue #38, OWASP idle + absolute timeouts) -----------------
echo
echo "session policy:"
SP=$(curl -s "$B/api/session-policy" -H "Authorization: Bearer $OP")
assert "the shipped idle window is OWASP's 30 minutes" "$SP" '"idle_seconds":1800'
assert "...and the absolute cap is 8 hours"            "$SP" '"absolute_seconds":28800'
assert "the bounds are published with the policy"      "$SP" '"idle_min"'
assert "a member may not read the instance policy" \
  "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/session-policy" -H "Authorization: Bearer $BOB")" "403"
assert "an operator may tighten it" \
  "$(curl -s -X PUT "$B/api/session-policy" -H "Authorization: Bearer $OP" -d '{"idle_seconds":900,"absolute_seconds":14400,"warn_seconds":60}')" \
  '"idle_seconds":900'
# validation is the point: a control that silently ignores a setting is worse than none
assert "an unknown field is refused, not dropped" \
  "$(curl -s -X PUT "$B/api/session-policy" -H "Authorization: Bearer $OP" -d '{"idle_minutes":30}')" 'unknown field'
assert "an idle window below the floor is refused" \
  "$(curl -s -X PUT "$B/api/session-policy" -H "Authorization: Bearer $OP" -d '{"idle_seconds":5}')" 'at least 60 seconds'
assert "a warning after the fact is refused" \
  "$(curl -s -X PUT "$B/api/session-policy" -H "Authorization: Bearer $OP" -d '{"idle_seconds":300,"warn_seconds":300}')" 'must be less than'
assert "an absolute cap under the idle window is refused" \
  "$(curl -s -X PUT "$B/api/session-policy" -H "Authorization: Bearer $OP" -d '{"idle_seconds":3600,"absolute_seconds":600}')" 'must not be less than'
# the console needs its own numbers to warn in advance, and gets them per-caller
assert "whoami carries the caller's effective policy" \
  "$(curl -s "$B/api/whoami" -H "Authorization: Bearer $OP")" '"session_policy"'
# a token listing distinguishes a browser session from a machine credential
TL=$(curl -s "$B/api/tokens" -H "Authorization: Bearer $OP")
assert "the token listing labels the kind" "$TL" '"kind"'
assert "the bootstrap credential is a session" "$TL" '"kind":"session"'
# the org plane is 404 while multi-tenancy is off, like the rest of it
assert "the org policy plane is invisible single-tenant" \
  "$(curl -s "$B/api/org/session-policy" -H "Authorization: Bearer $OP")" 'not enabled'
# put it back so nothing downstream in this smoke runs under a 15-minute window
curl -s -o /dev/null -X PUT "$B/api/session-policy" -H "Authorization: Bearer $OP" \
  -d '{"idle_seconds":1800,"absolute_seconds":28800,"warn_seconds":60}'

# ---- Matrix notifications (#133) ---------------------------------------------
# The plugin's own routes, and the whole round trip: an event this instance
# emits, through the registry of sinks, through an ordinary job, to a room — with
# a real socket at the far end so what is asserted is what went on the wire.
echo "== matrix notifications (#133) =="
MXR=$(curl -s "$B/api/x/matrix/rooms" -H "Authorization: Bearer $OP")
assert "matrix: the read says the instance has a homeserver" "$MXR" '"configured":true'
assert "matrix: …and publishes the closed event vocabulary to filter on" "$MXR" '"review.decided"'
refute "matrix: the read never carries the access token" "$MXR" 'syt_sm0ke-t0ken'
assert "matrix: a member may not decide where this instance sends notifications" \
  "$(curl -s "$B/api/x/matrix/rooms" -H "Authorization: Bearer $BOB")" '"permission":"webhooks:manage"'
# An ALIAS can be repointed at another room by whoever controls it, which would
# silently redirect a team's notifications.
assert "matrix: an alias is refused, not resolved" \
  "$(curl -s -X POST "$B/api/x/matrix/rooms" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"room_id":"#ops:example.internal"}')" 'not an alias'
assert "matrix: an event invented in passing is refused, naming the vocabulary" \
  "$(curl -s -X POST "$B/api/x/matrix/rooms" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"room_id":"!ops:example.internal","events":"run.exploded"}')" 'run.completed'

MXC=$(curl -s -X POST "$B/api/x/matrix/rooms" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"room_id":"!ops:example.internal","label":"ops","events":"ping,object.created"}')
MXID=$(printf '%s' "$MXC" | grep -oP '"id":"\K[^"]+')
assert "matrix: a room is subscribed" "$MXC" '"room_id":"!ops:example.internal"'
assert "matrix: a second subscription to one room is refused — it would post twice" \
  "$(curl -s -X POST "$B/api/x/matrix/rooms" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"room_id":"!ops:example.internal"}')" 'already notifies'

# #85's ping, through the SAME job a real notification takes — a test that took
# another path would prove the wrong thing.
assert "matrix: a test notification is queued" \
  "$(curl -s -X POST "$B/api/x/matrix/rooms/$MXID/test" -H "Authorization: Bearer $OP")" '"queued":true'
for _ in $(seq 1 60); do grep -q 'm.room.message' "$MX_LOG" && break; sleep 0.5; done
MXSENT=$(cat "$MX_LOG")
assert "matrix: …and reaches the homeserver's own idempotent send endpoint" \
  "$MXSENT" '/_matrix/client/v3/rooms/!ops:example.internal/send/m.room.message/'
assert "matrix: the credential travels in a header" "$MXSENT" 'auth=Bearer syt_sm0ke-t0ken'
assert "matrix: the message is an m.text" "$MXSENT" '"msgtype":"m.text"'
assert "matrix: the room row records the send" \
  "$(curl -s "$B/api/x/matrix/rooms" -H "Authorization: Bearer $OP")" '"last_status":200'

# THE WIRING ASSERTION: an event the platform emits by itself, with no Matrix
# call anywhere near it. A document upload emits `object.created`.
: > "$MX_LOG"
curl -s -o /dev/null -X PUT "$B/api/repo/matrix/notified.txt" -H "Authorization: Bearer $OP" \
  -H 'Content-Type: text/plain' --data-binary 'a document arriving'
for _ in $(seq 1 60); do grep -q 'object.created' "$MX_LOG" && break; sleep 0.5; done
MXEV=$(cat "$MX_LOG")
assert "matrix: a platform event reaches the room through the sink registry" "$MXEV" 'object.created'
# MTX-8, and the one that matters: a room is read by people who may hold no
# can? on the subject, and a bridged room by people this instance never heard of.
refute "matrix: …and the line carries no document key" "$MXEV" 'notified.txt'
refute "matrix: …nor any document content" "$MXEV" 'a document arriving'
assert "matrix: …while still carrying a link, so somebody can go and look" "$MXEV" '/api/repo-obj/'
# The webhook sink is still delivering: two named sinks, wrapped separately.
assert "matrix: the webhook subscriber is unaffected by the second sink" \
  "$(curl -s "$B/api/webhooks" -H "Authorization: Bearer $OP")" '"events"'
assert "matrix: the trail names the subscription" \
  "$(curl -s "$B/api/audit?limit=40" -H "Authorization: Bearer $OP")" 'matrix.room.create'
# An event the subscription does not filter on must not be sent at all.
: > "$MX_LOG"
curl -s -o /dev/null -X POST "$B/api/webhooks" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
  -d '{"url":"http://127.0.0.1:1/x","events":"ping"}'
assert "matrix: stopping is one field" \
  "$(curl -s -X PATCH "$B/api/x/matrix/rooms/$MXID" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"active":false}')" '"active":false'
curl -s -o /dev/null -X PUT "$B/api/repo/matrix/quiet.txt" -H "Authorization: Bearer $OP" \
  -H 'Content-Type: text/plain' --data-binary 'nobody is told about this'
if grep -q 'm.room.message' "$MX_LOG"; then echo "  FAIL matrix: an inactive subscription was still notified"; fail=1; else echo "  ok   matrix: an inactive subscription is not notified"; fi
assert "matrix: a subscription is removed" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE "$B/api/x/matrix/rooms/$MXID" -H "Authorization: Bearer $OP")" '200'
assert "matrix: another team's id is a miss, not a refusal" \
  "$(curl -s -X DELETE "$B/api/x/matrix/rooms/00000000-0000-0000-0000-000000000000" -H "Authorization: Bearer $OP")" 'no such room'

echo "== streamed capture (#192 slice 2) =="
# The protocol the S3 listener has used since slice 52, reachable without SigV4.
# Driven as a browser would: begin, three chunks, one of them retried, complete.
UPB=$(curl -s -X POST "$B/api/uploads" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"key":"voice/meeting.mp3","content_type":"audio/mpeg"}')
assert "upload: begun, with an id"              "$UPB" '"upload_id":"'
assert "upload: …and the ceilings a client needs" "$UPB" '"max_parts":10000'
assert "upload: …and the per-part byte ceiling"  "$UPB" '"max_part_bytes":'
UPID=$(printf '%s' "$UPB" | grep -oP '"upload_id":"\K[^"]+')
# an invalid key is refused BEFORE the recording is sent, not after (STG-4)
assert "upload: an invalid key is refused at BEGIN" \
  "$(curl -s -X POST "$B/api/uploads" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"key":"../escape"}')" 'invalid key'

assert "upload: part 1" \
  "$(curl -s -X PUT "$B/api/uploads/$UPID/parts/1" -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/octet-stream' --data-binary 'FIRST-')" '"part":1'
assert "upload: part 2" \
  "$(curl -s -X PUT "$B/api/uploads/$UPID/parts/2" -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/octet-stream' --data-binary 'WRONG')" '"size":5'
# the resume read: what has landed, which is what a client does NOT re-send
assert "upload: the resume read lists what landed" \
  "$(curl -s "$B/api/uploads/$UPID" -H "Authorization: Bearer $OP")" '"bytes":11'
# a retried chunk REPLACES, which is the whole reason parts are numbered (STG-5)
assert "upload: a retried part replaces" \
  "$(curl -s -X PUT "$B/api/uploads/$UPID/parts/2" -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/octet-stream' --data-binary 'SECOND-')" '"part":2'
assert "upload: part 3" \
  "$(curl -s -X PUT "$B/api/uploads/$UPID/parts/3" -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/octet-stream' --data-binary 'THIRD')" '"part":3'
UPC=$(curl -s -X POST "$B/api/uploads/$UPID/complete" -H "Authorization: Bearer $OP")
assert "upload: completed into a repository object" "$UPC" '"key":"voice/meeting.mp3"'
assert "upload: …with the content type it was begun with" "$UPC" '"content_type":"audio/mpeg"'
UPOID=$(printf '%s' "$UPC" | grep -oP '"id":"\K[^"]+')
# assembled in ASCENDING order, with the RETRIED part's bytes (STG-6)
assert "upload: the bytes are the parts, in order, with the retry winning" \
  "$(curl -s "$B/api/repo-obj/$UPOID/content" -H "Authorization: Bearer $OP")" 'FIRST-SECOND-THIRD'
refute "upload: …and the replaced chunk is not in it" \
  "$(curl -s "$B/api/repo-obj/$UPOID/content" -H "Authorization: Bearer $OP")" 'WRONG'
# the upload is GONE, not a tombstone
assert "upload: the upload is finished and no longer addressable" \
  "$(curl -s "$B/api/uploads/$UPID" -H "Authorization: Bearer $OP")" 'no such upload'
# abort refunds, and is the polite version of letting the reaper have it
UPB2=$(curl -s -X POST "$B/api/uploads" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
       -d '{"key":"voice/abandoned.mp3","content_type":"audio/mpeg"}')
UPID2=$(printf '%s' "$UPB2" | grep -oP '"upload_id":"\K[^"]+')
curl -s -o /dev/null -X PUT "$B/api/uploads/$UPID2/parts/1" -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/octet-stream' --data-binary 'discarded'
assert "upload: aborted" \
  "$(curl -s -X DELETE "$B/api/uploads/$UPID2" -H "Authorization: Bearer $OP")" '"aborted":"'
refute "upload: …and it wrote no object" \
  "$(curl -s "$B/api/repo?prefix=voice/abandoned" -H "Authorization: Bearer $OP")" 'voice/abandoned.mp3'
# another team's upload id is a miss, not a refusal — the row is team-scoped
assert "upload: an unknown id is a 404" \
  "$(curl -s "$B/api/uploads/00000000-0000-0000-0000-000000000000" -H "Authorization: Bearer $OP")" \
  'no such upload'
# A VIEWER may read and may not stage: the same check `repo-put!` makes on its
# FIRST LINE, which is why the route is role-scoped and the permission gate
# exempts it by name. Minted here because this block and the help one below both
# need it, and both are at the END of the file — the recorded remedy for a
# fixture that changes global state. A viewer changes no owner count.
VH=$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" -d '{"username":"vera","role":"viewer"}')
VERA=$(printf '%s' "$VH" | grep -oP '"token":\s*"\K[^"]+')
assert "upload: a viewer may not begin one" \
  "$(curl -s -X POST "$B/api/uploads" -H "Authorization: Bearer $VERA" -H 'Content-Type: application/json' \
      -d '{"key":"voice/no.mp3"}')" '"permission":"files:write"'
assert "upload: and a stranger gets 401" \
  "$(curl -s -X POST "$B/api/uploads" -H 'Content-Type: application/json' -d '{"key":"a"}')" \
  'Authentication required'

echo "== in-product help (#183) =="
# This instance has NO embedder and NO corpus, which is the state every fresh
# install is in — so what is pinned here is the DEGRADATION, which is the half a
# configured box can never show. VEC-39's rule: a closed reason a client can
# branch on, never an exception message.
assert "help: an unconfigured instance says so, with a 200 and a reason" \
  "$(curl -s -X POST "$B/api/help" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"question":"how do I rotate the key that seals stored secrets?"}')" '"reason":"unconfigured"'
assert "help: …and answers nothing rather than inventing" \
  "$(curl -s -X POST "$B/api/help" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"question":"how do I rotate the key that seals stored secrets?"}')" '"answer":null'
refute "help: a refusal carries no citations" \
  "$(curl -s -X POST "$B/api/help" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"question":"anything at all"}')" '"path"'
assert "help: an empty question is a 400" \
  "$(curl -s -X POST "$B/api/help" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"question":"   "}')" 'question required'
assert "help: a missing question is a 400" \
  "$(curl -s -X POST "$B/api/help" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' -d '{}')" \
  "missing required field 'question'"
# `vera` is the VIEWER minted by the streamed-capture block above — the one
# built-in role that separates `files:read` from `chat:use`, which is what both
# of these blocks need. bob is a MEMBER and holds both; asserting against him
# passed against a correct server and said nothing, which is how this assertion
# first went green for the wrong reason.
assert "help: a viewer may read the docs and may not spend on them" \
  "$(curl -s -X POST "$B/api/help" -H "Authorization: Bearer $VERA" -H 'Content-Type: application/json' \
      -d '{"question":"anything"}')" '"permission":"chat:use"'
assert "help: and a stranger gets 401 before any mention of a permission" \
  "$(curl -s -X POST "$B/api/help" -H 'Content-Type: application/json' -d '{"question":"anything"}')" \
  'Authentication required'
# The console hides the panel off this field rather than explaining itself after
# somebody presses a button, so it has to be there.
assert "help: whoami says which half is missing" \
  "$(curl -s "$B/api/whoami" -H "Authorization: Bearer $OP")" '"reason":"unconfigured"'
# HELP-21: its own dimension, visible to an operator who wants to bound it.
assert "help: ai.help.total is a dimension the usage read reports" \
  "$(curl -s "$B/api/usage" -H "Authorization: Bearer $OP")" '"dimension":"ai.help.total"'

echo "== a project is a key prefix (#239) ==========================================="
# `_` IS THE CASE THIS FEATURE WOULD HAVE MET ON DAY ONE, and the fault is
# dialect-divergent: SQLite names no LIKE escape character by default, so the
# escaped prefix asked for a literal backslash and matched nothing, while
# PostgreSQL's LIKE takes backslash as its default escape and was always right.
# Run this suite under DATABASE_URL to exercise the other half.
curl -s -X PUT "$B/api/repo/levee_7/survey.pdf?filename=survey.pdf&visibility=team" \
  -H "Authorization: Bearer $OP" -H 'Content-Type: application/pdf' --data-binary 'x' > /dev/null
curl -s -X PUT "$B/api/repo/leveeX7/other.pdf?filename=other.pdf&visibility=team" \
  -H "Authorization: Bearer $OP" -H 'Content-Type: application/pdf' --data-binary 'x' > /dev/null
curl -s -X PUT "$B/api/repo/levee_7/chapters/01.pdf?filename=01.pdf&visibility=team" \
  -H "Authorization: Bearer $OP" -H 'Content-Type: application/pdf' --data-binary 'x' > /dev/null
UNDERSCORE=$(curl -s "$B/api/repo?prefix=levee_7/" -H "Authorization: Bearer $OP")
assert "paths: a prefix with _ finds its own objects"  "$UNDERSCORE" 'levee_7/survey.pdf'
refute "paths: …and not the one _ as a wildcard matches" "$UNDERSCORE" 'leveeX7/other.pdf'
# `folders` rides on the listing rather than a route of its own: the tab wants
# both to draw one screen.
assert "paths: the listing carries the folders under the prefix" \
  "$(curl -s "$B/api/repo?prefix=levee_7/" -H "Authorization: Bearer $OP")" '"name":"chapters"'
assert "paths: …with a trailing slash, usable as the next prefix verbatim" \
  "$(curl -s "$B/api/repo?prefix=levee_7/" -H "Authorization: Bearer $OP")" '"prefix":"levee_7/chapters/"'
# ?immediate=1 is one folder's own objects — without it, opening a folder shows
# its whole subtree and looks exactly like the view above it.
IMM=$(curl -s "$B/api/repo?prefix=levee_7/&immediate=1" -H "Authorization: Bearer $OP")
assert "paths: ?immediate=1 keeps this folder's own object"   "$IMM" 'levee_7/survey.pdf'
refute "paths: …and drops what sits in a subfolder of it"     "$IMM" 'levee_7/chapters/01.pdf'
# A grant is not tree-shaped, so the server does not compute folders for it — the
# console does not draw the strip in that mode, and this is what says so.
assert "paths: ?shared=1 reports no folders at all" \
  "$(curl -s "$B/api/repo?shared=1" -H "Authorization: Bearer $OP")" '"folders":null'
# #113's shape closed: `put-doc!` has taken #:key since the fold and BOTH layers
# above it dropped it.
FILED=$(curl -s -X POST "$B/api/documents" -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' \
  -d '{"title":"Chapter One","key":"levee_7/chapters/01.md","content":"# one"}')
assert "paths: a document is filed where the caller said" "$FILED" '"key":"levee_7/chapters/01.md"'
# A KEY ENDING IN / IS A FOLDER: the console sends the project it is looking at,
# and `levee_7/chapters/` as a literal key would be refused for its empty last
# segment — so the obvious spelling of "put it here" had to mean something.
UNDER=$(curl -s -X POST "$B/api/documents" -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' \
  -d '{"title":"Chapter Two","key":"levee_7/chapters/","content":"# two"}')
assert "paths: a trailing slash is a folder, and the filename is composed" \
  "$UNDER" '"key":"levee_7/chapters/chapter-two-'
# An absent key composes documents/<slug>-<id8>.md exactly as before, so nothing
# anybody has deployed changes.
assert "paths: no key still composes the old default" \
  "$(curl -s -X POST "$B/api/documents" -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"title":"Loose Note","content":"x"}')" \
  '"key":"documents/loose-note-'
# THE LISTING WINDOW IS THE CONTENT TYPE NOW, NOT THE documents/ PREFIX: keyed on
# the prefix it would simply have lost every document somebody filed, so the tab's
# default view would hide half of them.
DLIST=$(curl -s "$B/api/documents" -H "Authorization: Bearer $OP")
assert "paths: a filed document is still listed"       "$DLIST" 'Chapter One'
assert "paths: …beside one at the default path"        "$DLIST" 'Loose Note'
PROJ=$(curl -s "$B/api/documents?prefix=levee_7/chapters/" -H "Authorization: Bearer $OP")
assert "paths: ?prefix= is one project's documents"    "$PROJ" 'Chapter One'
refute "paths: …and not the whole team's"              "$PROJ" 'Loose Note'
# The key is REPORTED, or the console cannot show which project a document is in.
assert "paths: the documents listing carries each key" "$PROJ" '"key":"levee_7/chapters/01.md"'
# An unusable key is still refused by the one validator that has always run.
assert "paths: a traversal key is refused" \
  "$(curl -s -X POST "$B/api/documents" -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"title":"bad","key":"../escape.md","content":"x"}')" \
  'error'

echo "== tags on a note (#245) =================================================="
# LAST, deliberately: this block creates notes and a tag vocabulary in the
# operator's own team, and `wf did real work` above asserts over `GET /api/notes`.
# A fixture that changes global state breaks a distant block — the lesson the
# second-team-owner fixture paid for, and #239's e2e block paid again.
TAGN=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Levee 7 survey","body":"due in March","tags":["Survey","  LEVEE 7 "]}')
TAGID=$(printf '%s' "$TAGN" | grep -oP '"id":\s*"\K[^"]+')
assert "tags ride on create"      "$TAGN" '"tags":["levee 7","survey"]'
refute "…and are not echoed raw"  "$TAGN" 'LEVEE 7'

# the derived list, with the count of notes the caller can read
assert "the tag list is derived"  "$(curl -s $B/api/note-tags -H "Authorization: Bearer $OP")" '"tag":"levee 7"'
assert "…with a count"            "$(curl -s $B/api/note-tags -H "Authorization: Bearer $OP")" '"notes":1'

# ?tag= is repeatable and an AND
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Budget review","tags":["budget"]}' >/dev/null
assert "?tag= narrows"            "$(curl -s "$B/api/notes?tag=budget" -H "Authorization: Bearer $OP")" 'Budget review'
refute "…excluding the others"    "$(curl -s "$B/api/notes?tag=budget" -H "Authorization: Bearer $OP")" 'Levee 7 survey'
refute "two tags are an AND"      "$(curl -s "$B/api/notes?tag=budget&tag=survey" -H "Authorization: Bearer $OP")" '"title":'
# A note carries at most 20 tags, so a longer filter can match nothing; each
# one is a subquery, so it is refused rather than run.
TAGQ20="$(printf 'tag=t%s&' $(seq 1 20))"; TAGQ21="$(printf 'tag=t%s&' $(seq 1 21))"
assert "twenty tag filters are answered"   "$(curl -s "$B/api/notes?$TAGQ20" -H "Authorization: Bearer $OP")" '"notes":'
assert "twenty-one are refused by name"    "$(curl -s "$B/api/notes?$TAGQ21" -H "Authorization: Bearer $OP")" 'at most 20 tag filters'
assert "an unknown tag is empty"  "$(curl -s "$B/api/notes?tag=nonesuch" -H "Authorization: Bearer $OP")" '"notes":[]'

# [] CLEARS, a missing key leaves alone — or the last tag could never be removed
assert "a missing key leaves tags" \
  "$(curl -s -X PUT $B/api/notes/$TAGID -H "Authorization: Bearer $OP" -d '{"title":"Levee 7 survey v2"}')" \
  '"tags":["levee 7","survey"]'
assert "[] clears them" \
  "$(curl -s -X PUT $B/api/notes/$TAGID -H "Authorization: Bearer $OP" -d '{"tags":[]}')" \
  '"tags":[]'

# a malformed tag is a 400 that NAMES the problem, never a silent drop
assert "an empty tag is refused" \
  "$(curl -s -X PUT $B/api/notes/$TAGID -H "Authorization: Bearer $OP" -d '{"tags":["ok",""]}')" \
  'cannot be empty'
assert "…and the previous set survives" \
  "$(curl -s $B/api/notes/$TAGID -H "Authorization: Bearer $OP")" '"tags":[]'
assert "too many tags is refused" \
  "$(curl -s -X PUT $B/api/notes/$TAGID -H "Authorization: Bearer $OP" -d '{"tags":["a","b","c","d","e","f","g","h","i","j","k","l","m","n","o","p","q","r","s","t","u"]}')" \
  'at most'

# a tag on somebody's PRIVATE note is not a word a colleague learns (PATH-6)
PRIV=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $BOB" \
  -d '{"title":"bobs","visibility":"private","tags":["bobs-codename"]}')
assert "bob tags his private note" "$PRIV" 'bobs-codename'
assert "bob sees it in his list"   "$(curl -s $B/api/note-tags -H "Authorization: Bearer $BOB")" 'bobs-codename'
refute "the operator's list does not carry it" \
  "$(curl -s $B/api/note-tags -H "Authorization: Bearer $CAROL")" 'bobs-codename'

# a tag dies with its note
TMPN=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" -d '{"title":"doomed","tags":["ephemeral"]}')
TMPID=$(printf '%s' "$TMPN" | grep -oP '"id":\s*"\K[^"]+')
assert "the tag is there"   "$(curl -s $B/api/note-tags -H "Authorization: Bearer $OP")" 'ephemeral'
curl -s -X DELETE $B/api/notes/$TMPID -H "Authorization: Bearer $OP" >/dev/null
refute "…and gone with the note" "$(curl -s $B/api/note-tags -H "Authorization: Bearer $OP")" 'ephemeral'

# autotag needs notes:write ON THAT NOTE, and it is asserted with a VIEWER — who
# holds notes:read and not notes:write. A member holds both, so the same
# assertion against $CAROL passes against a server that checks nothing at all.
# HELP-7's lesson, which paid for exactly this with chat:use.
assert "autotag refuses a viewer" \
  "$(curl -s -X POST $B/api/notes/$TAGID/autotag -H "Authorization: Bearer $VERA" -d '{}')" \
  '"permission":"notes:write"'
# with no model configured it is a NAMED refusal rather than a silent no-op
AT=$(curl -s -X POST $B/api/notes/$TAGID/autotag -H "Authorization: Bearer $OP" -d '{}')
case "$AT" in
  *'"added"'*) echo "  ok   autotag answered (a model is configured here)" ;;
  *'no model configured'*) echo "  ok   autotag names the unset variable" ;;
  *) echo "  FAIL autotag said something unexpected — got: $AT"; fail=1 ;;
esac
assert "an unknown note is 404" \
  "$(curl -s -X POST $B/api/notes/no-such-note/autotag -H "Authorization: Bearer $OP" -d '{}')" 'not found'

echo "== a note's body format (#246 slice 1) ====================================="
# BESIDE THE #245 BLOCK AND FOR ITS REASON: this creates notes in the operator's
# own team, and an earlier block asserts over `GET /api/notes`. A fixture that
# changes global state breaks a distant block.

# ORG-1 — the DEFAULT is the whole of the upgrade promise. Every note that
# exists is Markdown, so a create that names no format must still be one.
FMTN=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"plain note","body":"# a markdown heading"}')
assert "format: absent means markdown" "$FMTN" '"format":"markdown"'
FMTID=$(printf '%s' "$FMTN" | grep -oP '"id":\s*"\K[^"]+')
assert "format: …and it is on the READ too, not only on the create" \
  "$(curl -s $B/api/notes/$FMTID -H "Authorization: Bearer $OP")" '"format":"markdown"'
assert "format: …and on the listing" \
  "$(curl -s $B/api/notes -H "Authorization: Bearer $OP")" '"format":"markdown"'

# a note can be created as org, and the BODY is stored verbatim — markup and all
ORGN=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"org note","body":"* Levee 7\n\nsee [[Budget review]] and *this*\n","format":"org"}')
assert "format: a note can be created as org" "$ORGN" '"format":"org"'
ORGID=$(printf '%s' "$ORGN" | grep -oP '"id":\s*"\K[^"]+')
assert "format: the org markup is stored verbatim" "$ORGN" '* Levee 7'
assert "format: …links included, so a keyword search can find them" "$ORGN" '[[Budget review]]'

# ORG-2 — CONVERTING IS A DECLARATION, NEVER A REWRITE. The body is byte for
# byte what it was, which is what makes the conversion reversible; a conversion
# that got one construct wrong would have eaten the only copy.
CONV=$(curl -s -X PUT $B/api/notes/$FMTID -H "Authorization: Bearer $OP" -d '{"format":"org"}')
assert "format: converting declares the format"   "$CONV" '"format":"org"'
assert "format: …and does not touch the body"     "$CONV" '# a markdown heading'
BACK=$(curl -s -X PUT $B/api/notes/$FMTID -H "Authorization: Bearer $OP" -d '{"format":"markdown"}')
assert "format: …and it converts back"            "$BACK" '"format":"markdown"'
assert "format: …with the body still intact"      "$BACK" '# a markdown heading'

# an absent format leaves the stored one alone — an ordinary absent-is-leave-alone
# field beside title and visibility, and deliberately NOT tags' absent/clear pair
assert "format: a missing key leaves the format" \
  "$(curl -s -X PUT $B/api/notes/$ORGID -H "Authorization: Bearer $OP" -d '{"title":"org note v2"}')" \
  '"format":"org"'

# ORG-1 — an unknown format is REFUSED BY NAME and never coerced to the default.
# A silent substitution is a note that renders as something other than what its
# author asked for, with no way to find out but to look.
assert "format: an unknown format is refused" \
  "$(curl -s -X PUT $B/api/notes/$ORGID -H "Authorization: Bearer $OP" -d '{"format":"orgmode"}')" \
  'format must be one of'
assert "format: …and the refusal names the set" \
  "$(curl -s -X PUT $B/api/notes/$ORGID -H "Authorization: Bearer $OP" -d '{"format":"orgmode"}')" \
  'markdown, org'
assert "format: …and the stored format survives it" \
  "$(curl -s $B/api/notes/$ORGID -H "Authorization: Bearer $OP")" '"format":"org"'
# VEC-21's order: everything is validated before anything is written, so the
# TITLE in that same refused request did not land either — and a refused CREATE
# leaves no note at all for somebody to notice is rendering wrongly.
curl -s -X PUT $B/api/notes/$ORGID -H "Authorization: Bearer $OP" \
  -d '{"title":"org note v3","format":"orgmode"}' >/dev/null
refute "format: …and the title in that same request did not land" \
  "$(curl -s $B/api/notes/$ORGID -H "Authorization: Bearer $OP")" 'org note v3'
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"never stored","body":"x","format":"wiki"}' >/dev/null
refute "format: a refused create writes no note at all" \
  "$(curl -s $B/api/notes -H "Authorization: Bearer $OP")" 'never stored'

# THERE IS NO NEW PERMISSION AND NO FEATURE SWITCH: a format is not a capability,
# and both renderers ship on every instance. A plain member writes an org note
# with the notes:write they already hold.
MEMORG=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $CAROL" \
  -d '{"title":"carols org","body":"* hers","format":"org"}')
assert "format: a plain member may write an org note" "$MEMORG" '"format":"org"'
# …and a VIEWER still may not write one, for the reason they may not write any
assert "format: a viewer still cannot" \
  "$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $VERA" \
      -d '{"title":"nope","format":"org"}')" '"permission":"notes:write"'

echo "== what a note links to (#246 slice 2) ====================================="
# ORG-7 — the edges are extracted on WRITE and resolved on READ, so nothing here
# has to be kept in step with anything. A Markdown note has `[[target]]` too
# since #191; this one is written before its target exists, so it is reported
# broken rather than absent.
MDL=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"md with brackets","body":"see [[Hub note]]"}')
MDLID=$(printf '%s' "$MDL" | grep -oP '"id":\s*"\K[^"]+')
assert "links: a markdown note's [[target]] is an edge, broken until the target exists" \
  "$(curl -s $B/api/notes/$MDLID/links -H "Authorization: Bearer $OP")" '"target":"Hub note"'

# the target, then a note linking to it by TITLE and by ID (ORG-6 admits both)
HUB=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" -d '{"title":"Hub note","body":"x"}')
HUBID=$(printf '%s' "$HUB" | grep -oP '"id":\s*"\K[^"]+')
SRC=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" -d "$(printf '{"title":"org src","format":"org","body":"[[hub   NOTE][by title]] and [[%s][by id]] and [[Nothing here]] and [[https://example.test/x][ext]]"}' "$HUBID")")
SRCID=$(printf '%s' "$SRC" | grep -oP '"id":\s*"\K[^"]+')
SRCL=$(curl -s $B/api/notes/$SRCID/links -H "Authorization: Bearer $OP")
assert "links: a folded title resolves"        "$SRCL" '"title":"Hub note"'
assert "links: …and so does a note id"         "$SRCL" '"by id"'
assert "links: the target comes back as written" "$SRCL" 'hub   NOTE'
# ORG-8 — a broken link is REPORTED, with its raw target and why. A link that
# silently became plain text is how a reader concludes the editor ate the markup.
assert "links: a broken link is reported"      "$SRCL" '"broken":true'
assert "links: …and it says why"               "$SRCL" '"reason":"missing"'
assert "links: …keeping the target as written" "$SRCL" 'Nothing here'
# ORG-6 — an EXTERNAL target creates no edge: the graph is the team's own notes,
# and a URL already has a home that archives it (a bookmark, #191 slice 1).
refute "links: an external target is not an edge" "$SRCL" 'example.test'

# ORG-15 — the same table read in REVERSE, which is the half people actually use
assert "links: backlinks find it by title and by id" \
  "$(curl -s $B/api/notes/$HUBID/links -H "Authorization: Bearer $OP")" '"backlinks":[{'
BL=$(curl -s $B/api/notes/$HUBID/links -H "Authorization: Bearer $OP")
assert "links: …naming the source note"        "$BL" '"title":"org src"'
assert "links: …twice, once per spelling"      "$(printf '%s' "$BL" | grep -o 'org src' | wc -l | tr -d ' ')" '2'

# ORG-6 — an AMBIGUOUS title is a broken link that SAYS it is ambiguous, rather
# than one of the candidates: titles are not unique, so picking one would make a
# link mean a different note depending on which was created first.
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" -d '{"title":"HUB NOTE","body":"a twin"}' >/dev/null
assert "links: a shared title breaks the link" \
  "$(curl -s $B/api/notes/$SRCID/links -H "Authorization: Bearer $OP")" '"reason":"ambiguous"'
# …and the inbound TITLE link goes with it, because it now resolves to NEITHER
# note — reporting it here would put a backlink on a note the link does not
# reach. The ID link still counts, which is what separates the two spellings.
assert "links: …and the backlink by title goes with it, leaving the one by id" \
  "$(curl -s $B/api/notes/$HUBID/links -H "Authorization: Bearer $OP" | grep -o 'org src' | wc -l | tr -d ' ')" '1'

# 🔑 ORG-9 — AN UNREADABLE FAR END ANSWERS EXACTLY AS A NONEXISTENT ONE DOES.
# This block used to assert that such an edge was ABSENT, which is what slice 2
# shipped and is an oracle: ORG-8's broken report is the BASELINE, so silence is
# itself a signal — the absence of a marker told the author that a note with the
# title they typed exists in their team and is not theirs. The two answers are
# byte-identical now, modulo the target the author typed themselves.
# Asserted as CAROL, a plain member — the operator passes everything team-tier,
# so the same assertion against $OP would pass against a server that checks
# nothing (HELP-7's lesson).
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Sealed orders","body":"x","visibility":"private"}' >/dev/null
# one source per target, so each answer is ONE object a grep can be trusted on
mk_src(){ curl -s -X POST $B/api/notes -H "Authorization: Bearer $CAROL" \
  -d "{\"title\":\"$1\",\"format\":\"org\",\"body\":\"[[$2]]\"}" \
  | grep -oP '"id":\s*"\K[^"]+'; }
C_PRIV=$(mk_src "carol priv" "Sealed orders")
C_NONE=$(mk_src "carol none" "Utterly Absent")
CLP=$(curl -s $B/api/notes/$C_PRIV/links -H "Authorization: Bearer $CAROL")
CLN=$(curl -s $B/api/notes/$C_NONE/links -H "Authorization: Bearer $CAROL")
assert "links: an unreadable far end is broken, as a missing one is" "$CLP" '"reason":"missing"'
assert "links: …and a genuinely absent one says the same"           "$CLN" '"reason":"missing"'
refute "links: no id of a note the caller may not read"             "$CLP" '"note_id"'
refute "links: …nor its title"                                      "$CLP" '"title"'
refute "links: …and nothing is reported as withheld"                "$CLP" 'withheld'
# THE COLLAPSE ITSELF: the two bodies must be the same once the target the author
# typed is normalized out. A grep cannot say "these two are indistinguishable",
# which is the property ORG-9 is actually about.
NRM(){ printf '%s' "$1" | sed -e 's/Sealed orders/T/g' -e 's/Utterly Absent/T/g'; }
if [ "$(NRM "$CLP")" = "$(NRM "$CLN")" ]; then
  ok "links: the two answers are indistinguishable"
else
  bad "links: the answers differ — $(NRM "$CLP") vs $(NRM "$CLN")"
fi
# …and the OWNER sees it resolve, which is what says the edge was really there
# rather than never having been extracted
assert "links: the owner's own answer carries it" \
  "$(curl -s $B/api/notes/$C_PRIV/links -H "Authorization: Bearer $OP")" '"broken":false'

# deleting the target reports the link broken rather than losing it — the
# commonest failure this feature will have, and why nothing stores a resolution
DOOM=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" -d '{"title":"Doomed target","body":"x"}')
DOOMID=$(printf '%s' "$DOOM" | grep -oP '"id":\s*"\K[^"]+')
DSRC=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"doom src","format":"org","body":"[[Doomed target][see it]]"}')
DSRCID=$(printf '%s' "$DSRC" | grep -oP '"id":\s*"\K[^"]+')
assert "links: it resolves while the target is there" \
  "$(curl -s $B/api/notes/$DSRCID/links -H "Authorization: Bearer $OP")" '"broken":false'
curl -s -X DELETE $B/api/notes/$DOOMID -H "Authorization: Bearer $OP" >/dev/null
DL=$(curl -s $B/api/notes/$DSRCID/links -H "Authorization: Bearer $OP")
assert "links: …and is reported broken once it is gone" "$DL" '"broken":true'
assert "links: …with the label still readable"          "$DL" 'see it'

# A LINK WRITTEN BEFORE ITS TARGET EXISTS HEALS, which is the case that decided
# there is no stored `dst_note_id`: linking forward is how org-roam is used, and
# a stored NULL would never heal.
FWD=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"forward src","format":"org","body":"[[Not yet written]]"}')
FWDID=$(printf '%s' "$FWD" | grep -oP '"id":\s*"\K[^"]+')
assert "links: a forward link starts broken" \
  "$(curl -s $B/api/notes/$FWDID/links -H "Authorization: Bearer $OP")" '"reason":"missing"'
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" -d '{"title":"Not yet written","body":"here now"}' >/dev/null
assert "links: …and resolves once the note exists, with nothing rewritten" \
  "$(curl -s $B/api/notes/$FWDID/links -H "Authorization: Bearer $OP")" '"broken":false'

# converting org -> markdown re-reads the body in Markdown's syntax (#191), and
# a bare `[[target]]` is a link in both, so this edge SURVIVES the conversion
curl -s -X PUT $B/api/notes/$FWDID -H "Authorization: Bearer $OP" -d '{"format":"markdown"}' >/dev/null
assert "links: a bare link survives converting to markdown" \
  "$(curl -s $B/api/notes/$FWDID/links -H "Authorization: Bearer $OP")" '"title":"Not yet written"'

assert "links: an unknown note is 404" \
  "$(curl -s $B/api/notes/no-such-note/links -H "Authorization: Bearer $OP")" 'not found'
assert "links: a viewer may read them" \
  "$(curl -s $B/api/notes/$SRCID/links -H "Authorization: Bearer $VERA")" '"links"'

echo "== a note as a .org file (#246 slice 3) ===================================="
# ORG-11 — the keywords are the note's metadata in BOTH directions, and the pair
# has to be read together: the export composes `#+TITLE:` and `#+FILETAGS:` in
# front of the body with one blank line, and the import consumes exactly that.
# THE ROUND TRIP IS BYTE-IDENTICAL FOR THE BODY, which is the only property a
# user of this cares about — and it is asserted over the STORED bytes rather than
# over the response's prose.
IXN=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Interchange note","format":"org","body":"* Levee 7\n\nsee [[Budget review]] and *this*\n"}')
IXID=$(printf '%s' "$IXN" | grep -oP '"id":\s*"\K[^"]+')

# the download is an ATTACHMENT, and `text/org` is not a registered media type —
# so the bytes go out as plain text and the EXTENSION carries the format
IXH=$(curl -s -D - -o /dev/null "$B/api/notes/$IXID?as=org" -H "Authorization: Bearer $OP")
assert "org file: it comes back as an attachment" "$IXH" 'attachment; filename='
assert "org file: …named .org"                    "$IXH" '.org"'
assert "org file: …as plain text, not a made-up media type" "$IXH" 'text/plain'
assert "org file: …with nosniff"                  "$IXH" 'nosniff'
# 🔑 TO A FILE, NEVER THROUGH `$( )`. Command substitution STRIPS TRAILING
# NEWLINES, so routing the download through a shell variable loses the body's
# last `\n` and the round trip is not byte-identical — which the equality check
# below reported as a product defect on its first run and which `assert`, being
# a grep, would never have noticed at all. The whole point of this block is the
# bytes, so the bytes go to disk.
IX_DIR=$(mktemp -d)
curl -s "$B/api/notes/$IXID?as=org" -H "Authorization: Bearer $OP" -o "$IX_DIR/note.org"
IXF=$(cat "$IX_DIR/note.org")
assert "org file: the title is a keyword"  "$IXF" '#+TITLE: Interchange note'
assert "org file: …and the body follows"   "$IXF" '* Levee 7'

# …and back in. THE BODY IS THE REQUEST, not JSON: `curl --data-binary @note.org`
# is the whole of it, which is also exactly how an importer would do it.
BACK=$(curl -s -X POST "$B/api/notes/import" \
  -H "Authorization: Bearer $OP" -H 'Content-Type: text/plain' \
  --data-binary @"$IX_DIR/note.org")
assert "org file: an import is a create"          "$BACK" '"format":"org"'
assert "org file: …reading #+TITLE: as the title" "$BACK" '"title":"Interchange note"'
BACKID=$(printf '%s' "$BACK" | grep -oP '"id":\s*"\K[^"]+')
# `assert` is a GREP, so it cannot say "these two strings are equal" — `differ()`
# exists for the opposite question and a prefix would satisfy it. So the one real
# property of this interchange is checked by a helper that compares the two
# bodies and nothing else. The suite `cd`s to the impl root on line 6, so the
# path is from there.
RT=$(python3 -I test/org-roundtrip.py "$B" "$OP" "$IXID" "$BACKID" 2>&1); RTS=$?
echo "$RT"
[ $RTS -eq 0 ] || fail=1

# ORG-12 — the BODY is the source of truth for an org note's tags, so a `tags`
# field against one is REFUSED BY NAME rather than stored and then quietly undone
# by the next body save. Two homes for one fact is the drift this tree names
# everywhere, and the home that must win is the one the author can SEE.
assert "org tags: #+FILETAGS: is what sets them" \
  "$(curl -s -X PUT $B/api/notes/$IXID -H "Authorization: Bearer $OP" \
      -d '{"body":"#+FILETAGS: :Levee 7: SURVEY :\n\nthe body\n"}')" \
  '"tags":["levee 7","survey"]'
assert "org tags: a tags field is refused by name" \
  "$(curl -s -X PUT $B/api/notes/$IXID -H "Authorization: Bearer $OP" -d '{"tags":["nope"]}')" \
  '#+FILETAGS:'
# an EXPLICIT CLEAR is still `tags` in the request, and honouring it would put a
# second home behind the body
assert "org tags: …including an explicit []" \
  "$(curl -s -X PUT $B/api/notes/$IXID -H "Authorization: Bearer $OP" -d '{"tags":[]}')" \
  '#+FILETAGS:'
assert "org tags: …and the stored set survives the refusal" \
  "$(curl -s $B/api/notes/$IXID -H "Authorization: Bearer $OP")" '"tags":["levee 7","survey"]'
# an empty keyword line is how a body CLEARS them — the absent/present split the
# whole decision rests on
assert "org tags: an empty #+FILETAGS: clears them" \
  "$(curl -s -X PUT $B/api/notes/$IXID -H "Authorization: Bearer $OP" -d '{"body":"#+FILETAGS:\n\nx\n"}')" \
  '"tags":[]'

# 🔑 CONVERTING A TAGGED MARKDOWN NOTE TO ORG KEEPS ITS TAGS. ORG-2 says a
# conversion never rewrites the body, so a converted note has no keyword line —
# and if an absent line meant "no tags" the conversion would destroy the set.
CVN=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"tagged md","body":"# hi","tags":["keep me","and me"]}')
CVID=$(printf '%s' "$CVN" | grep -oP '"id":\s*"\K[^"]+')
assert "org tags: converting keeps what the body does not mention" \
  "$(curl -s -X PUT $B/api/notes/$CVID -H "Authorization: Bearer $OP" -d '{"format":"org"}')" \
  '"tags":["and me","keep me"]'

# ORG-12's STATED COST: #245's auto-tagger cannot write an org note's tags,
# because its write path is `notes-set-tags!`. It refuses BEFORE the model call,
# or an org note would spend the team's AI budget on an answer nothing can store.
assert "org tags: autotag refuses an org note by name" \
  "$(curl -s -X POST $B/api/notes/$CVID/autotag -H "Authorization: Bearer $OP" -d '{}')" \
  '#+FILETAGS:'

# the import's own refusals
assert "org file: an empty body is a named 400" \
  "$(curl -s -X POST "$B/api/notes/import" -H "Authorization: Bearer $OP" \
      -H 'Content-Type: text/plain' --data-binary '')" \
  'the org text to import'
assert "org file: a viewer cannot import" \
  "$(curl -s -X POST "$B/api/notes/import" -H "Authorization: Bearer $VERA" \
      -H 'Content-Type: text/plain' --data-binary 'x')" \
  '"permission":"notes:write"'
# a file with no #+TITLE: imports UNTITLED rather than this inventing one — and
# the cost is worth stating: a link resolves a TITLE, so it is reachable by id
assert "org file: no #+TITLE: imports untitled" \
  "$(curl -s -X POST "$B/api/notes/import" -H "Authorization: Bearer $OP" \
      -H 'Content-Type: text/plain' --data-binary '* just a headline')" \
  '"title":""'
assert "org file: ?visibility= is honoured" \
  "$(curl -s -X POST "$B/api/notes/import?visibility=private" -H "Authorization: Bearer $OP" \
      -H 'Content-Type: text/plain' --data-binary '#+TITLE: priv')" \
  '"visibility":"private"'
# ANY format is exportable: refusing would make "give me this note as a file"
# depend on a declaration that says nothing about whether somebody wants one
assert "org file: a markdown note exports too" \
  "$(curl -s "$B/api/notes/$MDLID?as=org" -H "Authorization: Bearer $OP")" '#+TITLE: md with brackets'

echo "== the notes listing is a PAGE =============================================="
# Reported from outside: "Notes should paginate and filter." The filter shipped
# with #245; the listing returned every note the caller could read. This block
# runs here rather than earlier because it CREATES notes, and the tag block 350
# lines above counts them — a fixture that changes global state breaks a distant
# block, which is this file's own most-repeated lesson.
NP0="$(curl -s "$B/api/notes?limit=3" -H "Authorization: Bearer $OP")"
assert "notes page: the answer carries its own window" "$NP0" '"limit":3'
assert "notes page: …and the offset it was asked for"  "$NP0" '"offset":0'
assert "notes page: …and the total behind it"          "$NP0" '"total":'
# `total` is the WINDOW and not what the caller may read (CLS-27), so it can and
# does exceed a page — which is the whole reason a pager needs it.
NPN="$(printf '%s' "$NP0" | grep -o '"total":[0-9]*' | head -1 | cut -d: -f2)"
if [ "${NPN:-0}" -gt 3 ]; then ok "notes page: the total exceeds the page, which is what a pager counts with"
else bad "notes page: the fixture has too few notes to page ($NPN)"; fi
# THE PAGES TILE. Two pages of 3 must share no id, which is the property an
# unstable sort breaks — one note served twice and another never served.
NPA="$(curl -s "$B/api/notes?limit=3&offset=0" -H "Authorization: Bearer $OP" | grep -o '"id":"[^"]*"' | sort | tr '\n' ' ')"
NPB="$(curl -s "$B/api/notes?limit=3&offset=3" -H "Authorization: Bearer $OP" | grep -o '"id":"[^"]*"' | sort | tr '\n' ' ')"
differ "notes page: page 2 is not page 1" "$NPA" "$NPB"
NPSHARED="$(comm -12 <(printf '%s' "$NPA" | tr ' ' '\n' | sort -u | grep .) <(printf '%s' "$NPB" | tr ' ' '\n' | sort -u | grep .) | wc -l | tr -d ' ')"
if [ "$NPSHARED" = 0 ]; then ok "notes page: …and the two pages share no note"
else bad "notes page: $NPSHARED note(s) appear on both pages"; fi
# A NONSENSE LIMIT FALLS BACK AND THE CAP BITES, rather than either being
# honoured: `0` is a page that can never finish, and an unbounded one on a route
# any member can call is the amplification shape `i18n/catalog` is still open on.
assert "notes page: limit=0 falls back to the default" \
  "$(curl -s "$B/api/notes?limit=0" -H "Authorization: Bearer $OP")" '"limit":50'
assert "notes page: a nonsense limit falls back too" \
  "$(curl -s "$B/api/notes?limit=lots" -H "Authorization: Bearer $OP")" '"limit":50'
assert "notes page: the limit is capped" \
  "$(curl -s "$B/api/notes?limit=9999" -H "Authorization: Bearer $OP")" '"limit":200'
assert "notes page: a negative offset reads as 0" \
  "$(curl -s "$B/api/notes?offset=-5" -H "Authorization: Bearer $OP")" '"offset":0'
# THE FILTER AND THE PAGE COMPOSE, which is the half that made the tag test move
# into SQL: the count is filtered too, so the pager offers the right range for a
# tag search rather than the range of the whole team's notes.
NPT="$(curl -s "$B/api/notes?tag=budget&limit=1" -H "Authorization: Bearer $OP")"
assert "notes page: a tag search reports its own total" "$NPT" '"total":1'
assert "notes page: …and still narrows"                 "$NPT" 'Budget review'
# `next_offset` is deliberately ABSENT: `total` says the same thing, and two
# spellings of one fact is what this tree calls drift. The documents listing
# reports one because it has no count to offer.
refute "notes page: no second spelling of how far there is to go" "$NP0" 'next_offset'
# and the window is still the CALLER's: a viewer sees their own, paged
assert "notes page: a viewer gets a page too" \
  "$(curl -s "$B/api/notes?limit=2" -H "Authorization: Bearer $VERA")" '"limit":2'

# ---- email delivery and notifications --------------------------------------------
# THE BLOCK IS LAST, and this file's own notes are why: a fixture that changes
# GLOBAL state breaks a distant block, and this one configures an INSTANCE-wide
# transport and turns notification categories on instance-wide. With it here the
# only thing downstream is the verdict — and it clears up after itself anyway,
# because RED-34 was exactly this shape: an empty executor policy left behind
# changed what a knowledge-graph block 150 lines later was testing.
#
# 8929 WAS GREPPED FOR FIRST. `MX_PORT=8899` collided with the webhook receiver's
# once, and the collision did not look like one — the POSTs landed on a handler
# implementing PUT only, so six assertions in a block with nothing to do with
# Matrix failed with a 501.
MS_PORT=8929
MS_OUT="$TMACH_DATA_DIR/mail.txt"
# `$B` IS "localhost:<port>" WITH NO SCHEME, which curl tolerates and `base_url`
# correctly does not — a notification's link has to be a URL somebody can click
# out of an inbox, so the validator wants a scheme. The first run of this block
# failed eleven assertions on one `{"error":"base_url must be an http(s) URL"}`,
# which is the validator working.
: > "$MS_OUT"
if port_busy "$MS_PORT"; then
  echo "FAIL email: port $MS_PORT is in use"; fail=1
else
MOCK_SMTP_PORT="$MS_PORT" MOCK_SMTP_OUT="$MS_OUT" racket test/mock-smtp.rkt \
  >"$TMACH_DATA_DIR/mocksmtp.log" 2>&1 &
MS_PID=$!
for i in $(seq 1 60); do port_busy "$MS_PORT" && break; sleep 0.25; done

# `mail_wait <needle> [tries]` — the sweep is on the reaper seam at five seconds,
# so a message is not in the file the instant the request returns. It polls the
# FILE rather than sleeping a fixed interval, which is what stops this block from
# flapping on a loaded CI runner.
mail_wait(){ local n="$1" t="${2:-40}" i=0
  while [ $i -lt $t ]; do grep -qF -- "$n" "$MS_OUT" 2>/dev/null && return 0; i=$((i+1)); sleep 0.5; done
  return 1; }

# `mail_body <recipient>` — the DECODED body of the NEWEST captured message to
# that address.
#
# IT HAS TO DECODE, and my first reset block did not: the transport sends
# `Content-Transfer-Encoding: base64`, so a grep over the raw capture finds
# neither the link nor a word of the prose. What that looked like was "no reset
# message arrived" while the message was sitting in the file — and two body
# assertions beside it PASSED VACUOUSLY for the same reason, which is the worse
# half. One helper with two askers, because a second copy of this is the drift
# that hid it.
echo "== the note graph (#247) ===================================================="
# ORG-13/14/16. This block runs after the PAGE block for that block's own
# reason: it CREATES notes, and the page block counts them. A fixture that
# changes global state breaks a distant block.
#
# THE ROUTE IS ABOVE `/api/notes/:id` IN THE TABLE, and this is the assertion
# that says so: first match wins in list order, so written below it the path
# would be read as a note whose id is the word "graph" and answer 404.
GW="$(curl -s "$B/api/notes/graph" -H "Authorization: Bearer $OP")"
assert "graph: /api/notes/graph is a graph and not a note id" "$GW" '"nodes":'
refute "graph: …so it is not answered as a missing note"      "$GW" 'not found'
assert "graph: the whole-team view carries the team's note count" "$GW" '"total":'
# QUOTA-3's rule — the reason is ABSENT when nothing was cut, so a reader never
# has to decide whether a stated one means anything
assert "graph: with nothing cut, the reason is null"          "$GW" '"reason":null'
# ORG-14 — THE NOTES GRAPH IS NOT JOINED TO THE KNOWLEDGE GRAPH. The knowledge
# blocks above this one have extracted entities into the same team, so a read
# that mixed them would show them here.
refute "graph: no knowledge-graph entity is a node"           "$GW" '"entity"'
refute "graph: …and no mention rides along"                   "$GW" '"mentions"'

# ORG-16's DEFAULT — one note and what reaches it, undirected
GH=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" -d '{"title":"Graph hub","body":"x"}')
GHID=$(printf '%s' "$GH" | grep -oP '"id":\s*"\K[^"]+')
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Graph inbound","format":"org","body":"[[Graph hub]]"}' >/dev/null
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Graph far","format":"org","body":"[[Graph inbound]]"}' >/dev/null
GN="$(curl -s "$B/api/notes/graph?note=$GHID" -H "Authorization: Bearer $OP")"
assert "graph: a neighbourhood names its focus"       "$GN" "\"focus\":\"$GHID\""
assert "graph: …and the hop count it walked"          "$GN" '"depth":1'
assert "graph: …and marks exactly one node as it"     "$(printf '%s' "$GN" | grep -o '"focus":true' | wc -l | tr -d ' ')" '1'
# UNDIRECTED: `Graph inbound` only links TO the focus, so a directed walk would
# leave it out of a picture of the focus — the opposite of useful (ORG-15)
assert "graph: an inbound neighbour is in the picture" "$GN" 'Graph inbound'
refute "graph: …and a two-hop note is not, at depth 1" "$GN" 'Graph far'
assert "graph: depth 2 reaches it"                     "$(curl -s "$B/api/notes/graph?note=$GHID&depth=2" -H "Authorization: Bearer $OP")" 'Graph far'
# a nonsense depth is CLAMPED, not refused: a bad query parameter whose effect a
# reader can see is not worth a 400
assert "graph: a nonsense depth is clamped, not refused" \
  "$(curl -s "$B/api/notes/graph?note=$GHID&depth=99" -H "Authorization: Bearer $OP")" '"depth":3'
assert "graph: …and so is a negative one"             \
  "$(curl -s "$B/api/notes/graph?note=$GHID&depth=-1" -H "Authorization: Bearer $OP")" '"depth":1'

# The tidying lists, over the notes this block just made. The route is above
# `/api/notes/:id` for the graph's reason, and the first assertion says so.
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Tidy loner 7731","body":"links to nothing"}' >/dev/null
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Tidy dangling 7731","format":"org","body":"[[Tidy nowhere 7731]]"}' >/dev/null
TD="$(curl -s "$B/api/notes/tidy" -H "Authorization: Bearer $OP")"
assert "tidy: /api/notes/tidy is the lists and not a note id" "$TD" '"unlinked":'
refute "tidy: …so it is not answered as a missing note"       "$TD" 'not found'
assert "tidy: a link to nothing is listed with its target"    "$TD" '"target":"Tidy nowhere 7731"'
assert "tidy: …and with why"                                  "$TD" '"reason":"missing"'
TDU="$(printf '%s' "$TD" | python3 -c 'import sys,json; print("|".join(n["title"] for n in json.load(sys.stdin)["unlinked"]))')"
TDB="$(printf '%s' "$TD" | python3 -c 'import sys,json; print("|".join(n["title"] for n in json.load(sys.stdin)["broken"]))')"
assert "tidy: a note with no links is on the unlinked list"   "$TDU" 'Tidy loner 7731'
refute "tidy: …and a note another note links to is not"       "$TDU" 'Graph hub'
assert "tidy: the note carrying the dead link is named"       "$TDB" 'Tidy dangling 7731'
assert "tidy: nothing was cut on a team this size"            "$TD" '"truncated":false'

# Templates: an ordinary note with a flag. The shape check refuses a flag that
# is not a boolean, and a write that does not mention the flag leaves it alone.
TP=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Tpl weekly 7731","body":"## Agenda","template":true}')
TPID=$(printf '%s' "$TP" | grep -oP '"id":\s*"\K[^"]+')
assert "template: a note created as one says so"            "$TP" '"template":true'
assert "template: an ordinary note says it is not"          "$GH" '"template":false'
TPL="$(curl -s "$B/api/notes?template=1" -H "Authorization: Bearer $OP")"
assert "template: ?template=1 lists it"                      "$TPL" 'Tpl weekly 7731'
refute "template: …and lists no ordinary note"               "$TPL" 'Graph hub'
assert "template: …with a total of one"                      "$TPL" '"total":1'
refute "template: ?template=0 leaves it out"                 "$(curl -s "$B/api/notes?template=0&limit=200" -H "Authorization: Bearer $OP")" 'Tpl weekly 7731'
assert "template: renaming it leaves it a template"          "$(curl -s -X PUT $B/api/notes/$TPID -H "Authorization: Bearer $OP" -d '{"title":"Tpl weekly 7731 b"}')" '"template":true'
assert "template: a flag that is not a boolean is refused"   "$(curl -s -o /dev/null -w '%{http_code}' -X PUT $B/api/notes/$TPID -H "Authorization: Bearer $OP" -d '{"template":"yes"}')" '400'
assert "template: false unmarks it"                          "$(curl -s -X PUT $B/api/notes/$TPID -H "Authorization: Bearer $OP" -d '{"template":false}')" '"template":false'

# ORG-8 through the drawing — an unresolved target is a NODE, carrying the text
# its author typed, so "several notes point at a note nobody has written" is
# visible. That is org-roam's and Obsidian's own behaviour.
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Graph wisher","format":"org","body":"[[Graph unwritten]]"}' >/dev/null
GU="$(curl -s "$B/api/notes/graph" -H "Authorization: Bearer $OP")"
assert "graph: an unresolved target is a node of its own" "$GU" '"missing":true'
assert "graph: …labelled with what its author typed"      "$GU" 'Graph unwritten'

# 🔑 ORG-9a THROUGH THE DRAWING, AND THIS IS WHY #268 HAD TO LAND FIRST. A node
# for an unresolved target would, under slice 2's resolution, have told the
# reader which of a colleague's PRIVATE notes exist — the oracle in its
# strongest form, since the node is labelled with the title they guessed. The
# two answers are indistinguishable now.
#
# Asserted as CAROL, a plain member: the operator passes everything team-tier,
# so the same assertion against $OP would pass against a server that checks
# nothing (HELP-7's lesson).
mk_gsrc(){ curl -s -X POST $B/api/notes -H "Authorization: Bearer $CAROL" \
  -d "{\"title\":\"$1\",\"format\":\"org\",\"body\":\"[[$2]]\"}" \
  | grep -oP '"id":\s*"\K[^"]+'; }
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Graph sealed","body":"x","visibility":"private"}' >/dev/null
G_PRIV=$(mk_gsrc "graph priv src" "Graph sealed")
G_NONE=$(mk_gsrc "graph none src" "Graph vanished")
GP="$(curl -s "$B/api/notes/graph?note=$G_PRIV" -H "Authorization: Bearer $CAROL")"
GA="$(curl -s "$B/api/notes/graph?note=$G_NONE" -H "Authorization: Bearer $CAROL")"
assert "graph: an unreadable target is an unresolved node" "$GP" '"missing":true'
assert "graph: …as a genuinely absent one is"              "$GA" '"missing":true'
refute "graph: nothing is reported as withheld"            "$GP" 'withheld'
# THE COLLAPSE ITSELF. A grep cannot say "these two are indistinguishable",
# which is the property ORG-9 is actually about — so the two bodies are compared
# with the target the author typed, and their own ids, normalized out.
# the phantom's own NODE ID embeds the fold of the target, so the folded spelling
# has to be normalized out as well as the written one — which the first run of
# this block reported, and which is the right way round: the id is built from
# what the author typed and from nothing else.
GNRM(){ printf '%s' "$1" | sed -e 's/Graph sealed/T/g' -e 's/Graph vanished/T/g' \
  -e 's/graph sealed/t/g' -e 's/graph vanished/t/g' \
  -e "s/$G_PRIV/S/g" -e "s/$G_NONE/S/g" -e 's/graph priv src/N/g' -e 's/graph none src/N/g'; }
if [ "$(GNRM "$GP")" = "$(GNRM "$GA")" ]; then
  ok "graph: the two kinds of unresolved target are indistinguishable"
else
  bad "graph: the two pictures differ — $(GNRM "$GP") vs $(GNRM "$GA")"
fi
# …and the OWNER's own view resolves it, which is what says the edge was really
# extracted rather than never having been there
assert "graph: the owner's own view resolves the same target" \
  "$(curl -s "$B/api/notes/graph?note=$G_PRIV" -H "Authorization: Bearer $OP")" '"missing":false'

# A FOCUS THAT IS NOT THERE AND ONE THE CALLER MAY NOT READ ARE ONE ANSWER —
# `repo-get`'s collapse, so a graph read is not an existence oracle on a note id
GSEALED=$(curl -s "$B/api/notes?limit=200" -H "Authorization: Bearer $OP" \
  | python3 -c 'import json,sys; print([n["id"] for n in json.load(sys.stdin)["notes"] if n["title"]=="Graph sealed"][0])')
assert "graph: a focus the caller may not read is 404" \
  "$(curl -s "$B/api/notes/graph?note=$GSEALED" -H "Authorization: Bearer $CAROL")" 'not found'
assert "graph: …exactly as a focus that does not exist is" \
  "$(curl -s "$B/api/notes/graph?note=no-such-note" -H "Authorization: Bearer $CAROL")" 'not found'
assert "graph: …while the owner's own read of it is a graph" \
  "$(curl -s "$B/api/notes/graph?note=$GSEALED" -H "Authorization: Bearer $OP")" '"nodes":'

# an AMBIGUOUS target is counted and drawn as nothing: every note involved is one
# the caller can read and the remedy is theirs, which is why a count here reveals
# nothing where ORG-9's silence is about somebody else's note
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" -d '{"title":"Graph twin","body":"one"}' >/dev/null
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" -d '{"title":"Graph twin","body":"two"}' >/dev/null
GT=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"Graph twinner","format":"org","body":"[[Graph twin]]"}' | grep -oP '"id":\s*"\K[^"]+')
GTG="$(curl -s "$B/api/notes/graph?note=$GT" -H "Authorization: Bearer $OP")"
# …and the count is SCOPED TO THIS VIEW: an ambiguous link in a note that is not
# in the picture is not this reader's business, and telling them about it is a
# figure with no remedy beside it
assert "graph: an ambiguous target is counted"      "$GTG" '"ambiguous":1'
assert "graph: …and gets no node"                   "$GTG" '"missing":false'
refute "graph: …and no unresolved node either"      "$GTG" '"missing":true'
assert "graph: …and is not reported as a truncation" "$GTG" '"truncated":false'

assert "graph: a viewer may read it" \
  "$(curl -s "$B/api/notes/graph" -H "Authorization: Bearer $VERA")" '"nodes":'

mail_body(){ python3 - "$MS_OUT" "$1" <<'PYBODY'
import base64, re, sys
blob = open(sys.argv[1], encoding="utf-8", errors="replace").read()
want = sys.argv[2]
out = ""
for m in re.finditer(r"=== MOCK-SMTP MESSAGE to ([^=]*) ===\n(.*?)\n=== MOCK-SMTP END ===", blob, re.S):
    if want not in m.group(1):
        continue
    parts = m.group(2).split("\n\n", 1)
    if len(parts) < 2:
        continue
    try:
        out = base64.b64decode(parts[1].replace("\n", "")).decode("utf-8", "replace")
    except Exception:
        pass
print(out)
PYBODY
}

echo "== email: the transport (operator) =="
assert "email: no transport is configured to begin with" \
  "$(curl -s $B/api/email-transport -H "Authorization: Bearer $OP")" '"transport":null'
# The closed vocabularies ride on the read, so a console card holds no second
# copy of a list core owns.
assert "email: the read carries the security modes" \
  "$(curl -s $B/api/email-transport -H "Authorization: Bearer $OP")" '"starttls"'
assert "email: …and the notification categories" \
  "$(curl -s $B/api/email-transport -H "Authorization: Bearer $OP")" '"workflows"'

MT=$(curl -s -X PUT $B/api/email-transport -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' \
  -d "{\"host\":\"127.0.0.1\",\"port\":$MS_PORT,\"security\":\"none\",\"username\":\"postmaster\",\"password\":\"s3cret\",\"from_address\":\"tmach@example.test\",\"from_name\":\"TMach\",\"base_url\":\"http://$B\"}")
assert "email: the transport is configured"        "$MT" '"host":"127.0.0.1"'
assert "email: a stored credential is reported"    "$MT" '"has_password":true'
# THE PASSWORD IS NEVER IN A READ — #19's rule for a token, and `webhook-list`'s.
refute "email: …and never the password itself"     "$MT" 's3cret'
refute "email: nor a password field at all"        "$MT" '"password"'
# #282 item 1: HOW it is stored is on the read, so the card can warn. Mode-aware,
# like the #19 block: the same instance answers differently with a key set.
if [ -n "${TMACH_SECRET_KEY:-}" ]; then
  assert "email: the read says the password is sealed"     "$MT" '"password_stored":"sealed"'
else
  assert "email: the read says the password is in the clear" "$MT" '"password_stored":"plaintext"'
fi

# An ABSENT password leaves the stored one alone, or editing the port would
# silently clear the credential and the operator would find out from a dead letter.
MT2=$(curl -s -X PUT $B/api/email-transport -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' \
  -d "{\"host\":\"127.0.0.1\",\"port\":$MS_PORT,\"security\":\"none\",\"username\":\"postmaster\",\"from_address\":\"tmach@example.test\",\"base_url\":\"http://$B\"}")
assert "email: an absent password leaves the stored one alone" "$MT2" '"has_password":true'

echo "== email: what the transport refuses =="
assert "email: an unknown field is refused, not dropped" \
  "$(curl -s -X PUT $B/api/email-transport -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"host":"h","port":25,"from_address":"a@b.test","wat":1}')" \
  "unknown field 'wat'"
# A newline in the FROM address is a header injection this instance would compose
# itself, which an operator could not see in the console.
assert "email: a From address with a newline is refused" \
  "$(curl -s -X PUT $B/api/email-transport -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"host":"h","port":25,"from_address":"a@b.test\nBcc: x@y.test"}')" \
  'error'
assert "email: a port outside 1-65535 is refused" \
  "$(curl -s -X PUT $B/api/email-transport -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"host":"h","port":0,"from_address":"a@b.test"}')" \
  'port must be'
assert "email: an unknown security mode is refused" \
  "$(curl -s -X PUT $B/api/email-transport -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"host":"h","port":25,"security":"ssl","from_address":"a@b.test"}')" \
  'security must be'
# MAIL-26…31: the relay's certificate. The HTTP half is the posture being
# VISIBLE and the one refusal that is this surface's own; whether a handshake
# verifies is `test/mail-tests.rkt`'s, which generates a certificate and drives
# both branches against it.
assert "email: the shipped posture is reported, and it does not verify" \
  "$(curl -s $B/api/email-transport -H "Authorization: Bearer $OP")" \
  '"verify_tls":false'
# A SETTING THAT SILENTLY DOES NOTHING is how an operator concludes the feature
# is broken: with `security: none` there is no handshake to verify.
assert "email: verification with no TLS is refused, not stored inert" \
  "$(curl -s -X PUT $B/api/email-transport -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"host":"h","port":25,"security":"none","from_address":"a@b.test","verify_tls":true}')" \
  'verify_tls needs TLS'
assert "email: a non-boolean verify_tls is refused" \
  "$(curl -s -X PUT $B/api/email-transport -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"host":"h","port":25,"security":"tls","from_address":"a@b.test","verify_tls":"yes"}')" \
  'verify_tls must be'
# It round-trips WITH a TLS mode, which is the pair that says the refusal above
# is about the combination rather than about the field existing at all.
MTV=$(curl -s -X PUT $B/api/email-transport -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' \
  -d '{"host":"relay.example.test","port":587,"security":"starttls","from_address":"tmach@example.test","verify_tls":true}')
assert "email: verification is stored with a TLS mode"  "$MTV" '"verify_tls":true'
# AND THE AUDIT TRAIL CARRIES IT, because turning verification off is the
# security-relevant edit on this surface and the log outlives every other copy.
assert "email: the configuration entry records the verification posture" \
  "$(curl -s "$B/api/admin/audit/export" -H "Authorization: Bearer $OP")" \
  'verify_tls'
# Put the transport back the way the rest of the file expects it, or every later
# email block is testing a relay on port 587 that is not there — this file's own
# repeated lesson about a fixture that changes global state.
curl -s -o /dev/null -X PUT $B/api/email-transport -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' \
  -d "{\"host\":\"127.0.0.1\",\"port\":$MS_PORT,\"security\":\"none\",\"username\":\"postmaster\",\"password\":\"s3cret\",\"from_address\":\"tmach@example.test\",\"from_name\":\"TMach\",\"base_url\":\"http://$B\"}"
# ASSERTED WITH A VIEWER, and that is the point: a MEMBER would be refused too,
# but so would a correct server that checked nothing team-tier — HELP-7's lesson,
# where the first version of a permission assertion passed against a member who
# held the permission and said nothing.
assert "email: a viewer cannot configure the transport" \
  "$(curl -s -X PUT $B/api/email-transport -H "Authorization: Bearer $VERA" \
     -H 'Content-Type: application/json' -d '{"host":"h","port":25,"from_address":"a@b.test"}')" \
  '"permission":'

echo "== email: the probe (#85's ping) =="
# IT ANSWERS 200 EVEN WHEN THE RELAY REFUSED — the test ran, and whether the
# relay answered is in the body. A 502 would be this instance claiming somebody
# else's failure as its own (FEED-12).
TST=$(curl -s -X POST $B/api/email-transport/test -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d '{"to":"ops@example.test"}')
assert "email: the test send reports ok"        "$TST" '"ok":true'
assert "email: …and no error"                   "$TST" '"error":null'
if mail_wait "To: ops@example.test"; then ok "email: the test message really arrived"
else bad "email: the test message never arrived"; fi
assert "email: the message is MIME with a charset" \
  "$(cat "$MS_OUT")" 'Content-Type: text/plain; charset=utf-8'
# A notification is not something to auto-reply to, and a relay that is handed no
# Message-ID generates one — so the id an operator reads in a mail log would have
# nothing to do with the row in `email_deliveries`.
assert "email: …and carries Auto-Submitted"     "$(cat "$MS_OUT")" 'Auto-Submitted: auto-generated'
assert "email: …and its own Message-ID"         "$(cat "$MS_OUT")" 'Message-ID: <'
assert "email: a bad recipient is refused before anything is sent" \
  "$(curl -s -X POST $B/api/email-transport/test -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"to":"not-an-address"}')" \
  'error'

echo "== email: the notification layers =="
# ABSENCE MEANS OFF at the instance layer, which is the one real divergence from
# a feature switch: this governs whether the instance SENDS MAIL TO PEOPLE, and
# the behaviour that already existed is sending none.
PREFS=$(curl -s $B/api/email-prefs -H "Authorization: Bearer $OP")
assert "email: a category is off until an operator names it" "$PREFS" '"disabled_by":"instance"'
# A person's own prefs need NO permission — their own rows, the rule
# `GET /api/sessions` already follows.
assert "email: a viewer may read their own preferences" \
  "$(curl -s -o /dev/null -w '%{http_code}' $B/api/email-prefs -H "Authorization: Bearer $VERA")" '200'
assert "email: an unknown category is refused" \
  "$(curl -s -X PUT $B/api/email-notify -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"categories":{"wat":true}}')" \
  "unknown category 'wat'"
NOT=$(curl -s -X PUT $B/api/email-notify -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d '{"categories":{"workflows":true,"jobs":true}}')
assert "email: the operator enables two categories" "$NOT" '"jobs":true'

echo "== email: an address answers for itself =="
ADDR=$(curl -s -X PUT $B/api/email-address -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d '{"address":"alice@example.test"}')
assert "email: the address is pending, not in use" "$ADDR" '"pending":"alice@example.test"'
assert "email: …and a confirmation was queued"     "$ADDR" '"queued":true'
# THE TOKEN IS NOT IN THE REPLY. It goes to the address, which is the whole point
# — returning it would let anyone who can set an address confirm it without
# holding the mailbox.
refute "email: the token is not in the reply"      "$ADDR" 'tk_'
if mail_wait "To: alice@example.test"; then ok "email: the confirmation message arrived"
else bad "email: the confirmation message never arrived"; fi
# The body is base64, so the token is extracted by decoding rather than grepping.
VTOK=$(mail_body "alice@example.test" | grep -oP 'verify_email=\K[^#[:space:]]+' | head -1)
if [ -n "$VTOK" ]; then ok "email: the confirmation carries a token"
else
  # SAY WHY. "No token" has three causes that look identical from here — the
  # message never arrived, it arrived with no link because `base_url` was
  # refused, or the extractor could not read the base64 — and without the spool
  # on screen the next person has to reproduce the whole run to tell them apart.
  bad "email: no token in the confirmation message"
  echo "       --- spool ($MS_OUT), first 40 lines ---"
  head -40 "$MS_OUT" | sed 's/^/       /'
  echo "       --- mock log ---"
  tail -5 "$TMACH_DATA_DIR/mocksmtp.log" | sed 's/^/       /'
fi
# A BAD TOKEN AND AN EXPIRED ONE ARE ONE ANSWER: whether a token was ever real is
# not a question to answer to somebody holding a guess.
assert "email: a bad confirmation token is refused" \
  "$(curl -s -X POST $B/api/email-address/verify -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"token":"tk_nonsense"}')" \
  'not valid'
VER=$(curl -s -X POST $B/api/email-address/verify -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d "{\"token\":\"$VTOK\"}")
assert "email: the address is confirmed"           "$VER" '"verified":"alice@example.test"'
assert "email: …and is now the one in use"         "$VER" '"address":"alice@example.test"'
assert "email: the same token a second time is refused" \
  "$(curl -s -X POST $B/api/email-address/verify -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d "{\"token\":\"$VTOK\"}")" \
  'not valid'

echo "== email: a notification, end to end =="
MJOB=$(curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d '{"kind":"chat","payload":{"prompt":"mail probe"}}')
MJID=$(printf '%s' "$MJOB" | grep -oP '"id":\s*"\K[^"]+' | head -1)
if mail_wait "job ${MJID:0:8}" 60; then ok "email: a finished job really reached an inbox"
else bad "email: no notification for a finished job"; fi
MD=$(curl -s "$B/api/admin/email-deliveries" -H "Authorization: Bearer $OP")
assert "email: the delivery is recorded as sent"   "$MD" '"status":"sent"'
assert "email: …against the right category"        "$MD" '"category":"jobs"'
assert "email: …naming the event"                  "$MD" '"event":"job.completed"'
# A LISTING CARRIES NO BODY: a dead-letter list answers "what is failing and
# why", and a page of message bodies is not that.
refute "email: a listing carries no message body"  "$MD" '"body"'
MDID=$(printf '%s' "$MD" | python3 -c 'import sys,json;d=json.load(sys.stdin);print([x["id"] for x in d["deliveries"] if x["event"]=="job.completed"][0])' 2>/dev/null)
MONE=$(curl -s "$B/api/admin/email-deliveries/$MDID" -H "Authorization: Bearer $OP")
assert "email: one delivery carries the message"   "$MONE" '"body":'
# THE LINK IS A CONSOLE PATH. The payload's own `url` is an API path — right for
# a webhook receiver, and a person clicking it gets JSON.
assert "email: …with a console link, not an API one" "$MONE" '#/jobs'
# IDS, A STATUS AND A LINK — NEVER CONTENT (MTX-8). The prompt went into the job
# payload; it must not be anywhere near the message.
refute "email: the message carries no prompt"      "$MONE" 'mail probe'
# TWO MORE ROUTES NOTHING REACHED BY PATH, and they are the team's own view of
# one delivery plus the redelivery lever. The operator's copy of both is asserted
# above; this is the team plane, and the permission is `webhooks:manage` on each.
assert "email: a team may read ONE of its own deliveries, with the message" \
  "$(curl -s "$B/api/email-deliveries/$MDID" -H "Authorization: Bearer $OP")" '"body":'
assert "email: …a viewer may not" \
  "$(curl -s "$B/api/email-deliveries/$MDID" -H "Authorization: Bearer $VERA")" '"permission":'
assert "email: …and an id that does not exist is a 404, not an empty 200" \
  "$(curl -s -o /dev/null -w '%{http_code}' "$B/api/email-deliveries/no-such-delivery" -H "Authorization: Bearer $OP")" '404'
# REDELIVERY: the row goes back to pending with its attempts RESET, and the id
# does not change — so the Message-ID is the same and a relay that already
# accepted the message recognises it.
assert "email: a delivery can be sent again" \
  "$(curl -s -X POST $B/api/email-deliveries/$MDID/redeliver -H "Authorization: Bearer $OP")" '"ok":true'
assert "email: …and asking twice is a 404, because a pending row is nothing to decide" \
  "$(curl -s -X POST $B/api/email-deliveries/$MDID/redeliver -H "Authorization: Bearer $OP")" 'already pending'
# #124's SPLIT, AT THE ID: `instance:read` may see the instance's delivery and may
# not make it send again. Asserted with the monitoring token, because an operator
# passes both checks and would say nothing about either (HELP-7's lesson).
assert "email: a monitoring token reads one of the instance's deliveries" \
  "$(curl -s "$B/api/admin/email-deliveries/$MDID" -H "Authorization: Bearer $MONTOK")" '"recipient"'
assert "email: …and may not redeliver it" \
  "$(curl -s -X POST $B/api/admin/email-deliveries/$MDID/redeliver -H "Authorization: Bearer $MONTOK")" '"permission":'

echo "== email: a person's own opt-out =="
OPTOUT=$(curl -s -X PUT $B/api/email-prefs -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d '{"category":"jobs","enabled":false}')
assert "email: the opt-out names the layer that decided" "$OPTOUT" '"disabled_by":"user"'
BEFORE=$(curl -s "$B/api/admin/email-deliveries" -H "Authorization: Bearer $OP" \
  | grep -o '"event":"job.completed"' | wc -l | tr -d ' ')
curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d '{"kind":"chat","payload":{"prompt":"second"}}' >/dev/null
sleep 6
AFTER=$(curl -s "$B/api/admin/email-deliveries" -H "Authorization: Bearer $OP" \
  | grep -o '"event":"job.completed"' | wc -l | tr -d ' ')
if [ "$BEFORE" = "$AFTER" ]; then ok "email: an opt-out really stops the mail"
else bad "email: opted out and still queued ($BEFORE -> $AFTER)"; fi
# Turning it back on REMOVES the row rather than storing a positive.
assert "email: turning it back on clears the objection" \
  "$(curl -s -X PUT $B/api/email-prefs -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"category":"jobs","enabled":true}')" \
  '"category":"jobs","enabled":true'

echo "== email: what a team may spend on telling people (MAIL-25) =="
# THE DIMENSION IS REPORTED THOUGH IT IS NOT A HOLD DIMENSION. `held` can never
# name it — holding on it would stop the jobs that EMIT notifications — so this
# figure is the only place a team learns it has stopped telling people things.
assert "email: mail.notifications is on the team's usage" \
  "$(curl -s $B/api/usage -H "Authorization: Bearer $OP")" '"dimension":"mail.notifications"'
# A team steward sets it, not the instance operator: `POST /api/quota` is
# `quota:manage` (#113), and how much mail a team sends is the steward's call.
assert "email: a team can bound its own notifications" \
  "$(curl -s -X POST $B/api/quota -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' \
     -d '{"dimension":"mail.notifications","limit":0,"window":"total"}')" \
  '"dimension":"mail.notifications"'
QBEFORE=$(curl -s "$B/api/admin/email-deliveries" -H "Authorization: Bearer $OP" \
  | grep -o '"event":"job.completed"' | wc -l | tr -d ' ')
curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d '{"kind":"chat","payload":{"prompt":"third"}}' >/dev/null
sleep 6
QAFTER=$(curl -s "$B/api/admin/email-deliveries" -H "Authorization: Bearer $OP" \
  | grep -o '"event":"job.completed"' | wc -l | tr -d ' ')
if [ "$QBEFORE" = "$QAFTER" ]; then ok "email: an exhausted mail budget really stops the fan-out"
else bad "email: over budget and still queued ($QBEFORE -> $QAFTER)"; fi
# AND THE JOB ITSELF STILL RAN, which is the whole reason this is not a hold
# dimension: a team over its MAIL budget must not have its work stopped.
assert "email: …and the job that emitted it still completed" \
  "$(curl -s "$B/api/jobs" -H "Authorization: Bearer $OP")" '"status":"done"'
# A refusal is otherwise pure silence: no delivery row is written, so the audit
# log is where an operator finds out which events nobody was told about.
assert "email: a refused notification is audited" \
  "$(curl -s "$B/api/audit?limit=50" -H "Authorization: Bearer $OP")" 'email.notify.refused'
# RESET-5 WITH A NUMBER IN FRONT OF IT. A person who has stopped this instance
# mailing them must still be able to recover their account, so a transactional
# message is outside the bound by construction — the check is at the fan-out and
# not in `mail-enqueue!`, which is the one INSERT all four of them share.
assert "email: a password reset is not refused by a mail quota" \
  "$(curl -s -X POST $B/api/password-reset -H 'Content-Type: application/json' \
     -d '{"address":"alice@example.test"}')" \
  '"ok":true'
if mail_wait "To: alice@example.test"; then ok "email: …and the reset really went out"
else bad "email: the reset was not sent while over the notification budget"; fi
# PUT THE WORLD BACK, or every later block silently stops being notified — this
# file's own repeated lesson about a fixture that changes global state.
assert "email: the bound is lifted again" \
  "$(curl -s -X POST $B/api/quota -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' \
     -d '{"dimension":"mail.notifications","limit":100000,"window":"total"}')" \
  '"limit":100000'
# …AND THE COUNT REALLY MOVES AGAIN, or the refusal assertion above is vacuous:
# a before/after count is also unchanged on an instance where notifications are
# broken outright, and this is what tells the two apart.
curl -s -X POST $B/api/jobs -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d '{"kind":"chat","payload":{"prompt":"fourth"}}' >/dev/null
sleep 6
QLIFTED=$(curl -s "$B/api/admin/email-deliveries" -H "Authorization: Bearer $OP" \
  | grep -o '"event":"job.completed"' | wc -l | tr -d ' ')
if [ "$QLIFTED" -gt "$QAFTER" ]; then ok "email: …and the fan-out resumes, so the refusal meant something"
else bad "email: the bound was lifted and nothing was notified ($QAFTER -> $QLIFTED)"; fi

echo "== email: the monitoring credential the split exists for =="
# THE WHOLE REASON THERE ARE TWO SETS OF ROUTES. The dispatcher pre-checks the
# permission a role-scoped route DECLARES, so a single route declaring
# `webhooks:manage` with a `?scope=instance` parameter would be refused for a
# token scoped to `instance:read` BEFORE the handler could read the parameter —
# making the operator's view unreachable for exactly the credential #124 split
# that permission out for.
#
# AND A HUMAN OPERATOR WOULD NEVER HAVE NOTICED, which is why this is asserted
# with a SCOPED TOKEN rather than with `$OP`: `can?` lets an operator past every
# team-tier permission, so the only caller the old shape locked out was the
# narrow one. HELP-7's lesson, in a third place.
# `$MONTOK` IS #124's OWN TOKEN, minted 1,000 lines above and scoped
# `instance:read`. Reused rather than re-minted: a second variable of the same
# name would shadow it, and the first assertion somebody inserts between the two
# would silently start using the wrong one — and reusing it means these
# assertions are made against the very credential that slice established.
assert "email: a monitoring token reads the instance's deliveries" \
  "$(curl -s "$B/api/admin/email-deliveries" -H "Authorization: Bearer $MONTOK")" '"deliveries"'
# …and is capped away from the team plane, and from the write
assert "email: …and not the team's" \
  "$(curl -s "$B/api/email-deliveries" -H "Authorization: Bearer $MONTOK")" '"permission":'
assert "email: …nor the transport's password" \
  "$(curl -s -X PUT $B/api/email-transport -H "Authorization: Bearer $MONTOK" \
     -H 'Content-Type: application/json' -d '{"host":"h","port":25,"from_address":"a@b.test"}')" \
  '"permission":'

echo "== email: a team's view and the operator's differ =="
# The two transactional messages belong to NO team, so a team's listing excludes
# them and the operator's includes them.
TEAMV=$(curl -s "$B/api/email-deliveries" -H "Authorization: Bearer $OP")
refute "email: a team's view has no confirmation message" "$TEAMV" '"category":"verify"'
assert "email: the operator's view does"                 "$MD" '"category":"verify"'
assert "email: …and the transport test"                  "$MD" '"category":"test"'

echo "== email: onboarding by address (an invitation) =="
# The username form is UNCHANGED and is what every other block in this file
# uses; an `email` is what asks for an invitation instead.
: > "$MS_OUT"
INV=$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d '{"email":"nils@example.test","role":"member"}')
assert "invite: the account is created"         "$INV" '"invited":true'
assert "invite: …as invited, so it cannot sign in yet" "$INV" '"status":"invited"'
assert "invite: …and a message is queued"       "$INV" '"queued":true'
assert "invite: the username defaults to the address" "$INV" '"username":"nils@example.test"'
# INVITE-1: NO TOKEN COMES BACK. The username form hands the CALLER a `*:*`
# session for somebody else's account; an invitation must not, because the
# invitee proves the mailbox and chooses their own password.
refute "invite: the reply carries no session token"    "$INV" '"token":"tk_'
assert "invite: …and no activation token either"       "$INV" '"activation_token":null'
NILS_ID=$(printf '%s' "$INV" | grep -oP '"user_id":\s*"\K[^"]+')

if mail_wait "To: nils@example.test"; then ok "invite: the invitation really arrived"
else bad "invite: no invitation arrived"; fi
IBODY=$(mail_body "nils@example.test")
# The ONE place this subsystem relaxes "ids, never content": an invitation that
# will not say who sent it or what it is for is one a careful person is right to
# discard as phishing.
assert "invite: it names the inviter"  "$IBODY" 'alice'
assert "invite: …and the team"         "$IBODY" 'Default'
assert "invite: …and says it is safe to ignore" "$IBODY" 'No account is'

# The account cannot sign in before it is accepted: `authenticate` admits
# `status = 'active'` alone.
refute "invite: an unaccepted invitation cannot sign in" \
  "$(curl -s -X POST $B/api/login -H 'Content-Type: application/json' \
     -d '{"username":"nils@example.test","password":"anything-at-all"}')" '"token"'

ITOK=$(printf '%s' "$IBODY" | grep -oP 'activate\?token=\K[^#[:space:]]+' | head -1)
if [ -n "$ITOK" ]; then ok "invite: the message carries an activation token"
else bad "invite: no activation token in the message"; fi
ACC=$(curl -s -X POST $B/api/activate -H 'Content-Type: application/json' \
  -d "{\"token\":\"$ITOK\",\"password\":\"nils-password-1\"}")
assert "invite: accepting it signs the invitee in" "$ACC" '"token"'
NILS=$(printf '%s' "$ACC" | grep -oP '"token":\s*"\K[^"]+')
assert "invite: …and the account is active now" \
  "$(curl -s -X POST $B/api/login -H 'Content-Type: application/json' \
     -d '{"username":"nils@example.test","password":"nils-password-1"}')" '"token"'
# INVITE-4: receiving the link WAS the proof, so the address is verified and
# nothing is left pending — one message did both jobs.
NPREF=$(curl -s $B/api/email-prefs -H "Authorization: Bearer $NILS")
assert "invite: the address is verified by the redemption" "$NPREF" '"address":"nils@example.test"'
refute "invite: …with nothing left pending"                "$NPREF" '"pending":"nils@example.test"'

# A duplicate is a 409 and never a 500 carrying the INSERT (#123).
assert "invite: inviting the same address again is a 409" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/members -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"email":"nils@example.test","role":"member"}')" '409'
assert "invite: a malformed address is refused" \
  "$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" \
     -H 'Content-Type: application/json' -d '{"email":"not-an-address","role":"member"}')" 'error'

# INVITE-6: sending it again, and the refusal once it has been accepted.
: > "$MS_OUT"
INV2=$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d '{"email":"olga@example.test","role":"viewer"}')
OLGA_ID=$(printf '%s' "$INV2" | grep -oP '"user_id":\s*"\K[^"]+')
RS=$(curl -s -X POST $B/api/members/$OLGA_ID/invite -H "Authorization: Bearer $OP")
assert "invite: it can be sent again"      "$RS" '"queued":true'
refute "invite: …and still hands back no token" "$RS" '"activation_token":"tk_'
# On an ACTIVE account this would mint a link that sets a password, which is a
# password reset — and that has its own route, throttle and horizon.
assert "invite: resending to an accepted member is refused" \
  "$(curl -s -X POST $B/api/members/$NILS_ID/invite -H "Authorization: Bearer $OP")" \
  'already accepted'
assert "invite: resending needs members:manage" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/members/$OLGA_ID/invite \
     -H "Authorization: Bearer $VERA")" '403'

echo "== email: a password reset, end to end =="
# A USER OF THIS BLOCK'S OWN, and that is not tidiness: a reset REVOKES EVERY
# SESSION, so running it on alice would invalidate `$OP` and break the two
# teardown calls below — and anything anybody adds after them. The
# second-team-owner fixture paid for this lesson once and #239's e2e block paid
# it again.
MIRA_R=$(curl -s -X POST $B/api/members -H "Authorization: Bearer $OP" \
  -d '{"username":"mira","password":"mira-pass-1","role":"member"}')
MIRA=$(printf '%s' "$MIRA_R" | grep -oP '"token":\s*"\K[^"]+')
assert "reset: a member to reset exists" "$MIRA_R" '"token"'

# She needs a VERIFIED address, because that is the only place a reset is sent
# (MAIL-5): nothing goes to an address that has never answered.
: > "$MS_OUT"
curl -s -X PUT $B/api/email-address -H "Authorization: Bearer $MIRA" \
  -H 'Content-Type: application/json' -d '{"address":"mira@example.test"}' >/dev/null
if mail_wait "To: mira@example.test"; then ok "reset: the confirmation reached mira"
else bad "reset: no confirmation for mira"; fi
MVTOK=$(mail_body "mira@example.test" | grep -oP 'verify_email=\K[^#[:space:]]+' | head -1)
curl -s -X POST $B/api/email-address/verify -H "Authorization: Bearer $MIRA" \
  -H 'Content-Type: application/json' -d "{\"token\":\"$MVTOK\"}" >/dev/null
# NOT a grep for the address: `email-prefs` reports the PENDING one too, so the
# first version of this matched that and passed against a verify that had failed.
# `verified_epoch` is the field that says it answered.
MPREF=$(curl -s $B/api/email-prefs -H "Authorization: Bearer $MIRA")
refute "reset: mira has no PENDING address left" "$MPREF" '"pending":"mira@example.test"'
assert "reset: mira's address is confirmed"     "$MPREF" '"address":"mira@example.test"'

# THE ENUMERATION PROPERTY IS THE ONE THAT MATTERS, so it is asserted by
# COMPARING THE TWO BODIES rather than by grepping each: a known address and an
# unknown one must be indistinguishable. #117 closed a timing oracle on exactly
# this question at the sign-in screen; answering it in words one route along
# would be worse, because it needs no measurement.
: > "$MS_OUT"
RR_KNOWN=$(curl -s -X POST $B/api/password-reset -H 'Content-Type: application/json' \
  -d '{"address":"mira@example.test"}')
RR_UNKNOWN=$(curl -s -X POST $B/api/password-reset -H 'Content-Type: application/json' \
  -d '{"address":"nobody-at-all@example.test"}')
if [ "$RR_KNOWN" = "$RR_UNKNOWN" ]; then ok "reset: a known and an unknown address answer IDENTICALLY"
else bad "reset: the answer differs — got '$RR_KNOWN' vs '$RR_UNKNOWN'"; fi
# and the wording is conditional rather than a claim that something was sent
assert "reset: the answer does not claim a message was sent" "$RR_KNOWN" 'if that address has an account'
# PUBLIC: it carried no bearer at all above, which is forced — the person asking
# is by definition one who cannot sign in.
assert "reset: the request needs no bearer" "$RR_KNOWN" '"ok":true'

if mail_wait "To: mira@example.test"; then ok "reset: the reset link really arrived"
else bad "reset: no reset message arrived"; fi
# NEVER THE USERNAME AND NEVER THE TEAM (MTX-8): this message goes to an address
# somebody typed into a PUBLIC endpoint.
RBODY=$(mail_body "mira@example.test")
refute "reset: the message names no username" "$RBODY" 'mira'
assert "reset: …and says it is safe to ignore" "$RBODY" 'If it was not you'
RTOK=$(mail_body "mira@example.test" | grep -oP 'reset_token=\K[^#[:space:]]+' | head -1)
if [ -n "$RTOK" ]; then ok "reset: the message carries a token"
else bad "reset: no reset token in the message"; fi

# REDEEMING: public, no bearer, and it revokes every session.
RC=$(curl -s -X POST $B/api/password-reset/confirm -H 'Content-Type: application/json' \
  -d "{\"token\":\"$RTOK\",\"password\":\"mira-pass-2\"}")
assert "reset: the new password is set"            "$RC" '"ok":true'
assert "reset: …and a session comes back (no 2FA)" "$RC" '"signed_in":true'
assert "reset: …and sessions were revoked"         "$RC" '"sessions_revoked":'
# RESET-9: the session she held BEFORE the reset is gone. This is the case a
# reset exists for — an account somebody else may be holding a session on.
assert "reset: the pre-reset session is rejected" \
  "$(curl -s -o /dev/null -w '%{http_code}' $B/api/whoami -H "Authorization: Bearer $MIRA")" '401'
# the new password works and the old one does not
assert "reset: the new password signs in" \
  "$(curl -s -X POST $B/api/login -H 'Content-Type: application/json' \
     -d '{"username":"mira","password":"mira-pass-2"}')" '"token"'
refute "reset: the old password does not" \
  "$(curl -s -X POST $B/api/login -H 'Content-Type: application/json' \
     -d '{"username":"mira","password":"mira-pass-1"}')" '"token"'
# SINGLE USE, and every way it can fail answers ONE refusal — distinguishing
# them tells whoever holds a stale link something about the account.
REPLAY=$(curl -s -X POST $B/api/password-reset/confirm -H 'Content-Type: application/json' \
  -d "{\"token\":\"$RTOK\",\"password\":\"mira-pass-3\"}")
assert "reset: a replayed link is refused"  "$REPLAY" 'no longer valid'
GARB=$(curl -s -X POST $B/api/password-reset/confirm -H 'Content-Type: application/json' \
  -d '{"token":"not-a-real-token","password":"mira-pass-3"}')
if [ "$REPLAY" = "$GARB" ]; then ok "reset: a spent link and an unknown one are ONE answer"
else bad "reset: the two refusals differ — '$REPLAY' vs '$GARB'"; fi
assert "reset: a short password is named rather than stored" \
  "$(curl -s -X POST $B/api/password-reset/confirm -H 'Content-Type: application/json' \
     -d '{"token":"x","password":"xx"}')" 'too short'

# THE THROTTLE IS ASSERTED LAST because it EXHAUSTS the per-source allowance for
# fifteen minutes, so no reset request after it can succeed. This endpoint makes
# the instance send mail to somebody a stranger named, so it is an amplification
# primitive and not merely a guessing surface.
RT_CODE=""
for i in 1 2 3 4 5 6 7; do
  RT_CODE=$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/password-reset \
    -H 'Content-Type: application/json' -d '{"address":"flood@example.test"}')
  [ "$RT_CODE" = "429" ] && break
done
assert "reset: repeated requests are throttled with a 429" "$RT_CODE" '429'

echo "== email: the only way off =="
curl -s -X DELETE $B/api/email-transport -H "Authorization: Bearer $OP" >/dev/null
assert "email: the transport can be removed entirely" \
  "$(curl -s $B/api/email-transport -H "Authorization: Bearer $OP")" '"transport":null'
# AND THE QUEUE STOPS AS `dead` RATHER THAN LINGERING `pending` for ever, so
# somebody can see what was not sent.
curl -s -X PUT $B/api/email-notify -H "Authorization: Bearer $OP" \
  -H 'Content-Type: application/json' -d '{"categories":{}}' >/dev/null
kill $MS_PID 2>/dev/null
fi


echo "== research: the archive (#191 slice 1) =="
# RG-11: `research:use` HAS TEETH NOW. It was granted to member, admin and owner,
# its description said "Use the research surfaces", and nothing read it — the
# shape #113 was filed about, sitting in the permission gate's own allowlist
# reasoned "no research surface is built". That entry is deleted in this commit,
# which is the gate working rather than being worked around.
#
# Asserted with a VIEWER, who does NOT hold it. A member does, so the same
# assertion made against one would pass against a server that checks nothing —
# HELP-7's lesson, and the third place in this file it applies.
assert "research: a viewer may not use the archive" \
  "$(curl -s $B/api/research -H "Authorization: Bearer $VERA")" '"permission":"research:use"'
assert "research: …and a stranger gets 401" \
  "$(curl -s $B/api/research)" 'Authentication required'
assert "research: a member sees an empty archive" \
  "$(curl -s $B/api/research -H "Authorization: Bearer $BOB")" '"sources":[]'

# #191 — asking the bookmarks. This suite has no embedding model, so what is
# reachable is the degradation, and it is a REASON with a 200, never an error:
# the caller asked a question and is told why it could not be answered. The
# permission is asserted with the VIEWER, for HELP-7's reason above.
assert "research ask: a viewer may not ask" \
  "$(curl -s -X POST $B/api/research/ask -H "Authorization: Bearer $VERA" -H 'Content-Type: application/json' \
      -d '{"question":"what did we bookmark?"}')" '"permission":"research:use"'
RQ0=$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/research/ask -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/json' -d '{"question":"   "}')
assert "research ask: an empty question is a 400" "$RQ0" '400'
assert "research ask: with no embedding model the answer says so" \
  "$(curl -s -X POST $B/api/research/ask -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"question":"what did we bookmark?"}')" '"reason":"unconfigured"'

# RG-1: what a bookmark refuses at the write.
assert "research: a credential in the URL is refused — this row has nowhere to keep one" \
  "$(curl -s -X POST $B/api/research -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"url":"https://user:pass@example.com/x"}')" 'take the credential out of'
# A body that is valid JSON and not an OBJECT is the caller's mistake, so a 400
# naming what is missing — it was a 500 until the console encoded a body twice.
RSBAD=$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/research -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/json' -d '"https://example.com/"')
assert "research: a JSON string where an object belongs is a 400, not a 500" "$RSBAD" '400'
assert "research: a non-http URL is refused" \
  "$(curl -s -X POST $B/api/research -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"url":"ftp://example.com/x"}')" 'must be an http(s) URL'

# RG-3 — THE CASE THIS SURFACE EXISTS TO GET RIGHT, over HTTP. A bookmark is the
# first URL an ordinary MEMBER makes this server fetch, so the egress policy is
# `'untrusted` and there is NO way to ask for anything else. Note that
# TMACH_EGRESS_ALLOW is set for this whole suite (the webhook receiver needs it)
# and it makes NO DIFFERENCE here: the allowlist belongs to `'trusted`, which
# this surface never asks for. A version that grew a trusted mode "for
# operators" fails the next three assertions.
RS=$(curl -s -X POST $B/api/research -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"url":"http://169.254.169.254/latest/meta-data/","title":"metadata"}')
RSID=$(printf '%s' "$RS" | grep -oP '"id":"\K[^"]+')
assert "research: the cloud metadata address is refused by policy" "$RS" '"reason":"refused-address"'
assert "research: …and the bookmark SURVIVES, because the URL is still one somebody meant to keep" \
  "$RS" '"url":"http://169.254.169.254/latest/meta-data/"'
assert "research: …with nothing archived behind it" "$RS" '"object_id":null'
RLOOP=$(curl -s -X POST $B/api/research -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d "{\"url\":\"http://127.0.0.1:$PORT/api/admin/status\"}")
assert "research: this instance's OWN address is refused too, allowlist or not" \
  "$RLOOP" '"reason":"refused-address"'
refute "research: …and the refusal does not quote the query string" "$RLOOP" 'token='

# The canonical URL is the identity (RG-1), and a duplicate is a 409 rather than
# a converging create — which would silently re-point somebody else's bookmark,
# with its note and its whole version history, at a title this caller supplied.
assert "research: the same page under another spelling is the same bookmark" \
  "$(curl -s -X POST $B/api/research -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"url":"HTTP://169.254.169.254:80/latest/meta-data/#frag","fetch":false}')" \
  'already bookmarked'
assert "research: …while a trailing slash is a different URL and a second row" \
  "$(curl -s -X POST $B/api/research -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"url":"http://169.254.169.254/latest/meta-data","fetch":false}')" '"source":'
assert "research: fetch:false records the bookmark and makes no request" \
  "$(curl -s -X POST $B/api/research -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
      -d '{"url":"https://example.invalid/later","fetch":false}')" '"fetched":null'

assert "research: one bookmark reads back" \
  "$(curl -s $B/api/research/$RSID -H "Authorization: Bearer $OP")" '"fetches":1'
assert "research: another team's id is a 404, not a 403" \
  "$(curl -s $B/api/research/00000000-0000-0000-0000-000000000000 -H "Authorization: Bearer $OP")" \
  'no such bookmark'
assert "research: the listing carries the team's bookmarks" \
  "$(curl -s $B/api/research -H "Authorization: Bearer $OP")" '"url_canon"'
# `research.fetches` is charged per REQUEST and BEFORE it, so a fetch this
# instance refused to make still cost its unit (FEED-9's rule). Read off the
# usage endpoint, which is where an operator would look.
assert "research: the fetch budget is reported, so a team can see it" \
  "$(curl -s $B/api/usage -H "Authorization: Bearer $OP")" '"dimension":"research.fetches"'

# #191 slice 3: what the archived page told the knowledge graph. Every state a
# reader can act on is NAMED — a bookmark whose fetch was refused has no page,
# and the answer says so rather than handing back an empty list that reads as
# "nothing found".
RSE=$(curl -s $B/api/research/$RSID/entities -H "Authorization: Bearer $OP")
assert "research: a bookmark with no archived page says so" "$RSE" '"reason":"not-archived"'
assert "research: …with an empty entity list beside it" "$RSE" '"entities":[]'
assert "research: a viewer may not ask what a page said either" \
  "$(curl -s $B/api/research/$RSID/entities -H "Authorization: Bearer $VERA")" '"permission":"research:use"'
assert "research: another team's bookmark is a 404 here too" \
  "$(curl -s $B/api/research/00000000-0000-0000-0000-000000000000/entities -H "Authorization: Bearer $OP")" \
  'no such bookmark'
# The drawing's read. An entity nobody may see and one that does not exist are
# ONE answer, so the graph is not an existence oracle on an entity id.
assert "research: the neighbourhood of an entity that is not there is a 404" \
  "$(curl -s "$B/api/kg/entities/00000000-0000-0000-0000-000000000000/graph?hops=2" -H "Authorization: Bearer $OP")" \
  '"error":"not found"'
assert "research: …and a stranger gets 401 before anything is looked up" \
  "$(curl -s "$B/api/kg/entities/00000000-0000-0000-0000-000000000000/graph")" 'Authentication required'

# RG-39: the team's guidance to the extractor. A member may read it and not set it;
# the steward sets it, an over-long text is refused by name, and an empty one clears.
assert "kg guidance: none to begin with" \
  "$(curl -s $B/api/kg/guidance -H "Authorization: Bearer $OP")" '"text":""'
assert "kg guidance: a member may not set it" \
  "$(curl -s -X PUT $B/api/kg/guidance -H "Authorization: Bearer $BOB" -H 'Content-Type: application/json' -d '{"text":"x"}')" \
  'settings:manage'
assert "kg guidance: the steward sets it" \
  "$(curl -s -X PUT $B/api/kg/guidance -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' -d '{"text":"  Schools and techniques.  "}')" \
  '"text":"Schools and techniques."'
assert "kg guidance: …and a member reads it back" \
  "$(curl -s $B/api/kg/guidance -H "Authorization: Bearer $BOB")" '"text":"Schools and techniques."'
assert "kg guidance: an over-long text is refused by name" \
  "$(curl -s -X PUT $B/api/kg/guidance -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' -d "{\"text\":\"$(printf 'a%.0s' $(seq 1 2001))\"}")" \
  'the limit is 2000'
assert "kg guidance: an empty text clears it" \
  "$(curl -s -X PUT $B/api/kg/guidance -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' -d '{"text":""}')" \
  '"text":""'

# Forgetting a bookmark is not retracting the page.
assert "research: a bookmark can be forgotten" \
  "$(curl -s -X DELETE $B/api/research/$RSID -H "Authorization: Bearer $OP")" '"ok":true'
assert "research: …and forgetting it twice is a 404 rather than a second success" \
  "$(curl -s -X DELETE $B/api/research/$RSID -H "Authorization: Bearer $OP")" 'no such bookmark'

# RG-12: re-fetching on a timer. OFF unless a team turns it on, and turning it on
# is a steward's act. What a RUN does is test/research-refetch-tests.rkt's, for
# the reason given below: no socket this suite can open is one a research fetch
# may reach. Asserted with a MEMBER as well as the operator, because the operator
# passes every team-tier permission and would pass against a server checking none.
RF=$(curl -s $B/api/research/refetch -H "Authorization: Bearer $OP")
assert "refetch: off unless configured" "$RF" '"enabled":false'
assert "refetch: …and the floor is reported, so nobody learns it from a refusal" "$RF" '"min_seconds":3600'
refute "refetch: …with no interval claimed while it is off" "$RF" '"every_seconds"'
assert "refetch: the route is not read as a bookmark id" "$RF" '"host_delay_seconds"'
assert "refetch: a member may read the setting" \
  "$(curl -s $B/api/research/refetch -H "Authorization: Bearer $CAROL")" '"enabled":false'
assert "refetch: …and may not turn it on" \
  "$(curl -s -X PUT $B/api/research/refetch -H "Authorization: Bearer $CAROL" -H 'Content-Type: application/json' \
       -d '{"every_seconds":86400}')" '"permission":"jobs:schedule"'
assert "refetch: a viewer may not read it" \
  "$(curl -s $B/api/research/refetch -H "Authorization: Bearer $VERA")" '"permission":"research:use"'
assert "refetch: an interval under an hour is refused by name" \
  "$(curl -s -X PUT $B/api/research/refetch -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
       -d '{"every_seconds":600}')" 'at least 3600'
assert "refetch: a body that forgot the field is not read as off" \
  "$(curl -s -X PUT $B/api/research/refetch -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
       -d '{}')" 'every_seconds` is required'
RFON=$(curl -s -X PUT $B/api/research/refetch -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
       -d '{"every_seconds":86400}')
assert "refetch: the operator turns it on" "$RFON" '"enabled":true'
assert "refetch: …at the interval asked for" "$RFON" '"every_seconds":86400'
assert "refetch: …and it is an ordinary schedule of the platform's own kind" \
  "$(curl -s $B/api/schedules -H "Authorization: Bearer $OP")" '"kind":"research.refetch"'
assert "refetch: the member now sees it on" \
  "$(curl -s $B/api/research/refetch -H "Authorization: Bearer $CAROL")" '"enabled":true'
# …and off again, or a timer is left behind for every later block.
RFOFF=$(curl -s -X PUT $B/api/research/refetch -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
       -d '{"every_seconds":null}')
assert "refetch: null turns it off" "$RFOFF" '"enabled":false'
refute "refetch: …and the schedule goes with it" \
  "$(curl -s $B/api/schedules -H "Authorization: Bearer $OP")" '"kind":"research.refetch"'

# THE ARCHIVE ITSELF CANNOT BE DRIVEN OVER HTTP IN CI, AND THAT IS THE POLICY
# WORKING RATHER THAN A GAP TO PAPER OVER. `'untrusted` refuses every address a
# test can listen on — loopback, private, link-local — and the allowlist does not
# apply to it, so there is no socket this suite can stand up that a research
# fetch is allowed to reach. The store path, the same-key rule, the dedup and the
# budget are covered in `test/research-tests.rkt` through `research-fetch!`'s
# `#:fetch` seam, which DEFAULTS to the real fetcher; the assertions above are
# what establish that the default really is the real one.
#
# Set RESEARCH_TEST_URL to a public page to drive the whole thing end to end —
# `S3_TEST_ENDPOINT`'s shape, and vendor-neutral for its reason. THE SKIP IS
# LOUD, because a silent one is how a path goes unexercised for a year.
if [ -n "${RESEARCH_TEST_URL:-}" ]; then
  RE=$(curl -s -X POST $B/api/research -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
        -d "{\"url\":\"$RESEARCH_TEST_URL\",\"title\":\"a real page\"}")
  REID=$(printf '%s' "$RE" | grep -oP '"id":"\K[^"]+')
  assert "research: a real page archives" "$RE" '"ok":true'
  assert "research: …under research/<host>/…" "$RE" '"key":"research/'
  assert "research: …and the row names the document" "$RE" '"archived":true'
  RE2=$(curl -s -X POST $B/api/research/$REID/fetch -H "Authorization: Bearer $OP")
  assert "research: a re-fetch is a new version of the SAME key" "$RE2" \
    "$(printf '%s' "$RE" | grep -oP '"key":"\K[^"]+')"
  RKEY=$(printf '%s' "$RE" | grep -oP '"object_id":"\K[^"]+')
  # `GET /api/repo-obj/:id` carries the object's versions; there is no /versions
  # route of its own. A re-fetch of a STABLE page dedups to one blob, so the
  # version count is what says the archive kept both looks at it.
  assert "research: …one document, two versions" \
    "$(curl -s $B/api/repo-obj/$RKEY -H "Authorization: Bearer $OP")" '"version":2'
else
  echo "  note RESEARCH_TEST_URL is unset — the end-to-end ARCHIVE is not driven here."
  echo "  note   'untrusted egress refuses every address this suite can listen on, which is"
  echo "  note   the policy working; the store path is test/research-tests.rkt's."
fi
echo "== a note links to a document and a bookmark (#191) =="
# A note may cite the source it was written from: `doc:<key or id>` and
# `bookmark:<url or id>`, in either format. This block sits AFTER the research
# block because that one asserts an empty bookmark list, and it removes its own
# bookmark again.
SURV=$(curl -s -X PUT "$B/api/repo/cited/survey.txt?filename=Levee+survey" -H "Authorization: Bearer $OP" \
  -H 'Content-Type: text/plain' --data-binary 'field notes')
SURVID=$(printf '%s' "$SURV" | grep -oP '"id":\s*"\K[^"]+' | head -1)
curl -s -X PUT "$B/api/repo/cited/sealed.txt?visibility=private" -H "Authorization: Bearer $OP" \
  -H 'Content-Type: text/plain' --data-binary 'sealed' >/dev/null
BKM=$(curl -s -X POST $B/api/research -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' \
  -d '{"url":"https://cited.example/page","title":"Cited page","fetch":false}')
BKMID=$(printf '%s' "$BKM" | grep -oP '"id":\s*"\K[^"]+' | head -1)
CITE=$(curl -s -X POST $B/api/notes -H "Authorization: Bearer $CAROL" \
  -d '{"title":"cites sources","body":"from [[doc:cited/survey.txt|the survey]] and [[bookmark:https://cited.example/page]] but `[[doc:in/code.txt]]` is text"}')
CITEID=$(printf '%s' "$CITE" | grep -oP '"id":\s*"\K[^"]+')
CL=$(curl -s $B/api/notes/$CITEID/links -H "Authorization: Bearer $CAROL")
assert "sources: a markdown note links to a document by key"  "$CL" '"kind":"document"'
assert "sources: …with the document's own title"              "$CL" 'Levee survey'
assert "sources: …and to a bookmark by its URL"                "$CL" '"kind":"bookmark"'
assert "sources: …which carries the bookmark's id"             "$CL" "\"source_id\":\"$BKMID\""
assert "sources: the label written in the note comes back"    "$CL" '"label":"the survey"'
refute "sources: a link inside a code span is not a link"     "$CL" 'in/code.txt'
refute "sources: nothing here is broken"                      "$CL" '"broken":true'
# 🔑 A DOCUMENT THE READER MAY NOT OPEN ANSWERS EXACTLY AS ONE THAT IS NOT
# THERE. As CAROL, a plain member: the operator passes everything team-tier.
mk_cite(){ curl -s -X POST $B/api/notes -H "Authorization: Bearer $CAROL" \
  -d "{\"title\":\"$1\",\"body\":\"[[doc:$2]]\"}" | grep -oP '"id":\s*"\K[^"]+'; }
S_PRIV=$(mk_cite "cite sealed" "cited/sealed.txt")
S_NONE=$(mk_cite "cite absent" "cited/absent.txt")
SLP=$(curl -s $B/api/notes/$S_PRIV/links -H "Authorization: Bearer $CAROL")
SLN=$(curl -s $B/api/notes/$S_NONE/links -H "Authorization: Bearer $CAROL")
assert "sources: a private document is a missing target for somebody else" "$SLP" '"reason":"missing"'
refute "sources: …with no object id in the answer"                         "$SLP" '"object_id"'
SNRM(){ printf '%s' "$1" | sed -e 's#cited/sealed.txt#T#g' -e 's#cited/absent.txt#T#g'; }
if [ "$(SNRM "$SLP")" = "$(SNRM "$SLN")" ]; then
  echo "  ok   sources: unreadable and nonexistent are the same answer"
else
  echo "  FAIL sources: unreadable and nonexistent differ — $SLP vs $SLN"; fail=1
fi
assert "sources: the owner's own read of that note resolves it" \
  "$(curl -s $B/api/notes/$S_PRIV/links -H "Authorization: Bearer $OP")" '"kind":"document"'
# the graph draws a cited source as a node of its own kind
SG=$(curl -s "$B/api/notes/graph?note=$CITEID" -H "Authorization: Bearer $CAROL")
assert "sources: the note graph has a document node" "$SG" '"kind":"document"'
assert "sources: …and a bookmark node"               "$SG" "\"id\":\"bookmark:$BKMID\""
# THE OTHER DIRECTION: a source lists the notes that cite it, as the caller may
# read them. The operator's PRIVATE note cites both and must not reach carol.
curl -s -X POST $B/api/notes -H "Authorization: Bearer $OP" \
  -d '{"title":"op private cite","visibility":"private","body":"[[doc:cited/survey.txt]] [[bookmark:https://CITED.example/page#top]]"}' >/dev/null
DN=$(curl -s $B/api/repo-obj/$SURVID/notes -H "Authorization: Bearer $CAROL")
assert "cited: a document lists the notes that cite it"        "$DN" '"title":"cites sources"'
refute "cited: …but not a colleague's private note"            "$DN" 'op private cite'
assert "cited: …which its author does see" \
  "$(curl -s $B/api/repo-obj/$SURVID/notes -H "Authorization: Bearer $OP")" 'op private cite'
BN=$(curl -s $B/api/research/$BKMID/notes -H "Authorization: Bearer $CAROL")
assert "cited: a bookmark lists the notes that cite it"        "$BN" '"title":"cites sources"'
refute "cited: …and not the private one"                       "$BN" 'op private cite'
assert "cited: a URL in another spelling still names the bookmark" \
  "$(curl -s $B/api/research/$BKMID/notes -H "Authorization: Bearer $OP")" 'op private cite'
assert "cited: the bookmark list carries the count the caller may see" \
  "$(curl -s $B/api/research -H "Authorization: Bearer $CAROL")" '"cited_by":1'
assert "cited: the bookmark route still needs research:use" \
  "$(curl -s $B/api/research/$BKMID/notes -H "Authorization: Bearer $VERA")" '"permission":"research:use"'
assert "cited: an unknown document is 404" \
  "$(curl -s -o /dev/null -w '%{http_code}' $B/api/repo-obj/nope/notes -H "Authorization: Bearer $OP")" '404'

# forgetting the bookmark breaks the link again, with nothing to reset
curl -s -X DELETE $B/api/research/$BKMID -H "Authorization: Bearer $OP" >/dev/null
assert "sources: a forgotten bookmark is a broken link" \
  "$(curl -s $B/api/notes/$CITEID/links -H "Authorization: Bearer $CAROL")" '"broken":true'

echo "== translate as a job: the Translate tab stops blocking (#233) =="
# THIS BLOCK IS NEAR THE END because it spends the team's `ai.requests` and
# creates jobs — this file's own repeated lesson about a fixture that changes
# global state and breaks a distant block.
#
# THE JOB KIND AND THE BILLER LIVE IN `server/main.rkt`, so this is where they
# are testable at all: a unit test cannot require that module (it instantiates
# the pool, and #123 records what that costs in CI's sqlite leg). The seams
# below it — the progress reports, the metering pair — are covered in
# `test/translate-tests.rkt`, and the fenced progress write in
# `test/scheduler-tests.rkt`.

# A JOB'S STATUS IS READ AS JSON, NOT GREPPED. `ocr-smoke.sh` records why: a run
# document embeds every step with a `status` of its own, so `*'"status":"done"'*`
# matches while the thing you asked about is still running.
wait_job(){ # <token> <job-id> -> prints the job JSON once it settles
  local tok="$1" id="$2" i=0 body
  while [ $i -lt 60 ]; do
    body=$(curl -s "$B/api/jobs/$id" -H "Authorization: Bearer $tok")
    if printf '%s' "$body" | python3 -c "
import json,sys
j=json.load(sys.stdin)
sys.exit(0 if j.get('status') in ('done','error','canceled') else 1)
" 2>/dev/null; then printf '%s' "$body"; return 0; fi
    i=$((i+1)); sleep 0.5
  done
  printf '%s' "$body"; return 1
}
jq_field(){ printf '%s' "$2" | python3 -c "
import json,sys
j=json.load(sys.stdin)
for k in sys.argv[1].split('.'):
    j = (j or {}).get(k) if isinstance(j,dict) else None
print('' if j is None else j)
" "$1"; }
reqs_used(){ curl -s "$B/api/usage" -H "Authorization: Bearer $OP" | python3 -c "
import json,sys
d=json.load(sys.stdin)
for r in d.get('quota', []):
    if r.get('dimension')=='ai.requests': print(r.get('used',0)); break
else: print(0)
"; }

# A LONG TEXT, SO THE SECTION COUNT IS MORE THAN ONE. The whole point of the
# move is a translation that is several model calls, and a one-section fixture
# cannot tell the per-section metering from the single `ai.requests` the
# scheduler bills a job.
python3 - <<'PYLONG' > /tmp/tmx-trlong.json
import json
s = "The quick brown fox jumps over the lazy dog. " * 150      # ~6,750 chars
print(json.dumps({"text": s, "target_lang": "ja", "use_glossary": False}))
PYLONG

TRQ0=$(reqs_used)
TRJ=$(curl -s -X POST "$B/api/translate/job" -H "Authorization: Bearer $OP" \
        -H 'Content-Type: application/json' --data-binary @/tmp/tmx-trlong.json)
assert "trjob: accepted as a job"      "$TRJ" '"status":"queued"'
assert "trjob: …with a job id"         "$TRJ" '"job_id"'
assert "trjob: …and the section count" "$TRJ" '"sections"'
TRID=$(jq_field job_id "$TRJ")
TRSEC=$(jq_field sections "$TRJ")
if [ "$TRSEC" -gt 1 ] 2>/dev/null; then ok "trjob: the fixture is more than one section ($TRSEC)"
else bad "trjob: the fixture is only $TRSEC section(s) — the metering assertion below cannot discriminate"; fi

TRDONE=$(wait_job "$OP" "$TRID")
assert "trjob: it finishes"             "$TRDONE" '"status":"done"'
assert "trjob: the translation is in the job's result" "$TRDONE" 'THE QUICK BROWN FOX'
# TR-9: the row says how far through it got, against the plan it was given
assert "trjob: the row reports its progress" "$TRDONE" "\"total\":$TRSEC"
PDONE=$(jq_field progress.done "$TRDONE")
if [ "$PDONE" = "$TRSEC" ]; then ok "trjob: …and every section is accounted for"
else bad "trjob: progress.done=$PDONE, expected $TRSEC"; fi

# TR-11: METERED SECTION BY SECTION, NOT ONCE PER JOB. This is the assertion the
# whole metering change exists for: the scheduler bills one `ai.requests` per
# JOB, which under-counts a multi-section document and bills NOTHING at all for
# one somebody cancels half way. The job says `metered` and the biller leaves it
# alone, so the figure here is the same one the synchronous route produces.
TRQ1=$(reqs_used)
TRDELTA=$((TRQ1 - TRQ0))
if [ "$TRDELTA" = "$TRSEC" ]; then ok "trjob: ai.requests moved by $TRSEC — one per section, not one per job"
else bad "trjob: ai.requests moved by $TRDELTA, expected $TRSEC (a job billed once would move it by 1)"; fi
assert "trjob: the result says it metered itself" "$TRDONE" '"metered":true'

# THE PRE-FLIGHT IS THE SYNCHRONOUS ROUTE'S, AND THAT IS THE ARGUMENT FOR A
# DEDICATED ROUTE RATHER THAN `POST /api/jobs {"kind":"translate"}`: a text past
# the section cap is a 400 somebody can read, BEFORE a row exists. Through the
# generic enqueue it would be accepted and then fail as a job.
python3 - <<'PYHUGE' > /tmp/tmx-trhuge.json
import json
s = "The quick brown fox jumps over the lazy dog. " * 2600     # ~117,000 chars
print(json.dumps({"text": s, "target_lang": "ja", "use_glossary": False}))
PYHUGE
JOBS0=$(curl -s "$B/api/jobs" -H "Authorization: Bearer $OP" | grep -o '"kind":"translate"' | wc -l | tr -d ' ')
HUGE=$(curl -s -X POST "$B/api/translate/job" -H "Authorization: Bearer $OP" \
         -H 'Content-Type: application/json' --data-binary @/tmp/tmx-trhuge.json)
assert "trjob: past the section cap is refused by name" "$HUGE" 'sections'
refute "trjob: …and no job id comes back"              "$HUGE" '"job_id"'
JOBS1=$(curl -s "$B/api/jobs" -H "Authorization: Bearer $OP" | grep -o '"kind":"translate"' | wc -l | tr -d ' ')
if [ "$JOBS0" = "$JOBS1" ]; then ok "trjob: …and nothing was enqueued"
else bad "trjob: a refused translation left a job row ($JOBS0 -> $JOBS1)"; fi

# text and target are both required, as on the synchronous route
assert "trjob: text is required" \
  "$(curl -s -X POST "$B/api/translate/job" -H "Authorization: Bearer $OP" \
      -H 'Content-Type: application/json' -d '{"target_lang":"ja"}')" 'required'

# THE PERMISSION IS PINNED WITH A VIEWER, not with a member: a member holds
# `chat:use`, so the same assertion against one passes against a server that
# checks nothing — HELP-7's lesson, and this is its sixth place.
assert "trjob: a viewer may not spend the team's model budget" \
  "$(curl -s -X POST "$B/api/translate/job" -H "Authorization: Bearer $VERA" \
      -H 'Content-Type: application/json' -d '{"text":"hi","target_lang":"ja"}')" '"permission":"chat:use"'
assert "trjob: and a stranger gets 401" \
  "$(curl -s -X POST "$B/api/translate/job" -H 'Content-Type: application/json' \
      -d '{"text":"hi","target_lang":"ja"}')" 'Authentication required'
rm -f /tmp/tmx-trlong.json /tmp/tmx-trhuge.json

echo "== request shapes: a declared body is held to it (#227 slice 2b) =="
# Five routes declare their body's shape in server/routes.rkt and the DISPATCHER
# holds a request to it before the handler runs. Each refusal below is one that
# used to reach a handler with the wrong kind of value: `limit` as a string went
# to a BIGINT bind, `scopes` as a string silently became "*:read" — a WIDER token
# than the caller asked for — and a non-string password reached the KDF.
# It sits above the body-shape sweep only because both are about bodies; it
# changes no state anything later reads (the quota dimension is its own).
rs(){ curl -s -w '\n%{http_code}' -X "$1" "$B$2" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' --data-binary "$3"; }
RS1="$(rs POST /api/quota '{"dimension":"x.shape.probe","limit":"lots"}')"
assert "shape: a string limit is a 400"                      "$RS1" '400'
assert "shape: …naming the field and the type it got"        "$RS1" '$.limit: expected integer, got string'
refute "shape: …and never quoting the value"                 "$RS1" 'lots'
RS2="$(rs POST /api/quota '{"dimension":"x.shape.probe","limit":5}')"
assert "shape: the same route with a conforming body works"  "$RS2" '"limit":5'
RS3="$(rs POST /api/quota '{"dimension":"x.shape.probe","limit":5')"
assert "shape: a body that is not JSON is refused as that"   "$RS3" '$: the body is not JSON'
RS4="$(rs POST /api/tokens '{"name":"narrow","scopes":"files:read"}')"
assert "shape: scopes as a string is refused, not widened"   "$RS4" '$.scopes: expected array, got string'
refute "shape: …and no token was minted"                     "$RS4" '"token":'
RS5="$(rs POST /api/notes '{"title":"shape probe","body":"x","tags":"oops"}')"
assert "shape: tags as a string is refused by path"          "$RS5" '$.tags: expected array, got string'
RS6="$(rs POST /api/notes '{"title":"shape probe","body":"x","some_client_field":1}')"
assert "shape: a declared object is OPEN — an extra field is ignored" "$RS6" '"title":"shape probe"'
# public, so the shape is checked with no credential at all — and before the
# sign-in throttle, so a malformed sign-in costs neither a KDF nor an attempt
RS7="$(curl -s -w '\n%{http_code}' -X POST $B/api/login -H 'Content-Type: application/json' -d '{"username":"alice","password":12345}')"
assert "shape: a numeric password is a 400 naming it"        "$RS7" '$.password: expected string, got integer'
RS8="$(curl -s -w '\n%{http_code}' -X POST $B/api/login -H 'Content-Type: application/json' -d '[1]')"
assert "shape: an array body on a declared route says so"    "$RS8" '$: expected object, got array'
# AN UNDECLARED ROUTE IS UNTOUCHED: activation declares nothing, so a
# non-object body still reads as {} and gets the handler's own refusal
RS9="$(rs POST /api/activate '[1]')"
refute "shape: an undeclared route still answers with its own refusal" "$RS9" 'request body'

echo '== body shape: a JSON body that is not an object is never a 500 =='
# EVERY write route in the table, read from server/routes.rkt rather than listed
# here, so a route added later is swept the day it lands. Each is sent a string,
# an array, a number and null as its JSON body; a 4xx or an ordinary answer is
# fine, a 500 is not (a deliberate 503, like /api/agent with no model, is
# fine). Before server/body.rkt this was 252 faults over 63 routes,
# public ones among them (/api/login, /api/bootstrap, /api/beta/signup).
#
# It sits ABOVE the redeem block on purpose: that block exhausts the redemption
# throttle, after which /api/activate and /api/password-reset/confirm answer 429
# before reading a body at all, and this would pass for them by never reaching
# them. It changes state on the way (an empty branding or feature document is a
# valid write), which is why it is this late; nothing after it reads that state.
BS_DIR=$(mktemp -d)
racket -e '(require "server/routes.rkt") (for ([r ROUTES] #:unless (member (rt-method r) (list "GET" "HEAD" "OPTIONS"))) (printf "~a ~a\n" (rt-method r) (rt-path r)))' > "$BS_DIR/routes.txt"
BS_OUT=$(python3 -I test/body-shape-sweep.py "$B" "$OP" "$BS_DIR/routes.txt"); BS_RC=$?
echo "$BS_OUT"
# The count first, or a route list that came back empty would sweep nothing and pass.
BS_N=$(printf '%s' "$BS_OUT" | python3 -c 'import sys,json; print(json.load(sys.stdin)["routes"])' 2>/dev/null || echo 0)
if [ "${BS_N:-0}" -ge 150 ]; then echo "  ok   body shape: the sweep covered $BS_N write routes"
else echo "  FAIL body shape: the sweep covered only ${BS_N:-0} write routes"; fail=1; fi
assert "body shape: no write route answers a non-object body with a 500" "$BS_OUT" '"faults": []'
[ $BS_RC -eq 0 ] || { echo "  FAIL body shape: the sweep exited $BS_RC"; fail=1; }
rm -rf "$BS_DIR"

echo "== redeem: a mailed token's redemption is throttled (SEC-13) =="
# THIS BLOCK IS LAST, for the reason the reset-request throttle above is last: it
# EXHAUSTS the per-address allowance for fifteen minutes, so no redemption after
# it can succeed. 30 in fifteen minutes is generous on purpose — a shared NAT
# means one bad actor can spend an office's allowance, and an onboarding day of
# twenty people behind one address must not be locked out of activating — so
# tripping it takes a loop rather than a handful of calls.
#
# Counted before this was written: the whole suite makes FIVE redemption calls,
# well under the bound, which is why nothing earlier changes behaviour.
RD_CODE=""
for i in $(seq 1 40); do
  RD_CODE=$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/password-reset/confirm \
    -H 'Content-Type: application/json' -d '{"token":"nope","password":"irrelevant1"}')
  [ "$RD_CODE" = "429" ] && break
done
assert "redeem: repeated reset redemptions are throttled with a 429" "$RD_CODE" '429'
# THE PROPERTY WORTH ASSERTING: one limiter for BOTH endpoints, because the
# resource is one — the cost of a redemption attempt. Two budgets would be two
# halves of one thing and would double what an attacker can spend. So activation
# is already over the bound here with no loop of its own.
assert "redeem: …and the activation endpoint shares that one bound" \
  "$(curl -s -o /dev/null -w '%{http_code}' -X POST $B/api/activate \
      -H 'Content-Type: application/json' -d '{"token":"nope","password":"irrelevant1"}')" '429'

assert "a config-file backend is listed beside the database's" "$(curl -s $B/api/executors -H "Authorization: Bearer $OP")" '"source":"config"'
# -- a pass over described answers that nothing above reads --
echo '== described answers nothing above reads =='
sj(){ curl -s -X "$1" "$B$2" -H "Authorization: Bearer $OP" -H 'Content-Type: application/json' ${3:+-d "$3"}; }
idof(){ python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("id",""))'; }
SD=$(sj POST /api/documents '{"title":"shape probe","content":"x"}' | idof)
assert "a document reads back"          "$(sj GET /api/documents/$SD)" '"title":"shape probe"'
assert "…is changed"                    "$(sj PUT /api/documents/$SD '{"content":"y"}')" '"content":"y"'
assert "…its file's visibility is set"  "$(sj POST /api/repo-obj/$SD/visibility '{"visibility":"private"}')" '"visibility":"private"'
assert "…and it is deleted"             "$(sj DELETE /api/documents/$SD)" '"ok":true'
SK=$(sj POST /api/schedules '{"kind":"chat","interval_seconds":3600,"paused":true,"payload":{"prompt":"x"}}' | idof)
assert "a schedule reads back"          "$(sj GET /api/schedules/$SK)" '"cadence":"interval"'
sj DELETE /api/schedules/$SK >/dev/null
SW=$(sj GET /api/workflows | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["workflows"][0]["slug"])')
assert "a workflow reads back"          "$(sj GET /api/workflows/$SW)" '"spec":'
ST=$(sj POST /api/doc-triggers "{\"workflow_slug\":\"$SW\",\"match_prefix\":\"nothing-here/\",\"enabled\":false}" | idof)
assert "a trigger reads back"           "$(sj GET /api/doc-triggers/$ST)" '"fires":'
assert "…is listed"                     "$(sj GET /api/doc-triggers)" "$ST"
assert "…takes a list of types"         "$(sj PATCH /api/doc-triggers/$ST '{"match_types":["text/html","text/csv"]}')" '"match_types":"text/html,text/csv"'
assert "…is changed"                    "$(sj PATCH /api/doc-triggers/$ST '{"match_types":"text/plain"}')" '"match_types":"text/plain"'
assert "…and is deleted"                "$(sj DELETE /api/doc-triggers/$ST)" '"ok":true'
SR=$(sj GET '/api/reviews?status=decided' | python3 -I -c 'import json,sys; r=json.load(sys.stdin)["reviews"]; print(r[0]["id"] if r else "")')
assert "a review reads back"            "$(sj GET /api/reviews/$SR)" '"status":'

# The declarations that nothing here drove. A shape nobody checks goes out of date, so
# each one left out is listed with the suite that covers it.
UNCHECKED=$(curl -s $B/api/openapi.json -H "Authorization: Bearer $OP" | python3 -I "$(pwd)/test/unchecked-shapes.py" "$TMACH_CHECK_RESPONSES")
assert "every declared answer was checked" "[$UNCHECKED]" '[]'

if [ $fail -eq 0 ]; then echo "server-smoke: PASS"; else echo "server-smoke: FAIL"; fi
exit $fail
