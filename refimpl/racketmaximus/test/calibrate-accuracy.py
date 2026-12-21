#!/usr/bin/env python3
"""Score a box's chat and speech engines on the browser bench's fixed set.

The set is plugins/browser-worker/landing/bench-set.json, the same file the
browser page scores itself on, so a box and a phone are compared on the same
items. The four rules in that file's `rules` block are implemented here a
second time (the page's are in score.js); a change to either is a change to the
set's version.

Not a suite: it needs live endpoints. Standard library only.

  python3 -I test/calibrate-accuracy.py \
      --chat-url http://127.0.0.1:11434/v1/chat/completions --chat-model qwen2.5:7b \
      --speech-url http://127.0.0.1:8880/v1/audio/speech --speech-model kokoro --voice af_heart \
      --stt-url http://127.0.0.1:8080/v1/audio/transcriptions --stt-model whisper-large-v3-turbo

Any of the three parts may be left out. Speech out needs both the speech and
the transcription endpoint: each sentence is synthesised, transcribed, and
scored against the sentence. The record goes to stdout as JSON.
"""
import argparse
import json
import pathlib
import re
import statistics
import sys
import time
import unicodedata
import urllib.error
import urllib.request
import uuid

HERE = pathlib.Path(__file__).resolve().parent
SET_PATH = HERE.parent / "plugins" / "browser-worker" / "landing" / "bench-set.json"
JA = re.compile(r"[぀-ヿ㐀-鿿]")


def normalize(s):
    s = unicodedata.normalize("NFKC", str(s or "")).lower()
    s = "".join(c for c in s if c.isalnum() or c.isspace())
    return " ".join(s.split())


def edits(a, b):
    prev = list(range(len(b) + 1))
    for i in range(1, len(a) + 1):
        diag, prev[0] = prev[0], i
        for j in range(1, len(b) + 1):
            up = prev[j]
            prev[j] = min(prev[j] + 1, prev[j - 1] + 1, diag + (a[i - 1] != b[j - 1]))
            diag = up
    return prev[len(b)]


def error_rate(hyp, ref):
    r, h = normalize(ref), normalize(hyp)
    by_char = " " not in r and bool(JA.search(r))
    R = list(r.replace(" ", "")) if by_char else r.split()
    H = list(h.replace(" ", "")) if by_char else h.split()
    unit = "char" if by_char else "word"
    if not R:
        return (1.0 if H else 0.0), unit
    return edits(H, R) / len(R), unit


def in_language(text, lang):
    ja = len(JA.findall(text or ""))
    if lang == "ja":
        return ja > 0
    letters = sum(1 for c in (text or "") if c.isalpha())
    return True if letters == 0 else ja / letters < 0.3


def answer_correct(answer, item):
    a = normalize(answer)
    facts = all(any(normalize(alt) in a for alt in group) for group in item["must"])
    lang = in_language(answer, item["lang"])
    return facts and lang, facts, lang


def post(url, body, headers, raw=False, timeout=180):
    req = urllib.request.Request(url, data=body, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            data = r.read()
    except urllib.error.HTTPError as e:
        detail = e.read()[:300].decode("utf-8", "replace")
        sys.exit(f"calibrate-accuracy: {url} answered HTTP {e.code}: {detail}")
    except urllib.error.URLError as e:
        sys.exit(f"calibrate-accuracy: {url} could not be reached: {e.reason}")
    return data if raw else json.loads(data)


def auth(key):
    return {"Authorization": f"Bearer {key}"} if key else {}


def r3(x):
    return None if x is None else round(x, 3)


def run_chat(a, s):
    items = []
    for it in s["chat"]:
        body = {"model": a.chat_model, "temperature": 0, "max_tokens": 96, "stream": False,
                "messages": [{"role": "system", "content": s["system"]},
                             {"role": "user", "content": f"Passage: {it['passage']}\nQuestion: {it['question']}"}]}
        if a.no_think:
            # a reasoning model (qwen3.5) otherwise spends the whole reply budget thinking and
            # answers with empty content; ollama's OpenAI endpoint honours this and ignores `think`
            body["reasoning_effort"] = "none"
        t0 = time.monotonic()
        resp = post(a.chat_url, json.dumps(body).encode(), {"Content-Type": "application/json", **auth(a.key)})
        total = time.monotonic() - t0
        msg = (resp.get("choices") or [{}])[0].get("message", {})
        text = re.sub(r"<think>.*?</think>", "", msg.get("content") or "", flags=re.S).strip()
        ok, facts, lang = answer_correct(text, it)
        items.append({"id": it["id"], "lang": it["lang"], "answer": text, "correct": ok,
                      "facts": facts, "language": lang, "total_s": r3(total)})
    correct = sum(1 for x in items if x["correct"])
    return {"model": a.chat_model, "url": a.chat_url, "no_think": a.no_think, "correct": correct, "of": len(items),
            "total_s_median": r3(statistics.median(x["total_s"] for x in items)), "items": items}


def multipart(fields, fname, data, ctype):
    b = uuid.uuid4().hex
    out = b""
    for k, v in fields.items():
        out += f"--{b}\r\nContent-Disposition: form-data; name=\"{k}\"\r\n\r\n{v}\r\n".encode()
    out += (f"--{b}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"{fname}\"\r\n"
            f"Content-Type: {ctype}\r\n\r\n").encode() + data + f"\r\n--{b}--\r\n".encode()
    return out, f"multipart/form-data; boundary={b}"


def wav_seconds(wav):
    # RIFF: byte rate at 28, the data chunk found by walking the chunks
    if wav[:4] != b"RIFF":
        return None
    rate = int.from_bytes(wav[28:32], "little")
    i = 12
    while i + 8 <= len(wav):
        cid, size = wav[i:i + 4], int.from_bytes(wav[i + 4:i + 8], "little")
        if cid == b"data":
            return size / rate if rate else None
        i += 8 + size
    return None


def run_speech(a, s):
    items = []
    for sentence in s["read"]:
        body = {"model": a.speech_model, "input": sentence, "voice": a.voice, "response_format": "wav"}
        t0 = time.monotonic()
        wav = post(a.speech_url, json.dumps(body).encode(), {"Content-Type": "application/json", **auth(a.key)}, raw=True)
        synth = time.monotonic() - t0
        audio = wav_seconds(wav)
        payload, ctype = multipart({"model": a.stt_model, "response_format": "json"}, "s.wav", wav, "audio/wav")
        t1 = time.monotonic()
        heard = post(a.stt_url, payload, {"Content-Type": ctype, **auth(a.key)}).get("text", "").strip()
        rate, unit = error_rate(heard, sentence)
        items.append({"sentence": sentence, "heard": heard, "error_rate": r3(rate), "unit": unit,
                      "synth_s": r3(synth), "audio_s": r3(audio),
                      "synth_rtf": r3(synth / audio) if audio else None,
                      "transcribe_s": r3(time.monotonic() - t1)})
    return {"voice": f"{a.speech_model}/{a.voice}", "judge": a.stt_model,
            "error_rate_mean": r3(statistics.mean(x["error_rate"] for x in items)),
            "synth_rtf_median": r3(statistics.median(x["synth_rtf"] for x in items if x["synth_rtf"] is not None)),
            "first_sentence_synth_s": items[0]["synth_s"] if items else None, "items": items}


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--box", default=None, help="a name for the machine, carried into the record")
    p.add_argument("--chat-url"); p.add_argument("--chat-model")
    p.add_argument("--no-think", action="store_true",
                   help="ask a reasoning model not to think (reasoning_effort none), as the browser page does")
    p.add_argument("--speech-url"); p.add_argument("--speech-model", default="kokoro")
    p.add_argument("--voice", default="af_heart")
    p.add_argument("--stt-url"); p.add_argument("--stt-model", default="whisper-1")
    p.add_argument("--key", default=None, help="a bearer for the endpoints, if they need one")
    a = p.parse_args()
    s = json.loads(SET_PATH.read_text())
    rec = {"set_version": s["version"], "box": a.box, "when": time.strftime("%Y-%m-%dT%H:%M:%S%z")}
    if a.chat_url:
        if not a.chat_model:
            sys.exit("calibrate-accuracy: --chat-url needs --chat-model")
        rec["chat"] = run_chat(a, s)
    if a.speech_url or a.stt_url:
        if not (a.speech_url and a.stt_url):
            sys.exit("calibrate-accuracy: speech out needs both --speech-url and --stt-url")
        rec["speech_out"] = run_speech(a, s)
    if len(rec) == 3:
        sys.exit("calibrate-accuracy: nothing to run; give --chat-url, or --speech-url with --stt-url")
    print(json.dumps(rec, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
