# The kendo corpus

A deeper corpus than pickleball, for trying Diana on a specialised subject in
English and in Japanese: the equipment, the kata, technique and mindset terms,
grading and titles, the federations and championships, the sword schools kendo
descends from, and the people who shaped it.

Unlike `../pickleball`, the documents are **not in this repository**. They are
Wikipedia articles, gathered when you build the corpus, and Wikipedia text is
CC BY-SA 4.0. This folder holds only the list of articles, `topics.json`: 32 in
English and 36 in Japanese, each checked on 10 Dec 2026 to be more than a stub. The two lists are
not translations of each other; each language has the articles its own
Wikipedia covers well.

## Building it

On the machine that runs the staged instance (`scripts/stage-voice.sh`), from
the repository root:

```sh
python3 -I scripts/gather-wikipedia.py \
  --topics refimpl/racketmaximus/examples/corpora/kendo/topics.json \
  --out ~/tmach-stage/corpora/kendo

python3 -I scripts/load-corpus.py --credentials-file ~/tmach-stage/credentials \
  --dir ~/tmach-stage/corpora/kendo/en --prefix kendo-en/ \
  --publish kendo --title "Kendo" --raise-budget

python3 -I scripts/load-corpus.py --credentials-file ~/tmach-stage/credentials \
  --dir ~/tmach-stage/corpora/kendo/ja --prefix kendo-ja/ \
  --publish kendo-ja --title "剣道"
```

The gatherer exits 1 if any listed article is missing or too short, and names it.

**Each language is its own corpus**, `kendo-en/` and `kendo-ja/`, rather than one
folder holding both. The embedding model matches across languages, so a mixed
folder lets an English question pull in Japanese passages, and Japanese costs
about one token per character: five Japanese passages already come close to a
4,096-token model window.

Ask in English on `kendo-en/`, or the public page `?c=kendo`; ask in Japanese
on `kendo-ja/`, or `?c=kendo-ja`. Run the gatherer and the loader again to
refresh: a document whose text changed becomes a new version of the same key.
