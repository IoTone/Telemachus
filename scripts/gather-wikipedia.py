#!/usr/bin/env python3
"""Gather Wikipedia articles into a folder of Markdown documents, one per article.

    python3 -I scripts/gather-wikipedia.py \
        --topics refimpl/racketmaximus/examples/corpora/kendo/topics.json \
        --out ~/tmach-stage/corpora/kendo

The topics file names, per language, the articles to fetch:

    {"en": [{"slug": "kendo", "title": "Kendo"}, ...],
     "ja": [{"slug": "kendo", "title": "剣道"}, ...]}

Each article is written to <out>/<lang>/<slug>.md as plain text with Markdown
headings, under a line naming its source URL, the revision it was taken from
and the licence. Reference sections (notes, references, external links and the
like) are dropped. A README.md listing every article and its revision is
written beside them; scripts/load-corpus.py skips README.md.

Wikipedia text is CC BY-SA 4.0: keep the source line on every document and the
README beside them, and do not commit the gathered text to this repository.

--lang limits the run to one language. Nothing is written for an article that
is missing or too short; each is reported, and the exit status is 1 when any
article in the list was not gathered, so a stale title cannot go unnoticed.
"""
import argparse
import datetime
import json
import pathlib
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

# Wikimedia asks automated clients for a descriptive User-Agent naming the tool.
UA = "TMach-corpus-gatherer/1.0 (+https://github.com/IoTone/Telemachus)"
PAUSE = 1.0          # seconds between requests: one at a time, as the API etiquette asks
MIN_CHARS = 400      # below this an article is a stub and is not worth a document
DROP = {
    "en": {"references", "external links", "see also", "further reading", "notes",
           "bibliography", "sources", "citations", "footnotes", "notes and references"},
    "ja": {"脚注", "出典", "参考文献", "関連項目", "外部リンク", "注釈", "参考資料", "関連書籍"},
}
SLUG = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")

ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
ap.add_argument("--topics", required=True)
ap.add_argument("--out", required=True)
ap.add_argument("--lang", choices=sorted(DROP))
args = ap.parse_args()

topics_path = pathlib.Path(args.topics).expanduser()
if not topics_path.is_file():
    sys.exit(f"gather-wikipedia: no topics file {topics_path}")
try:
    topics = json.loads(topics_path.read_text(encoding="utf-8"))
except ValueError as e:
    sys.exit(f"gather-wikipedia: {topics_path} is not JSON: {e}")
out_root = pathlib.Path(args.out).expanduser()
langs = [args.lang] if args.lang else [l for l in topics if l in DROP]
unknown = [l for l in topics if l not in DROP]
if unknown:
    sys.exit(f"gather-wikipedia: no section rules for language(s) {unknown}; known: {sorted(DROP)}")
for lang in langs:
    for t in topics.get(lang, []):
        if not SLUG.match(t.get("slug", "")) or not t.get("title"):
            sys.exit(f"gather-wikipedia: bad entry in {lang}: {t!r} (needs an a-z0-9- slug and a title)")


def fetch(lang, title):
    q = urllib.parse.urlencode({
        "action": "query", "format": "json", "formatversion": "2", "redirects": "1",
        "prop": "extracts|info|revisions", "explaintext": "1", "exsectionformat": "wiki",
        "inprop": "url", "rvprop": "ids", "titles": title})
    req = urllib.request.Request(f"https://{lang}.wikipedia.org/w/api.php?{q}",
                                 headers={"User-Agent": UA})
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                pages = json.loads(r.read()).get("query", {}).get("pages", [])
                return pages[0] if pages else None
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504) or attempt == 2:
                raise
        except urllib.error.URLError:
            if attempt == 2:
                raise
        time.sleep(5 * (attempt + 1))


def to_markdown(lang, text):
    """Wiki-style '== Heading ==' lines become Markdown; reference sections are dropped."""
    out, skip_level = [], None
    for line in text.splitlines():
        m = re.match(r"^(={2,6})\s*(.*?)\s*\1\s*$", line)
        if m:
            level = len(m.group(1))
            if skip_level is not None and level > skip_level:
                continue
            skip_level = None
            if m.group(2).strip().lower() in DROP[lang]:
                skip_level = level
                continue
            out.append("")
            out.append("#" * level + " " + m.group(2))
            out.append("")
        elif skip_level is None:
            out.append(line)
    return re.sub(r"\n{3,}", "\n\n", "\n".join(out)).strip()


today = datetime.date.today().isoformat()
missing = []
for lang in langs:
    folder = out_root / lang
    folder.mkdir(parents=True, exist_ok=True)
    rows = []
    for t in topics.get(lang, []):
        time.sleep(PAUSE)
        try:
            page = fetch(lang, t["title"])
        except (urllib.error.URLError, OSError) as e:
            print(f"  FAIL {lang} {t['title']}: {e}")
            missing.append(f"{lang}:{t['title']}")
            continue
        if not page or page.get("missing") or not page.get("extract"):
            print(f"  MISS {lang} {t['title']}: no such article")
            missing.append(f"{lang}:{t['title']}")
            continue
        body = to_markdown(lang, page["extract"])
        if len(body) < MIN_CHARS:
            print(f"  STUB {lang} {t['title']}: {len(body)} characters, not written")
            missing.append(f"{lang}:{t['title']}")
            continue
        title, url = page["title"], page.get("fullurl", "")
        rev = (page.get("revisions") or [{}])[0].get("revid", "?")
        source = (f"出典: [{title}]({url})（版 {rev}、{today} 取得）。ウィキペディアの記事で、CC BY-SA 4.0 で提供されています。"
                  if lang == "ja" else
                  f"Source: [{title}]({url}) (revision {rev}, retrieved {today}). Text from Wikipedia, available under CC BY-SA 4.0.")
        doc = f"# {title}\n\n{source}\n\n{body}\n"
        tmp = folder / (t["slug"] + ".md.tmp")
        tmp.write_text(doc, encoding="utf-8")
        tmp.replace(folder / (t["slug"] + ".md"))      # a reader never sees half a file
        rows.append(f"| `{t['slug']}.md` | [{title}]({url}) | {rev} |")
        print(f"  got  {lang} {t['slug']}.md  {len(body):>6} characters  ({title})")
    readme = (f"# Wikipedia articles ({lang}), gathered {today}\n\n"
              "Text from Wikipedia, available under CC BY-SA 4.0 "
              "(https://creativecommons.org/licenses/by-sa/4.0/). Each document names the "
              "article and revision it was taken from; reference sections were removed.\n\n"
              "| File | Article | Revision |\n|---|---|---|\n" + "\n".join(rows) + "\n")
    (folder / "README.md").write_text(readme, encoding="utf-8")
    print(f"{lang}: {len(rows)} document(s) in {folder}")

if missing:
    print(f"gather-wikipedia: {len(missing)} article(s) not gathered: {', '.join(missing)}")
    sys.exit(1)
