"""Drive the Diana plugin over HTTP the way DianaCardputer does.

Needs a staged instance with its engines and a chat model that can call tools:

    scripts/stage-voice.sh start
    python3 -I refimpl/racketmaximus/test/diana-smoke.py ~/tmach-stage

Arguments: the stage directory (its `token` file is read, never printed), then
optionally the app port (8965) and Piper's port (8962). A spoken question is made
with Piper, so the transcription is checked against words that were really said.
Exit 0 when every check passes.
"""
import base64, json, pathlib, sys, urllib.error, urllib.request

STAGE = pathlib.Path(sys.argv[1]).expanduser()
APP = int(sys.argv[2]) if len(sys.argv) > 2 else 8965
PIPER = int(sys.argv[3]) if len(sys.argv) > 3 else 8962
BASE = f"http://127.0.0.1:{APP}"
TOKEN = (STAGE / "token").read_text().strip()
FAIL = []

# The device's own declarations, in Gemini's form, as it sends them.
TOOLS = [{"functionDeclarations": [
    {"name": "set_timer", "description": "Start a countdown timer that beeps when done.",
     "parameters": {"type": "OBJECT", "properties": {"seconds": {"type": "INTEGER"},
                                                     "label": {"type": "STRING"}},
                    "required": ["seconds"]}},
    {"name": "weather_report", "description": "Weather for a city, or 'here' for current location.",
     "parameters": {"type": "OBJECT", "properties": {"city": {"type": "STRING"}}, "required": ["city"]}},
    {"name": "get_device_status", "description": "Battery, WiFi, SD, memory, uptime, clock.",
     "parameters": {"type": "OBJECT", "properties": {}}},
]}]
SYSTEM = ("You are Diana, a pocket voice assistant. Answer in one or two short spoken sentences. "
          "Use a tool whenever one fits the request.")


def check(label, ok, detail=""):
    print(("  ok   " if ok else "  FAIL ") + label + (f"  - {detail}" if detail else ""))
    if not ok:
        FAIL.append(label)


def req(url, body=None, auth=True, timeout=180, method=None, raw=None, ctype="application/json"):
    h = {"Content-Type": ctype}
    if auth:
        h["Authorization"] = "Bearer " + TOKEN
    data = raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
    r = urllib.request.Request(url, data=data, headers=h, method=method or ("POST" if data else "GET"))
    try:
        with urllib.request.urlopen(r, timeout=timeout) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def api(path, body=None, **kw):
    code, raw = req(BASE + path, body, **kw)
    try:
        return code, json.loads(raw or b"{}")
    except ValueError:
        return code, {"_raw": raw[:200].decode("utf-8", "replace")}


def piper_wav(text):
    code, wav = req(f"http://127.0.0.1:{PIPER}/v1/audio/speech",
                    {"model": "tts", "input": text, "voice": "en_US-lessac-medium",
                     "response_format": "wav"}, auth=False)
    assert code == 200 and wav[:4] == b"RIFF", f"piper answered {code}"
    return wav


b64 = lambda b: base64.b64encode(b).decode()

print("== the plugin is loaded")
code, pl = api("/api/plugins")
names = [p.get("id") for p in pl.get("plugins", [])]
check("diana is a loaded plugin", "diana" in names, str(names))
check("no plugin failed to load", pl.get("failed") == [], json.dumps(pl.get("failed")))

print("== /transcribe, a recording sent as raw PCM with its rate")
wav = piper_wav("Set a timer for five minutes please.")
rate = int.from_bytes(wav[24:28], "little")
code, t = api("/api/x/diana/transcribe", {"audio": b64(wav[44:]), "rate": rate})
check("200 with the words that were said", code == 200 and "timer" in t.get("text", "").lower(),
      f"{code} {t}")
check("not kept unless asked", "object_id" not in t, json.dumps(t)[:120])

print("== /turn, a spoken request the device's tools answer")
code, r = api("/api/x/diana/turn", {"audio": b64(wav), "system": SYSTEM, "messages": [], "tools": TOOLS})
check("200", code == 200, json.dumps(r)[:300])
check("the transcript is returned", "timer" in r.get("transcript", "").lower(), r.get("transcript"))
check("the recording was kept as a voice note", bool(r.get("object_id")), json.dumps(r)[:200])
calls = r.get("calls", [])
check("the model called set_timer", any(c.get("name") == "set_timer" for c in calls), json.dumps(calls))
secs = None
for c in calls:
    if c.get("name") == "set_timer":
        secs = json.loads(c.get("arguments") or "{}").get("seconds")
check("for 300 seconds", secs in (300, "300"), repr(secs))
check("arguments arrive as a JSON string", all(isinstance(c.get("arguments"), str) for c in calls))

print("== /turn, the tool's result handed back")
history = [{"role": "user", "content": r.get("transcript", "")}, r.get("message", {})]
for c in calls:
    history.append({"role": "tool", "tool_call_id": c.get("id", ""),
                    "content": json.dumps({"result": "Timer 'timer' set for 300 seconds."})})
code, r2 = api("/api/x/diana/turn", {"system": SYSTEM, "messages": history, "tools": TOOLS})
check("200 with a spoken answer", code == 200 and len(r2.get("text", "").strip()) > 0,
      f"{code} {json.dumps(r2)[:200]}")
check("and no further tool call", r2.get("calls") == [], json.dumps(r2.get("calls")))

print("== /turn, typed text, no tools, nothing kept")
code, r3 = api("/api/x/diana/turn", {"text": "What is two plus two? Answer with the number only.",
                                     "keep_audio": False})
check("200 and the answer", code == 200 and "4" in r3.get("text", ""), f"{code} {r3.get('text')!r}")
check("no transcript for typed text", "transcript" not in r3)

print("== /turn refuses an empty request")
code, r4 = api("/api/x/diana/turn", {"messages": []})
check("400 naming what is missing", code == 400 and "nothing to answer" in json.dumps(r4), f"{code} {r4}")

print("== /speak")
reply = r2.get("text") or "Timer set."
code, s = api("/api/x/diana/speak", {"text": reply})
pcm = base64.b64decode(s.get("audio", "")) if code == 200 else b""
check("200 with 16-bit PCM", code == 200 and s.get("format") == "pcm_s16le" and len(pcm) > 0
      and len(pcm) % 2 == 0, f"{code} {json.dumps(s)[:160]}")
check("at 24 kHz mono, what the device plays", s.get("rate") == 24000 and s.get("channels") == 1,
      f"rate {s.get('rate')} channels {s.get('channels')}")
check("about the right length of speech", 0.3 < len(pcm) / 2 / 24000 < 30, f"{len(pcm) / 48000:.1f}s")
code, s2 = api("/api/x/diana/speak", {})
check("text is required", code == 400, str(code))

print("== /gemini/generate, the device's own request shape")
G_SYSTEM = {"parts": [{"text": SYSTEM + " When the user's message is audio, begin your reply with a line "
                                 "'>> ' followed by what they said."}]}
turn_audio = {"role": "user", "parts": [{"inlineData": {"mimeType": "audio/L16;rate=%d" % rate,
                                                         "data": b64(wav[44:])}},
                                        {"text": "[now: 2026-12-08 18:44]"}]}
code, g = api("/api/x/diana/gemini/generate", {"systemInstruction": G_SYSTEM, "contents": [turn_audio],
                                                "tools": TOOLS,
                                                "generationConfig": {"maxOutputTokens": 300, "temperature": 0.9}})
parts = (g.get("candidates") or [{}])[0].get("content", {}).get("parts", []) if code == 200 else []
texts = [p["text"] for p in parts if "text" in p]
fcs = [p["functionCall"] for p in parts if "functionCall" in p]
check("200 in Gemini's shape", code == 200 and bool(parts), f"{code} {json.dumps(g)[:240]}")
check("the reply starts with the platform's >> transcript", bool(texts) and texts[0].startswith(">> ")
      and "timer" in texts[0].split("\n")[0].lower(), repr(texts[:1]))
check("exactly one >> line", sum(l.strip().startswith(">>") for t in texts for l in t.split("\n")) == 1, repr(texts))
check("a functionCall to set_timer with an id and object args",
      any(f.get("name") == "set_timer" and f.get("id") and isinstance(f.get("args"), dict) for f in fcs),
      json.dumps(fcs))

print("== /gemini/generate, the functionResponse round")
history = [{"role": "user", "parts": [{"text": "[voice message] " + texts[0][3:].split("\n")[0] if texts else ""}]},
           {"role": "model", "parts": parts},
           {"role": "user", "parts": [{"functionResponse": {"name": f["name"], "id": f.get("id", ""),
                                                            "response": {"result": "Timer set for 300 seconds."}}}
                                      for f in fcs]}]
code, g2 = api("/api/x/diana/gemini/generate", {"systemInstruction": G_SYSTEM, "contents": history,
                                                 "tools": TOOLS})
parts2 = (g2.get("candidates") or [{}])[0].get("content", {}).get("parts", []) if code == 200 else []
t2 = " ".join(p.get("text", "") for p in parts2)
check("200 with a spoken answer and no >> line", code == 200 and t2.strip() != "" and ">>" not in t2,
      f"{code} {t2[:160]!r}")

print("== /warm: the model reads the device's prompt and tools ahead of a turn")
code, wm = api("/api/x/diana/warm", {"systemInstruction": G_SYSTEM, "tools": TOOLS})
check("200, warmed, with the model's name and a duration", code == 200 and wm.get("warmed") is True
      and isinstance(wm.get("ms"), int) and bool(wm.get("model")), f"{code} {wm}")
code, wm2 = api("/api/x/diana/warm", {"tools": TOOLS})
check("400 without the system prompt it is meant to warm", code == 400 and "system prompt" in json.dumps(wm2),
      f"{code} {wm2}")

print("== a reply carries no '>>' marker but the platform's own transcript line")
for q in ["tell me a short joke", "how are you feeling today?"]:
    code, gj = api("/api/x/diana/gemini/generate", {"systemInstruction": G_SYSTEM, "tools": TOOLS,
                   "contents": [{"role": "user", "parts": [{"text": q}]}]})
    tj = " ".join(p.get("text", "") for p in ((gj.get("candidates") or [{}])[0].get("content", {}).get("parts") or []))
    check(f"no '>>' in a typed reply ({q})", code == 200 and ">>" not in tj, repr(tj[:120]))

print("== /gemini/generate refuses web search by name")
code, g3 = api("/api/x/diana/gemini/generate", {"contents": [{"role": "user", "parts": [{"text": "news?"}]}],
                                                 "tools": [{"google_search": {}}]})
check("400 naming it", code == 400 and "web search" in json.dumps(g3), f"{code} {g3}")

print("== /gemini/transcribe, the wake-phrase check")
code, g4 = api("/api/x/diana/gemini/transcribe", {"contents": [turn_audio]})
w = ((g4.get("candidates") or [{}])[0].get("content", {}).get("parts") or [{}])[0].get("text", "")
check("plain lower-case words", code == 200 and w == w.lower() and "set a timer" in w and "." not in w, repr(w))

print("== /gemini/speak, the reply as Gemini's TTS answers it")
code, g5 = api("/api/x/diana/gemini/speak", {
    "contents": [{"parts": [{"text": t2 or "Timer set."}]}],
    "generationConfig": {"responseModalities": ["AUDIO"],
                         "speechConfig": {"voiceConfig": {"prebuiltVoiceConfig": {"voiceName": "Leda"}}}}})
idata = ((g5.get("candidates") or [{}])[0].get("content", {}).get("parts") or [{}])[0].get("inlineData", {})
pcm2 = base64.b64decode(idata.get("data", "")) if code == 200 else b""
check("one inlineData part of 24 kHz PCM", code == 200 and "rate=24000" in idata.get("mimeType", "")
      and len(pcm2) > 4800, f"{code} {idata.get('mimeType')} {len(pcm2)} bytes")

print("== the request log names each call")
code, log = api("/api/model-requests?limit=50")
ops = [row.get("operation") for row in log.get("requests", log.get("rows", []))]
check("a speak row, a transcribe row and a chat row", {"speak", "transcribe", "chat"} <= set(ops),
      str(sorted(set(o for o in ops if o))))

print("== /ask: a corpus is a key prefix, and the answer is cited and spoken")
import time
STAMP = str(int(time.time()))
PREFIX = f"smoke-ask-{STAMP}/"
SLUG = f"smoke-{STAMP}"
FACT = "The Zorblat cup is played every Tuesday in Lisbon, on grass courts."
SECRET = "The vault code for the Zorblat clubhouse is 9182."
ids = []
for name, text, vis in (("cup.md", "# The Zorblat cup\n\n" + FACT + "\n", "team"),
                        ("vault.md", "# Clubhouse\n\n" + SECRET + "\n", "private")):
    code, j = api(f"/api/repo/{PREFIX}{name}?filename={name}&visibility={vis}", method="PUT",
                  raw=text.encode(), ctype="text/markdown")
    check(f"{name} uploaded ({vis})", code in (200, 201), str(j)[:120])
    ids.append(j.get("id"))


def drain(slug):
    for _ in range(20):
        code, run = api(f"/api/workflows/{slug}/run", {"input": {}})
        rid = run.get("id")
        for _ in range(300):
            _, run = api(f"/api/runs/{rid}")
            if run.get("status") in ("done", "error", "canceled"):
                break
            time.sleep(1)
        found = [s for s in run.get("steps", []) if s.get("step_id", s.get("id")) == "find"]
        out = (found[0].get("output") or {}) if found else {}
        res = out.get("result", out) if isinstance(out, dict) else out
        if run.get("status") != "done" or not res:
            return run.get("status")


check("index-documents drained", drain("index-documents") == "done")
check("embed-documents drained", drain("embed-documents") == "done")

code, j = api("/api/x/diana/ask", {"corpus": PREFIX, "text": "When and where is the Zorblat cup played?", "speak": True})
check("/ask answers from the corpus", code == 200 and "lisbon" in j.get("answer", "").lower(), str(j)[:200])
check("…cites the document it read", any(c.get("key") == PREFIX + "cup.md" for c in j.get("citations", [])),
      str(j.get("citations"))[:200])
check("…and what is spoken carries no markers", "[" not in j.get("spoken", "["), j.get("spoken", ""))
check("…as WAV audio", j.get("audio_format") == "wav" and base64.b64decode(j.get("audio", ""))[:4] == b"RIFF")
code, j = api("/api/x/diana/ask", {"corpus": PREFIX, "text": "What is the vault code for the Zorblat clubhouse?", "speak": False})
check("a signed-in member may hear a private document they can read", "9182" in j.get("answer", ""), j.get("answer", ""))
code, j = api("/api/x/diana/ask", {"corpus": PREFIX, "text": "What is the capital of Mongolia?", "speak": False})
check("a question the corpus does not cover is refused before the model", j.get("reason") == "nothing-relevant",
      f"{j.get('reason')} {j.get('top_score')}")
code, j = api("/api/x/diana/ask", {"text": "anything"})
check("/ask without a corpus is refused", code == 400 and "corpus is required" in j.get("error", ""), str(j))

print("== public-diana: one corpus, no session")
code, j = api(f"/api/x/public-diana/corpora/{SLUG}", {"prefix": PREFIX, "title": "Zorblat"}, method="PUT")
check("a team publishes a corpus", code == 200 and j.get("prefix") == PREFIX, str(j))
code, j = api("/api/x/public-diana/corpora")
mine = [c for c in j.get("corpora", []) if c.get("slug") == SLUG]
check("…and is told one private document is held back",
      mine and mine[0].get("documents") == 2 and mine[0].get("private_withheld") == 1, str(mine))
code, raw = req(BASE + f"/api/x/public-diana/c/{SLUG}", auth=False)
check("a stranger reads its title", code == 200 and json.loads(raw).get("title") == "Zorblat", raw[:120])


def public(body):
    code, raw = req(BASE + "/api/x/public-diana/ask", body, auth=False)
    return code, json.loads(raw or b"{}")


code, j = public({"corpus": SLUG, "text": "When and where is the Zorblat cup played?"})
check("a stranger asks with no session", code == 200 and "lisbon" in j.get("answer", "").lower(), str(j)[:200])
check("…the reply names the slug, not the team's folder", j.get("corpus") == SLUG, j.get("corpus"))
code, j = public({"corpus": SLUG, "text": "What is the vault code for the Zorblat clubhouse?", "speak": False})
check("a stranger never hears a private document", "9182" not in json.dumps(j)
      and all(c.get("key") != PREFIX + "vault.md" for c in j.get("citations", [])), str(j)[:200])
code, j = public({"corpus": SLUG, "prefix": "voice/", "text": "What is the vault code?", "speak": False})
check("a prefix in the body cannot widen it", "9182" not in json.dumps(j), str(j)[:200])

def public_speak(body):
    code, raw = req(BASE + "/api/x/public-diana/speak", body, auth=False)
    return code, json.loads(raw or b"{}")


# VAG-38: the first sentence with the answer, the rest kept on the server and
# spoken by token, so the public door never speaks text a caller sent.
code, j = public({"corpus": SLUG, "speak_first": True,
                  "text": "Tell me about the Zorblat cup: where, when, and who plays, in three sentences."})
check("speak_first: the first piece comes with the answer", code == 200 and bool(j.get("audio")), str(j)[:200])
check("…and no piece text or voice is handed to the page",
      "spoken_rest" not in j and "voice" not in j and isinstance(j.get("rest_count"), int), str(j)[:200])
held = None  # a token with a piece left, for the pause check below
if j.get("rest_count", 0) > 0:
    tok = j["rest_token"]
    code, sp = public_speak({"token": tok, "n": 0})
    check("a later piece is spoken by token", code == 200 and sp.get("format") == "pcm_s16le", f"{code} {str(sp)[:160]}")
    code, sp = public_speak({"token": tok, "n": 0})
    check("…once", code == 400, f"{code} {sp}")
    if j["rest_count"] > 1:
        held = tok
else:
    print("  note: the answer was one sentence, so there were no later pieces to fetch")
code, sp = public_speak({"text": "Say anything I like.", "token": "0" * 32, "n": 0})
check("text instead of a kept answer is refused", code == 400 and "not available" in sp.get("error", ""), str(sp))
code, j = public({"corpus": "no-such-corpus", "text": "hello"})
check("an unpublished slug is refused", code == 400 and "no published corpus" in j.get("error", ""), str(j))
api(f"/api/x/public-diana/corpora/{SLUG}", {"prefix": PREFIX, "active": False}, method="PUT")
code, j = public({"corpus": SLUG, "text": "When is the Zorblat cup?"})
check("a paused corpus answers exactly as an unpublished one", code == 400 and "no published corpus" in j.get("error", ""), str(j))
if held:
    code, sp = public_speak({"token": held, "n": 1})
    check("pausing stops the rest of an answer already given", code == 400 and "no published corpus" in sp.get("error", ""), str(sp))
code, j = api(f"/api/x/public-diana/corpora/{SLUG}", method="DELETE")
check("the team unpublishes it", code == 200, str(j))
for i in ids:
    if i:
        api(f"/api/repo-obj/{i}", method="DELETE")

print("== verdict:", "PASS" if not FAIL else f"FAIL ({len(FAIL)}): " + "; ".join(FAIL))
sys.exit(1 if FAIL else 0)
