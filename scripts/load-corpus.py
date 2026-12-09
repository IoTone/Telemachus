#!/usr/bin/env python3
"""Load a folder of Markdown documents into TMach as one corpus, and make it searchable.

    python3 -I scripts/load-corpus.py --token-file ~/tmach-stage/token \
        --dir refimpl/racketmaximus/examples/corpora/pickleball --prefix pickleball/

Every *.md in --dir except README.md is uploaded to <prefix><file name>
(PUT /api/repo/<key>), which adds a version when the key already exists. Then the
two drains run, in order, until each reports nothing left: Index Documents
(extract the text) and Embed Documents (chunk and embed it). Diana's /ask, and
search by meaning, read only what Embed Documents has finished.

The token is read from a file and never printed. --base defaults to the staged
instance (scripts/stage-voice.sh). --raise-budget sets the team's daily
ai.requests and ai.tokens.total limits high enough for a demo; it needs an
operator or team owner token (quota:manage). Exit 0 when every file landed and
both drains finished.
"""
import argparse
import json
import pathlib
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
ap.add_argument("--base", default="http://127.0.0.1:8965")
ap.add_argument("--token-file", required=True)
ap.add_argument("--dir", required=True)
ap.add_argument("--prefix", required=True)
ap.add_argument("--visibility", default="team", choices=["team", "private"])
ap.add_argument("--raise-budget", action="store_true")
args = ap.parse_args()

BASE = args.base.rstrip("/")
prefix = args.prefix.strip().strip("/") + "/"
folder = pathlib.Path(args.dir).expanduser()
token_path = pathlib.Path(args.token_file).expanduser()
if not folder.is_dir():
    sys.exit(f"load-corpus: no directory {folder}")
if not token_path.is_file():
    sys.exit(f"load-corpus: no token file {token_path}")
TOKEN = token_path.read_text().strip()


def call(method, path, body=None, content_type="application/json"):
    data = None
    if body is not None:
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
    req = urllib.request.Request(BASE + path, data=data, method=method,
                                 headers={"Authorization": "Bearer " + TOKEN,
                                          "Content-Type": content_type})
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        # the server's own refusal, never the request (which carries the token)
        try:
            detail = json.loads(e.read()).get("error", "")
        except ValueError:
            detail = "(the answer was not JSON)"
        return e.code, {"error": detail}
    except urllib.error.URLError as e:
        sys.exit(f"load-corpus: cannot reach {BASE}: {e.reason}")


if args.raise_budget:
    for dim in ("ai.requests", "ai.tokens.total"):
        st, j = call("POST", "/api/quota", {"dimension": dim, "limit": 1000000, "window": "day"})
        if st != 200:
            sys.exit(f"load-corpus: raising {dim} answered {st}: {j.get('error')}")
    print("budget: ai.requests and ai.tokens.total raised to 1,000,000 a day")

files = sorted(p for p in folder.glob("*.md") if p.name.lower() != "readme.md")
if not files:
    sys.exit(f"load-corpus: no Markdown documents in {folder}")
failed = []
for f in files:
    key = prefix + f.name
    q = urllib.parse.urlencode({"filename": f.name, "visibility": args.visibility})
    st, j = call("PUT", "/api/repo/" + urllib.parse.quote(key) + "?" + q,
                 f.read_bytes(), "text/markdown")
    ok = st in (200, 201)
    print(("  put  " if ok else "  FAIL ") + key + ("" if ok else f"  {st} {j.get('error')}"))
    if not ok:
        failed.append(key)
if failed:
    sys.exit(f"load-corpus: {len(failed)} document(s) did not upload")


def drain(slug, label):
    """Run a drain until its lister finds nothing; a drain caps each run's batch."""
    for n in range(1, 21):
        st, run = call("POST", f"/api/workflows/{slug}/run", {"input": {}})
        if st not in (200, 201, 202):
            sys.exit(f"load-corpus: {label} would not start: {st} {run.get('error')}")
        rid = run.get("id") or run.get("run", {}).get("id")
        for _ in range(600):
            st, run = call("GET", f"/api/runs/{rid}")
            if run.get("status") in ("done", "error", "canceled"):
                break
            time.sleep(1)
        else:
            sys.exit(f"load-corpus: {label} run {rid} did not finish in ten minutes")
        if run.get("status") != "done":
            sys.exit(f"load-corpus: {label} run {rid} ended {run.get('status')}: {run.get('error')}")
        found = None
        for s in run.get("steps", []):
            if s.get("step_id", s.get("id")) == "find":
                out = s.get("output") or {}
                res = out.get("result", out) if isinstance(out, dict) else out
                found = len(res) if isinstance(res, list) else None
        print(f"  {label}: run {n} took {found if found is not None else '?'} document(s)")
        if not found:
            return
    sys.exit(f"load-corpus: {label} was still finding documents after 20 runs")


drain("index-documents", "index")
drain("embed-documents", "embed")
print(f"done: {len(files)} document(s) under {prefix}")
