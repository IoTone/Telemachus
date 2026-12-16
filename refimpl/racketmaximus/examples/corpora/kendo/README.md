# The kendo corpus

A deeper corpus than pickleball, for trying Diana on a specialised subject in
English and in Japanese: the equipment, the kata, technique and mindset terms,
grading and titles, the federations and championships, the sword schools kendo
descends from, and the people who shaped it.

Unlike `../pickleball`, the documents are **not in this repository**. They are
Wikipedia articles, gathered when you build the corpus, and Wikipedia text is
CC BY-SA 4.0. This folder holds the list of articles, `topics.json`: 32 in
English and 37 in Japanese, each checked to be more than a stub (10 Dec 2026;
打突 added 15 Dec 2026). The two lists are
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

Then load the strike documents written for this corpus (below) into the same
English folder:

```sh
python3 -I scripts/load-corpus.py --credentials-file ~/tmach-stage/credentials \
  --dir refimpl/racketmaximus/examples/corpora/kendo/en --prefix kendo-en/
```

The gatherer exits 1 if any listed article is missing or too short, and names it.

## The strike documents

A point in kendo is scored with one of four strikes: men, kote, dō and tsuki.
English Wikipedia has no article for any of them; they are paragraphs inside
"Kendo", which a question about one strike often does not reach. So `en/` holds
five short documents written for this corpus and covered by the repository's
licence: one per strike and an overview of what makes a strike valid. Each
states its rules outright, because a model answers from what a document says,
not from what it implies. Japanese Wikipedia covers the four in one article,
打突, which is in `topics.json`.

**Each language is its own corpus**, `kendo-en/` and `kendo-ja/`, rather than one
folder holding both. The embedding model matches across languages, so a mixed
folder lets an English question pull in Japanese passages, and Japanese costs
about one token per character: five Japanese passages already come close to a
4,096-token model window.

Ask in English on `kendo-en/`, or the public page `?c=kendo`; ask in Japanese
on `kendo-ja/`, or `?c=kendo-ja`. Run the gatherer and the loader again to
refresh: a document whose text changed becomes a new version of the same key.
