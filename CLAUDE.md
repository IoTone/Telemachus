# TMach — working notes for Claude

**The product is branded TMach (#128); the codebase is still Telemachus.** The
rename covered PROSE and the displayed name only — the README pair, the design
docs and runbooks, the e-book both editions, the generated reference's heading,
the site builder, the default `<title>` and the console's fallback title. It
deliberately did NOT touch the variables; **job 2 did** — every one is
`TMACH_*` now, with its old `TELEMACHUS_*` spelling still answering as a
fallback (ENVN‑1…9 below). Still untouched: the
`X-Telemachus-*` headers, `tmx_*` in the browser, `data/telemachus.db`, the
`cli/telemachus-*.rkt` commands, `refimpl/racketmaximus/`, the Racket module
namespace, `define-sealed-column`'s thirteen AAD context strings, `CHAIN-VERSION`
or `telemachus.digest.v1` — the last three because changing them stops existing
rows opening and existing exports verifying. The brand SVGs keep their
`aria-label` because the wordmark is drawn as PATHS: a label saying TMach over
an image spelling Telemachus is worse than an old label.

**Three things a word-level rename got wrong here, all caught by a gate:**

- **A SENTINEL IS COMPARED AGAINST ITSELF, so it must move with its own
  literal.** `07-render.js` draws the Mentor mark on a funnel only when
  `logoText === '<the default title>'` — "is this still unbranded?". Renaming the
  fallback and not the comparison leaves a funnel that silently stops drawing the
  mark, with nothing failing. Grep for the OLD string once more after a rename
  and read every remaining hit.
- **An assertion that names the thing it checks hides from a quoted-string
  grep.** `demo-validate.mjs` had `ok('wordmark reads Telemachus', …
  .includes('Telemachus'))`, which a sweep for `'Telemachus'` as a VALUE missed
  because the label carries it too. The e2e gate caught it; nothing else would
  have.
- **`tail` eats the exit code.** `bash validate.sh 2>&1 | tail -25` reports
  `tail`'s status, so a FAILED gate read as exit 0 and the verdict line was off
  the end of the window. Redirect to a file and echo `$?` — the same shape as
  this file's note about a smoke helper that silently never ran.

**DO NOT USE "claim" AS A WORD FOR AN ASSERTION.** Reported from outside as
LLM speak, and it was: sixty-odd sentences across the design documents, the
decision log, the runbooks and the book said "the claim is narrow", "every claim
about what exists", "an export with no consumer is a claim", "overclaiming here
would be #119's shape". Say what it actually is — what it **protects**,
**promises**, **detects**, **guarantees**, **reports**, **says** or **states**.
`scripts/check-config-reference.sh` gates the unambiguous phrasings over `docs/`
and both READMEs, and it caught three I had missed on its first run.

**The word itself STAYS where it names the protocol**, and that is why the gate
lists phrases rather than the word: a worker CLAIMS a job, `claim-job!` is the
one atomic claim (#17), `claim_token` fences an attempt (#24),
`POST /api/workers/claim` is a route, `?status=claimed` is a stored enum value
in the feed queue, and an extractor plugin claims a content type (LAY-7).
Renaming any of those would break the wire, the schema, or the prose explaining
them. A claim has no "to", no "whose" and no "about", and nothing in the queue is
ever "overclaimed" — which is what makes the two separable by grep.

TMach is a clean-MIT, team-oriented, self-hosted, privacy-first, Racket-first
platform for hosting AI tools & apps (the successor to the Python "Odysseus"). Pure
OSS: no open-core, no held-back tier. Concepts may be reused from Odysseus; **only
owner-authored Racket + owner-authored docs** may be carried over (see
`docs/provenance/` if present, and `docs/design/`).

## Layout

- Design docs at the repo root and under `docs/` (`docs/design/`, `docs/FeatureRequirements.md`).
- Implementation lives under `refimpl/<name>/`. The reference impl is
  **`refimpl/racketmaximus/`** (Racket 9.2 CS). A second impl may later target the
  same contracts — the durable product is the SDK contract, APIs, security model, protocols.
- Copyright: IoTone, Inc. (MIT).

## Build / test (run from `refimpl/racketmaximus/`)

**Nix is the toolchain. There is no second one.** `nix develop` from the repo root
pins Racket 9.2, exports `PLTCOLLECTS`, and adds postgres/sqlite/openssl/node.
`nix build` runs the unit suite in the sandbox; `nix flake check` adds the HTTP
smoke. Nix only sees **git-tracked** files, so `git add` a new source file before
building.

```sh
nix develop                              # from the repo root; then:
cd refimpl/racketmaximus
raco make server/main.rkt                # precompile before running/smoke (startup is slow otherwise)
raco test test/*-tests.rkt               # the unit suite
```

Run a one-off without entering the shell: `nix develop --command <cmd>`.

> **Do not use linuxbrew/homebrew — it is a proven bad path and was removed from
> these notes.** Its glibc mismatch breaks `libcrypto` (so no SHA‑256, and the
> `openssl` binary won't run), and it is the "python spice kitchen" the
> deterministic-deps tenet exists to prevent. apt Racket is 8.2 and also unusable.
> If Nix is unavailable on a box, that box is not a build host.

- **Never `raco test test/*.rkt`** — the glob pulls in `test/mock-*.rkt`, which are
  mock *servers* that block forever. Use `test/*-tests.rkt`.
- After changing a module's **exports**, `raco make` the test files too, or a stale
  `.zo` throws "reference to a variable that is not exported".
- Migrations: `domain/db/migrations.rkt` (`all-migrations` list, applied at startup).
  Keep SQL dialect-neutral (SQLite now, PostgreSQL target): quote reserved words
  (`"window"`), portable epoch columns for time windows, `db-dialect`-aware clauses.
  `pkgs/db-kit/portable.rkt` is a drop-in for `(require db)` that rewrites `?`→`$n`
  on Postgres — always `(require db-kit/portable)`, not `(require db)`. Forgetting is
  invisible on SQLite and fails on Postgres with `syntax error at or near "AND"`.
- **Verify on Postgres, not just SQLite.** The unit suite AND both smoke suites
  honour a pre-set `DATABASE_URL`, so everything runs against either dialect. Unit
  fixtures come from `test/db-fixture.rkt`: `(fresh-db)` gives a migrated, isolated
  database — in-memory on SQLite, a private SCHEMA per fixture on Postgres (test
  files run concurrently and would otherwise share one). `(fresh-db #:shared k)` is
  for the rare test needing two connections over the SAME data (workflow
  durability); `close-db!` drops the schema. **Test files issue raw SQL too, so they
  need `db-kit/portable`, not `db`** — same rule as production code.
  ```sh
  DATABASE_URL="postgres://…" raco test test/*-tests.rkt
  ```
  ```sh
  initdb -D $PGDATA -U telemachus --auth=trust && \
    pg_ctl -D $PGDATA -o "-k /tmp/tmxpg -h 127.0.0.1 -p 55432" -l pg.log start
  createdb -h 127.0.0.1 -p 55432 -U telemachus tmx
  DATABASE_URL="postgres://telemachus@127.0.0.1:55432/tmx" bash test/server-smoke.sh
  DATABASE_URL="postgres://telemachus@127.0.0.1:55432/tmx" bash test/s3-smoke.sh
  ```
  Keep the socket dir SHORT (`-k /tmp/…`): the 107-byte `sun_path` limit rejects a
  scratchpad path. Drop and recreate the database between runs — bootstrap is
  first-run-only, and a stale one silently yields an empty token.

## Running the server

```sh
export DATABASE_URL="sqlite:///$PWD/data/telemachus.db"   # or postgres://user:pass@host:port/db
export TMACH_MODEL_URL=http://127.0.0.1:11434/v1/chat/completions   # OpenAI-compat (ollama)
export TMACH_MODEL=qwen2.5:7b
export TMACH_HOME=login              # or `beta` to serve the beta funnel at /
export PORT=8835                          # default; the server reads PORT / TMACH_PORT
racket server/main.rkt
```

- **`TMACH_MODEL_URL` is required for real model calls** — without it `run-chat`
  uses a *simulated* uppercase-echo fallback. It is no longer SILENT about it
  (issue #64): the boot line warns, `/api/ai/chat` and the stream's final event
  carry **`simulated: true`** (the key is absent on a real call), and the console
  marks the reply. `chat-simulated?` in `executor.rkt` is the one seam that
  decides — read it, never re-derive it from `model-configured?`, or the endpoint
  will report "real" for a call the echo answered. A NAMED executor is never
  simulated: a pull worker answers it or `run-chat` refuses it by name. The doc
  tools, the knowledge graph and `/api/agent` still refuse outright, because an
  echo is useless to them.
- The server **caches `static/index.html` at startup** — restart to pick up a change
  to the SHELL. The console's script is `static/console/*.js` since #110 r6 and is
  read per request with `no-store`, so a change there needs only a reload.
- Local model: ollama on `:11434`, `qwen2.5:7b` (tool-calling works; avoid qwen3.5
  "reasoning" models — the answer lands in a `reasoning` field). Warm it before e2e.

## e2e (Playwright) — `refimpl/racketmaximus/test/e2e/`

```sh
export PATH=~/.nvm/versions/node/v24.18.0/bin:$PATH   # box default node is v16 (too old)
node beta-tour.mjs        # drives a live server, writes catalog/beta/*.png + manifest.json
node build-catalog.mjs beta "<title>" "<subtitle>" "<footer>"   # → catalog/beta/catalog.html
```

- Use **plain Playwright** (`import { chromium } from '@playwright/test'`) — the
  `@playwright/test` *runner* hangs in this env (buffered, zero output).
- Launch chromium with `['--no-sandbox','--disable-dev-shm-usage']`.
- **A harness that drives a real model must raise its own AI budget first.** The
  shipped `ai.tokens.total` default is 2,000/day, and since the model-access
  consolidation `/api/agent` both admits on that dimension and meters the
  PROVIDER's token count — a tool-using run costs thousands where it used to bill
  50. So one agent step exhausts a fresh team's whole day, and every model-backed
  step after it is refused. `demo-validate.mjs`, `doc-pipeline-smoke.sh` and
  `pull-smoke.sh` all `POST /api/quota {"dimension":"ai.tokens.total","limit":
  1000000,"window":"day"}` for this reason; `run-tour.mjs` did not, and the
  2026-10-14 refresh caught it only because the tour asserts on the translation —
  it was one assertion away from committing a screenshot of a "quota exceeded"
  toast as the Translation app. Assert the raise, so a silent refusal cannot
  return. The same default is what stalls a downstream batch after its first
  document, so treat "it worked and then stopped" as a budget question first.
- **`ai.requests` IS A SECOND BUDGET AND IT DEFAULTS TO 200/DAY**
  (`default-policy!`), and raising `ai.tokens.total` does nothing for it. Every
  harness here raised tokens and none raised requests, so the suites ran for a
  year with a ceiling nobody had noticed — until issue #87 req 3b added a handful
  of fixtures and `doc-pipeline-smoke` crossed it. **What it looks like is a hung
  engine**: the knowledge-graph fan-out stopped with eleven children `queued`,
  nothing `running`, no error anywhere, and the smoke went from 21 seconds to
  timing out. I lengthened the poll budget first and that was the wrong move — a
  longer wait HIDES a stall, and the queue state (`queued` with nothing running)
  is what says "budget" rather than "slow". Raise BOTH, and assert both: the
  whole-suite cost grows with every fixture, because each new document is several
  more model calls in the next fan-out.

## Environment constraints (this sandbox)

- **No root**; `sudo` is broken (`sudoers_audit` plugin fails). No Docker (no root).
  glibc 2.35 (too old for brew bottles generally — this is why brew is out). To run
  live Postgres, use a host with working sudo → `apt install postgresql`, or the
  `nix develop` shell, which already provides it — **do NOT use conda/brew** (see the
  deterministic-deps tenet: no "python spice kitchen").
- The **Bash tool** reaps `&`-backgrounded procs when the call returns and blocks
  foreground `sleep` — run long-lived servers via `run_in_background`, poll with a
  bounded `curl` loop.
- **`pkill` self-match footgun:** `pkill -f '<pat>'` also matches the *current*
  command's own line. `pkill -f server/main; raco make server/main.rkt` kills its own
  shell (exit 144). Kill in a **standalone** command, and prefer a bracket pattern
  (`[s]erver/main`) — but only when the literal doesn't appear elsewhere in the command.

## Beta onboarding subsystem

Skinnable, admin-configurable, plugin-owned funnel — see
`docs/design/beta-onboarding-experience.md`. Core captures leads + resists abuse +
stores the experience; the plugin owns fields/copy/theme/frontend. Three render tiers,
all through one anti-abuse gate: **A** built-in themeable shell, **B** custom plugin
bundle (`/beta/bundle/<plugin>/` + `window.Telemachus.beta` SDK), **C** sandboxed HTML
template (`/beta/template`). ENV seeds first-boot defaults (`TMACH_ONBOARDING`,
`TMACH_ONBOARDING_FILE`); a published DB experience then wins.

### Configuring the funnel's fields

The experience document's `fields` list IS the form — turning a field off means
removing it from the list, adding one means adding it. Two things used to make that
untrue and are now fixed (ONB‑9):

- **`required` is enforced from the config** (`field-problem`, which lives in
  `domain/fields/fields.rkt` since LAY‑4 and is re-exported from `beta.rkt` —
  the repository's object metadata uses the same vocabulary, so there is one
  implementation rather than two that drift).
  It used to render a `*` and nothing checked it.
- **An unconfigured field is never demanded.** A hardcoded rule required `name`
  whatever the form showed, so removing `name` gave a funnel nobody could submit.
- **`email` is structural** and cannot be removed — the velocity caps, disposable
  check and prospect dedup are all keyed on it (`structural-field?`).
- Adding a field needs **no migration**: any key outside `reserved-field-keys` lands
  in the `attributes` blob, and Admin > Beta renders prospect details generically.
- Validation vocabulary is `required` / `digits` / `minlength` / `maxlength` and is
  deliberately **NOT a regex** — it would be admin-authored and run against
  attacker-chosen input on a public endpoint. Same call as the frozen workflow
  binding sublanguage. A 13-digit 法人番号 is `digits` + min/max 13.
- `"minlength": "13"` (quoted) is accepted too — hand-written JSON will quote a
  number eventually, and silently dropping the rule is the worse failure.
- The refusal names the **localized** label, so the server localizes the experience
  BEFORE validating. Worked example: `examples/onboarding-jp-corporate.json`.
- Client-side gets `required`/`minlength`/`maxlength`/`inputmode` only — the server
  is the authority; duplicating messages would drift from `locales/*.json`.
- **Enforcing `required` is a behaviour change**: a caller that omitted a field the
  config marks required now gets a 400 where it used to succeed. `test/server-smoke.sh`
  was omitting `job_title` and had to be fixed.

### Localizing the funnel

The funnel's copy is operator-authored, so it is an **`i18n` overlay on the
experience document**, not a catalog — `{"i18n":{"ja":{"title":…,"fields":{"email":
{"label":…}}}}}`. Base config stays the default-locale copy, so no overlay = today's
behaviour exactly.

- **Translation is presentation only** (ONB‑8). An overlay matches fields BY KEY and
  takes only `label`/`options`; it can never rename a key, change a type, flip
  `required`, or reach `judge-system`/`theme`/`landing`/`template`. The submitted
  body is identical in every language, which is why `doBetaSignup()` fetches the
  field list with no locale.
- Resolution is `?lang=` → `X-Telemachus-Locale` → instance default. `?lang=` wins
  because a funnel is a page people are LINKED to — the switcher must leave a
  shareable URL. An unknown locale falls back **whole**, never half-translated.
- The switcher renders from `locales`, derived server-side from the document, so it
  cannot offer a language with no copy behind it. It vanishes when instance
  negotiation is off.
- The public slice ships ONE language — never the overlay table, never the judge prompt.
- Three homes, do not mix them: funnel **copy** → the experience document; server
  **refusals** → `surface/messages.rkt` + `locales/*.json`; and, since Sept 2026,
  the console's own **chrome** ALSO lives in `locales/*.json`, under the `ui.`
  namespace — see "Localization Manager" below. There is no `const L` any more.
- The honeypot's fake success must use the SAME localized string as the real one.

```sh
bash test/e2e/funnel-l10n.sh    # 16 browser assertions; boots with TMACH_HOME=beta
```

## Localization (Admin > Localization)

Instance-wide default locale plus an off switch, `domain/i18n/policy.rkt` over the
same generic `instance_settings` table branding uses (`domain/settings/settings.rkt`
is now the shared accessor — use it for the next instance-wide setting).

- Resolution is `resolve-locale`: `X-Telemachus-Locale` → `Accept-Language` → the
  **instance default**. It used to end at a hardcoded `"en"`, which made a
  Japanese-default instance impossible. Never reintroduce a literal fallback here.
- **An unknown locale falls back to the instance default, not to English** — `fr`
  on a `ja` instance gets Japanese.
- `enabled: false` pins EVERY request to the default and makes the console drop its
  language switcher. It does not remove catalogs; flipping it back restores them.
- `available` is derived from the `locales/*.json` on disk, never stored, so the
  instance cannot advertise a language it cannot render. `default` is validated
  against it — an unknown one is a 400, not a silent substitution.
- **The read rides on the PUBLIC `GET /api/config`** and must stay public: the
  sign-in screen picks its language before anyone has a token. Write is
  `PUT /api/i18n`, `instance:manage`.
- Console: `loadI18n()` runs on every render pass (a signed-in user must see an
  operator turn the switcher off). A stored `tmx_lang` only wins while switching is
  enabled AND the catalog still ships.
- Settings are deliberately **not cached** — one indexed single-row lookup beside
  the token and permission queries the same request already runs. A cache would
  have to be keyed by connection to stay correct under `fresh-db`.
- Catalogue hashes in `locales/ja.json` are the **source** hash (sha1 of the
  English), i.e. what the translation was made against. Editing Japanese text does
  not change them; editing English marks the translation stale.
- **An empty target string is dropped at load** and falls through to English — so a
  blank looks like "not translated yet", never a blank UI. Four shipped that way
  until the Aug 2026 sweep.
- `test/server-smoke.sh` asserts on real Japanese text (`権限がありません`,
  `認証が必要です`) — changing those strings means changing those assertions.
- Review sheet: `python3 scripts/build-l10n-review.py` regenerates
  `build/l10n-ja-review.html` from the real sources (console `const L`,
  `locales/*.json`, and the funnel copy in `domain/beta/beta.rkt` — the last read by
  EVALUATING the module through `racket`, so run it inside `nix develop`). A string in no group, or a note for a key that no longer
  exists, is a build error — both by design.

## Localization Manager (the Localize tab)

The flagship: the platform building a real tool out of its own primitives. Design:
`docs/design/localization.md`.

**The catalogs on disk stay the shipping artifact.** `locales/*.json` is what the
runtime loads, what git diffs and what `telemachus-localize check` gates. Migration
`0024`'s two tables (`l10n_messages`, `l10n_translations`) are the WORKFLOW around
them — `POST /api/l10n/import` pulls the catalogs in, `POST /api/l10n/export` writes
approved strings back. Neither is on the request path.

- **`missing` and `stale` are DERIVED, never stored.** Missing is the absence of a
  row; stale is `source_hash_at <> l10n_messages.source_hash`. Editing the English
  therefore makes every translation pinned to the old hash stale with *nothing
  rewriting a status*. Storing either would let a row disagree with the base
  catalog, which is the one thing these tables must never do.
- **Instance-scoped, not team-scoped.** The design doc says team-scoped, but its own
  data shapes carry no `team_id` and the artifact is the instance's own catalog —
  two teams cannot both be right about `ja.json`. The shapes win.
- **A translator cannot approve their own string**, enforced in `l10n-review!`. A
  machine draft has no human author, so anyone with `localization:review` may
  approve it — which is the review the AI path needs.
- **The permission split is the contract**: a plain `member` has
  `localization:read` + `:translate` (translating is a team activity) but NOT
  `:review` or `:manage`. Approving a colleague's work and writing catalogs to disk
  are admin acts. `server-smoke.sh` pins all three.
- **Export refuses a locale with nothing approved.** `available` locales are derived
  from the files in `locales/`, so writing an empty catalog would put the language
  in the switcher with English behind it — the exact failure that derivation
  prevents. Partial catalogs are fine; the fallback chain covers gaps.
- **AI drafting** is job kind `l10n_draft`, one scheduler job per batch of 20, so a
  5,000-string draft is a cancellable queue rather than one hour-long job. Output
  lands as `machine`, never `approved`. Metered: a run of 8 strings charged 1,004
  `ai.tokens.total` against the team.
- **A bulk draft STOPS when the team is over its AI budget, and it looks like a
  hang.** Draft jobs are quota-admitted like every scheduler job: with the default
  `ai.tokens.total` of 2,000/day, the first two batches of the console's 170
  strings spent 4,571 tokens and the remaining 16 jobs sat `queued` with nothing
  `running`. That is the platform working. Before drafting a whole namespace,
  raise the team's budget (`POST /api/quota {"dimension":"ai.tokens.total",
  "limit":200000,"window":"day"}`, operator) — 170 UI strings cost roughly 20k
  tokens on qwen2.5:7b. The Localize tab says this when it queues a draft (the
  draft endpoint returns `budget` with an estimate; `l10nDraft` toasts it).
- **A draft that loses, invents, or mangles a placeholder is refused, not stored**
  (`draft-acceptable?` in `manager.rkt`). Two checks: the simple-placeholder set
  must match, AND the **brace count** must match. The second is what catches the
  stray `{}` / `{.}` qwen2.5:7b appends to sentences — the name check cannot see
  it, and the ICU renderer will not reject it either (it renders an empty name as
  `""`). Never replace this with "does it parse": the formatter is lenient by
  design and accepts exactly the drafts that need refusing. A bad draft in the
  review queue looking finished is worse than a missing one.
- **`nl` and `es-419` were produced with the tool** — drafted by qwen2.5:7b, every
  string reviewed (Dutch quality was rough: Chinese characters in one string, an
  untranslated `AlREADY INITIALIZED.`, `Notitie`→`Regel`; Spanish was mostly fine
  but mixed tú/usted — normalized to usted for system messages). The catalogs
  cover the SERVER messages only; the console's `const L` is a separate home
  (see "Three homes" above) and still ships `en`/`ja`, with a hardcoded switcher.
- **The console's strings are in the catalogs too.** `static/ui-strings.json` is
  the English source of truth for the console (a flat `{"ui.key": "text"}` object);
  the extractor treats a `.json` path as a **JSON surface** and folds it into the
  SAME `en.json` as the Racket surfaces, so one `extract` and one Manager cover
  everything. Japanese lives in `ja.json` under `ui.*`; `const L` is gone. The
  console fetches its strings pre-auth from **`GET /api/i18n/catalog?locale=`**
  (public — the sign-in screen needs them before any token), already resolved
  through the fallback chain server-side, so a 40%-translated locale still gets a
  complete UI in one fetch. A miss shows the bare key, visibly. The CI gate
  includes `static/ui-strings.json`; so does `scripts/build-l10n-review.py`, which
  reads the JSON now rather than scraping `index.html`, and refuses any console
  key that is in no review group.
- **`localizer-for` goes through `locales-dir`** too, so the runtime and the Manager
  see the same catalogs during a test run.
- **The CI gate now covers `en.json`'s FRESHNESS and `ja`'s staleness** (Oct 2026).
  `target-files` deliberately excludes `en.json`, so `locale-report` never had a
  row for "en" and **`--required en` could never fail** — a forgotten
  `telemachus-localize extract` was invisible. That is how issue #43's
  `bundle-ticket` doc string reached `docs/reference/strings.json` and never
  reached `en.json`: the Manager then imported a base ONE STRING SHORT and
  reported Japanese as 100% translated while an English-only string shipped.
  `--required en` now means **the source catalog is current** (`en-report` diffs
  `en.json` against the catalog the surfaces define); `--required en,ja` is what
  CI runs, so an edited English string whose Japanese was not updated fails and
  is named. **An ORPHAN is reported but never blocking**: an orphan only means
  something when the surface list is COMPLETE, and `nix/telemachus.nix`
  legitimately gates two surfaces — treating orphans as fatal there reported 528
  of them and broke `nix build`. `missing` and `changed` are sound under any
  surface list; those two block.
- **The export writes keys in `en.json`'s order, not sorted.** It is byte-stable
  run to run, so a translation diff is minimal — but the committed `ja.json` had
  once been sorted, so bringing it back under the tool renumbered every line
  (1,646 insertions for 36 real changes, one time). `ja.json` and `en.json` are
  key-for-key aligned now, which is what side-by-side review wants. Do not
  "tidy" a catalog by sorting it.
- **A human submission is NOT placeholder-checked.** `draft-acceptable?` guards
  machine drafts only; `l10n-submit!` takes what it is given, so the model is
  held to a standard the human is not. Check placeholder names AND brace counts
  by hand when submitting a batch over HTTP.
- **`POST /api/l10n/review/:id` takes the TRANSLATION id** (not the message id)
  and the body field is **`decision`**, not `action`. `GET /api/l10n/messages`
  caps `limit` at 200 — page with `offset` or an id map comes back short and the
  writes land on the wrong rows.
- **The server honours `TMACH_LOCALES`** (as the CLI does) because export
  WRITES into that directory. The smoke and e2e suites point it at a temp copy
  and use the pseudo-locale `qps` for "a locale with no catalog" — a real locale
  name there is a bug waiting for the day someone produces it, which is exactly
  what happened with `nl`.

```sh
raco test test/l10n-manager-tests.rkt    # 13 cases, no server
bash test/server-smoke.sh                # includes the HTTP block (see below)
```

**Test the ENDPOINTS, not just the model.** The bug that actually bit here lived in
the HTTP layer: `query-param` compared a string key with `assq` against
`url-query`'s *symbol* keys, so every filter silently fell back to its default and
a request for Dutch was answered with Japanese. A filter that is ignored rather
than refused is invisible to a model test.

## Chat: content parts and response formats (issue #18)

`domain/ai/content.rkt` is the ONE place both are decided, so the agent loop, the
chat endpoint, the stream and the pull wire cannot disagree.

- **A reply's content may be PARTS**, the OpenAI `[{type:"text",text:…}]` shape.
  `(if (string? c) c "")` used to read every reply, so a parts reply became an
  empty message and nobody complained. `content->text` joins text parts; content
  that carries parts and NO text is a named error, never a quiet `""` — that is
  the whole point, an empty answer must never be manufactured. Content that is
  absent/`null`/`[]` is still legitimately "" (a tool-call-only turn), which is
  why the agent parsers only raise when the turn has no tool calls either.
- **`prompt` on `/api/ai/chat` is a string OR parts.** `content-problem` refuses
  anything else up front (`text` and `image_url` only) — an unknown part shape
  otherwise reaches the provider as an opaque 400 that names nothing.
- **`response_format` rides to the model AND is checked here.** Most local servers
  ignore the field, so a schema request would otherwise come back as prose the
  caller parses as if it had conformed. `json_object` and `json_schema` go through
  `domain/tools/jsonschema.rkt` — the same validator, and the same
  `$.total: expected number, got string` refusal, as the pipeline's DWF‑5
  extraction. `outer-json` (a fence or a sentence around the JSON is fine) is
  shared with doc-tools for the same reason.
- **The simulated fallback refuses a format** rather than passing an upper-cased
  echo off as conforming JSON — same call as the doc tools' "no model configured".
- **Streaming judges the format at the END**: `run-chat-stream` returns
  `(values tokens text)` now, and the final SSE event carries `parsed` or
  `schema_error`. Raising after the answer has already streamed would be worse.
- **The wire carries it too**: `infer.chat`'s payload takes `response_format`, its
  validator accepts `reply` (a string) or `content` (parts), and the reference
  worker forwards the format. The `pull-router` box is
  `(name msgs temp rf)` — a 3-arg test double will fail with an arity mismatch.

## The Translation app: a long document is translated in SECTIONS (TR‑1…TR‑8)

`domain/apps/translate.rkt`. Issues #231 (make the failure loud) and #232 (make
it work); decisions TR‑1…TR‑8 in `docs/design/decisions.md`.

```sh
raco test test/translate-tests.rkt    # 13 cases, eight controls
```

- **A TEXT PAST ONE WINDOW IS CHUNKED, NOT REFUSED — #232 SUPERSEDES #231's
  CONTRACT.** #231's symptom: a 39,462-character paste came back as a
  1,187-character English summary and the platform stored it as the Japanese
  translation, because the model server serves a 4,096-token window, the overflow
  is discarded oldest first, and what goes first is the system prompt that said
  "translate". #231's answer was a refusal; #232 chunks instead, and the old
  refusal test is what caught the change.
- **THE SIZE IS SOLVED FOR, NEVER A CONSTANT**: the section, its translation and
  the composed prompt must fit at once. On a Latin target with a small glossary
  the arithmetic **reproduces `max-input-chars` exactly (7,680 at a 4,096-token
  window)**, the number #231 measured either side of — so do not replace it with
  a literal. A CJK target gets **3,072**, which is CHUNK‑2's trap priced in:
  English runs near four characters to the token and Japanese near one, so an
  English section sized against the window has its JAPANESE reply truncated by the
  model, silently. **The reserve is computed against the TARGET.**
- **THE OVERLAP IS ZERO and the sections TILE.** Retrieval's 15% rescues recall at
  a mid-clause seam; a translation cannot emit the overlap twice without the
  reader seeing the seam sentence rendered in both directions. `chunk-text`'s
  boundary search (sentence ends, CJK enders included) is what carries the
  quality, and the test asserts every character of the source appears **exactly
  once**.
- **THE GLOSSARY AND THE INSTRUCTIONS GO TO EVERY SECTION.** An agreed term
  applied to half a document is worse than no glossary, because nobody reading the
  output can tell which half to trust.
- **24 SECTIONS IS THE CAP and past it is still a pre-flight refusal** — each
  section is a model request and `ai.requests` defaults to 200/day. The model is
  never called and nothing is stored.
- **METERING IS PER SECTION AND BEFORE THE SECTION** (FEED‑9), through `#:admit`
  and `#:record!`, which default to today's behaviour so every existing caller is
  unchanged. **The ENDPOINT fills them**, because only the caller knows its tier:
  the `translate` JOB kind passes neither and the scheduler bills the job, which
  is the existing job-tier/tool-tier split CLAUDE.md declines to change. A refusal
  mid-document **stores nothing**; what was already spent **is** recorded.
- **`max_chars` on `GET /api/translate` is the WORST case** (a CJK target, no
  glossary), because the tab reports it before anybody has chosen a target. Being
  allowed more than the counter showed is fine; being refused below it is the
  failure #231 was reported for.
- ~~Still synchronous, and that is #233's.~~ **IT IS A JOB NOW (TR‑9…TR‑12,
  #233, 8 Nov 2026)** — see the section below. `POST /api/translate` is
  untouched and still answers a translation inside the request, which is what an
  integrator's script wants; the CONSOLE enqueues instead.

## A translation is a job, and a job says how far through it is (TR‑9…TR‑12, #233)

Built 8 Nov 2026, which **closes #233**. Migration `0075-job-progress`;
`job-progress!` in `domain/sched/scheduler.rkt`; `translate-metering` and
`#:progress!` in `domain/apps/translate.rkt`; `POST /api/translate/job`; the
Translate tab's follow card. **No new permission, no new environment variable.**

```sh
raco test test/translate-tests.rkt test/scheduler-tests.rkt   # 39 cases, six controls
raco test test/console-tests.rkt                               # 84 cases, five controls
bash test/server-smoke.sh                                      # the "trjob" block, 16 assertions
bash test/e2e/validate.sh                                      # §6c — the idle criterion, in a browser
```

- 🔑 **THE TRADE GOES THE OTHER WAY FROM HELP‑23, AND THAT IS WHY THIS ONE IS A
  JOB AND HELP IS NOT.** #238 asked the same question about the `⌘/` panel and
  the answer was no: 0.9–3.8 s warm, and `ai.concurrency` defaults to **2**, so
  queueing it behind two running jobs is worse than the call it replaced. #233
  measured the other end of the same curve — **20.1 s at 8,000 characters**, with
  a cap of 24 model calls — where no request budget survives. One mechanism,
  asked about two callers, decided from each caller's own measurement.
- 🔑 **A KIND THAT METERS ITS OWN MODEL CALLS SAYS SO (`metered`), AND THE BILLER
  LEAVES IT ALONE.** main.rkt's one biller charges one `ai.requests` per JOB and
  `tokens_used` once at the end — right for every kind that is one model call,
  wrong twice for a translation: it under-counts a 24-section document as a
  single request, and because it bills only a job that FINISHES, a run cancelled
  at section 20 of 24 would cost the team **nothing**. The job fills
  `#:admit`/`#:record!` itself, so a translation is metered identically whether
  it ran in the request or in the queue. `eq? … #t`, not truthiness — a jsexpr
  `'null` is TRUE in Racket.
- **`translate-metering` IS ONE RULE WITH TWO ASKERS**, built in the domain
  rather than written out twice: a team billed differently for the same work
  depending on which button they pressed is `executor-can-run?`'s drift in the
  worst place available.
- **`jobs.progress_done`/`progress_total` ARE NULLABLE AND THE PROJECTION
  WITHDRAWS THE PAIR.** NULL means "this kind does not report progress"; `0 of 0`
  would be a field a reader learns to distrust (PULL‑11e, RED‑20), and the
  absence is also the compatibility guarantee — every kind that existed before
  migration 0075 is untouched. **The write is FENCED on the attempt's
  `claim_token`** (issue #24; `current-job` carries it now) **and on
  `status='running'`**: a reaped attempt would otherwise keep writing 10, 11, 12
  over a new attempt that restarted at 1, and a figure still climbing after a
  cancel reads as a cancel that did not take.
- **THE LEADING `0 of N` REPORT IS LOAD-BEARING**, not cosmetic: without it the
  unit count is unknown until the first section lands, which on a 24-section
  document is a minute of showing nothing but a clock.
- **ITS OWN ROUTE, AND THE GENERIC ENQUEUE IS THE ARGUMENT.**
  `POST /api/jobs {"kind":"translate"}` has worked since slice 17 and is the
  wrong door three ways: it carries no `#:feature "translate"`, so it is a way
  past the feature switch for the app the switch is named after; it admits ONE
  request where a long document is 24; and it cannot refuse a text past the cap
  at all, because only `translate!` runs the plan — by which time there is a job
  row and a failure instead of a 400 somebody can read.
- **AND THE JOB KIND TOOK TWO FIELDS FOR A YEAR.** It passed `text` and
  `target_lang` only, so a translation enqueued from the Jobs tab silently
  ignored the team's glossary and the declared source language — for the one app
  whose whole point is agreed terminology.
- **THE GUARD MOVED RATHER THAN BEING REMOVED** (#174's shape): `S.trBusy`
  covered the whole 20-second call, **which is what made a second submission
  impossible**; `S.trSending` covers the enqueue, where two activations in one
  tick would still enqueue two jobs. No `await` between the check and the set,
  and a `finally` so one network error cannot leave the button dead.
- **THE FOLLOW POLL TICKS ONLY WHILE SOMETHING IS LIVE** (QVIZ‑6): #38's clock
  counts from the last REQUEST, so a self-refreshing tab holds a session open.
  **That is the one acceptance criterion no source assertion can establish**, so
  the e2e gate counts requests over six seconds after the work settles; the
  control names the three polls it finds.
- **ONE REQUEST FOR THE WHOLE CARD** — `GET /api/jobs` filtered by the followed
  ids — because a poll per row multiplies with the number of translations this
  screen now invites somebody to queue. **A page of it swaps the CARD, not the
  tab**: `renderTab()` re-fires all four of the tab's requests and would throw
  away the next translation being typed (ORG‑1, CARD‑1, NPG‑10, each of which
  paid for this).
- **`ui.jobscope` SAID SOMETHING THAT IS NOW FALSE** and changed, which made its
  Japanese stale. `docs/ui/jobs.md` QUOTES it, which is UIDOC‑2's rule working —
  a paraphrase would have gone stale invisibly.
- **IT FOUND THREE DEAD USER-FACING STRINGS.** `ui.trworking`, `ui.trdone` and
  `ui.trsections` belonged to the elapsed clock and the done toast the job row
  replaced, and a one-directional catalog check cannot see a string nothing asks
  for. Both directions now, over the whole `ui.tr*` family.
- **`pregexp` HAS NO `\n` ESCAPE — FOURTH APPEARANCE, and it cost a run here
  too.** A `"\\n"` in the string literal reaches the engine as backslash-then-n
  and is `read-syntax: illegal alphabetic escape`, at READ time. A SINGLE
  backslash in the literal is a real newline and is what the pattern wants.
- **A CONTROL WITH AN INLINE `;;` COMMENT BEFORE THE CLOSING PARENS DOES NOT
  RUN.** The comment swallows the rest of the line, including `)))` — the trap
  this file records for editing a `provide`, met in a control harness. A control
  that will not read has not bitten; use a value, not a comment.
- **`cardSwap` REPLACES THE ELEMENT'S `outerHTML`, so the BUILT card must carry
  the id.** A placeholder `<div id="x">` with a built card that has no id swaps
  the id out of the DOM: the first refresh works and every one after it finds
  nothing. The e2e gate caught it as a locator timeout.
- **`build-l10n-review.py` IS ALREADY BROKEN AND IS NOT A CI GATE.** It refuses
  any console key in no review group and reports **~600** of them. Datable: its
  last commit is `d82ef7a`, **11 Sept 2026**, which is the commit that moved the
  console's strings into the catalogs — so it was broken by the change it was
  never updated for, and nobody has run it since. Recorded rather than fixed:
  auditing 600 keys into review groups is the Japanese review's slice, and that
  review is held.

## Multi-tenancy (several companies on one instance)

Off by default. `TMACH_MULTITENANT=1` adds an **org** layer above teams plus two
management planes — see `docs/design/multi-tenancy.md` (decision TEN‑2, supersedes TEN).

Operator runbook: `docs/ops/multi-tenancy-runbook.md`.

- **superadmin** (`instance:*`, from bootstrap) runs the instance: `/api/orgs*`.
- **org admin** (`org:*`, `users.org_role_key`) runs one company: `/api/org*`.
  It **manages but does not read** team data (TEN‑2a).
- Isolation is **step 0 of `can?`** — an unconditional deny *before* permissions,
  owner-ok, token scopes and resource grants, so a share can't tunnel out of an org.
  The gate never reads the feature flag: turning the flag off on a populated
  instance hides the management planes and keeps enforcing, which leaves tenants
  nobody can administer. The flag is not an off switch.
- `teams.slug` is now unique **per org** (migration `0016-orgs` rebuilds the table on
  SQLite); `users.username` stays instance-global — use email.
- Org quotas nest above team quotas (`subject_type='org'`); admission needs both.
- **Onboarding a company needs no restart** — `POST /api/orgs` writes rows and the
  org, its team and its owner are live on the next request. Setting
  `TMACH_MULTITENANT=1` is the only restart the subsystem ever needs.
- Every `/api/orgs/<ref>` route takes an **id or a slug** (`org-resolve`); a pipeline
  holds the slug it declared, not the id the server minted.
- **Create is a converging operation** (TEN‑2f): an explicit `slug` is a natural key
  and a re-run is `409`; a slug *derived from `name`* still suffixes to `acme-1`.
  Getting this backwards mints duplicate companies silently.
- `PATCH /api/orgs/<ref>` renames and/or changes the plan — a plan change
  **re-applies that plan's caps**, so a hand-set quota survives only until the next
  plan write. Name-only patches never touch quotas.
- Always send `owner_password` on create: without it `password_hash` is NULL,
  `authenticate` refuses forever, and the 201's token is the account's ONLY
  credential (nothing mints a token for another user).
- The superadmin **cannot** add people to a customer org — `/api/org/members` is
  always the caller's own org, and the superadmin's is `system`. Chain off the
  owner token the create call returned.
- There is deliberately **no `DELETE /api/orgs`** (TEN‑2g) and **no console UI** —
  the whole surface is HTTP.
- **TEN‑2d (slice 68): a company's hostname and branding.** `orgs.domain`
  (migration 0029, unique) is set by the SUPERADMIN only — `PATCH /api/orgs/<ref>
  {"domain": "acme.example"}`, `null` clears — because a company must not be able
  to claim another company's hostname, or the instance's. `request-org` in
  main.rkt resolves the Host header first (`org-by-domain`: lower-cased, a
  trailing `:port` dropped, a hostname and nothing else), then the caller's own
  org when the request carries a valid token, and only when multi-tenancy is on.
  Branding is one more `instance_settings` document, `branding:<org-id>`
  (`branding-for` = the company's if set, else the instance's, WHOLE — no
  per-field merge, so "unset" looks exactly like today). `PUT/GET/DELETE
  /api/org/branding` + `POST /api/org/branding/logo` for the org admin; the
  public `GET /api/branding` and the console's `<title>`/OG tags follow it, with
  `scope: org|instance` saying which one answered. The console needs no change:
  `loadBranding()` already sends the bearer, so a signed-in user gets their
  company's branding on any host. Slug-derived subdomains were rejected: a real
  customer has a real hostname with DNS and TLS in front of the box.
  `test/multitenant-demo.sh` section 8b; `test/tenancy-tests.rkt` (the upgrade
  test's "old world" is now every migration BEFORE 0016 — a later migration may
  touch `orgs`, and 0029 does).
- **TEN‑2h (slice 65): the `org_reader` role reads across the company.** It holds
  `org:read-data`, which `can?` maps onto the team-tier DATA reads only
  (`DATA-READ-PERMS` = notes/documents/files `:read`) in every team of its org —
  `org-data-reader?` in `can?`'s base check and in the cross-team reachability
  branch, which still refuses `private`. **`org:*` does NOT imply `org:read-data`**
  (`perm-matches?` special-cases it): org_admin and org_owner still do not read,
  so TEN‑2a stays the default. `?scope=org` on `GET /api/notes`, `/api/repo` and
  `/api/search` lists every team in the caller's org through the same per-row
  `can?` — a plain member asking for it sees nothing new. `PATCH
  /api/org/members/<id> {org_role}` grants/revokes any org role (never your own).
  `org-teams-of` in authz.rkt is the org's team list for such listings.

```sh
TMACH_MULTITENANT=1 bash test/multitenant-demo.sh   # 2 seeded companies + 1 provisioned, 84 assertions
raco test test/tenancy-tests.rkt                          # the authz core, no server
```

`POST /api/admin/seed-tenants` (superadmin) seeds Acme + Globex with **known dev
passwords** (`admin@acme.test` / `acme-admin-2026`, etc.) — demo fixture only, never prod.
The owner passwords are 12 characters because an org owner holds `members:manage`, and the
one password floor holds that account to 12; the member passwords stay at 8.

## S3 endpoint (slice 52)

`TMACH_S3_PORT=8836` turns it on — a SECOND listener, on `web-kit/http1`, off by
default. `aws`, `rclone`, `boto3` and Cyberduck all work. Bucket = team slug,
path-style, region from `TMACH_S3_REGION` (default `us-east-1`).

- `domain/s3/sigv4.rkt` verifies signatures. **Built from the spec, not ported** —
  pinned to AWS's published vectors AND to real aws-cli requests captured on the wire.
- **S3 rules that differ from the generic SigV4 suite:** the path is used AS RECEIVED
  (no re-encode, no normalize — `web-kit/http1` keeps it raw for this reason), and the
  payload hash comes from `x-amz-content-sha256` so verification never needs the body.
- **Query values arrive percent-encoded.** Decode every one in the handler
  (`delimiter=%2F`!) — forgetting produces a plausible wrong answer, not an error.
- **`Range` is mandatory.** `aws s3 cp` downloads large objects as parallel ranged
  GETs; ignoring `Range` yields a corrupt file the client calls a success.
- Multipart is mandatory too (aws switches above 8 MiB). Parts arrive out of order,
  each is its own blob, assembled at Complete via `input-port-append` → `repo-put!`.
- Access keys are `repo_credentials`, secret stored **in the clear** — SigV4 needs it
  to verify. Scopes cap it (RBAC-4). Same trust boundary as `users.totp_secret`.
- Unimplemented sub-resources (`?acl`, `?policy`, …) answer **501**, never a silent
  success — a swallowed bucket policy is the worst failure this subsystem could have.
- **Presigned links** (slice 53): `POST /api/repo-obj/<id>/presign`. Signed with the
  CALLER'S own newest S3 key, so a link can never exceed that key and revoking the
  key kills the link. `X-Amz-Signature` is excluded from its own canonical query;
  every other `X-Amz-*` is included. Expiry is a second, separate clock check and has
  its own verdict (`'expired`) so the message can say "ask for a new link".

```sh
raco test test/sigv4-tests.rkt     # 64 cases, AWS's own vectors + presign rules
bash test/s3-smoke.sh              # 33 checks with the real aws CLI (skips if absent)
```

**The smoke runs with secrets SEALED** (issue #25): it exports a
`TMACH_SECRET_KEY` unless you set one, because since #19 SigV4 unwraps the
credential on every signed request and the presign path unwraps through
`s3-cred-newest` — the case a mock cannot prove. `awscli2` is in the devShell and
CI installs AWS CLI v2, so the suite no longer skips silently; a skip was how that
path went unexercised in the first place. Pass `TMACH_SECRET_KEY=` (empty) to
exercise the plaintext path instead.

The smoke EXPORTS `PORT` (default 8890): the server reads it from the environment,
and a merely-defaulted shell variable is not exported — the server then boots on
8835 and the readiness loop waits on 8890 for ten minutes before "server never
came up". Run the S3 and server smokes one at a time; both default to 8835-ish
ports and the sweep runs them sequentially for that reason.

## HTTP/1.1 listener (`web-kit/http1`, slice 51)

`serve/servlet` stays the JSON control plane. `pkgs/web-kit/http1.rkt` is the data
plane — the thing that can move a 2 GB file.

- Bodies are an **input port**, not bytes. `Content-Length` and `chunked` both.
- **`Expect: 100-continue` is sent lazily, on the first read of the body.** A
  handler that refuses before reading (401/403/quota) means the client never sends
  the body at all. Measured: the AWS CLI gets its continue in **1 ms** here vs
  **16,016 ms** against `serve/servlet`, which never implements it. Do NOT "fix"
  this by sending the continue eagerly — that discards the whole point.
- Never peek at a request body port: peeking fires the continue. `body-state`
  carries started?/finished?/remaining for the keep-alive decision instead.
- The path and query stay **percent-encoded** — SigV4 signs what was sent.

```sh
raco test test/http1-tests.rkt    # 46 cases over raw TCP
```

## Document repository (binary documents, slices 49-50)

Any format in, byte-identical out, with the creator setting visibility. See
`docs/design/document-repository.md` (decisions DOC-1…DOC-17).

- `domain/repo/repo.rkt` is the ownable resource; **`can?` governs it with no new
  authorization code** — same `team_id`/`owner_user_id`/`visibility` triple as notes.
- **`repo-get` RAISES on a permission failure while `repo-open` answers `#f` for
  a MISS.** Any caller that reads a document has to handle both, or a forbidden
  read surfaces as a 500 instead of a refusal. It has caught two callers already
  (LAY‑6's out-of-process `repo.*` capabilities, PULL‑9's worker read), which is
  why the note lives here rather than beside either of them. Where the two
  outcomes should be INDISTINGUISHABLE — "does not exist or is not yours" as one
  answer, the knowledge graph's rule — collapse them deliberately and say so.
- Bytes live in a **content-addressed** store keyed by SHA-256, never in the DB.
  `domain/repo/blobs.rkt` is the seam; `plugins/rs3/` is the local filesystem one
  (`TMACH_BLOB_STORE`, default `rs3`). **The store is never handed a principal**
  — only a namespace and a digest — so a backend has no authorization to get wrong.
- The namespace is the **org id**, deliberately: global dedup across tenants is an
  existence oracle. Blob refcounts must be org-scoped too (DOC-6).
- `pkgs/sha2-kit` (a sibling collection, required by `domain/authz/authz.rkt`) is
  SHA-256/HMAC-SHA256 over **libcrypto** — do NOT add it
  to `crypto.rkt`, whose contract is "no native deps". Pinned to NIST/RFC vectors.
- Uploads are a **raw `PUT` body**, not base64 in JSON. `TMACH_MAX_UPLOAD`
  (default 32 MiB) sets `web-kit`'s `#:max-body-length`; web-server's own default is
  1 MiB and it enforces it by **dropping the connection with no response at all**.
- **Timestamps differ by dialect** and S3 clients *parse* `LastModified`: SQLite
  gives `2026-08-21 04:16:09`, Postgres `2026-08-21 10:12:10.225696-07`. `iso8601`
  in `domain/s3/server.rkt` normalizes both — a malformed one makes every listing
  fail, not just look wrong.
- Every download is `Content-Disposition: attachment` + `nosniff` + a denying CSP
  unless the type is on a short inline allowlist. **SVG/HTML are never inline** —
  same origin as the console means stored XSS.
- `storage.bytes` is a **gauge**: `+size` on write, `-size` on delete, window
  `"total"` (the ledger's `window-clause` falls through to `1 = 1`).
- **Search covers repo objects** (`domain/apps/search.rkt`) by key, filename, AND
  extracted content (`repo_text`, slice 54), with the same per-row `can?` filter as
  notes.
- **The `documents` table is GONE** (migration `0022-fold-documents`, slice 55). A
  text document is a repo object: `content_type text/markdown`, title in the
  version's `filename` (verbatim), key `documents/<slug>-<id8>.md`, body a blob,
  text in `repo_text`. `domain/documents/documents.rkt` is a compatibility SHIM
  keeping the old five-function API — do not add features there; add them to the
  repository. The object kept the old document's id, so grants survived. Tests that
  create documents MUST set `current-blob-root` to a temp dir or they write blobs
  into the checkout's `data/`.
- **Content indexing (slice 54)**: run the `index-documents` workflow (plugin
  `doc-indexer`) — find-unindexed → map → extract, ≤40 docs/run, idempotent. Tools in
  `domain/repo/index-tools.rkt`; extractors in `domain/repo/extract.rkt` (txt/md,
  html/xml/svg tag-stripped, docx via `file/unzip`, pdf via `pdftotext` — pinned as
  nixpkgs `poppler-utils`). Gotchas: a tool handler may return a jsexpr list (the
  agent boundary stringifies; `map #:over` needs the real list); an UNREADABLE file
  is recorded as processed-with-nothing, never raised — one corrupt PDF must not
  wedge the team's indexing forever ('missing-tool still fails hard, deliberately);
  quota admission defers `flow.step` jobs too — an over-budget team stops indexing.

  ```sh
  raco test test/index-tests.rkt   # extractors + the whole pipeline via the scheduler
  ```

```sh
raco test test/repo-tests.rkt test/sha2-tests.rkt   # 99 cases, no server
bash test/server-smoke.sh                            # includes the repository block
```

## Document sharing (slice 56)

Three capabilities over the grants table that already existed. Design:
`docs/design/document-sharing.md` (DSH‑1…6, decided; all built — slice 59 added
the dialog's pickers and "Shared with me").

- **The share dialog's principal picker is `GET /api/share-targets`**: the team's
  active members plus the org's teams (`own: true` marks the caller's). Nothing
  outside the org is ever offered — DSH‑6 by construction, not by validation.
- **`GET /api/repo?shared=1`** is "handed to me": objects with a LIVE grant for
  the caller (user or acting team) that the caller does not own. A team-visible
  document is not "shared with me", and neither is your own.
- The dialog sends `expires_at` as `<date>T23:59:59Z` — "until this day",
  inclusive. Revoke is per principal (`principal_type` + `principal_id`).

- **A grant DELEGATES now.** `can?` used to take the permission from the caller's
  role and use a grant only to *reach* a private resource, so a member handed
  `manage` still could not share and a viewer given `edit` could not edit. A
  matching grant now confers the permission on that one resource, team tier only,
  still capped by token scopes. This is the single contract change of the slice —
  if a test that grants `documents:write` to a viewer starts passing, that is why.
- Capabilities are permission SETS granted row by row (`CAPABILITIES` in
  `repo.rkt`): view = `files:read`; edit = + `files:write`; manage = +
  `files:delete` + `files:manage`. Never a wildcard. Sharing again with the same
  principal REPLACES the set (narrowing drops rows) and renews the expiry.
- **Only `manage` re-shares** (DSH‑2): `repo-share!`, `repo-unshare!`,
  `repo-grants` AND `repo-set-visibility!` require `files:manage` on the object.
  Owner-ok covers the owner; a team admin has it by role for what the role reaches
  — a colleague's team-visible document, **never their private one** (private is
  private from admins too; only a grant or the owner opens it).
- `expires_at` is **epoch seconds** in the row, `NULL` = never; `has-grant?` adds
  `expires_at IS NULL OR expires_at > now`. Expired rows stay (audit trail) and are
  listed with `expired: true`. The API takes ISO‑8601 or epoch seconds
  (`expiry->seconds`), returns ISO‑8601 UTC. A past expiry is a 400, never a row.
- A principal must be **in the object's org**: a user by `users.org_id` OR an active
  membership in one of its teams (an operator's `org_id` is NULL — the membership
  clause is what lets you share with the operator); a team by `teams.org_id`. Else
  400 — the org gate would leave the row inert, and nobody should be told "shared".
- `{user_id}` on `POST /api/repo-obj/<id>/share` still means "this person, view".
  The full body is `{principal_type, principal_id, capability, expires_at}`.
- `repo-inherit!` (DSH‑5) copies the source's visibility + LIVE grants onto a
  derived document and writes a `repo_derivations` row; afterwards the two are
  independent. It needs `files:read` on the source and `files:manage` on the
  target (owner-ok for the run's principal). `GET /api/repo-obj/<id>/derivations`
  is the provenance read.
- `grant!` is now an **upsert** (`ON CONFLICT … DO UPDATE SET expires_at,
  granted_by`) — granting again renews. `test/fold-tests.rkt` seeds its pre-0025
  grant with raw SQL because the column does not exist yet in that database.
- The grants listing is ordered by `created_at`, which has second resolution — a
  test must find a principal's entry by id, never by position.
- Notes sharing took a free-form permission string; it is pinned to `notes:*` now,
  because a grant delegates.

```sh
raco test test/repo-tests.rkt          # case 7 + expiry parsing (151 cases in the file)
bash test/server-smoke.sh              # the "share:" block, 20 assertions
```

## Document pipeline (slices 57–58) — the first-user path

Upload a file, run `process-upload` (by hand, or let a **trigger** run it on
arrival), get fields + a filled form + translations back as documents beside the
source. Design: `docs/design/document-workflows.md` (DWF‑1…8, decided; all
five steps built, slices 57–59). Four core tools in
`domain/repo/doc-tools.rkt` (`doc_text`, `doc_extract_fields`, `doc_render`,
`doc_translate`), composed by `plugins/doc-pipeline/`; triggers in
`domain/repo/triggers.rkt` on the seam at the end of `repo-put!`.

### Triggers (slice 58)

- **One seam.** `repo-put!` ends by calling the hook in a box (`set-put-hook!`);
  requiring `triggers.rkt` installs `fire-triggers!`. Console upload, the
  documents shim and an S3 PUT all pass through it. The hook never raises into
  the upload — a fire that cannot start leaves `error` on its `doc_trigger_fires`
  row and a `doc.trigger.error` audit event.
- **The run is the uploader's** (DWF‑2), scopes and all. An S3 key issued with the
  default `files:*` scopes CANNOT start a workflow — the fire row says
  `workflows:run`. Issue the key with `workflows:read` + `workflows:run`. The
  smoke's section 7 pins both halves with the real `aws` CLI.
- **`#:derived?` on `repo-put!` is `#t` or the run id.** The tools pass the run id
  (`derive!`), because the derivation row is written AFTER `repo-put!` returns and
  the seam needs to know, right then, that this output came from a run this
  trigger started. Without it an opted-in trigger on `application/json` fired on
  its own extracted JSON 50 times in the unit test.
- **`fire_on_derived` = other pipelines' outputs, never its own** (`own-descendant?`).
  Off by default (DWF‑3).
- **Exactly once per version**: the `(trigger_id, version_id)` row is claimed
  before the run starts; a re-upload is a new version and fires again. Fires are
  ordered by `fired_ms` (epoch ms) — `CURRENT_TIMESTAMP` is seconds, and a test
  that asserts "newest first" on two fires in one second will flap.
- The arrival (`object_id`, `version_id`, `key`, `content_type`) WINS over the
  trigger's `input` on a clash.
- `GET /api/doc-triggers` carries `budget` (the team's `ai.tokens.total`): queued
  runs under a trigger are a team out of tokens, not a broken trigger.

```sh
raco test test/doc-triggers-tests.rkt      # matching, the seam, exactly-once, derived guard, scoped keys
```

### "Processed by", Automations, DOCX (slice 59)

- `GET /api/repo-obj/<id>/processing` (`object-processing` in `triggers.rkt`):
  derived documents, sources, and every run that touched the document — found
  through derivation rows, trigger fires, and a `LIKE '%"object_id":"<id>"%'`
  over `workflow_runs.input` (the JSON is written without spaces, so the pair is
  one substring). Each row is authorized on its own. Runs are ordered by
  `created_at`, which is second-resolution — do not assert "newest first" on
  runs started in the same second.
- The Automations card lives on the **Workflows** tab (`automationsCard`), with
  `trgCreate/trgToggle/trgDelete/trgHistory`; the create form's input textarea
  is prefilled with `PIPELINE_EXAMPLE_SCHEMA`.
- **PDF forms (DWF‑6, slice 68)**: `doc_render {format: "pdf"}` fills a
  Markdown or HTML template as before and hands the finished text to
  **pandoc → tectonic** (`render-pdf`), writing `<key>.form.pdf` as
  `application/pdf`. The toolchain is `find-executable-path`'d at CALL time —
  a box without it boots and every other format works; the one call fails with
  "needs pandoc and tectonic". `nix/telemachus.nix` puts both on the packaged
  wrapper's PATH; a bare `racket server/main.rkt` needs them installed. tectonic
  fetches TeX packages on its first run into `~/.cache/Tectonic` (the SERVER's
  home) — a fresh box needs the network once, or a pre-warmed cache; a 429
  from the bundle mirror is a retry, not a failure. A DOCX template is refused
  for PDF (no LibreOffice). `format` is a TOOL argument, not a pipeline input:
  a workflow binds it as a literal (`"with": {"format": "pdf", …}`, see the
  `pdf-form` spec `test/doc-pipeline-smoke.sh` publishes); the four
  `process-upload` inputs did not change. The unit test and the smoke exercise
  the real toolchain when it is on PATH and assert the named refusal otherwise.
- **DOCX**: `render-docx` unzips to a temp dir, runs `docx-prepare` on
  `word/document.xml` (re-joins placeholders Word split across runs; turns a
  marker-only table row into the `{{#each}}` marker so the rows between repeat),
  renders with XML escaping, and zips back with `file/zip` from inside the temp
  dir. A template that is not a zip, or a zip with no `word/document.xml`, is a
  named error. Tests build real .docx files with `file/zip`; the smoke with
  Python's `zipfile`.
- **The e2e gate boots the scripted mock model** (`test/mock-llm.rkt`, chat
  mode) when it boots its own server, so the pipeline scenario is deterministic
  and takes seconds; `VALIDATE_PIPELINE=1` opts a live box in. The scenario
  drives the console only: `repoRunWorkflow`, the run form by `S.wfKeys` index
  (input order is a hash's — never assume `#wfi_0` is `object_id`), `wfStart`,
  `repoOpenDetail` → `#rprocessed`, `repoFilter(true)` → `#rf_shared`,
  `trgCreate` → `trgHistory` → `#tg_history`.
- **Switching tabs in the gate is `goTab(page, tab, sel)`, never `go()` +
  `waitForSelector`.** `go()` re-renders asynchronously and `renderTab` paints a
  `…` placeholder first; on a tab the page is ALREADY showing, `waitForSelector`
  matches the old DOM and the next assertion can run against the placeholder.
  That is exactly how "localization card present in Admin" failed once in CI
  (slower runner) and never locally. `goTab` waits for a LATER `renderSeq`, no
  placeholder, and the selector.

- **The model is a parameter**: `current-doc-chat`. Tests script it; the HTTP
  smoke uses `test/mock-llm.rkt`'s CHAT mode (`MOCK_REPLY_FILE`, a `{"needle":
  "reply"}` map matched against the request text — needles are `"extract
  structured data"` and `"professional translator"`); set `TMACH_MODEL_URL`
  and the same smoke runs live. **With no model the tools refuse** ("no model
  configured") — the uppercase-echo fallback would otherwise fail every schema
  with "did not return a JSON object", which is true and useless.
- **Extraction is refused on mismatch, never flagged** (DWF‑5).
  `domain/tools/jsonschema.rkt` is a JSON Schema subset with one deliberate
  difference: an object with no `additionalProperties` is CLOSED. The refusal
  names the path (`$.total: expected number, got string`). The `fields` step
  retries once. The reply's outermost `{…}` is what gets parsed, so a fence or a
  sentence around the JSON is fine; no object at all is refused.
- **The renderer is strict**: a `{{placeholder}}` the data lacks is an error, not
  a blank. `{{#each}}` blocks nest; the outer scope is visible inside one; HTML
  templates escape. The template is a repository document, by id or by key.
- **Keys**: `<key>.extracted.json`, `<key>.form.<template ext>`,
  `<key>.form.<locale>.<ext>`; a translation of the SOURCE is
  `<key minus ext>.<locale>.<ext-or-txt>`. Re-runs version the same key.
- **A derived document is private from its first byte**: `derive!` passes the
  source's visibility to `repo-put!` and THEN `repo-inherit!` copies grants and
  writes the derivation row. Do not reorder that.
- **All four workflow inputs are required** by the engine (`check-input!`); `""`
  and `[]` mean "skip". The console's run form sends a PREFILLED empty (from
  "Run workflow…" on a document) instead of dropping it; an untouched blank on
  any other workflow is still omitted, as before.
- **The AI tools meter themselves** (`tenant-quota-record!`, both tiers): the
  scheduler bills a job's top-level `tokens_used`, and a tool step's result sits
  under `result`. `quota-check` reports `used: 0` when no limit is set — read the
  ledger with `quota-used … "total"` in a test. Raise `ai.tokens.total` before a
  batch (the smoke sets 1,000,000/day) or the queue stalls silently.
- **`doc_text` fails on an unreadable document** (unlike indexing, which records
  nothing): someone is waiting for fields, and silence would look like success.
- **`render-template` clashes with the beta template renderer's name** — main.rkt
  requires `doc-tools.rkt` with `(only-in …)` for registration only.
- **`translate!` takes `#:chat` as `(chat text sys)`**, positional; the doc tools
  adapt the keyword seam to it. `translate!` does not meter — the caller does.
- A viewer of a shared document may run the pipeline; the outputs are THEIRS. If
  the owner already ran it, the derived keys are the owner's private objects and
  the viewer's run fails with `forbidden: files:write` rather than clobbering.

```sh
raco test test/doc-pipeline-tests.rkt      # validator, renderer, refusals, the whole pipeline via the scheduler
bash test/doc-pipeline-smoke.sh            # deterministic, scripted mock model; ends with an S3 PUT firing a trigger
TMACH_MODEL_URL=… bash test/doc-pipeline-smoke.sh   # the same against a live model
```

## The route table ENFORCES what it declares (#110 r2)

`dispatch` in main.rkt applies `rt-auth`, `rt-feature` and — when the permission
is ROLE-scoped — `rt-perm`, before the handler runs. The table was documentation;
`GET /api/retention` is what forgetting looked like (#109).

- **THE ORDER IS LOAD-BEARING** and it is why `dispatch` is a `cond`:
  `with-mt` FIRST for the two multi-tenancy planes (the flag gate answers **404**,
  "invisible when off", and a permission answers 403 — reversed, a single-tenant
  instance would tell an anonymous caller the route exists), then authentication
  (401 before any mention of a permission), then the FEATURE flag, then the
  permission. Both smokes pin the 404.
- **`#:scope` is per ROUTE, not per permission** — and deriving it from the
  permission was my first version and was WRONG. `files:read` on
  `/api/repo-obj/:id/content` has a resource to weigh; on `/api/retention` there
  is none. The wrong version left `/api/retention` unchecked by the dispatcher
  *while looking covered*.
- **`'resource` means the dispatcher keeps out.** A role pre-check there is
  STRICTER than the handler's `can?`, which also admits the owner and a grant
  holder — it would refuse exactly what DSH‑1 built. 30 routes; the other 93 are
  pre-checked.
- **A create or a list IS role-scoped**, verified one function at a time rather
  than assumed: `repo-list`, `kg-find` and `flow-runs` each `require-perm` up
  front before any per-row filtering, so moving the check earlier is equivalent.
- **`#:auth 'handler`** is the one route that authenticates itself — the plugin
  bundle takes a bearer OR a ticket (#43), and pre-authenticating refused the
  ticket navigation. `server-smoke` caught it in four assertions on the first run.
- **Handlers keep their own checks**, deliberately: two layers on the
  authorization path is a feature, and deleting 93 lines would make the
  dispatcher a single point of failure. The duplication worth removing was the
  RULE written five times (r1), not a second check.
- **Build an `rt` through `R`, never positionally.** `install-plugin-routes!` did
  it positionally, so adding the 8th field broke plugin routes at BOOT with an
  arity mismatch — after a full green suite, and only the control that strips a
  handler's own check found it.
- Proven by control: with `ep-retention-get`'s own `require-perm` removed, the
  request is still refused and the whole smoke passes.
- **SO A CONTROL ON A ROUTE WITH A DECLARED PERMISSION HAS TO REMOVE BOTH
  LAYERS.** Asserting a member may not set the company's timezone: stripping `ep-my-org-timezone-put`'s `require-perm` changed nothing,
  because the dispatcher's role pre-check from `routes.rkt` refused first — and
  that is the two-layer design working, not a weak test. Removing the route's
  `#:perm` as well is what bites: the member's PUT comes back
  `{"ok":true,"timezone":"Asia/Tokyo"}` and the assertion names it. Worth
  knowing before concluding an assertion is vacuous.

## The route table's `#:perm` is now GATED (code audit, 20 Oct 2026)

`test/route-perm-gate-tests.rkt` asks, for every route, whether the permission
`routes.rkt` DECLARES is enforced anywhere reachable from the handler it names.

- **`rt-auth`, `rt-perm` and `rt-feature` are enforced NOWHERE by the
  dispatcher** — `route` reads `rt-handler` and nothing else. Each handler does
  auth, permission and feature by hand, so those three fields were documentation
  that `docs/reference/api.md` published as fact.
- **It was wrong once.** `GET /api/retention` declared `files:read` and enforced
  nothing: `with-auth` and straight to the data, so any authenticated caller
  could read the team's, the company's and the INSTANCE's retention policy. Its
  sibling two definitions below had the line. One forgotten line, nothing
  checking.
- **The gate reads source through Racket's own READER**, not a regex: each module
  is `read` as a module form and walked as data. The first version counted
  parens, got 83 top-level forms out of ~1,600 and passed its way to a wrong
  answer — caught only by its own "can the walk find a permission that IS
  enforced" assertion, which is why that assertion leads the file.
- The walk is a call graph BY NAME, 4 levels, over every module under `server/`
  (`main.rkt` alone until #110 r3 moved the handlers out) + `domain/` + `pkgs/`. It is an approximation and sound in the safe direction: something
  enforced where the walk cannot reach is a false PASS, never a false failure, so
  the gate cannot block a correct change.
- **Eleven HANDLERS entries are an inline `lambda`**, not a named handler; the
  gate walks those in place. The alternative — exempting the two routes that
  surfaced — would have excused exactly the routes nobody looks at.
- Positive-controlled: with the `require-perm` removed again, the gate fails and
  names `GET /api/retention`.

## A granted permission nothing enforces (issue #113)

The gate above asks "is the permission a route DECLARES enforced?". It cannot see
the opposite failure, and that one shipped: **`quota:manage` was granted to the
team steward and to both company-admin roles, no route declared it, nothing read
it, and `POST /api/quota` demanded `instance:manage`** — so a team that hit its
2,000-token daily default could be unblocked only by the INSTANCE operator.
Reported from outside, a year after the permission was written into the catalog.

```sh
raco test test/route-perm-gate-tests.rkt   # 7 cases; the reverse direction is the last two
```

- **`POST /api/quota` is `quota:manage`.** A team owner sets their own team's
  limit (the catalog's `*:*` always said so), and an org admin may too —
  `can?`'s team-tier branch unions `user-org-permissions`. A team **ADMIN**
  deliberately does not hold it: `permissions.rkt` says "manage without
  destroying — no team:delete / quota:manage / roles:manage", and spending is the
  steward's call.
- **It cannot widen what a tenant may spend**, which is why it is safe:
  `tenant-quota-check` takes the ORG decision FIRST and lets it refuse, so a team
  raising its own limit still hits the company's cap. Pinned in
  `test/tenancy-tests.rkt`. On a SINGLE-TENANT instance there is no tier above
  the team, so there the team limit is the only one there is — stated rather
  than implied, because no instance-tier quota subject exists.
- **`POST /api/org/teams/:ref/quota`** is the company plane's per-team write,
  because the team-tier route only ever sets the CALLER'S OWN team and an org
  admin administering several teams would otherwise need a token in each. It is
  `org:manage` + `quota:manage`, id or slug, **404 for a team outside the
  company**.
- **`org-team-resolve` carries `org_id` in BOTH branches.** `teams.slug` is
  unique per org but an ID is instance-global, so the id branch without the org
  clause hands a company admin another company's team. The unit test fails
  against exactly that version.
- **A granted permission nothing enforces is a promise the role listing makes
  and the server does not keep**, and `GET /api/roles` publishes it. So every
  catalog permission must be enforced somewhere reachable from a route handler,
  or be listed in `UNREACHABLE-BY-DESIGN` **with a reason**. The list fails in
  BOTH directions — unlisted-and-unreachable, and listed-but-now-enforced —
  which is the shape `scripts/check-config-reference.sh` uses. A one-directional
  allowlist rots into a list of excuses.
- **A WILDCARD is excluded, not excused.** `*:*`, `*:read`, `instance:*` and
  `org:*` are what a role HOLDS; asking whether one is "enforced" is a category
  error, and the walk answers yes for the wrong reason because `"*:*"` appears
  as a token SCOPE in bootstrap. The partition is asserted, not assumed.
- What the check found besides #113, all now listed with reasons: **`documents:read`
  /`:write`/`:delete` are vestigial** since the 0022 fold (`/api/documents/*`
  enforces `files:*`) — and that is not cosmetic, because those three are offered
  in the API-token SCOPE vocabulary, so **a token scoped to `documents:write`
  is capped away from the only routes that write a document**; `team:read`
  /`team:write`/`features:manage` are the team-tier spellings the company plane
  does not use (it gates on `org:read`/`org:manage`); `team:delete` has no route,
  as TEN-2g decided for orgs.
- **Positive-controlled, and the control is the issue itself**: with both
  `require-perm` lines removed the gate prints `granted and enforced NOWHERE:
  quota:manage` — the exact state #113 was filed against.

### Three traps this slice paid for again

- **`audit!`'s `#:team-id` defaults to ABSENT and `org-audit` INNER JOINs
  `teams` on it**, so the first `org.team.quota` entry was written and invisible
  in the company's own trail. Third appearance of this shape (QUOTA-3's rule;
  `user.2fa.reset` still has it). Pass the team the event is ABOUT, not the
  caller's acting team — it also puts the event in the trail of the team whose
  budget changed, which is where somebody would look.
- **`org-audit` was missing issue #47's ordering key** while `audit-list` had it:
  `at` is `CURRENT_TIMESTAMP` at second resolution and `id` is a random UUID, so
  a burst inside one second came back in an order unrelated to what happened.
  Now `at DESC, at_us DESC, id DESC`, like its sibling.
- **A smoke fixture that changes GLOBAL state breaks a distant block.** Minting a
  second team owner made alice no longer the LAST owner, and the membership block
  300 lines below asserts that the last owner can be neither demoted nor removed
  — six red assertions in a block with nothing to do with quotas. The new block
  removes its own owner again. (`dana` was also already taken, and
  `POST /api/members` answers `{role, token, user_id}` with no `username`.)
- **`telemachus-docs check` covers `docs/reference/ja/` now, and the way it did
  not is worth remembering.** `cmd-check` rendered with the locale hardcoded to
  `#f`, and `--locale` was parsed by the flag splitter and then **silently
  ignored by `check`** — so `check --locale ja` reported "8 page(s) match the
  sources" with deliberate drift sitting in `docs/reference/ja/api.md`. **I
  asserted three times in one session that this was "one line in `ci.yml`"
  without testing it, and the control proved it false.** That is how the
  Japanese reference lost r2's whole "Checked" column and both the OCR and
  s3blobs plugins without anything failing, and why it was re-rendered by hand in
  five separate slices.
  `check` now checks English **and every locale directory committed under
  `--out`**, derived from what is on disk rather than from a flag CI has to
  remember — so **`ci.yml` needed no change at all**, and a new translation is
  gated the day it is committed. Same rule as `available` locales being derived
  from the catalogs rather than stored. A drifted locale prints the exact
  `render --locale xx` to fix it. Both directions are positive-controlled.

## A closed vocabulary that nothing checked (#110 r4's leftovers)

r4's reverse sweep found two constants that are declared, commented as CLOSED,
and referenced by **nothing at all** — not another module, not a test, not even
the module defining them: `READ-DOORS` (audit/reads.rkt) and `QUESTION-TYPES`
(judge/wire.rkt). Each comment says a value invented in passing "would arrive as
something nothing explains", and nothing was stopping one. That is #113's shape.

```sh
raco test test/vocabulary-tests.rkt   # 5 cases, both controlled
```

- **STATIC CHECKS, NOT RUNTIME VALIDATION, deliberately.** A `read-context` is
  built on the path of every read, so raising there would turn a typo'd door into
  a **500 on a document download** — worse than recording an odd string. Every
  door in the tree is a platform-supplied literal, so reading the source and
  comparing is sound, catches the whole class, and cannot break a request. It is
  the route-permission gate's shape applied to a vocabulary. Control: a door
  renamed to `wurker` in pull.rkt is reported by name.
- **Both vocabularies are checked in BOTH directions** — nothing used that is
  not declared, and nothing declared that no constructor produces. The second
  half is the one #113 was about.
- **The list itself is PINNED, not re-derived.** A test that rebuilt the list
  from the source would agree with any change whatsoever; the point of a closed
  vocabulary is that adding to it is a decision somebody makes on purpose.
- **r4 had un-exported both as having no consumer.** That was true and was the
  problem: they are exported again, FOR the gate, which is what makes "closed"
  mean something. An export with a test behind it is not an over-wide export.
- **A text scan over the tree reads its own comments.** This file's prose
  describes the pattern it scans for, so the first run reported a door called
  `<door>` that nobody uses — the same shape as r3's require analyser counting
  `'tool` inside a quoted literal. Comment lines are skipped.
- r4's narrowing also left a trailing `" )"` wherever the last name in a
  `provide` was removed, in 12 modules. Cosmetic, tidied, and the lesson is that
  a scripted edit to a form's last element wants a look at the result.

## S3 GetObject: the tests were the missing half (#110 r7)

r7 listed seven "complexity hotspots". Re-measured after r2 and r3 the table had
moved — 10 functions over 60 lines and **zero over 100**, where the issue
measured 13 and one, and both `main.rkt` entries had flattened out of it on their
own. What was left at the top was `domain/s3/server.rkt:op-get-object`.

```sh
raco test test/s3-get-tests.rkt   # 12 cases, written BEFORE the refactor
```

- **THE REAL FINDING WAS NOT THE DEPTH: it had no unit test at all.** Its only
  coverage was one ranged GET in `test/s3-smoke.sh`, which needs the real `aws`
  CLI and **skips without it** — and this file already records that "a skip was
  how that path went unexercised in the first place". **Four of its six outcomes
  had nothing checking them**: HEAD, the 416, a suffix range, and a version that
  does not exist. So the riskiest function in the tree had the least coverage,
  and its failure mode is not an exception — it is `aws s3 cp` writing a corrupt
  file and reporting success.
- **Characterisation tests FIRST, extraction second.** The 12 cases were written
  against the behaviour as it stood and passed against the unchanged function;
  only then was anything moved. That is what makes "behaviour-preserving" a claim
  rather than a hope.
- **One test pins a deliberate asymmetry nobody had written down**: a malformed
  `Range` is IGNORED and the whole object comes back (`rubbish`, `items=0-5`,
  `bytes 0-5`), while a `bytes=` range that parses and satisfies nothing is a
  416. RFC 7233 says to ignore a range unit you do not understand, so a refactor
  that "tidied" these into 416 would break any client sending one.
- **An `http-res` body is EITHER bytes or a procedure** — `s3-error` builds its
  XML eagerly, the streaming arms hand back a writer so nothing is buffered. A
  test helper has to handle both, and knowing it is a prerequisite for touching
  either.
- **What was extracted: the two body writers, and nothing else.** 48 lines → 32,
  and out of the depth table altogether. `closing-writer` states ONCE that the
  port is closed whatever happens — it was written twice, and a leaked port here
  is a descriptor leak on the data plane under exactly the load that hides it.
- **The `cond` is deliberately untouched.** The ORDER of its arms is load-bearing
  (HEAD before range, the 416 before the satisfiable range) and splitting the arms
  into functions would hide exactly that — the same argument `dispatch` makes for
  being a `cond` rather than three independent checks.
- `COPY-CHUNK` replaces the same bare literal in two places, LIVE-IN's shape in
  miniature.
- **`op-get-object` and `parse-range` are exported FOR the test.**
  `make-s3-handler` was the module's only export, so the unit under test could
  not be reached at all. An export with a test behind it is not an over-wide
  export (r4).
- **The other five rows are measured-and-declined**, with the numbers on the
  issue: in each the complexity IS the subject matter (`worker-claim!` is the
  claim protocol with its lease and fence, `validate-step!` is the spec's own
  validation, `render-template` is 26 template arms), and splitting them buys
  line count against the risk of changing behaviour — in a codebase whose own
  audit opened by saying function-level complexity is healthy.
- **An assertion that greps for a literal must not run against a comment
  mentioning it.** Twice now: the db-kit note listing the helpers it removed, and
  here a comment explaining which literal `COPY-CHUNK` replaced. Assert on the
  CALL SITE, not on the digits.

## main.rkt is the dispatcher, not the server (#110 r3)

main.rkt was 4,065 lines and 43 feature areas. It is **873** now: the `HANDLERS`
table, the dispatcher r2 built, the plugin-route mount, the security headers and
the boot sequence. Nothing else moved — every handler body is byte-identical,
and a line-for-line bag comparison of the old region against the new modules is
how that was checked rather than asserted.

- **`server/kit.rkt` is the hoist the split needed first**, and it had to come
  first: 456 handler bodies closed over `db-conn` and the request/response
  helpers defined above them, so without it every handler would have had to be
  REWRITTEN to move. It holds the pool, the request accessors, `with-auth` /
  `with-mt` / `require-feature`, the response constructors, the static-file and
  bundle-ticket machinery, `fmt`, and the five method predicates. **`db-conn`
  lives there deliberately** — threading it through every signature would have
  been a behaviour-changing refactor wearing a mechanical one's clothes. The
  pool is lazy, so requiring kit costs nothing until a query runs.
- **`server/admission.rkt`** is what a metered endpoint passes before it costs
  anything: the governor, `quota-429`, the hold reason QUOTA-3 reports, and the
  idempotency key. It is separate from kit because kit is HTTP plumbing and this
  is policy; both are shared, for different reasons.
- **`server/api/*.rkt`, eighteen modules, 56–464 lines.** The issue's plan was
  "each `;; ---- <area>` section becomes `server/api/<area>.rkt`" — **43 modules
  at a median of 50 lines, which is worse than one navigable file.** Grouped by
  domain instead. The file's own order mostly matched its domains; the handlers
  that did not (`ep-whoami` sat in the brand-assets section, `ep-login` in the
  org plane, `ep-i18n-catalog` above `;; ---- endpoints`) were moved to where
  they belong, which is behaviour-neutral because module-level definition order
  is not.
- **main.rkt's own `require` list went from 70 modules to what it uses**, and
  that is where the one real trap of this slice is: **three requires exist for
  their SIDE EFFECT.** `index-tools.rkt`, `doc-tools.rkt` and `kg-tools.rkt`
  register tools on instantiation and export nothing anybody imports, so a
  computed import list drops all three with no compile error and no failing unit
  test (a test requires the tool module itself). They are back, with the reason
  at the require. The control is subtler than it looks: dropping one leaves the
  tool registered anyway, because the plugin that owns the matching workflow
  requires it too — so the lines matter only for an instance that does NOT load
  those plugins, which is exactly the case nothing tests.
- **`test/route-perm-gate-tests.rkt` names a DIRECTORY now, not main.rkt.**
  `SOURCES` was `server/main.rkt` plus `domain/` and `pkgs/`; it walks every
  module under `server/` instead, or it would have gone on passing while reading
  a module that no longer holds the handler bodies — the false PASS the gate
  exists to avoid. Positive-controlled across the new boundary: with
  `ep-retention-get`'s `require-perm` stripped in `server/api/policy.rkt`, the
  gate still names `GET /api/retention`.
- **main.rkt's `req-header` had been SHADOWING `web-kit/http1`'s** for as long as
  both existed. Every handler in the file always used the web-server-request one;
  it is `(except-in web-kit/http1 req-header)` now, so that stays true by
  declaration rather than by accident of definition order.
- **The require lists were computed, not guessed.** A throwaway script read each
  extracted fragment as data, collected its free symbols (skipping `(quote …)`,
  or `'tool` in a `hasheq` literal reads as a use of the `tool` export), and
  intersected them with each candidate module's real exports via
  `module->exports` — restricted by the same `only-in`/`except-in` main.rkt
  already carried, so no handler could acquire a binding from somewhere new.

## The console's script is files now, and the nonce is gone (#110 r6)

`static/index.html` was 2,431 lines, 2,295 of them one inline `<script>`. It is
**148** lines and loads `static/console/*.js` — thirteen files, 69–317 lines,
numbered so the load order is in the filename.

- **The cut is CONTIGUOUS, and that is the whole safety argument.** Classic
  scripts share one global scope and run in order, so concatenating the thirteen
  files in name order reproduces the original block **byte for byte** — which is
  asserted, not assumed. A grouping that moved code around would have risked the
  one thing that differs between one file and many: a top-level `const`/`let`
  does NOT hoist across files, so a reordered declaration is a `ReferenceError`
  at load with nothing but a browser to catch it.
- **No build step and no policy change were needed**, because `script-src
  'self'` already permitted a same-origin file. One new route serves them:
  `GET /console/*path`, `safe-seg?` on every segment.
- **THE NONCE IS GONE, and that is a tightening.** Issue #27 earned
  `script-src 'self' 'nonce-…'` by moving 141 inline handlers to delegated
  listeners; the nonce existed solely to authorize OUR OWN inline block. With no
  inline script left it authorizes nothing, so the console's policy is now plain
  `script-src 'self'` — an injected inline script was blocked by the absence of
  `'unsafe-inline'` before and is blocked by it now. `new-nonce`,
  `ui-html-branded`'s `<script>` rewrite and the `nonce` argument are all gone.
  The **baseline** policy every other response carries still has
  `'unsafe-inline'` (`console-csp #t`), because a plugin's own bundle page may
  legitimately ship inline script and that page is not the console.
- **`test/console-tests.rkt` read `static/index.html` by name.** It reads the
  shell PLUS every file in `static/console/`, or it would have gone on passing
  while looking at a shell that no longer holds a single handler — r3's `SOURCES`
  lesson again. Its last case is stronger than the one it replaced: no inline
  `<script>` at all, and the `src` tags match the directory listing **in both
  directions**, so a file added but never loaded (dead code that looks live) and
  a tag naming a file that is not there (a 404 the console cannot recover from)
  both fail. Positive-controlled both ways.
- **Adding a route adds a `doc.route.*` string**, so the localization gate fails
  until Japanese exists for it — `--required en,ja`. Insert the one entry into
  `locales/ja.json` **textually, beside its neighbour**: rebuilding the file in
  `en.json`'s key order reorders it and turns a one-string change into 155
  changed lines, which is the churn the "do not tidy a catalog by sorting it"
  rule exists to prevent. The `hash` is `sha1` of the English, no salt.

## An export is a promise; a kit's export is its API (#110 r4)

89 bindings were `provide`d with no consumer anywhere in the tree — not another
module, not a test, not a plugin. 84 are narrowed out and five are deliberately
kept, and the line between them is the useful part:

- **`domain/`, `server/`, `surface/` — narrow it.** An export there is a statement
  about this application's internal structure, and one nothing imports is a
  thing the next reader has to assume is load-bearing.
- **`pkgs/` — leave it.** `db-kit`, `web-kit`, `sha2-kit` are reusable kits;
  an export with no in-tree caller is their API, not dead weight. `open-sqlite`,
  `sha256-port`, `serve-http1`, `req-header*` and `DEFAULT-LIMITS` stay for that
  reason. The exception is a kit export a NEWER kit module superseded, which is
  why #110 named db-kit's six coercion helpers (`sql->str`, `sql->int`,
  `sqlite-datetime->iso`, …) specifically: `db-kit/portable` replaced them and
  nothing called any of the six. Those are deleted.
- **`LIVE-STATUSES` and `LIVE-IN` in scheduler.rkt were two independent
  literals** saying which job statuses are live — r1's shape in miniature, where
  nothing stopped one from gaining a status the other did not. `LIVE-IN` is
  built from the list now.
- **Two unenforced closed vocabularies turned up and are NOT fixed here**:
  `READ-DOORS` (audit/reads.rkt) and `QUESTION-TYPES` (judge/wire.rkt) are
  declared, commented as closed, and referenced by nothing at all — not even the
  module that defines them. That is #113's shape, and enforcing them is a
  behaviour change rather than an export change, so they are named rather than
  quietly deleted.
- **`msg-note-saved` and `inbox-summary` are dead and still here.** They are
  localized-message functions, so removing one is a CATALOG change — `extract`
  rewrites `locales/en.json`, `ja.json` gains an orphan, and
  `scripts/build-l10n-review.py` treats a note for a key that no longer exists
  as a build error. Not an export slice's job.
- **Do not fold a lone `)` onto the previous line** when editing a `provide`
  programmatically. That line often ends in a `;;` comment, which swallows the
  paren — `domain/judge/wire.rkt` failed to read exactly that way, and the error
  points at the `(provide`, four lines above the damage.

## One SQL-NULL rule, under three names (#110 r5)

`domain/db/nulls.rkt`. `nz` was hand-written **fourteen** times (the issue
counted eleven), and it is not the mechanical win that count suggests, because
the copies were not all the same function:

- **`nz`** — SQL NULL becomes `'null`, the jsexpr null. Eleven of the fourteen,
  which is what a row being rendered into JSON wants.
- **`nz/false`** — SQL NULL becomes `#f`, for a caller that branches in Racket.
  It was spelled two ways, `(if (sql-null? v) #f v)` in review.rkt and
  `(and v (not (sql-null? v)) v)` in authz.rkt, and **those are the same
  function on every input** — the second only looks stricter.
- **`nz/string`** — `#f` or SQL NULL becomes `""`, else formatted. One caller,
  and a different job: building a string, not answering whether there was a
  value.

A single `nz` would have been wrong for eleven call sites or for three, so there
are three names. What that bought beyond the de-duplication: **authz.rkt had two
different functions both called `nz`** — the module-level one answering `#f` and
a local one inside `audit-list` answering `'null`, shadowing it. That is gone.

## The route table and the generated reference (slice 60)

`server/routes.rkt` DECLARES every HTTP route: method, path pattern, handler key,
auth, permission, feature, one line of doc. `main.rkt`'s `HANDLERS` binds keys to
procedures of `(req . path-params)` and **refuses to boot** if the two disagree.
`docs/reference/` is generated from that table, the tool registry, the plugin
loader, the workflow specs and the permission catalog by `cli/telemachus-docs.rkt`
and is COMMITTED; CI runs `telemachus-docs check` and fails on drift.

- **Adding an endpoint = one entry in `routes.rkt` + one handler in `HANDLERS`**,
  then `racket cli/telemachus-docs.rkt render` and commit `docs/reference/`.
  Forgetting the render fails CI; forgetting either half refuses to boot.
- Patterns: literal segments, `:name`, `*name` (rest of path). First match wins in
  list order — keep `/api/workflows/schema` above `/api/workflows/:slug`.
- **Every permission needs a description** in `PERMISSION-DOCS`
  (`domain/authz/permissions.rkt`); a built-in role granting an undescribed one
  is a LOAD error, and the docs CLI checks every route's permission too.
- **Never `write-json` a hash in the generator**: `hasheq` iteration order is not
  stable across processes and the drift gate would cry wolf. `json-out` sorts.
- `docs/reference/strings.json` is a JSON surface for `telemachus-localize`:
  every description is a `doc.*` message (249). The CI localize gate includes it.
  `render --locale ja` writes `docs/reference/ja/` from the catalogs, English
  where a string is not yet translated. `doc.*` was drafted into Japanese with the Manager on 15 Sep 2026 (257 machine drafts, 142 corrected by hand — the 7B model mixes in French/Spanish/Chinese fragments and leaves English words; review every draft) and `docs/reference/ja/` is committed; re-render it after drafting more.
- The CLI evaluates the plugins (`load-plugins!`), so run it inside `nix develop`.

```sh
racket cli/telemachus-docs.rkt render      # regenerate docs/reference/
racket cli/telemachus-docs.rkt check       # the CI gate
```

### …and it is machine-readable too (DOCGEN‑7…11, #227 slice 2a)

`docs/reference/openapi.json`, OpenAPI 3.1, from the same route table as
`api.md`. **No migration, no route, no permission, and no new localization
string** — every description is the `doc.route.*` message `api.md` already
renders, resolved through the same `L`, so `strings.json` is byte-identical.

```sh
raco test test/openapi-tests.rkt           # 10 cases, eight controls, all biting
racket cli/telemachus-docs.rkt check       # the same gate; it is a PAGE, not a target
bash scripts/build-site.sh                 # + the workflow's own link check
```

- 🔑 **IT CARRIES NO REQUEST OR RESPONSE SCHEMAS AND SAYS SO IN
  `info.description`, and the test checks BOTH HALVES.** They exist in no
  declarative form in this tree — they are read out of 290-odd handler bodies —
  so emitting them is not a generation problem but a contract decision about
  where a shape LIVES, with 259 core instances behind it (#227 slice 2b). A
  reference that implied completeness would be worse than none, so the note must
  be present AND no operation may carry `requestBody`, `responses` or `content`.
  When 2b lands, both halves of that case are edited deliberately.
- **`responses` IS OMITTED ENTIRELY RATHER THAN STUBBED.** OpenAPI 3.1 made it
  optional where 3.0 required it, and a fabricated `"200": {"description":
  "OK"}` on every operation is the generator asserting a status code it has not
  read — wrong for every 202, 204 and 302, and the one claim a code generator
  would act on.
- **IT IS A PAGE OF `render`, NOT A SUBCOMMAND.** #227 proposed an `openapi`
  target; a target needs its own line in `ci.yml`, and **a gate CI has to
  remember is a gate that rots** — this file's own `check --locale` defect, where
  the flag was parsed and then silently ignored and the Japanese reference
  drifted through five slices. As a page it is written by `render`, diffed by
  `check`, and `ci.yml` needed no change at all.
- **A TEMPLATE COLLAPSE IS REFUSED BY NAME.** `paths` is keyed by template, so a
  second operation at one (template, method) would REPLACE the first and the
  document would describe 312 of 313 routes with nothing failing — #119's shape
  in a generator. The table has two parameter forms where OpenAPI has one, so
  `/a/:x` and `/a/*x` both become `/a/{x}`; **a parameter and a LITERAL of the
  same spelling do NOT collapse**, because `{x}` keeps its braces, and that is a
  correction the test made to the comment at the definition.
- **THE operationId IS THE `doc.route.*` ID WITHOUT ITS PREFIX** — one
  derivation, two askers, so an operation maps back to the catalog entry that
  carries its prose. `route-id` is a COMMITTED key (it is in `locales/ja.json`),
  which is why `route-key` must keep producing exactly what it always has: the
  path `/` has no segments, so its key really is `get.`, trailing dot and all,
  and that is pinned rather than tidied.
- **`x-tmach-permission-checked` is #110 r2's distinction, and losing it would be
  invisible.** `files:read` on `/api/retention` is `role` — the dispatcher
  pre-checks it, so the declaration IS the enforcement — and on
  `/api/repo-obj/:id/content` it is `resource`, weighed by `can?`, which also
  admits the owner and a grant holder. Same permission, different answer; the
  test pins both, on the two routes that paid for it.
- **A ROUTE WITH NO PERMISSION CARRIES NO KEY, never a null** — PULL‑11e's rule.
  And `security: []` is how "no credential" is spelled, while #43's bearer-OR-
  ticket route gets TWO requirement objects one of which is EMPTY: that empty one
  is the whole of what makes the bearer optional.
- **TWO SHAPES ARE THE GENERATOR'S AND IT SAYS SO**: `x-tmach-rest` on a
  parameter that takes the remainder of the path (OpenAPI has no multi-segment
  form, so it is one string whose value may contain `/` — declared as a plain
  string it would say "one segment" and mean "the remainder", the one place this
  document could actively mislead), and `tags`, derived from the path to group
  313 operations in a viewer. Nothing in the source declares a tag.
- 🔑 **NO CONFORMING OPENAPI VALIDATOR HAS RUN AGAINST IT.** One is not in the
  Nix closure and fetching one was refused, so the structural checks in
  `test/openapi-tests.rkt` are written against the specification BY HAND — they
  agree with a reading of it, not with an implementation. Stated at the top of
  that file, the way the LibreOffice branch, veraPDF and the four feed adapters'
  fixtures are. If a validator ever lands in the closure, point it at this file
  first.
- **A CONTROL THAT DID NOT BITE FOUND THE SORTED-KEY CASE PASSING VACUOUSLY.**
  Substituting `write-json` for `json-out` emits the whole document on ONE LINE,
  so the line-wise scan matched nothing and agreed — the check is over the TEXT,
  because a hasheq's iteration order is not stable across processes and an
  unsorted document would make the drift gate cry wolf for ever (DOCGEN‑6). It
  COUNTS its comparisons now and fails under 500.
- **AND A SECOND ONE WAS TESTING THE WRONG PROPERTY.** "A route silently skipped"
  patched `oa-paths` to skip on collision — which differs from the real generator
  only WHEN there is a collision, and there is none in the table. The control
  that bites drops real routes (every `OPTIONS` one).
- **`openapi.json` IS PUBLISHED AS ITSELF, and that needed TWO edits that must
  move together.** `scripts/build-site.sh` copies it (the builder enumerates
  `*.md`, so a `.json` is otherwise unpublished — `strings.json` deliberately
  still is, being a localization surface) AND `scripts/site/links.lua`'s
  `PUBLISHED` list keeps the link local. Without the second, the rewriter points
  at a GitHub **blob** URL, which serves an HTML page — so a viewer or a
  generator pointed at it gets markup. That is the screenshots' own lesson
  (19 broken images for as long as the site had existed) in a form where the
  breakage would be silent rather than visible.
- 🔑 **`servers` IS A TEMPLATED URL, NOT A RELATIVE `/`, AND READING MY OWN
  COMMENT IS WHAT FOUND IT.** The comment said "relative, because this document
  is served from the instance it describes" and was false twice: **no route
  serves it** (it is committed and copied onto the published site), and a
  relative server URL resolves against where the DOCUMENT was loaded from — so a
  viewer opening it from the documentation site would have aimed every request at
  the documentation site. A self-hosted platform has no canonical origin, so the
  honest shape is `{instance}` with a declared variable defaulting to the
  server's own documented `http://127.0.0.1:8835`. The test asserts every `{var}`
  in the server url is declared, which is the path template's rule at a second
  asker.
- **`member` ANSWERS A TAIL, NOT `#t`** — `check-true` fails while printing the
  list that proves it right. Fifth appearance; `(and … #t)`.

### …and a route may declare its request body (DOCGEN‑12…18, #227 slice 2b)

`#:body` on an `R` entry in `server/routes.rkt`, built with `body-object` /
`of` / `array-of`; `body-problems` in `server/body.rkt`; one check in
`dispatch`. **Declared on five routes so far** (`POST /api/login`,
`POST /api/notes`, `PUT /api/notes/:id`, `POST /api/quota`,
`POST /api/tokens`). No migration, no permission, no catalog string.

```sh
raco test test/route-shape-tests.rkt test/openapi-tests.rkt   # the check, the schemas, both directions
bash test/server-smoke.sh                                     # the "request shapes" block, 12 assertions
```

- **A DECLARED SHAPE IS ENFORCED, AND THE CONTROL SAYS WHAT IT WAS LETTING
  THROUGH.** With the dispatcher's check removed: `{"limit":"lots"}` was STORED
  as a quota limit (`ok: true`, SQLite), `{"scopes":"files:read"}` minted a
  **`*:read`** token — wider than asked for, because a non-list fell back to the
  default — and a numeric password was a 500.
- **THE ORDER**: auth (401), feature, role permission (403), THEN the shape
  (400), then the handler. On `/api/login` that puts it before the sign-in
  throttle, so a malformed attempt costs no KDF and no attempt.
- **OPEN UNLESS `#:closed? #t`**, which is the opposite of jsonschema.rkt's own
  default. Every route these went onto ignored unknown fields; closing one is a
  per-route behaviour change, never a side effect of declaring.
- **TYPES AND `required` ONLY — NEVER AN `enum`.** Visibilities, note formats and
  quota windows have homes in the domain, which refuses a bad value by name; a
  second copy here drifts.
- **AN UNDECLARED ROUTE IS UNTOUCHED** and its operation carries no
  `requestBody`; `openapi-tests.rkt` checks both directions (every declared body
  is emitted, none is invented), and `info.description` says an absence is
  unknown.
- **Responses are NOT declared** (DOCGEN‑18): a handler returns a `response`, so
  there is nothing for the dispatcher to check yet.
- **Adding a field to `rt` breaks every compiled importer**: "expected a
  struct-type value with 8 fields". `raco make server/main.rkt cli/*.rkt
  test/*-tests.rkt plugins/*/*.rkt`.
- **To declare the next route**: read the handler AND its callers (the console's
  `api(…, {body})`, the smokes) before choosing a type — `limit` is an integer
  because the console sends `parseInt`, `ttl` is number/string/null because
  `"never"` is a value.

## Knowledge graph (slice 61)

Entities and relations from the team's documents, every fact bound to the
document and version that said it. Design: `docs/design/knowledge-graph.md`
(KG‑1…7, all built). `domain/kg/kg.rkt` + `kg-tools.rkt`; plugin
`knowledge-graph` (workflow `index-knowledge`); `/api/kg/*`; the Knowledge tab.

- **Nothing enters without a source, and visibility is the source's** (KG‑3):
  `kg-entity`/`kg-find` return only what has a mention on an object the caller
  `can?` read, and each relation carries only ITS readable mentions. `#f` means
  "does not exist or you cannot see it" — indistinguishable on purpose.
- **The extractor refuses** a reply whose snippet is not a verbatim substring of
  the text, a relation to an entity not in the reply, or a nameless entity
  (`validate-extraction`). The step retries once. Same model seam as the pipeline
  (`current-doc-chat`); with no model it refuses loudly.
- **`kg_extract` reads `repo_text`** — run `index-documents` first. A document
  with no text is marked extracted-with-nothing (`kg_extractions`) so it is not
  listed forever; that fourth table is the one deviation from the design.
- A new version supersedes (old mentions go, orphans pruned); `repo-delete!`
  calls the delete hook (`set-delete-hook!` in repo.rkt) → `kg-forget!`.
- Dedup: `(team, type, normalize-name)` — lower-case, collapsed whitespace, a
  short suffix list. No cross-type merging (KG‑4).
- Search returns `type: "entity"` rows under the same rule; the agent's
  `kg_query` answers in text with `[key]` citations.
- KG‑7 (a `utility` model role) is not distinct yet — one configured model.

- **THE LISTER WAS THE THIRD ASKER OF TWO RULES AND HAD NEITHER** (#234, #235).
  `kg-list-unextracted` selected by `o.team_id` alone and excluded nothing, so a
  member running **index-knowledge** on a team holding a colleague's PRIVATE
  document was handed its id and `kg_extract` then raised `forbidden:
  files:read` — failing the step and the run, which reads as a broken extractor
  rather than a permission; and it was asked to extract entities from the
  pipeline's OWN output, where the "entities" are phrases from the renderer's
  boilerplate (`TMach document pipeline`) and the refusals are KG‑3 working
  correctly on input it should never have been given. **Measured on the demo: 2
  entities from 13 documents, nine of them derived, and a red run.** Both rules
  had been fixed once already — `repo-readable?` by #189 step 4, as "the ONE
  predicate both listers ask", and CLS‑26's derivation test for the
  classification backfill — and neither reached here. **`repo-derived-ids` and
  `REPO-NOT-DERIVED` are CLS‑26's test's home now**, in `repo.rkt` beside
  `repo-readable?`, in two shapes because a page already authorized in Racket
  and a SQL window cannot share an implementation; the note at the definition is
  what keeps it one rule. **Neither fault was visible because the lister offers
  only what is UNEXTRACTED** — once the owner has run the workflow the private
  document stops being listed — so a regression test needs a private document
  created AFTER a run, or it passes for the wrong reason. Third appearance of
  "exactly-once hides every later mistake", and the second in a lister.
- **A SQL exclusion narrows the WINDOW; a `can?` filter narrows the ANSWER**, and
  that asymmetry is why the derivation test went into the statement and the
  readability test could not. Nine derived documents in a window of forty
  otherwise consume nine slots, and past the batch a page comes back empty with
  real documents behind it — a silent early stop for a drain somebody runs until
  it finds nothing. The residual (an unreadable document still occupies a slot)
  is the one the sibling lister also carries, bounded by the same batch.

```sh
raco test test/kg-tests.rkt        # the mention rule, validation, supersession, the pipeline
```

## The developer e-book (`docs/book/`)

**The source is Markdown, one file per chapter** — `docs/book/en/*.md` — because a
translator must never have to edit LaTeX (issue #50). `docs/book/build.sh` inside
`nix develop` assembles those into one intermediate and writes two editions from
it: `tectonic` → the PDF, `pandoc` → a single self-contained HTML page
(`book.css` inlined). `bash build.sh` is English; `bash build.sh ja` builds from
`ja/`. The built PDF and HTML are committed beside the source; rebuild and commit
them together. The old `telemachus-for-developers.tex` is GONE — do not
reintroduce a hand-edited `.tex`, it would be a second source of truth for a book
that now has translations.

- **`chapters.json` is the spine**: the chapter ORDER, each chapter's art stem and
  its flags (`unnumbered`, `toc_after`). A translated title therefore cannot
  reorder the book or lose its sketch. Per-language metadata (title, subtitle,
  author, date) is `<lang>/book.yaml`; a CJK language adds `cjkmainfont` /
  `cjksansfont`. The LaTeX preamble is `template/book.latex`.
- **The heading id comes from the ART stem, not from the title** (`# Title {#ch-04-authz}`,
  injected by build.sh), so the HTML's `h1#<stem>::before` art rules survive
  translation — pandoc's title-derived ids would change in every language. Two
  chapters sharing one art stem is refused for that reason.
- **A missing translated chapter is omitted and LISTED**, so a partial translation
  still builds a readable book. Tectonic fetches TeX packages on first run (a 429
  from the bundle mirror is a retry, not a failure), cached under `~/.cache/Tectonic`.
- **Three checks on a translated chapter**, all of which have caught a real defect:
  a code span must be ASCII (it names a path or a command; a full-width character
  or a typographic quote in one otherwise surfaces as `Undefined control sequence`
  pointing into a deleted intermediate) — that one REFUSES; Cyrillic/Hangul/Arabic/
  Hebrew/Thai/Devanagari in the prose warns (the machine-assisted `ja` catalog
  leaked French, Spanish and Chinese, and the first sample chapter here shipped a
  Russian word); and a chapter carries the **sha1 of the English it was made
  against** on its first line, so editing the English marks it stale with nothing
  rewriting a status — same rule as `locales/ja.json` and `captions.ja.json`.
  `bash build.sh ja --record` stamps them and builds nothing.
- **`xeCJK`'s default family is FandolSong (Chinese) and it silently DROPS Japanese
  glyphs** — 権 vanished from 権限 with no error. `template/book.latex` sets
  `\setCJKmainfont` from `book.yaml`.
- **The CJK fonts ARE in the devShell now; they were not, and this note said they
  were.** Two separate problems sat behind one error message
  (`The font "Noto Serif CJK JP" cannot be found`). First, `flake.nix` never
  listed them. Second, adding them is not enough: **tectonic resolves fonts
  through Core Text on macOS, not fontconfig**, so a devShell font is invisible to
  it however much `fc-list` can see — and nixpkgs now ships Noto CJK as
  **variable-font collections** (`NotoSerifCJK-VF.otf.ttc`) whose family name
  XeTeX cannot resolve at all, by name or by face index. So the devShell takes the
  `-static` packages, and `build.sh` resolves them to a DIRECTORY and the template
  loads the faces **by path**: `[Path=…, Extension=.ttc, FontIndex=0]`, where
  index 0 is the JP face (1 KR, 2 SC, 3 TC, 4 HK — the wrong index is the same
  failure xeCJK's Chinese default produces, silently). `BoldFont` is named
  explicitly, because a face loaded by path gives fontspec no family to search and
  every heading would otherwise be a faux-bold smear. Serif and sans are resolved
  SEPARATELY: one directory for both built fine and was a trap, since fontspec
  loads a face lazily and no chapter has a sans CJK glyph yet.
  `TMACH_CJK_DIR` overrides the search; with no directory found the template
  falls back to the family name, which is what works on a box with the fonts
  installed system-wide.
- Translator-facing instructions and the term list (pinned to the console's own
  `locales/ja.json`, so the book and the product use the same words) are
  `docs/book/TRANSLATING.md`.
- **The character art**: `docs/book/art/telemachus-sketch.svg` is the master
  (hand-authored SVG: ink paths, a `feTurbulence` wobble, construction marks).
  **`art/vignettes.py` generates one scene per chapter** (`ch-NN-*.svg`) from a
  parts library in the master's coordinate space — head, five expressions, bust
  or full figure, arm poses, walking legs, the owl in three poses — plus a
  per-chapter prop; it reads `../chapters.json` and writes `chapter-art.css` (one
  `h1#<stem>::before` rule per chapter, SVG data URIs). `art/render.mjs` renders
  every SVG in the directory to PNG at 3× with the e2e directory's Playwright
  (`node docs/book/art/render.mjs` from the repo root). The PDF picks each
  chapter's PNG via `\chapterart{…}` before the `\chapter`; the HTML gets the
  SVGs through `book.css` + `chapter-art.css`. Change a scene in the generator,
  never in a generated SVG; then regenerate, render, rebuild.
- **Adding a chapter is four steps**: `en/NN-stem.md` (plain Markdown, `# Title`
  first line), a row in `chapters.json`, a scene in `art/vignettes.py` (the stem
  carries the number, so inserting one renames the stems after it — `git rm` the
  old pair), `python3 art/vignettes.py && node art/render.mjs`, then
  `bash build.sh`. Every translated copy of a chapter you edit goes stale and says
  so on the next build.
- **Props live in a 360×300 viewBox under `translate(-30 -40) scale(0.55)`**, so a
  prop's x must stay under ~700 and y between ~80 and ~600 or it is clipped. The
  proven slots: a main block at x 500–700, a held item at x 120–240 / y 150–230,
  and a small item beside the figure at x 364–434.
- Keep the Markdown plain — headings, lists, pipe tables, fenced code — so pandoc
  renders the same book in both editions. **Pipe tables, never width-aligned
  ones**: a CJK edition's column widths do not match the English.
- `\texttt{}` has no `…`: the typewriter font drops it with a warning and the
  character vanishes from the PDF. Spell it `...` inside code text.
- `KEEP=1 bash build.sh [lang]` leaves the assembled Markdown, the generated
  `.tex` and the TeX log (`docs/book/.book.<lang>.*`, gitignored). A LaTeX error
  names a line in the GENERATED file, so without it there is nothing to read.

## Localized prose docs (issue #50)

The top-level README ships in Japanese as `README.ja.md`, and the two link to each
other with a switcher line under the badges.

- **The feature-tour section of BOTH READMEs is generated**, between the
  `<!-- BEGIN/END FEATURE-TOUR -->` markers, by
  `refimpl/racketmaximus/test/e2e/refresh-screenshots.sh`. Hand-translating that
  region would have been silently reverted by the next refresh, which is the
  whole reason the captions live in a catalog instead.
- **Japanese captions are `docs/screenshots/captions.ja.json` and
  `docs/screenshots/beta/captions.ja.json`**, keyed by screenshot filename and
  carrying a **sha1 of the ENGLISH title + caption** — the same source-hash rule
  `locales/ja.json` lives by. Edit an English caption in `run-tour.mjs` /
  `beta-tour.mjs` and the hash stops matching.
- **A missing or stale caption falls back to English and is REPORTED by name.** A
  half-translated page that looks finished is worse than an obviously
  untranslated one; the script prints every fallback and tells you which file to
  fix.
- **`README_ONLY=1 bash refimpl/racketmaximus/test/e2e/refresh-screenshots.sh`** is
  the translator's mode: it rebuilds both READMEs from the committed manifests and
  caption catalogs with no browser and no image work. Use it after editing a
  caption catalog. **Do NOT reach for `SKIP_TOURS=1` for translation work** — if a
  `catalog/` happens to exist it re-promotes every PNG from that possibly stale
  run, which is 19 changed images that have nothing to do with the translation.
- The site publishes `README.ja.html`, and the English README is now emitted at
  **both** `readme.html` (what the landing page links) and `README.html` (what the
  link rewriter produces from a `../README.md` link, which four docs use). The
  Pages link check is what proves both resolve.
- **The `ja` catalog is COMPLETE and gated** (Oct 2026): 548/548, zero stale,
  reviewed string by string. The 36 that were outstanding were drafted with the
  Manager and hand-corrected — 15 of 23 machine drafts needed it, including
  `nunca` (Spanish) in two strings and `上的文本` / `可能是的` (Chinese) in two
  more. Twelve were STALE rather than missing, and three of those documented the
  **pre-#24 worker protocol**: `docs/reference/ja/api.md` told a Japanese reader
  to post `{result}` with no `claim_token`, which 409s on every write. CI now
  fails on that class (see the Localization Manager section).
- **#50 is complete: all 19 e-book chapters are translated** (14 Oct 2026), stamped
  against the English they were made against, and both `ja` editions are committed.
  The title page says what the edition IS — machine-translated, pending native
  review, English authoritative — rather than implying more than was done. The
  sample chapter `ja/00-read.md` was also one paragraph SHORT of its English: the
  source-hash rule catches a stale translation and cannot see an incomplete one, so
  a chapter copied across needs reading to the end.

## The published site (GitHub Pages)

`scripts/build-site.sh` assembles `build/site/` with pandoc — the book (both
editions, already built and committed), the README, the integrator's guide, the
generated reference (including `ja/`), the runbooks and the design documents.
`.github/workflows/pages.yml` runs it on a push to `main` that touches `docs/`,
the README or the builder, and deploys with `actions/deploy-pages`.

- **The site mirrors the REPOSITORY's layout**, `.md` becoming `.html`, so every
  relative link between documents resolves on the site exactly as in a checkout.
  Flattening the paths broke four links the first time it ran; the workflow now
  fails on any local link that does not resolve.
- `scripts/site/links.lua` rewrites a link to a source file (anything not
  published) into a GitHub blob URL, which is honest where a dead relative link
  would 404.
- **The measure lives on `body`**, not on `main`: a pandoc page has no wrapper
  element, so a rule keyed on `<main>` leaves every generated page full-bleed.
- CI needs only pandoc — no LaTeX, no Racket — because the book's PDF and HTML
  are committed artifacts. Rebuild them with `docs/book/build.sh` inside
  `nix develop` and commit them with the source.
- **THE LINK CHECK PARSES THE MARKUP NOW, AND THE REGEX IT REPLACED HAD TAKEN
  THE SITE DOWN FOR DAYS.** It matched `(href|src)="…"` over the raw bytes, so
  it also matched prose and code spans that merely SHOW an attribute — and
  `doc_render`'s `engine` description documents `src="repo:<object id>"`. Three
  consecutive `pages.yml` runs on `main` failed on it, which means **the
  published site silently stopped updating** when #88 req 1 landed and nothing
  said so: a Pages failure is not a pull-request check, so nobody meets it. It
  is an `html.parser` walk of real attributes, positive-controlled in both
  directions — a genuinely dead `href` fails it, the same string inside
  `<code>` does not.
- **AND THE STRING WAS A SECOND, REAL DEFECT THE FALSE POSITIVE WAS HIDING.**
  Raw `<object id>` is a VALID HTML tag name, so pandoc's `raw_html` passed it
  through as an element and the published English reference read `src="repo:";`
  — the documentation lost the very thing it was documenting. The Japanese page
  was fine, because `<オブジェクト ID>` is not a tag name and got escaped. So
  the fix is backticks in the tool description, which costs a stale `doc.*`
  translation: the ja text is edited textually in the same place and re-stamped
  with the new English sha1, never re-translated and never re-sorted.
- **Check this gate from a checkout before trusting it.** It needs no Racket and
  no LaTeX: `bash scripts/build-site.sh` then the workflow's own python. A gate
  only CI runs is a gate whose failures nobody reads.

## Workflow engine (plugins that process in steps)

Slice 46. A workflow is a **validated data spec** — that spec is the public
contract (WF‑9), and `define-workflow` is a macro that emits it, the same move
`define-tool` already makes for tools. See `docs/design/workflow-engine.md`.

- `domain/flow/spec.rkt` is **normative**: both the macro's output and a document
  posted to `/api/workflows` go through `validate-spec`. Never add a second path.
- **Unknown fields are rejected** (WF‑10), including a newer `spec` version and a
  step kind this build lacks. That refusal is the design, not a gap.
- The binding sublanguage is **frozen** (`domain/flow/bind.rkt`): references and
  seven predicates, no arithmetic, no eval. The escape hatch is "write a tool".
- Execution is a reducer: `flow-advance!` reads the run from the DB and enqueues
  the next step as a `flow.step` **scheduler job**, so durability, cancel, quota
  admission and the org gate are all inherited. Nothing lives in memory — a run
  survives a restart because the rows are the state.
- Ships `tool:<name>`, `choice` and `map` (fan-out). `agent`/`job:`/`flow:` deferred.
- 🔑 **A `map` THAT IS NOT THE LAST STEP USED TO DEADLOCK A POOL THREAD, AND
  EVERY SHIPPED SPEC'S MAP BEING LAST IS THE ONLY REASON IT NEVER FIRED**
  (WF‑18, found 4 Nov 2026 by #191 slice 2's `distil-bookmarks`, the first spec
  with a non-terminal one). `complete-map!` is a critical section for a good
  reason — children settle on different threads, so "was I the last one?" and the
  parent's write must be atomic — and it also called **`flow-advance!` inside**
  it. An advance into a `map` over an EMPTY list takes the `(null? items)` arm,
  which calls `complete-map!` again on the SAME thread, and `map-lock` is a plain
  `make-semaphore 1`. The thread blocks for ever holding a claimed job, the lease
  expires, the reaper requeues it, and the next attempt deadlocks another thread:
  **a team loses a pool slot per attempt with no error anywhere**, which on the
  default `ai.concurrency` of 2 is an outage that looks like the queue going
  quiet. The advance is decided inside the lock and performed OUTSIDE it now;
  nothing is given up, because the parent is already `done` with its cursor
  written, so a concurrent child still sees `status != "running"`.
  **The first fix broke three other cases, because `(when #f …)` answers
  `#<void>`, which is TRUTHY** — so every child advanced the run and the map
  re-ran once per child. The decision comes back through `eq? #t`. Third
  appearance of that shape after `'null` in a feed's `pull_request` and in a
  schedule's "has this ever fired". **The test runs the drain in a thread with a
  60-second deadline and is the LAST case in `flow-tests.rkt`**, because a
  regression is a hang and killing the stuck worker leaves `map-lock` held for
  ever — so every later case that completes a map would block too, and the suite
  would wedge instead of reporting one failure. Being last bounds that to
  nothing.
- **A `map` DECLARES what a child's error does to its siblings** (`on_error`,
  WF‑11…WF‑17, issue #236). `"fail"` is the default and is what every `map` did
  before the key existed; `"continue"` records the child's error and carries on,
  and the parent's output then reports `count`, `succeeded`, `failed` and a
  `failures` list with an index, a step id and a reason each. **`results` stays
  POSITIONAL with a null where a child failed** — the index is what `${item}` was
  bound from, so compacting would re-align every downstream binding. A fan-out
  where NOTHING succeeded still fails the run (WF‑15). **A misconfiguration is
  fatal on the first child whatever the policy says**: raise
  `exn:fail:misconfigured` (`domain/tools/faults.rkt`, no dependencies, so a tool
  and the engine can both require it) rather than `error` for "an operator must
  change something" — the engine is TOLD, because no message string survives a
  register sweep and a translation. **The clause order in `flow-step-execute!`'s
  `with-handlers` is load-bearing**: it is a subtype of `exn:fail` and the first
  match wins, so reversing them silently makes every misconfiguration tolerable.
  The five DRAINS declare `continue`; `process-upload` and `translate-chat` do not,
  because they fan out over a list the caller named (WF‑17).
- **A PLUGIN CAN SHIP A SECOND VERSION OF A WORKFLOW NOW, AND COULD NOT** (WF‑16).
  `materialize-plugin-defs!` keyed its guard on `(team, slug)` and hardcoded
  `version 1` in the INSERT, so `define-workflow #:version 2` was inert for every
  team that had ever opened the Workflows tab. It is keyed on `(team, slug,
  version)` and inserts the spec's own version; `flow-def-by-slug` already takes
  the highest, and the old row SURVIVES because #90 r3's `version` on a run must
  not become a lie. **Bump `#:version` when you change a shipped spec**, or the
  change reaches new teams only.
- A plugin may `(provide workflows)` or drop `workflows/*.json`; those specs are
  **materialized** into a team's `workflow_defs` on first lookup (`source:
  'plugin:<id>'`) — a plugin has no team at load time. The insert is `ON
  CONFLICT DO NOTHING`: the console fires the Workflows list and a "Run
  workflow…" lookup in parallel, and on a team that had never looked, both saw
  no row and the second insert 500ed on `UNIQUE(team_id, slug, version)`. The
  e2e gate caught it; the smokes, which look things up one at a time, never did.
- `${principal.locale}` is `users.locale` (migration 0018), NOT `Accept-Language`.

Operator runbook: `docs/ops/workflow-engine-runbook.md`.

```sh
raco test test/flow-tests.rkt      # 20 cases, no server
bash test/server-smoke.sh          # includes publish → run → assert over HTTP
# needs a live model; refuses to start without one, on purpose:
TMACH_MODEL_URL=... bash test/translate-chat-demo.sh
```

## Issue #54's remaining platform defects (built 12 Oct 2026)

- **LAY‑8 — a PDF with no text layer is `'needs-ocr`, not a successful empty
  extraction.** It used to be indistinguishable from a blank page: the row was
  written, the object was never listed again, and the real failure surfaced much
  later as a schema refusal on an empty document that named nothing. Scanned
  paperwork is the normal case for the documents this platform is for. The
  indexer's `else` branch already records any reason as processed-with-nothing,
  so there is no retry loop; `doc_text` refuses by name ("it is a scan, and needs
  OCR"). This is the prerequisite for any OCR work — without it nothing can tell
  which documents need it.
- **A misconfigured `TMACH_BLOB_STORE` refuses to boot.**
  `active-blob-store-name` falls back want → rs3 → builtin, so a typo quietly
  wrote every document to local disk while the instance reported healthy. Checked
  after plugins load, beside the relative-blob-root refusal, and the message
  lists what IS registered.
- **Quota limits are BIGINT** (migration `0035`, PostgreSQL only — SQLite's
  INTEGER is already 64-bit). `limit_value INTEGER` meant a limit above
  2,147,483,647 worked in development and threw a raw SQL error in production.
  Not hypothetical: `storage.bytes` is a byte count, so **any storage quota above
  2 GiB crossed it**. Validating the input instead would have refused a legitimate
  configuration.
- **A worker claim filters by kind in SQL.** It took the oldest 64 queued jobs of
  ANY kind and filtered in Racket, so a remote job behind a wall of in-process
  ones was invisible and the worker polled forever against work it could have
  run. `remote-kinds` (scheduler.rkt) feeds an `IN` clause, so the window bounds
  the scan rather than the answer. `test/pull-tests.rkt` pins it — and that test
  FAILS against the old code, which is the only reason it is worth having.
- **`.mjs`, `.map`, `.wasm`** (plus `.txt`, `.webmanifest`) are in `STATIC-MIME`.
  An unknown extension becomes `application/octet-stream`, and every response
  carries `nosniff`, so a Tier‑B bundle shipping ES modules or wasm was REFUSED
  by the browser rather than mistyped.
- **The `approve` gate the workflow-engine design named for months does not
  exist and must not be built.** `docs/design/workflow-engine.md` specified an
  `approve` step kind and `POST /api/runs/<id>/approve/<step>` while `spec.rkt`'s
  own `planned_step_kinds` never listed it — the contradiction issue #54
  reported. The human gate shipped as **`review`** (LAY‑1…3), wider than that row
  described and with its own queue rather than a release endpoint. The design doc,
  its slice plan and decision WF‑5 all say so now.

## Cancelling running work, a run-time ceiling, worker reads (issue #54's four questions)

Built 12 Oct 2026 — SCHED‑8, SCHED‑9, PULL‑9, RBAC‑5b in `docs/design/decisions.md`.

- **A running job is cancellable, and the status that makes it safe is
  `canceling`.** `status` was doing two jobs at once: "is this work live" (the
  per-team cap counts it) and "may its result land" (`finish!` guards on
  `running`). Cancellation needs those to diverge, so a running job goes to
  `canceling` — `finish!` still names `running` alone, so the handler's answer
  matches no row and is discarded, while the cap counts `running` + `canceling`
  (`LIVE-IN`, used by BOTH claim paths). Flipping straight to `canceled` would
  have been a **quota-evasion path**: cancel N running jobs in a loop and the
  team gets N draining handlers plus N freshly claimed ones, with the cap
  reading as satisfied throughout. `settle-canceling!` frees the slot when the
  handler actually returns — guarded on the attempt's `claim_token`, so a
  reaped-and-re-claimed job is left alone.
- **Nothing is preempted, and the reason is specific.** Killing the handler
  thread would leave the SHARED db connection in an undefined state and could
  wedge the whole pool. The cooperative half is `job-canceled?`, for a handler
  that runs in steps; it is an optimization (CPU and tokens), never a
  correctness requirement, because the result is fenced out either way.
- **Who may cancel: owner-ok OR `jobs:cancel`.** A job's owner may always stop
  their own work, queued or running — the person whose team budget a runaway run
  is burning is exactly the person who should be able to stop it, and it is the
  rule notes and documents already live by. `jobs:cancel` (admin, and owner by
  `*:*`) is for stopping SOMEBODY ELSE's. The route stays ungated in
  `routes.rkt` and the finer check is in the handler, as the repo routes do.
- **A remote worker learns it was cancelled from its HEARTBEAT** — there is no
  handler to return, so that is the only channel back. `holder-check` answers
  `'canceled`, which is a 409 naming it, and the holder/token are checked FIRST
  so a stranger can never learn that somebody's job was cancelled. Posting to
  `/complete` or `/fail` afterwards is what SETTLES the row, which is how the
  slot comes back without waiting the lease out. `queued`/`done`/`error` still
  answer `'not-running` exactly as before — a pinned smoke assertion depends on
  it. **The reference worker now reads the heartbeat's status** and stops; it
  used to discard the response entirely, so a third-party worker needs the same
  change to honour a cancel.
- **The reaper SETTLES an expired `canceling` row, never re-queues it.**
  Cancellation is final, and re-running work somebody stopped is the one outcome
  nobody asked for. `reap-orphans!` does the same for a NULL-lease one.
- **SCHED‑9's ceiling is enforced in the LEASE REFRESHER, not in the reaper** —
  the plan recorded in `decisions.md` said the reaper and was wrong: that sweep
  only ever sees an EXPIRED lease, and an overrunning job's lease is being
  refreshed every 40 seconds, so the reaper could never see it. Past the ceiling
  `lease-tick!` flips the job to `canceling` with a reason naming the knob and
  STOPS refreshing; the reaper then settles it. This is the one case where a slot
  is freed before the work provably stopped — a handler that ignored both the
  ceiling and `job-canceled?` has proven it will not stop, and holding its slot
  for ever is the worse failure.
- `TMACH_MAX_JOB_SECONDS` defaults to **1800**, `never` disables it, and an
  unparseable or non-positive value falls back to the default — **never to 0**,
  which would cancel every job the instant it started.
- **The clock is `jobs.started_epoch` (migration `0038`), stamped in
  `claim-job!`.** `started_at` is TEXT `CURRENT_TIMESTAMP`, whose format differs
  by dialect — the trap `LastModified` and the session clocks both set. It goes
  in `claim-job!` because that is the ONE claim both paths make (issue #17); a
  second claim path appearing later would leave the column NULL and the ceiling
  would quietly stop applying to those jobs, so `test/scheduler-tests.rkt`
  asserts every claim stamps it.
- **`lease-tick!` is exported because the loop sleeps 40 seconds**: the
  interesting behaviour is what one tick DECIDES, not when it happens.
- **PULL‑9: a worker reads the documents ITS OWN job names.**
  `POST /api/workers/jobs/:id/document` — three conditions and no new
  authorization code: the caller holds this attempt (`claim_token`), the object
  id appears in **that job's own payload** (checked over every string value in
  it, because the payload's shape is the kind's business), and the read happens
  **as the job's own user**, so `can?` decides. A `forbidden` and a miss collapse
  to ONE answer, as in the knowledge graph. `as: "bytes"` (base64, capped at
  `TMACH_MAX_UPLOAD` — a worker is not a way past the front door's ceiling)
  or `as: "text"`, where a scan answers `{text: null, reason: "needs-ocr"}`
  rather than erroring, since that is the branch an OCR worker exists to take.
- **`audit!` takes `#:resource-type`/`#:resource-id`, not `#:target-*`.** The
  wrong keyword compiles fine and fails at the call.
- **RBAC‑5b: custom team roles are not in v1**, and `roles:manage`'s description
  says so — it is granted and nothing reads it. A permission with nothing behind
  it reads as an unfinished feature unless the text says otherwise.

```sh
raco test test/scheduler-tests.rkt test/pull-tests.rkt   # 25 cases: the cap property, the ceiling, the fence
bash test/pull-smoke.sh                                   # section 5, 13 assertions over HTTP
bash test/server-smoke.sh                                 # the four "cancel:" assertions
```

## Issue #54's last items: abandoned uploads, staged bytes, attempts (14 Oct 2026)

Decisions S3‑7, S3‑8, PULL‑10, LOC‑6 in `docs/design/decisions.md`.

- **An abandoned multipart upload is reaped** (`reap-uploads!` in
  `domain/s3/server.rkt`), seven days by default, `TMACH_UPLOAD_REAP_HOURS`
  (`never` disables; a nonsense or non-positive value falls back to the default,
  **never to 0**, which would reap an upload as its first part landed).
  Migration `0039-upload-age` adds `created_epoch` to `repo_uploads` AND
  `repo_upload_parts` — `created_at` is TEXT `CURRENT_TIMESTAMP` and differs by
  dialect, the trap migration 0038 names.
- **The clock is the NEWEST PART, not the create time.** A 2 GB upload over a bad
  link legitimately takes hours; reaping one that is still making progress would
  be a new bug in place of the old one. An upload that never sent a part falls
  back to its create time.
- **The sweep rides the pool's reaper seam, not the S3 listener.** `set-reaper!`
  stays ONE seam: main.rkt installs a lambda that runs `reap-leases!` every tick
  and `reap-uploads!` every ten minutes. It is deliberately not in the listener,
  which is **off by default** — an instance that staged parts and then turned it
  off would otherwise hold those bytes for ever.
- **Staged parts are CHARGED against `storage.bytes` on arrival and refunded in
  `drop-upload!`.** Charging only at Complete left the quota walkable by a client
  that never completes: `TMACH_MAX_UPLOAD` caps ONE part and nothing caps
  their number. `drop-upload!` is the one place an upload stops existing, so
  Complete, Abort and the reaper all refund and no path can forget; at Complete
  the refund lands AFTER `repo-put!` charged the assembled object, so the steady
  state equals a single-shot PUT. **`repo-usage` therefore exceeds the sum of the
  listing while an upload is in flight** — true, since the bytes are there, and
  visible, which a bypass is not.
- `release-blob!` was extracted from `drop-upload!`: a blob is deleted only when
  no part row and no version row in that ORG still point at it. A part refused on
  quota releases its staged blob through the same check — never `blob-delete!`
  directly, which would drop bytes another upload or object shares.
- **The claim response carries `attempt` and `max_attempts`** so a worker can tell
  it is on its last try. `attempt` is 0 on a first claim.
- `org-quota` and `org-usage` now include **`storage.bytes`**, which `repo-put!`
  has been enforcing at the org tier all along: an operator could set a company
  storage cap, see it nowhere and conclude it had not taken.
- **The lease reaper runs on EVERY pool tick**, not the idle one. The code comment
  and `pull-executors.md` both said idle, so a reader planned against a delay that
  is not there.
- **Plugin-contributed catalogs stay unbuilt** (LOC‑6) and `localization.md` says
  so now. `locales/*.json` is the shipping artifact *because* CI gates it; a
  catalog loaded from a plugin directory would carry none of that.
- ~~A worker cannot report ready/paused.~~ **Built as PULL‑11** — see below.
  ~~A releasable claim that does not spend an attempt.~~ **Built as PULL‑12**
  (#61). ~~Writable derived objects from a worker result.~~ **Built as PULL‑13**
  (#62) — see below. ~~Worker-token expiry with a rotation overlap.~~ **Built as
  PULL‑15** (#60) — see below. #59 (purge a finished job's payload) was built
  too, so **all four of #54's deferred questions are closed**.

```sh
raco test test/upload-reap-tests.rkt   # 5 cases: the horizon, the part clock, the refund
bash test/s3-smoke.sh                  # the live multipart path, with the real aws CLI
```

## A region a person marked (LAY‑13…17, issue #65 piece 2)

Built 22 Oct 2026 — the half of #65 that #92's OCR extractor did not close. LAY‑5
is where a MACHINE says it read something; this is what a PERSON said about a
place. Migration `0057-annotations`; `domain/repo/annotations.rkt`;
`GET/POST /api/repo-obj/:id/annotations` and `GET/PATCH/DELETE /api/annotations/:id`.

```sh
raco test test/annotation-tests.rkt   # 9 cases, seven of them positive-controlled
bash test/server-smoke.sh             # the "== annotations ==" block, 24 assertions
```

- **A SEPARATE TABLE FROM `repo_text.spans`, and the reason is lifetime.** A span
  is a function of the bytes: an extractor reports it and a new version replaces
  the set wholesale. A person's observation was true about the bytes they were
  looking at, so it survives — bound to `version_id`, which is NOT NULL because a
  region with no version is a region on unknown bytes.
- **`stale` is DERIVED** against the object's current version. A column would be a
  second copy of a decision the next upload re-makes, and re-uploading the same
  bytes would leave a row saying "stale" about a version that is current again. A
  listing defaults to the CURRENT version — a region drawn on replaced bytes must
  not be shown as if it applied to what is on screen — and `?version=all` shows
  every one with its flag.
- **ANYONE WHO MAY READ MAY ANNOTATE** (LAY‑14). Requiring `files:write` would
  mean a specialist handed a document to review could not mark it up, and `view`
  (DSH‑1) is exactly what sharing for review gives them — the asymmetry would fall
  on the one case the feature exists for. Nothing about the document changes and
  the row records whose observation it is. The cost is real and stated: a
  colleague may annotate your team-visible document and you cannot edit what they
  wrote.
- **EDITING IS A NARROWER POWER THAN DELETION**, which is the opposite of the
  usual shape and is deliberate. Only the author may edit; the author or a
  `files:manage` steward may delete. A steward may remove an annotation from their
  document and may never put words in somebody's mouth. Somebody else's is a
  **403, not a 404** — the request is fine, the person is wrong for it (LAY‑3's
  four-eyes refusal).
- **A place is REQUIRED**: a bbox with its page, a `start`/`end` range, or both.
  Without one it is a comment on the document, which a note or a review rationale
  already is, and "what is marked on page 3" would answer with rows that belong
  nowhere.
- **ONE bbox rule, two askers.** `bbox-problem` is extracted from
  `span-problem` in `extract.rkt` and shared, because deriving it twice is
  `executor-can-run?`'s drift. The platform still never INTERPRETS the numbers —
  only the renderer knows whether they are PDF points or image pixels.
- **`ANNOTATION-KINDS` is closed**: `note` needs a body, `highlight` does not, and
  that behavioural difference is the bar for a second member. `redaction` was left
  out because it would imply enforcement, and enforcement is #91's doc_redact.
- **A refusal and a miss are ONE answer, in every entry point** — `readable` in
  annotations.rkt is the single place that collapses them, so a caller cannot tell
  them apart by picking a different function. `repo-get` raises on forbidden and
  answers `#f` for a miss; nothing is lost from the record, because the audit seam
  for reads is `repo-open`, which hands out bytes.
- **The review link is a REFERENCE, not a second chain** (LAY‑16). LAY‑11 hashes
  the decision; `annotations-for-review` reads cited regions back **per object**
  under that object's own `can?`, because a review may legitimately cite a region
  in a document the reader cannot see.
- **An annotation dies with its document.** `repo-delete!` clears the rows beside
  `repo_text`'s — a region naming a version that no longer exists, on a document
  nobody can open, would leave a team's deletion request half honoured.
- **The audit entry names the DOCUMENT's team and carries no body.** Sixth
  appearance of the `#:team-id` shape; and the body stays out because the log is
  chained, exported and kept through an erasure, so a copy there would outlive the
  thing it describes.
- **`repo-put!` answers the OBJECT, not an id.** Passing the hash where an id
  belongs is "cannot convert given value to SQL type" at the first query, which is
  how the first test run failed.
- **Not built, deliberately**: resolution (marking an annotation addressed),
  threaded replies, and a console canvas. The first two are workflow on top of
  storage and the review queue already carries a decision with a rationale; the
  canvas is a plugin's, exactly as LAY‑12 decided.

## A delivery is claimed before it is sent (WHK‑1…4, issue #85)

Built 25 Oct 2026. **Reported by a flake, and the fixture was not the problem:**
two `server-smoke.sh` webhook assertions failed on one CI run and passed on a
re-run, on a branch whose `server-smoke.sh` was byte-identical to `main`. The
platform could send one delivery twice.

```sh
raco test test/webhook-tests.rkt   # 18 cases, six controls
bash test/server-smoke.sh          # the webhook block, 25 assertions
```

- **`deliver-one!` SELECTED AND THEN POSTED**, with nothing in between that said
  "this attempt is mine". Two things made that collide in practice rather than in
  principle: the delivery sweep rides the reaper seam at
  `WEBHOOK-SWEEP-EVERY = 1` **second**, and `POST /api/webhooks/:id/ping` inserts
  a delivery and then delivers it **synchronously** in the same request. Both
  senders selected the same row and both sent it; the receiver saw one
  `x-telemachus-delivery` id arrive twice, and the row's final state was
  whichever write landed last — a delivery that had SUCCEEDED could be recorded
  as awaiting a retry. **And on two replicas, which this platform supports, every
  ordinary event was liable to go out twice**, not just a ping.
- **THE CLAIM IS #17's RULE, ARRIVING LATE** (WHK‑1). `claim-job!` has been a
  guarded `UPDATE … RETURNING id` believed only when a row comes back since the
  scheduler grew a second claim path; SCHED‑14's schedule tick and #114's feed
  poller both reuse the shape. The delivery sweep was the one piece of recurring
  work left that selected and acted. `attempts` is compared as well as set, so
  the UPDATE is a compare-and-swap: two senders that read the same row cannot
  both win it.
- **THE CLAIM IS THE DUE TIME, NOT A `sending` STATUS** (WHK‑2). A status was the
  obvious alternative and is the wrong trade: a row whose sender dies mid-POST
  would be stuck in it for ever, so it would need a LEASE and a second sweep to
  unstick — SCHED‑8's machinery, built for jobs where a handler runs for minutes.
  A delivery is one POST with a ten-second timeout. Moving `next_attempt_epoch`
  out to this attempt's backoff makes the failure **self-healing**: a vanished
  sender leaves a row that comes due again on its own schedule, with no status
  anybody has to learn and nothing to reap. SCHED‑14's own argument — advance the
  due time BEFORE deciding to fire.
- **THE ATTEMPT IS COUNTED AT THE CLAIM**, which is the honest reading (an
  attempt that was started was made) and is what makes the compare-and-swap
  possible. The failure path consequently stops writing `next_attempt_epoch`.
  **That half is a one-home rule, not a behaviour fix, and the control is what
  established it**: re-applying `backoff-seconds attempts` yields the same number,
  so a second write differs only by the seconds the POST took. The test says so
  where somebody might otherwise trust it to catch a regression —
  `canonical-json`'s sort rule carries the same note.
- **THE SYNCHRONOUS PING OWNS ITS DELIVERY FROM BIRTH** (WHK‑3). Letting it
  contend would have been *correct* — one POST either way — and would make the
  answer to "does my webhook work" occasionally "somebody else is finding out",
  which is useless to the asker and flaky for the suite. `enqueue-event!
  #:claim <webhook-id>` mints THAT subscription's row already claimed, with its
  first attempt counted and a future due time. Every other subscription's row is
  born pending and due and the sweep delivers those — pinned in its own case,
  because a `#:claim` that claimed the whole fan-out would silently delay
  everybody else by a minute.
- **AN UNCONDITIONAL `add1` ON THE ATTEMPT NUMBER IS WRONG, and my first version
  had it.** A sender that claimed read the row BEFORE its own claim, so its
  attempt is one more than it read; the ping's row was born carrying it. Plain
  `add1` made the ping's delivered row report **two attempts for one POST**, and
  the test that counts the receiver's calls is what said so. The smoke asserts
  `"attempts":1` now, because that number is what an operator reads.
- **THE FIXTURE'S OWN HALF** (WHK‑4): the receiver's scripted 500 fired on
  `state["calls"] == 1` while the subscription covers `ping,object.created`, so any
  other delivery arriving first would eat it and two assertions would fail for a
  reason with nothing to do with them. The double-send is fixed at the source, so
  the ordering is deterministic again; keying the failure on the **event** is what
  stops a future event from reproducing it. `ocr-smoke.sh`'s rule, in a fixture.
- **The one-second sweep interval STAYS.** The first retry is a minute away and
  #85's acceptance asks for a first attempt within two seconds, so a slower sweep
  would make the backoff a lie. The race was never the interval's fault — an
  hourly sweep has the same defect and hides it for a year.
- **A FLAKE IS A REPORT.** This one was dismissible twice over: it passed on a
  re-run, and the file it failed in was identical to `main`. Both facts were true
  and neither meant what they looked like — the fixture was innocent and the
  product was not. The re-run that goes green is the beginning of the
  investigation, not the end of it.

## Matrix notifications, and the event sink that is now a registry (MTX, issue #133)

Built 23 Oct 2026. `plugins/matrix/` (the plugin's own table, five routes, a job
kind, an event sink) plus ONE platform change: `domain/events/events.rkt` holds
several NAMED sinks. Decisions MTX‑1…9.

```sh
export TMACH_MATRIX_HOMESERVER=https://matrix.example.internal
export TMACH_MATRIX_TOKEN=syt_...        # a bot account's token
raco test test/matrix-tests.rkt               # 11 cases, eight controls
bash test/server-smoke.sh                     # the "matrix:" block, 23 assertions
```

- **THE EVENT SINK IS A REGISTRY NOW, and the old header promised it.**
  `events.rkt` said "the next consumer plugs in here rather than growing a box of
  its own" while the box was single-slot and taken by webhooks. `add-event-sink!`
  takes a NAME (re-adding your own replaces it — the loader may run twice), and
  **each sink is wrapped separately**: with one handler round the loop the first
  to raise swallows the rest. `set-event-sink!` survives as "clear and set one"
  for the tests that predate this. Positive-controlled.
- **THE ACCESS TOKEN IS IN THE ENVIRONMENT, NOT THE DATABASE** (MTX‑3), because a
  plugin cannot own a sealed column — FEED‑5's recorded gap — and a credential
  stored unsealed is the failure that rule exists to prevent. One bot identity
  per instance, a tenant admin never sees the token, and per-team credentials
  wait for that seam.
- **THE SINK ONLY ENQUEUES** (MTX‑5). It runs inline in the emitter's thread, so
  sending from it would let a dead homeserver hold a workflow run open for the
  timeout. The JOB ROW is the pending state, so the plugin needs no table for it,
  and `jobs.payload` is sealed, so the composed line is encrypted at rest with
  nothing extra.
- **THE MATRIX TRANSACTION ID IS THE JOB'S ID** (MTX‑6), so a re-claimed attempt
  cannot post the line twice — the idempotency is the protocol's. `current-job`
  is where it comes from; outside a job a fresh id is right, because there is no
  attempt to be idempotent about.
- **IDS, STATUS AND A LINK — NEVER CONTENT** (MTX‑8). Harder than for a webhook: a
  room is read by PEOPLE who may hold no `can?` on the subject, and rooms are
  routinely bridged onwards. One composer, so no call site can forget; the
  control is a fixture carrying a patient name, a note body and a prompt.
- **AN ALIAS IS REFUSED** (`#room:server`): it is resolved by the homeserver and
  can be repointed at another room by whoever controls it. **A `/` in a room id is
  refused too**, and that one is about our own stack: #142's fetcher parses the
  URL and REBUILDS the path, so any percent-encoding this plugin applies is
  decoded one layer down — `!` and `:` go out literal (legal per RFC 3986, and
  Synapse accepts them) and a slash would become a path separator addressing
  another endpoint. Do not "fix" that by hand-encoding here; it is defeated.
- **`webhooks:manage`, not a permission of its own** (MTX‑9) — a plugin cannot add
  one to the catalog, which is #113's rule working.
- **TWO ATTEMPTS, A SECOND APART, AND THE LIMIT IS WRITTEN DOWN.** Webhooks' ten
  with backoff live in a table built for them; a second delivery subsystem inside
  a plugin is not worth it, and a missed chat line is not a lost event. The README
  says to use a webhook if you need guarantees.
- **OFF UNLESS CONFIGURED — BUT ONLY THE SINK.** `init!` with no homeserver adds
  no event sink, so an instance that does not speak Matrix carries nothing in its
  emit path (the OCR plugin's rule). The JOB KIND is registered either way, and
  CI is what taught me the difference: **`docs/reference/plugins.md` is generated
  from the loaded plugins and gated on drift**, so a kind that appeared only on a
  configured box made that gate depend on the environment — the committed file
  had been rendered in a shell where the variables were set, the suite passed
  locally, and the drift gate failed in CI. A generated reference must be a
  property of the BUILD. Registering an unused kind costs nothing; a sink in
  every emitter does.
- **A FIXED PORT IN A SMOKE MUST BE GREPPED FOR FIRST.** `MX_PORT=8899` collided
  with the webhook receiver's, and the collision does not look like one: the
  webhook POSTs landed on a handler implementing PUT only, so six assertions in a
  block with nothing to do with Matrix failed with a 501.
- **`string-downcase` on a whole header lower-cases the TOKEN too**, which is the
  quiet way to write an assertion that cannot fail. Match the name
  case-insensitively and the value as sent.
- **A POSITIVE-CONTROL HARNESS THAT RESTORES FILES MUST INVALIDATE THE
  BYTECODE.** `shutil.copy2` (and `cp -p`, and anything else that preserves
  mtimes) puts the ORIGINAL file back looking OLDER than the `compiled/*.zo`
  built from the mutated one, so `raco` keeps the stale bytecode and the restored
  tree runs the CONTROL's code. Here that made "with no homeserver the plugin
  registers nothing" fail against correct source, which reads as a real defect
  and is not one; the same shape could as easily make a control look like it bit
  when it did not. `rm -rf <dir>/compiled` after restoring, and re-run the
  baseline before believing anything. Third appearance of stale `.zo` in these
  notes, and the first where a harness caused it.

## Email delivery and notifications (MAIL‑1…24)

`domain/mail/{transport,mail,addresses}.rkt` + `domain/events/describe.rkt`;
migration `0069-email`; `server/api/mail.rkt`; cards on Admin and Usage. Design:
`docs/design/email-notifications.md`.

```sh
raco test test/mail-tests.rkt                              # 28 cases, 14 controls
DATABASE_URL="postgres://…" raco test test/mail-tests.rkt  # the whole file, both dialects
bash test/server-smoke.sh                                  # the "== email:" blocks, 48 assertions
MOCK_SMTP_PORT=8928 MOCK_SMTP_OUT=/tmp/mail.txt racket test/mock-smtp.rkt
```

- **`users.email` HAD EXISTED SINCE MIGRATION 0001 AND NOTHING IN THE TREE HAD
  EVER WRITTEN TO IT.** `create-user!` does not take an address,
  `POST /api/profile` took `locale` and `timezone`, `POST /api/members` takes a
  username, and `provision!` uses the address as the USERNAME. #113's shape, and
  it is why the first slice was not the transport: a notifier keyed on that
  column would have sent nothing to nobody for ever, and the only symptom would
  have been silence. **It holds a VERIFIED address and nothing else now**
  (PULL‑11e: a field a reader learns to distrust is worse than no field); a
  pending one lives in `email_verifications` until it answers.
- **`net/smtp` IS IN BASE RACKET** — `#:auth-user`, `#:auth-passwd`,
  `#:port-no`, `#:tcp-connect` for implicit TLS, `#:tls-encode` for STARTTLS — so
  the transport is **no new dependency and no change to the Nix closure**. Read
  `net/smtp.rkt` before touching the mock: the client expects 220 → EHLO (a
  multi-line 250 whose FIRST line it drops as flavour text, so an advertisement
  placed first is invisible) → optional STARTTLS → optional AUTH PLAIN (235) →
  MAIL FROM → RCPT TO → DATA (354) → a lone "." → 250 → QUIT (221).
- **THE CREDENTIAL IS A SEALED CORE COLUMN AND IS IN `CREDENTIAL-SECRETS`.**
  Matrix put its token in the environment (MTX‑3) because a plugin cannot own a
  sealed column (FEED‑5); this is core and the requirement is that an ADMIN
  configures it, so it is a row — no restart, no shell on the box. `#:credential`
  rather than the content gate, which is ENC‑23's live defect. **Forgetting the
  `CREDENTIAL-SECRETS` line means every notification stops for ever at the first
  key rotation while the transport still reports itself configured.**
- **A TEAM CONFIGURES NOTHING ABOUT THE TRANSPORT**, and there is no `team_id`
  column to tempt anybody: a team-chosen SMTP host is an SSRF primitive and
  `from_address` is the instance's own identity. **#142's egress gate is NOT on
  this path and that is not an omission** — `smtp-send-message` opens its own
  socket, and FEED‑4's rule is that the policy attaches to who CHOSE the address,
  which here is the operator (the same trust as `TMACH_MODEL_URL`).
- **THE INSTANCE LAYER IS AN OPT‑IN AND ABSENCE MEANS OFF**, which is the one
  real divergence from `features.rkt`. There absence means ENABLED, because a
  feature switch governs whether an endpoint ANSWERS; this governs whether the
  instance SENDS MAIL TO PEOPLE and the behaviour that already existed is sending
  none. `object.created` fires on every upload, so a features.rkt-shaped default
  would mail every member once per document the first time anybody verified an
  address — on an UPGRADE, to an operator who had configured nothing. A PERSON
  may always turn a category off, including one every layer above allows, and
  that choice survives the layer above being switched back on.
- **A CATEGORY IS NOT AN EVENT NAME.** Four categories over seven events, closed
  in both directions and asserted: `run.completed` and `run.failed` are one want,
  so a surface built on event names would be seven checkboxes of which two matter
  and would grow one every time the platform learned to emit something.
- **IDS, A STATUS, THE WORKFLOW SLUG AND A LINK — NEVER CONTENT**, and the
  SUBJECT goes through the same composer as the body so it cannot leak what the
  body refuses. MTX‑8 binds harder here: an inbox leaves the instance altogether,
  rests on a third party's server, is indexed by them and is forwarded onwards.
- **THE LINK IS A CONSOLE PATH, AND IT IS A RULE DERIVED FROM JAVASCRIPT.** The
  `url` in an `emit!` payload is an API path — right for a webhook receiver
  (#85 r2: the receiver fetches the rest under its own credentials) and useless
  to a person, who gets JSON. So `describe.rkt` composes `#/workflows/runs/<id>`
  from #230's hash grammar, and **`test/console-tests.rkt` gates it in both
  directions**: a rename in `19-route.js` would otherwise silently break every
  link in every message already sent.
- **CONFIRMING AN ADDRESS IS AUTHENTICATED** (MAIL‑19). The obvious shape is an
  unauthenticated GET on a link and it is wrong twice: this platform has kept a
  no-cookie JSON API precisely so no GET mutates anything (#27), and a token in a
  URL is logged by proxies and kept in history — which is why `/activate` already
  strips its own. The link opens the console with `?verify_email=`, the console
  strips it from the address bar at once and POSTs it with the caller's bearer.
  The token is in the SEARCH string and the destination in the fragment, because
  the console cannot strip what is in the fragment without fighting #230's router.
- **A 5xx IS A DEAD LETTER ON THE FIRST ATTEMPT; A 4xx RETRIES.** RFC 5321's own
  split, read off the reply code, and it is the whole of the retry policy. The
  relay's reply is KEPT (the most useful thing an operator has for a transport
  that will not answer) and BOUNDED at 400 characters saying it was cut, because
  many relays echo the message back inside a reply (FEED‑6, SEC‑8).
- **TWO SETS OF DELIVERY ROUTES, NOT ONE WITH A `?scope=`, AND THE DISPATCHER IS
  WHY.** #110 r2 has it pre-check the permission a role-scoped route DECLARES, so
  one route declaring `webhooks:manage` is refused for a token scoped to
  `instance:read` BEFORE the handler can read a query parameter — making the
  operator's view unreachable for exactly the monitoring credential #124 split
  that permission out for. **A human operator would never have noticed**, since
  `can?` lets an operator past every team-tier permission, so the smoke asserts
  it with a SCOPED token (HELP‑7's lesson, third place). **FLEET‑2a had already
  decided this exact question in the decision table** — "its own route vs
  `?scope=instance` on `GET /api/jobs`" — and this slice built the shape it
  refuses and rediscovered why from the dispatcher. A decision table is only
  consulted when somebody thinks to look.
- **THE SWEEP IS FIVE SECONDS WHERE THE WEBHOOK SWEEP IS ONE.** A webhook's first
  retry is a minute away so a slower sweep would make its backoff a lie; an email
  is read minutes later, so a tick a second would spend connections on latency
  nobody can perceive. Five bounds the delay on a confirmation message, which is
  the one somebody is waiting for.

**Five traps this slice paid again, all of them already in this file:**

- **`ok`/`bad` DID NOT EXIST IN `server-smoke.sh`** — the FOURTH time after
  `refute` and `differ`. Five assertions would have run as unknown commands,
  printed to stderr, set nothing and left the suite reporting PASS with them
  silently absent. **Grep for a helper's definition before using it.**
- **A TEXT SCAN READ ITS OWN COMMENT, twice in one session.** A `python` assert
  checking that no composed catalog key remained tripped on the comment three
  lines above it explaining why composed keys are bad; and an assert for
  `#:port 0` tripped on the prose describing it. Strip comment lines, or assert
  over code.
- **`(void (address-claim! …))` IS AN ARITY ERROR, NOT A DISCARD** — the seventh
  appearance of that shape. `define-values`.
- **A TEST HELPER DEFINED BELOW ITS FIRST USE** is "cannot reference an
  identifier before its definition" at module instantiation. Third appearance.
- **A CONTROL THAT DID NOT BITE FOUND A REAL DEFECT, AND FIVE DID NOT BITE.**
  The per-recipient `can?` was calling `can?` with `#:resource-type`/
  `#:resource-id`, keywords it does not take — so EVERY document notification was
  refused for EVERYBODY and the fail-closed handler reported it as "nobody may
  read this". RED‑17's logger box again: the swallow that protects the request
  also hides a programming error, so it says so on stderr now. The other four
  were a dead-code bound (`printable` truncated at 200, so a 400-character limit
  was unreachable — #110 r1's redundant guard), a fixture too short to reach the
  bound it was testing, a filter that was belt-and-braces exactly as its own
  migration said, and a guard whose sibling asks the same question first.

**Not built, deliberately**: bounce handling (it wants an inbound path and a
suppression list, and one nothing populates is worse than none), an HTML body, a
digest, a vendor HTTP API (SES/Postmark — a plugin's, and the notification API is
what makes that possible), an unsubscribe link (it would need a GET that mutates
a preference), and a per-team preference. **The quota dimension IS built** — see
the section below.

**BOTH TLS BRANCHES ARE EXERCISED NOW** (MAIL‑9), and this note used to say they
were not — it was written when `mock-smtp.rkt`'s `mock-tls-encode` hook had no
caller, and it stayed after one arrived. `test/mail-tests.rkt` generates a
self-signed certificate with the `openssl` in the devShell, hands the mock the
accepting half, and asserts that a WHOLE message crossed the wrap in each mode
— which is what establishes that MAIL FROM, RCPT TO, DATA, the body and the dot
were all read through encrypted ports, and in the implicit case the 220 too. A
box with no `openssl` SKIPS AND SAYS WHICH BRANCH went unexercised, because a
silent skip is how a path goes untested for a year.

**AND WHAT THOSE TWO CASES DID NOT ESTABLISH IS WHAT THE HANDSHAKE WAS WORTH** —
see the section below. They passed against a certificate the test file generates
for itself, which was the whole finding: nothing verified.

## Whether the relay's certificate is checked (MAIL‑26…31)

Built 5 Nov 2026 — the item `transport.rkt`'s own header had carried since the
MAIL slice, raised four times in passing and never decided. Migration
`0072-mail-verify-tls`; `verify_tls` on the transport document; one context
builder and two makers in `domain/mail/transport.rkt`. **No route, no
permission**, and one operator variable.

```sh
raco test test/mail-tests.rkt                              # 44 cases; three controls here, all biting
DATABASE_URL="postgres://…" raco test test/mail-tests.rkt  # the whole file, both dialects
bash test/server-smoke.sh                                  # the posture, two refusals and the audit entry
```

- **THE STATE IT WAS IN IS WHY THIS IS A SLICE AND NOT A FLAG.** `net/smtp`
  passes no `#:context`, so the default client context answered BOTH TLS
  branches and that one does not verify — a self-signed certificate was
  accepted. So TLS here defended against a PASSIVE listener on the path and never
  against an active machine-in-the-middle, which can present any certificate it
  likes.
- **THE DEFAULT IS OFF, AND IT IS REPORTED** (MAIL‑26). This tree's standing rule
  rather than a preference: an upgrade must change nothing anybody has deployed
  (ENVN‑1, DEL‑9, PULL‑15a), and verification would refuse the self-signed
  internal relay many of these deployments run — so flipping it silently stops a
  working instance's mail with a message about a certificate. It is a COLUMN and
  not an environment variable for the reason the credential beside it is one
  (MAIL‑3): an admin configures the transport over HTTP, no restart and no shell
  on the box; there is one transport row, so a column is instance-wide anyway.
  **On-for-new-rows-only was rejected** — the same field would mean different
  things depending on when the row was written. What makes a default of `false`
  honest rather than quiet is that `verify_tls` is on every read: RED‑20's shape,
  where the gap is visible rather than assumed.
- **ONE BUILDER, ASKED BY BOTH BRANCHES** (MAIL‑27) — `executor-can-run?`'s drift
  in a place where the failure is silent and in the attacker's favour: the branch
  that quietly stopped verifying would still deliver mail and report success. The
  two makers exist only because `net/smtp` chooses the keywords (the encoder gets
  `#:encrypt 'tls` hardcoded, the connector is `(host port)`), so the decision
  and the hostname are CLOSED OVER rather than passed.
- **`verify_tls` WITH `security: "none"` IS REFUSED, NOT STORED INERT**
  (MAIL‑28). There is no handshake to verify, so it would be a setting that
  silently does nothing — the call an unknown field, an unknown theme token, an
  unknown retention field and an unknown feature all make. It also refuses the
  one ordering an operator could get wrong without noticing: verification on and
  the mode down to `none` in the same request.
- 🔑 **`TMACH_MAIL_CA_BUNDLE` IS WHAT MAKES VERIFICATION USABLE RATHER THAN MERELY
  STRICTER** (MAIL‑29), loaded IN ADDITION to the host's default sources, with
  `SSL_CERT_FILE` honoured as a fallback because it is the variable the rest of
  the world sets and the one the Nix closure already speaks. Without it the
  switch's only outcome for an internal relay is "no mail leaves", and a switch
  like that is one nobody turns on. **A bundle an operator NAMED and that is not
  there is a refusal**, never a fall back to the defaults: falling back verifies
  against a different trust store than the one they configured and reports
  success.
- 🔑 **THE HOSTNAME IS NOT SEPARATELY OPTIONAL: `verify_tls` MEANS THE CHAIN AND
  THE NAME, OR IT MEANS NOTHING** (MAIL‑30). A verified chain with no name check
  accepts any certificate a public CA ever issued, for any host — so against the
  active machine-in-the-middle this switch is about, chain-only verification buys
  very nearly nothing while reading in a console exactly like protection. The
  name comes from the STORED configuration, never from anything the relay says
  about itself. **And `/CN=127.0.0.1` IS NOT ENOUGH**: OpenSSL's check reads
  subjectAltName and an address must be there as `IP:`, so the certificate the
  MAIL‑9 cases use — correct for them, since nothing checks a name — cannot be
  reused here, and a test that reused it would report a NAME failure as a chain
  failure.
- **A CERTIFICATE REFUSAL IS PERMANENT AND NAMES THE SWITCH** (MAIL‑31). It
  carries no SMTP code, so the existing 5xx/4xx split reads it as transient and
  the delivery is retried on the whole curve — ten identical handshake failures
  against a certificate that will never verify, which is the shape that split
  exists to avoid. And openssl's text is IDENTICAL for an untrusted issuer and a
  mismatched name and says nothing about the switch, so an operator who has just
  turned verification on reads it as the relay having broken. The detail is kept
  and clipped with ours in front: SEC‑8's line.
- **A REFUSAL AND A CONNECTION FAILURE ARE ONE ANSWER FROM THE OUTSIDE**, so the
  wrong-name case needed a control for it: openssl says `certificate verify
  failed` either way and a refused socket is a refusal too, so the case would
  pass against a build where `localhost` simply does not reach the mock. The
  control is the same host with the switch OFF, which must deliver.
- **Not built, deliberately**: a probe reporting whether verification WOULD
  succeed while the switch is off (useful — it would let an operator on a public
  relay learn "turn this on" at no risk — and it is a second handshake per probe
  and its own decision); a per-relay pinned certificate, which the CA bundle
  already covers for the case that wanted it; and a console control, since the
  field is on the read and the `PUT` already sets it.

## The transactional mail a service needs: a reset, and an invitation (RESET, INVITE)

`domain/authz/mailed-tokens.rkt` (the token rules), `domain/accounts/reset.rkt`,
`domain/accounts/invite.rkt`; migration `0070-token-purpose`; four routes.
Decisions RESET‑1…12 and INVITE‑1…8.

```sh
raco test test/password-reset-tests.rkt test/invite-tests.rkt   # 33 cases, 13 controls
bash test/server-smoke.sh                                        # the invite + reset blocks, 43 assertions
```

- **MOST OF IT ALREADY EXISTED AND WAS STUBBED OUT BECAUSE THERE WAS NO
  TRANSPORT**, which is the finding rather than the work.
  `POST /api/admin/users/:id/password`'s own route doc said *"there is no mail
  transport to send a reset link"*; `users.status` has carried `'invited'` since
  0006; `activation_tokens` has stored a peppered-HMAC token with an expiry and a
  single-use marker since the same migration; and **`POST /api/activate` has been
  a public, no-bearer "set this password" endpoint** since hosted onboarding. So
  a reset is a composition — which is why reading what it would compose WITH came
  first.
- **TWO GATING DEFECTS IN `activate!`, FOUND BY READING IT RATHER THAN FROM A
  FAILING TEST.** It bypasses `authenticate`, which is where TOTP is enforced, so
  a mailed link redeemed through it mints a `*:*` session **with no second
  factor** — a complete 2FA bypass for anybody who can read the mailbox. And its
  `UPDATE users SET status = 'active'` is unconditional, with a
  `provisioning … 'activated'` beside it, so on an account somebody SUSPENDED a
  redemption is a **privilege restoration reachable from the mailbox**. Three
  smaller ones: it revokes no session (#54's rule, and the case a reset exists
  for is an account somebody else holds a session on), clears no login lock
  (#116's way back from a lock is an operator, which is what this exists to stop
  needing), and audits as `"activate"`, making a reset and an onboarding one
  event in a chained, exported log.
- **`purpose` IS NOT COSMETIC** (migration 0070). `mint-mailed-token!` retires a
  user's prior unused token — right per purpose, wrong across them: asking for a
  reset would silently retire a pending invitation, and accepting an invitation
  would retire a reset link the same person had just asked for. And the two
  redemptions are different WRITES, so a token must name which it authorizes.
- **ONE ANSWER WHATEVER HAPPENED.** The domain reports `queued` / `no-transport`
  / `unknown` and the endpoint flattens all three — `mail-send-test!`'s split, so
  a test and the audit log can assert on the outcome and a stranger cannot ask
  whether an address has an account. #117 closed a 168-ms TIMING oracle on that
  question one route along; answering it in words would be worse, because it
  needs no measurement. **The order inside the domain is load-bearing**: unknown
  is decided BEFORE the transport is consulted, or removing the transport would
  make the two distinguishable. What it costs is stated — a mistyped address is
  answered identically, so the wording is conditional rather than a claim.
- **TWO LIMITERS AND NEITHER IS THE LOGIN'S.** This endpoint makes the instance
  SEND MAIL to an address a stranger typed, so it is an amplification primitive
  aimed at a third party's mailbox as well as a guessing surface; 20 a minute is
  far too generous. **The two 429s are deliberately identical**, or the throttle
  becomes the oracle the body refuses to be.
- **A RESET IS TRANSACTIONAL, AND HERE THAT IS A SECURITY PROPERTY.** The
  preference layers let a person stop this instance mailing them, and a person
  who turned every category off must still recover their account — otherwise a
  preference screen is a way to lock yourself out permanently, from a screen
  that does not warn you.
- **AN INVITATION ANSWERS WITH NO TOKEN; the `username` form still does.**
  `POST /api/members` mints a `*:*` session for the new account and hands it to
  the CALLER — fine for a script, and not onboarding. An `email` in the body asks
  for an invitation instead; the existing form is untouched because every
  fixture, smoke block and demo here uses it. **With no transport the link comes
  back once** so it can be handed over (`provision!`'s precedent): an invitation
  nobody can act on is worse than one delivered by hand.
- **REDEEMING THE INVITATION VERIFIES THE ADDRESS**, so no second confirmation is
  sent — receiving the link is the same proof a verification token carries. The
  pending address waits in `email_verifications` and is NEVER written to
  `users.email` before it answers (MAIL‑5/PULL‑11e). `address-verify-by-redemption!`
  **takes no token**, which is what makes it dangerous to export carelessly: the
  caller asserts the proof already happened, so it has exactly one caller,
  immediately after a token minted for that user has been spent.
- **AN INVITATION NAMES THE INVITER AND THE TEAM; A RESET NAMES NOTHING.** The
  one place this subsystem relaxes MTX‑8, and the relaxation is the point: a
  message that will not say who sent it or what it is for is one a careful person
  is right to discard as phishing. A reset goes to an address typed into a PUBLIC
  endpoint, so it says only that somebody asked — which tells the holder all they
  need and an attacker nothing they did not supply.
- **STATED RATHER THAN IMPLIED: a reset is useless until somebody has a VERIFIED
  address, and on an existing instance nobody has one** — `users.email` was NULL
  on every row until the MAIL slice. The invitation is what fills it at scale;
  existing members add one from the Usage tab. That is the honest reading of why
  both halves had to land together.

**Four traps paid again, all already in this file:**

- **BACKTICKS INSIDE A DOUBLE-QUOTED BASH STRING ARE COMMAND SUBSTITUTION.** An
  assertion label reading ``"invite: …as `invited`, so…"`` ran `invited` as a
  command and printed with a hole in it. Recorded here for an `echo` heading
  (`@fleet`); this was a label.
- **`assert` IS A CASE-SENSITIVE `grep -F`.** A needle of `no account is` cannot
  match `No account is` at the start of a sentence.
- **A SMOKE ASSERTION CAN PASS AGAINST A STEP THAT FAILED.** "The address is
  confirmed" grepped `/api/email-prefs` for the address — which that endpoint
  reports as `pending` too, so it matched while the verification had not
  happened. Assert `verified_epoch`, or refute the pending form beside it.
- **THE TRANSPORT SENDS `Content-Transfer-Encoding: base64`**, so a grep over a
  captured message finds neither the link nor a word of the prose. That read as
  "no reset message arrived" while the message sat in the file, and two body
  assertions beside it PASSED VACUOUSLY. `mail_body` in `server-smoke.sh` decodes
  and the existing verification extractor is its second asker, not a second copy.
- **DO NOT EDIT THE TREE WHILE A SUITE IS RUNNING.** A Postgres leg running in
  the background read `addresses.rkt` mid-edit and failed with
  `jsexpr->string: unbound identifier` plus a server that would not boot — which
  reads exactly like a real defect in a module that compiles cleanly a minute
  later. Both failures were the race and neither was real.

## What a team may spend on telling people (MAIL‑25)

`mail.notifications` — the one thing `email-notifications.md` named as not built.
`domain/mail/mail.rkt`'s fan-out plus `tenant-quota-check/team` in orgs.rkt.
**No migration, no route, no new permission, no new environment variable.**

```sh
raco test test/mail-tests.rkt                              # 37 cases, five controls, all biting
DATABASE_URL="postgres://…" raco test test/mail-tests.rkt  # the whole file, both dialects
bash test/server-smoke.sh                                  # the "MAIL-25" block, 9 assertions
```

- **IT COUNTS MESSAGES QUEUED TO A MAILBOX, so one event to five members is
  five** (MAIL‑25a) — the resource being protected is this instance's standing
  with the relays, and that is spent per mailbox, not per event. **A RETRY IS NOT
  COUNTED**: the retry curve is the platform's own business, and charging a team
  for the relay having been down would make its budget a function of somebody
  else's uptime.
- **THE BOUND IS AT THE FAN-OUT AND NOT IN `mail-enqueue!`, WHICH IS WHAT MAKES
  THE FOUR TRANSACTIONAL MESSAGES SAFE BY CONSTRUCTION** (MAIL‑25b).
  `mail-enqueue!` is also the one INSERT for a verification, a reset, an
  invitation and the transport test, so a check there would need a keyword saying
  "do not count this one" — a per-caller exemption list, where the one caller
  that forgot it would silently make a password reset refusable. RESET‑5 is that
  a reset must work for somebody who has turned every category off, because the
  alternative is a screen that locks you out permanently; a quota that could
  refuse one is that defect with a number in front of it.
- **DELIBERATELY NOT IN `QUOTA-HOLD-DIMS`, and that is the sharpest decision
  here** (MAIL‑25d). A hold stops a team's SCHEDULER QUEUE until the window
  resets — right for every AI dimension, because those are spent *inside* a job
  and holding the job is holding the spend. **A notification is emitted FROM a
  job**: a workflow run completing is what fires `run.completed`. So a hold here
  would stop a team's actual work because it had sent too much mail, which is an
  outage with no obvious cause. A delivery is not a job either; it is a row swept
  on the reaper seam, so there is no queue of deliveries for a hold to govern.
  **Gated by a SOURCE SCAN over `server/admission.rkt`**, because that module
  requires `kit.rkt` and #123 records what a unit test that requires kit costs:
  it passes everywhere and fails in CI's sqlite leg alone, where `DATABASE_URL`
  is the empty string. Comment lines are stripped — the fourth-appearance rule
  for a scan that would otherwise read the prose explaining what it looks for.
- **THE CHECK ASKS FOR ONE UNIT, NOT FOR THE WHOLE FAN-OUT, AND THE OVERSHOOT IS
  STATED** (MAIL‑25e). Asking for N and refusing the lot means a team of five
  under a limit of three is refused EVERY event for ever **while its ledger stays
  at `used: 0`** — a bound that silences a team and reports that it was never
  reached, which is a day of somebody's time. Asking "is there any budget left"
  and metering what was queued lets the figure reach and pass the limit, which is
  what says plainly what happened. The cost: a window may end OVER the limit by
  at most one team's membership, the same overshoot every AI dimension already
  accepts between an admission estimate and a metered actual.
- **A REFUSAL IS AUDITED** (`email.notify.refused`), one entry per refusal and
  **not deduped per window** (MAIL‑25f). A notification that was not sent is
  otherwise pure silence: `mail_deliveries` is where an operator looks and a
  refused message writes no row there, so the symptom is silence and the
  diagnosis is "email is broken". `ai.egress.refused` (RED‑24) is the precedent
  and so is its shape — `quota.exhausted`'s dedup exists because every pool tick
  re-asks the same question about the same queued job, where here each entry is
  about a DIFFERENT event. The entry carries **how many recipients there were and
  not who they are** (MAIL‑25g): the log is chained, exported and kept through an
  erasure (DEL‑7), so a list of the mailboxes of everybody on a team is the one
  thing here most worth not writing into it. `#:team-id` is the team whose
  members were not told — **the ninth appearance of that shape**.
- **THE RECIPIENTS ARE RESOLVED BEFORE ANYTHING IS SPENT** (MAIL‑25h). On a team
  where every member has turned the category off, or may not read the subject
  (MAIL‑17), that is the ordinary case rather than a corner, so a check and an
  audit entry per such event would be a ledger and a log full of nothing.
  Positive-controlled by moving the check above the resolution.
- **ENFORCED AND REPORTED AT BOTH TIERS** (MAIL‑25i): `ORG-DIMENSIONS`,
  `org-usage` and `GET /api/usage`. What a company protects is its own domain's
  reputation, which is one resource however many teams spend it, so the company
  cap is the one that matters — and orgs.rkt's own line is that a limit enforced
  and not reported is worse than one that is neither, which is the defect
  `storage.bytes` had there for months. **Because it is not a hold dimension
  `held` can never name it**, so the usage figure is the ONLY place a team learns
  it has stopped telling people things.
- **`tenant-quota-check/team` / `tenant-quota-record!/team` — one rule, two
  spellings of its subject** (MAIL‑25j). The principal-keyed pair is what every
  metered endpoint asks, because a request has a caller; a notification does not,
  since `mail-notify!` is handed a team and an event that belongs to the team
  rather than to any one person — so building a principal to satisfy the
  signature would mean choosing a user the event does not have. A second copy of
  the ordering (the org decision first, and let it refuse) would be
  `executor-can-run?`'s drift in the one place where getting it wrong lets a team
  spend a company's budget after the company has run out.

**A CONTROL THAT DID NOT BITE FOUND A VACUOUS TEST, and the honest answer was to
delete the test rather than to strengthen it.** The record site charges the count
of rows that were WRITTEN, and a case was written to pin "the actual, not the
intended" — it passed, and substituting `(length recips)` for it passed too.
`mail-enqueue!` answers `#f` on two conditions only: no transport, which
`mail-notify!`'s own second arm has already refused, and an address
`mail-address-problem` rejects, which `notification-recipients` filters out
BEFORE the loop. **So nothing reachable from there can make the two differ**, the
rule is unfalsifiable on this path, and it is STATED at the definition rather
than pinned — the LibreOffice branch's and VEC‑13's shape. It is still the
written count, because if `mail-enqueue!` ever gains a third refusal that stays
the honest figure while the intended one quietly starts billing a team for
messages nobody sent.

**A SMOKE BLOCK THAT COUNTS BEFORE AND AFTER IS VACUOUS ON A BROKEN INSTANCE.**
"An exhausted budget stops the fan-out" is also satisfied where notifications are
broken outright, so the block LIFTS the bound and asserts the count moves again.
It also puts the limit back, or every later block silently stops being
notified — this file's own repeated lesson about a fixture that changes global
state.

**Not built, deliberately**: a console control (the Usage tab renders every
dimension the endpoint reports, and `POST /api/quota` already sets it); a
per-CATEGORY budget, which would be five numbers where the thing protected is
one; and a rate limit as distinct from a windowed budget, which `window:
"minute"` already is.

## A bookmarked URL, archived (RG‑15…23, issue #191 slice 1)

Migration `0071-research-sources`; `domain/research/research.rkt`;
`server/api/research.rkt`; five routes behind **`research:use`**, which until
this slice was granted to three roles and read by nothing. **No new permission,
no new environment variable, no console code.** Design:
`docs/design/research-graph-rag.md` (RG‑1…14, and slice 3 still waits on RG‑14,
which is the owner's).

```sh
raco test test/research-tests.rkt                              # 18 cases, nine controls, all biting
DATABASE_URL="postgres://…" raco test test/research-tests.rkt  # the whole file, both dialects
bash test/server-smoke.sh                                      # the "research:" block, 19 assertions
RESEARCH_TEST_URL=https://example.com/ bash test/server-smoke.sh   # …plus the five that need a public page
```

- **MOST OF IT WAS ALREADY BUILT, AND THAT IS THE FINDING.** #191's motive is
  that "that old CERN philosophy about the permanence of links is being eroded",
  and the answer needs **no new mechanism at all**: blobs are keyed by SHA‑256
  and an object is a sequence of versions, so **a re-fetch is a NEW VERSION OF
  THE SAME KEY** — the old bytes stay addressable and "what did this page say
  when I bookmarked it" is a version read. Identical bytes dedup to the same
  blob, so watching a stable page costs one row and no storage. An RSCH block
  from 13 Oct had called the SSRF-safe fetcher "the whole cost of the research
  surface"; it was built seventeen days later for #142 and #114.
- **`research:use` HAD TEETH NOWHERE AND THE GATE WAS POINTED AT IT.** Granted to
  member, admin and owner, described as "Use the research surfaces", read by
  nothing, and sitting in `test/route-perm-gate-tests.rkt`'s
  `UNREACHABLE-BY-DESIGN` reasoned *"no research surface is built"*. That list
  fails in BOTH directions, so **the entry is deleted in the same commit that
  enforces the permission** — #113's shape, closed by the gate #113 produced. The
  description changed too, which costs `strings.json`, `en.json`, `ja.json` and
  both rendered reference trees.
- **THE EGRESS POLICY IS `'untrusted` AND THERE IS NO WAY TO ASK FOR ANYTHING
  ELSE, NOT EVEN AS AN OPERATOR** (RG‑3). FEED‑4's rule is that the policy
  attaches to WHO CHOSE THE URL: a feed URL is operator-authored behind
  `feeds:manage`, the same trust as `TMACH_MODEL_URL`, which is why #114 could
  ask for feeds inside the network. **A bookmark is MEMBER-authored**, so this is
  the first URL an ordinary member makes this server fetch, and being
  authenticated does not make `http://169.254.169.254/latest/meta-data/` safe to
  request. An internal page that should be archived is a FEED, which already has
  the right permission and the right argument; a flag here would put an SSRF
  switch behind a permission a plain member holds.
- **WHICH MEANS THE STORE PATH CANNOT BE DRIVEN OVER A SOCKET, AND THAT IS THE
  POLICY WORKING** (RG‑19). `'untrusted` refuses every address a suite can listen
  on — loopback, private, link-local — and `TMACH_EGRESS_ALLOW` belongs to
  `'trusted`, which this surface never asks for. So `research-fetch!` takes a
  `#:fetch` seam that **defaults to the real fetcher**, and the egress cases pass
  NO seam, which is what establishes that the default really is the real one.
  `RESEARCH_TEST_URL` drives the whole thing end to end against a public page
  (`S3_TEST_ENDPOINT`'s shape) and **the skip is LOUD**, because a silent one is
  how a path goes unexercised for a year. Verified by hand against
  `https://example.com/`: a real page archives, a re-fetch is a new version of
  the same key, one document and two versions.
- **THE KEY IS STORED, NOT RECOMPUTED** (RG‑15). `research/<host>/<slug>-<id8>`
  plus an extension taken from the content type the FIRST fetch was served, kept
  on the row and reused for ever. Recomputing changes the key the day a page
  starts answering as a PDF, and a changed key is a second object — the "N
  documents nobody can diff and N search hits for one page" failure RG‑2 exists
  to prevent. The cost is stated at the definition: that page becomes a new
  version with its own `content_type` under a key still ending `.html`.
- **THE CANONICAL URL IS THE IDENTITY AND THE CANONICALIZATION IS NARROW ON
  PURPOSE** (RG‑1): lower-case the scheme and host, drop a default port, drop the
  fragment, and nothing else. **Every tempting addition merges two pages that
  differ on some real site, and the failure is silent in the worst direction** —
  the second page's bytes land as a VERSION of the first, so the version chain
  then says a page changed when what changed was which page was fetched. The
  test therefore asserts what it does NOT do (a trailing slash, query order, a
  tracking parameter) as well as what it does, because a test that pinned only
  the three normalizations would pass against every one of those.
- **A CREATE FETCHES, UNLESS `fetch: false`** (RG‑16) — the one place this
  surface deliberately differs in shape from the feed plane, which configures
  then probes. A bookmark exists because somebody is reading a page NOW. **A
  FAILED FETCH STILL LEAVES THE ROW**, with the reason on it: a site that is down
  today is the ordinary case this feature is for.
- **`research.fetches` IS CHARGED PER REQUEST, BEFORE THE REQUEST, AND IN THE
  DOMAIN** (RG‑17). FEED‑9's rule — the dimension protects somebody ELSE's site
  as much as this instance, and metering only successes would make a bookmark
  pointed at a refusing host free to retry for ever. In `research-fetch!` rather
  than at the two endpoints, so there is one place to forget rather than two; the
  endpoint renders the 429 and its `resets_at`, because the domain has no HTTP in
  it, which is also what lets a test assert the refusal with no server. In
  `QUOTA-HOLD-DIMS`, no default limit.
- **AND IT FOUND THAT `feed.fetches` WAS ENFORCED AT THE COMPANY TIER AND
  REPORTED AT NEITHER** (RG‑18). `tenant-quota-record!/team` meters at both tiers
  and `tenant-quota-check/team` lets the org decision refuse first, so every
  metered dimension is already enforceable there — which made `feed.fetches` a
  limit an operator could set, that bit, and that they could see nowhere. The
  defect `storage.bytes` had for months (MAIL‑25i). Both are in `ORG-DIMENSIONS`
  and `org-usage` now.
- **`last_error` IS SEALED AND `#:forgiving`**, under the CONTENT switch, and it
  is in `CONTENT-SECRETS` rather than left out for the reason the schedule
  payload gives — **LIFETIME**: a job row settles in minutes and #59 purges it,
  while a bookmark is configuration that outlives key rotations, and a sealed
  column `rewrap` does not walk is silently unrotatable. It stores somebody
  else's server's words about a URL a member chose, which is the class #83 r4
  sealed four `error` columns over; `safe-url` has already dropped the query on
  the way into the exception.
- **`safe-key-part` MOVED TO `domain/repo/keyparts.rkt`** (RG‑21), because a
  bookmark's host and its path slug are FEED‑16's rule's second asker. The module
  has no dependencies on purpose: `domain/feeds/adapters.rkt` promises in its own
  header that an adapter never fetches and never writes, so it must be able to
  ask without requiring the repository. One name, not an alias beside it.
- **`archived` AND `object_id` ARE JOINED, NOT READ OFF THE STORED COLUMN**
  (RG‑23). The archive is an ordinary document, so #86's retention sweep and an
  ordinary delete can both take it away, and a row still carrying a non-NULL
  `object_id` would report `archived: true` with nothing behind it —
  PULL‑11e's withdrawn field in its most literal form. **`deleted_at IS NULL` is
  not optional and the test is what said so**: a repository delete is a SOFT
  delete, so a join on the id alone goes on matching. `object_key` is NOT
  withdrawn, because it is what makes the re-fetch land where it always was.
- **Forgetting a bookmark is not retracting the page** (RG‑22). `DELETE` removes
  the ROW; the archive is an ordinary repository object, so the cascade, the blob
  release and the storage refund all live where the document does — exactly as
  deleting a feed is not a retraction of its items.
- **What this does NOT archive, stated rather than implied** (RG‑2): the bytes
  the FETCHER received, not the page a browser renders, so a single-page
  application archives as its loader shell. A headless browser has been declined
  three times — HPDF‑1 on the merits, OFFICE‑1 and `container.md` on the ~1 GB —
  so the honest answer there is a reader-mode copy the person uploads, which the
  repository already takes.

**Three traps paid again, and two of them by a control that did NOT bite:**

- **A `..` PATH SEGMENT IS A SYMBOL, NOT A STRING.** Racket's URL parser answers
  `'up` for `..` and `'same` for `.`, so `(string=? (path/param-path seg) "")` is
  a contract violation rather than a wrong answer — the trap recorded from the
  day the public bundle route answered 500 instead of its intended 404. Format
  first, then compare.
- **TWO CONTROLS THAT DID NOT BITE FOUND THE SAME RULE HALF-TESTED, TWICE.**
  Patching `safe-key-part` out of the HOST changed nothing (the hostile-path case
  exercises the PATH), and patching it out of the SLUG changed nothing either,
  because `../../etc/passwd` is harmless once the segments are joined with
  dashes — the raw slug is already `up-up-etc-passwd`. What `valid-key?` refuses
  besides a `..` segment is a **BACKSLASH and a control character**, and both
  arrive percent-encoded in a well-formed URL (`/a%5Cb%0Ac`); and a HOST of `..`
  passes "non-empty host, http(s) scheme", so `http://../x` is bookmarkable and
  would have reached `repo-put!` as `research/../x-…` and surfaced as a 500 on a
  URL somebody typed. Both are cases now.
- **BACKTICKS INSIDE A DOUBLE-QUOTED BASH STRING ARE COMMAND SUBSTITUTION**, and
  `bash -n` passes. An assertion label reading ``"research: `fetch: false`
  records…"`` ran `fetch:` as a command. Third appearance.
- **`(require "/abs/path.rkt")` is a bad module path** — a throwaway probe needs
  `(require (file "/abs/path.rkt"))`. Second appearance.

**Not built at THIS slice, deliberately**: slice 2's distillation (built the
next day — the section below), RG‑12's scheduled re-fetch (built later — see
"Bookmarks re-fetched on a timer"), a console screen, and everything below RG‑14 — which is a
product question, not a technical one, and nothing should start on a guess.

## The distillation, and the deadlock it found (RG‑24…27, issue #191 slice 2)

Built 4 Nov 2026. `domain/research/research-tools.rkt` (one tool,
`research_list_stale`) and `plugins/research/` (one workflow,
`distil-bookmarks`). **No migration, no route, no permission, no environment
variable, and no new tool but the lister** — which is what the build plan said,
for a reason it did not know.

```sh
raco test test/research-distil-tests.rkt                              # 6 cases
DATABASE_URL="postgres://…" raco test test/research-distil-tests.rkt  # both dialects
raco test test/flow-tests.rkt                                          # 34 cases; WF‑18 is LAST
```

- **MOST OF IT WAS ALREADY TRUE, AND THE TEST IS WHAT ESTABLISHED THAT** (RG‑24).
  It drives an archived bookmark end to end **through the shipped specs** rather
  than by calling tools: `text/html` is in `extract.rkt`'s markup list, so
  **Index Documents** reads an archived page; `kg-list-unextracted` excludes only
  DERIVED documents and an archive is deliberately not one, so **Index
  Knowledge** extracts from it; and the mention that lands names the page **and
  the version it was read from** — RG‑5's whole promise, asserted rather than
  claimed. So what was missing was not work but a QUESTION ("which bookmarks are
  behind") and a RATE: the shipped drains are keyed on the whole team's
  documents, so an operator who has just bookmarked twelve pages cannot distil
  those without draining everything else at the same batch size.
  `embed-documents`' own argument for existing separately (VEC‑24), landing the
  same way — the first step is free and the second spends the AI budget.
- **BEING BEHIND IS A JOIN AGAINST THE MARKERS THE DOCUMENT ALREADY CARRIES**
  (RG‑25) — `repo_text` and `kg_extractions`, never a `distilled` column on
  `research_sources`. RG‑4 is that the distillation produces nothing new in the
  schema, and a column would be a second copy of a decision the next re-fetch
  re-makes, free to disagree with the document — `polling`'s and `archived`'s
  rule (RG‑23) a third time. It also makes re-fetching correct for free: the
  markers are keyed to the VERSION, so a changed page is behind again with
  nothing to reset.
- 🔑 **A PAGE THAT WAS READ AND HAD NO TEXT IN IT IS TERMINAL, AND THE BLANK TEST
  CANNOT BE SQL** (RG‑26). `repo_extract_text` records an unreadable document as
  processed-with-nothing — deliberately, so one bad file cannot wedge a team's
  indexing — and `kg-list-unextracted` then declines an empty text, so such a
  page can never acquire a `kg_extractions` row and would be listed by every run
  **for ever**: an operator draining until the workflow finds nothing never
  finishes (VEC‑23, exactly). **And `t.content <> ''` cannot express it**: under
  `TMACH_ENCRYPT_CONTENT` the stored content is a SEALED string, so an empty text
  is not an empty column and the clause is TRUE for it — a check that works on
  the documented default and silently stops working on a sealed instance. The
  window is bounded in SQL (`RESEARCH-STALE-SCAN` 200, `RESEARCH-STALE-BATCH`
  25) and the blank test is made in Racket on the unsealed text. **RG‑2's own
  limitation arrives here as a test**: a single-page application archives as its
  loader shell, which extracts to nothing, so such a bookmark is archived,
  versioned and searchable by URL and title and is never offered for
  distillation.
- **`doc_classify` IS LEFT OUT ALTHOUGH RG‑4 NAMED IT** (RG‑27). It needs a
  `labels` list, which CLS‑5 settled is a team's own vocabulary and a
  spec-authored literal; there is no label set a research plugin could supply
  that would be right for anybody, and a wrong one writes `doc_type` values no
  trigger and no `?attr=` filter will ever match. `classify-backfill` already
  does this with the team's own labels.
- **IT IS A WORKFLOW TOOL, NOT A CONVERSATIONAL ONE** (`#:agent? #f`): a drain
  lister exists to hand a step a page of ids, which is the line the agent-surface
  gate draws.
- 🔑 **AND THE SLICE FOUND WF‑18, WHICH IS WORTH MORE THAN THE SLICE.**
  `distil-bookmarks` is the first spec in the tree with a NON-TERMINAL `map`, and
  the second run of a drain — both lists empty — wedged a pool thread for ever.
  The reasoning is in the workflow-engine section above; what belongs here is why
  nobody had met it: every shipped spec's `map` is its last step.
- **NOTHING CHECKS A TOOL STEP'S BINDINGS AGAINST THE TOOL'S OWN SCHEMA**, and
  this spec is where that surfaced: `kg_extract` takes **`#:object`** where
  `repo_extract_text` takes `#:id`. `validate-spec` refuses an unknown FIELD of a
  step and `check-input!` requires every declared workflow INPUT, so a wrong
  keyword is simply a binding the tool never sees and arrives at run time as
  `no such document: ` with nothing after the colon. **Recorded rather than
  fixed**: making the validator schema-aware is its own decision and would have
  to cope with a plugin-registered tool that is not loaded at publish time.

**Four traps paid again:**

- **THE ENGINE SHIPS `tool:`, `choice` AND `map`, SO THREE TOOLS PER ITEM IS TWO
  MAPS OVER THE SAME ID LIST**, not one map over three tools — `map` fans out
  over ONE tool and `flow:` is deferred (WF‑9). Threading the first map's
  positional results into the second would also re-align every binding the moment
  a child failed (WF‑13), which is why both maps are `#:over` the lister's list.
- **`define-tool`'s `#:description` MUST BE A STRING LITERAL**, not a
  `string-append`.
- **A SIDE-EFFECT-ONLY REQUIRE USES AN EMPTY `only-in`**
  (`(only-in "../../domain/repo/index-tools.rkt")`), which is how two tool
  modules whose `LIST-BATCH` constants collide can both be instantiated for
  registration — #110 r3's side-effect-require trap, met from the other side.
- **`sync-locale ja` REWRITES THE WHOLE CATALOG**: the four new `doc.*` strings
  were patched into `locales/ja.json` TEXTUALLY, beside `doc.perm.research:use`
  — 16 added lines, no reordering.


## Bookmarks re-fetched on a timer (RG‑12, RG‑28…34, issue #191)

`domain/research/refetch.rkt`; `#:scheduled?` on `research-fetch!`;
`GET`/`PUT /api/research/refetch`; job kind `research.refetch`. **No migration,
no new permission, no environment variable.** The console control is the
"Keep bookmarks current" card on the Research tab (`rsKeepCard` in
`22-research.js`): the select is live for `jobs:schedule` and disabled
otherwise, and a change swaps the card, not the tab.

```sh
raco test test/research-refetch-tests.rkt test/research-tests.rkt   # 15 + 18 cases, ten controls
bash test/server-smoke.sh                                           # the "refetch:" block, 15 assertions
```

- **Off until a team turns it on.** `PUT /api/research/refetch {"every_seconds": n}`
  needs `jobs:schedule`; `null` turns it off; an absent field is a 400, not "off".
  Reading the setting needs `research:use`.
- **The setting is an `instance_settings` document (`research-refetch:<team>`) that
  owns one `job_schedules` row**, FEED‑21's shape. `enabled` is read from the
  schedule row, so a schedule deleted from the schedules plane reports off.
- **The job's payload is empty.** The team is the job's own and the interval is
  read from the setting at run time, so a hand-made schedule of this kind on a
  team that never turned it on reports "not configured" and fetches nothing.
- **The bounds are constants in `refetch.rkt`**: one-hour floor, 20 per run, 5
  seconds between requests to one host, 5 requests per host per run. Deferred
  bookmarks stay the stalest, so the next run takes them first.
- **`#:scheduled? #t` changes two things in `research-fetch!` and nothing else**:
  the request is conditional when the archive exists, and unchanged bytes write
  no new version. A manual fetch is unchanged and still writes a version row.
- **A 304 is a success only when a condition was sent.** `record-research-fetch!`
  takes `#:not-modified?` from the caller and does not infer it from the status.
- **Each fetch acts as the bookmark's own user** (`research-member?`, then
  `user-principal`). A bookmark whose user has left is skipped and counted as
  `no_user`.
- **A refused budget stops the run** (`stopped: "quota"`); nothing is sent for the
  bookmark that was refused.
- **The fetch seam takes `(url)` or `(url headers)`**, chosen by arity, so the
  older one-argument test seams still work.
- **Tests pass a clock that never moves** (`#:clock`), so the full host delay is
  always owed and the `#:sleep` seam records it without waiting.

## The Research tab: what a bookmark said, drawn (RG-9, #191 slice 3)

Built 11 Nov 2026. `kg-entities-on` and `kg-graph` in `domain/kg/kg.rkt`;
`GET /api/research/:id/entities` and `GET /api/kg/entities/:id/graph`;
`static/console/22-research.js`. **No migration, no new permission.** Slice 4
(RG-6's graph-first retrieval, RG-10's shared citation rule) waits on a recall
measurement, as decided on #191.

```sh
raco test test/research-graph-tests.rkt   # 5 cases; the readability and name-order controls bite
raco test test/console-tests.rkt          # the five Research cases
bash test/server-smoke.sh                 # the slice-3 lines of the "research:" block
bash test/e2e/validate.sh                 # §3c7 — the real form, and a seeded picture
```

- **TWO GATES ON ONE READ, AND THEY ARE DIFFERENT QUESTIONS.** `research:use`
  is whether the caller may use the bookmark surface; the archived page carries
  its OWN visibility, so `kg-entities-on` asks `can?` on the page. A member may
  see that a bookmark exists and not be shown what its page says. Under KG-3
  every entity on a readable page is visible by construction, so the page's
  readability is the whole check, made once.
- **EVERY STATE A READER CAN ACT ON IS NAMED**: `not-archived` (fetch again),
  `unreadable`, and `extracted` beside the list, which separates "nothing found"
  from "Index Knowledge has not read this version yet". The marker is keyed to
  the CURRENT version, so a re-fetch makes the page unread again with nothing
  to reset.
- **THE GRAPH IS BOUNDED AND ITS ORDER IS DETERMINISTIC.** `KG-GRAPH-CAP` 40,
  `hops` clamped to 1..2, the frontier and each entity's neighbours walked in
  (name, id) order, so a cap drops the same nodes on every instance and
  `truncated` says it did. The control is a hub whose spokes are inserted in
  REVERSE name order; a walk that followed row order keeps the wrong ones.
- **THE ENTITY GRAPH IS A d3 FORCE-DIRECTED TREE (RG‑40, 12 Dec 2026)**,
  `21-forcetree.js`, superseding the shared still layout for this picture only.
  d3 is vendored in `static/console/vendor/` (loaded first; the shell test holds
  that directory to the both-directions rule). The first layout runs to rest
  synchronously, so the SVG is deterministic; a `MutationObserver` attaches
  `d3.drag` once the SVG is on the page, and d3's timer runs only while a node
  is dragged. Without d3 the note graph's `graphLayout` draws it.
- **`api()` ENCODES `body` ITSELF**, and passing `JSON.stringify(...)` sends a
  JSON string. The server answered that with a **500** from `hash-ref`; the
  create now treats a non-object body as empty, so it is a 400 naming the
  missing URL. The other handlers had the same shape — see "A JSON body that is
  not an object" below.
- **The browser gate drives a fetch the egress policy refuses at once** (RG-3),
  so it needs no network, and asks for no 4xx: every 4xx is a console error to
  that gate.

## A JSON body that is not an object (the body-shape sweep)

`server/body.rkt`; `read-json-body` in kit is its one asker for core handlers.
**No route, no migration, no permission.**

```sh
raco test test/body-tests.rkt    # the rule, no server; controlled
bash test/server-smoke.sh        # the "body shape" block: every write route, four bodies
```

- **IT WAS 252 FAULTS OVER 63 ROUTES, MEASURED BEFORE THE FIX.**
  `read-json-body` turned MALFORMED JSON into `{}` and passed a VALID non-object
  (`"x"`, `[1]`, `1`, `null`) straight through, so every handler that
  `hash-ref`s its body answered a 500 for a mistake wholly the caller's — public
  doors among them (`/api/login`, `/api/bootstrap`, `/api/beta/signup`,
  `/api/activate`), where a 500 is also log noise anybody can make. A
  non-object now reads as `{}`, so each route gives the 400 it gives a missing
  field. Fixed in the reader, not per handler: one rule rather than 63 guards.
- **A PLUGIN ROUTE STILL GETS ANY JSON VALUE** (`read-json-value`). Its
  `'body` is a published contract that never promised an object, so narrowing
  it would break a downstream route that takes an array.
- **The rule is in its own DB-free module** because a test that requires
  `kit.rkt` instantiates the pool, and CI's SQLite leg sets `DATABASE_URL=""`.
- **THE SWEEP READS `ROUTES`, NOT A LIST**, so a route added later is swept the
  day it lands, and it asserts it covered at least 150 of them, or an empty list
  would sweep nothing and pass. It fails on a **500** (what `handle` answers for
  an unhandled exception) or a dropped connection, not on every 5xx:
  `/api/agent`'s 503 naming `TMACH_MODEL_URL` is deliberate, whatever the body.
  It skips only `POST /api/logout`, which would end the token it is using, and
  sits **above** the `redeem` block, which exhausts the redemption throttle and
  would otherwise answer 429 for two routes before they read a body.
- **The per-handler `(if (hash? b) b (hasheq))` guards are now redundant** and
  were left in place: removing ~15 of them is a tidy, not a fix.

## A translated string is escaped once, by `t` itself (#282 item 3)

`static/console/01-base.js`. **Console only: no route, no migration, no catalog
change.**

```sh
raco test test/console-tests.rkt   # the three source shapes
bash test/e2e/validate.sh          # "a translation cannot be markup", controlled
```

- **A catalog string is somebody's TRANSLATION**, approved in the Localize tab
  and exported to disk, and `t()` handed it to `innerHTML` as written. Of 862
  calls, 135 were wrapped in `esc()` and the rest were not. `script-src 'self'`
  still blocked script, so the reach was defacement by whoever could get a
  translation approved.
- **TWO ACCESSORS, CHOSEN BY DESTINATION.** `t(key)` is for markup and is
  already escaped. `tRaw(key)` is for a place that takes plain text: a toast
  (`textContent`), `confirm()`, a DOM property, or a helper that escapes its own
  argument (`hRow`, `hBadge`, `col`, `pick`, `pill`, `qvSpark`, `seg`, `tog`,
  `wfJson`, `visLabel`'s callers, the palette's labels).
- **NEVER `esc(t(…))`.** It is escaping twice, and it shows nothing until a
  translation contains an ampersand, which then reads `&amp;`. No shipped
  string in any of the four catalogs contains `< > & "` today, which is why
  neither defect had ever been visible.
- **THE BROWSER GATE IS THE PROOF, because this is a question about what the
  console COMPUTES.** It gives every string a tag and an entity, renders every
  tab the operator can see plus the shell and the sign-in view, and asserts that
  nothing became an element and nothing shows an entity as text. A static pass
  changed about 290 sites; the gate then found **about twenty more**, all one shape: a
  string returned from a small function or held in a variable and escaped again
  by its consumer. Control: with the escape removed from `t`, marked strings
  become elements on every tab.
- **What it does not reach, stated**: a card that only opens on a click (a
  detail panel, a run view). Those were converted by the static pass and are
  covered by the source test, not by the runtime one.
- **Older console tests matched the literal `t('…')` spelling**; the catalog
  scans accept `t(?:Raw)?` now. Same catalog, so no assertion is weaker.

## The citation rule has one home (RG‑10, #191)

`domain/ai/citations.rkt`, no dependencies. In-product help's three rules —
the score floor (HELP‑15), resolving every citation against what was offered
(HELP‑16) and "citing every source is citing nothing" (HELP‑22) — moved there
so #191's research answerer (RG‑6) asks the same rules rather than a copy.
**No route, no migration, no behaviour change.**

```sh
raco test test/citations-tests.rkt test/help-tests.rkt   # 7 + 27 cases, two controls
```

- **The RULE is shared; the floor's VALUE is not.** `floor-admits?` takes the
  caller's floor, because `HELP-SCORE-FLOOR` is model-dependent and
  provisional, and a research corpus will want its own number.
- **It takes identifiers as plain strings** (a help passage's path, a research
  passage's object key) and knows nothing about a passage's shape, so neither
  asker has to require the other's subsystem.
- **`uncited` and `unfocused` belong to the rule** (`CITATION-REASONS`); a
  caller's own "no corpus" reasons are APPENDED to them, so neither can invent a
  spelling the other's client does not know. Help's order is unchanged.
- **`citations-tests.rkt` refuses a second copy in `answer.rkt`**: a source
  scan, with comment lines stripped, for the marker regexp and the two reason
  literals. Positive-controlled.
- **For now it has one caller.** RG‑6 is still waiting on a recall measurement,
  so this is #110 r4's stated exception: an export with a test behind it.

## Asking the bookmarks (#191)

`domain/research/ask.rkt`; `POST /api/research/ask` behind `research:use` and
`chat:use`; the "Ask your bookmarks" card on the Research tab. **No migration,
no new permission.** Retrieval is plain `passages-for` because RG‑35 measured
the graph and it did not help.

```sh
raco test test/research-ask-tests.rkt test/citations-tests.rkt   # 11 + the inventory regression
bash test/server-smoke.sh                                        # three "research ask:" assertions
```

- **The prefix narrows; a bookmark admits.** The scan runs under `research/`,
  then only objects some bookmark owns are offered — a member can upload
  anything under that prefix by hand. Positive-controlled.
- **A citation names the archived version** (`version_id`, `archived_epoch`
  from `repo_versions.created_epoch`), which is RG‑2's permanence point: the
  reader can open the bytes that were quoted after the live page changed.
- **`indices` are the passage numbers the answer USED**, not the page's first
  passage. A page is several passages, and the first live run showed `[1]`
  beside an answer citing `[6]`.
- **`citations.rkt`'s inventory rule counted PASSAGES and now counts SOURCES.**
  Three passages from one page, the page cited, read as "cites everything" and
  the citation was dropped (`unfocused`). Diana had the same bug. Found only by
  a real model run; the scripted embedder never produced one page as several
  passages.
- **The window fit is `domain/ai/prompt-fit.rkt`**, one home for Diana and this.
  `cjk-char?` moved there; `kg-tools` requires it.
- **Bookmark fetches send `User-Agent: TMach-bookmarks`.** With none, Wikipedia
  answers 403 and the bookmark archives nothing. The value names nothing about
  the instance or who asked.
- **Reasons are closed** (`RESEARCH-ASK-REASONS`): the rule's `uncited`/
  `unfocused` plus `unconfigured`, `empty`, `nothing-relevant`, `no-model`.
- **The floor (0.35) is provisional.** With bge-m3: relevant 0.51–0.73,
  unrelated 0.30–0.35. The bag-of-words test embedder scores far lower, so tests
  pass `#:floor`.
- **A throwaway server writes blobs to the checkout's `data/`** unless
  `TMACH_DATA_DIR` is set. Set it.
- Not built: follow-up questions (history), and the HTML extractor's noise
  (Wikipedia's data attributes reach the excerpt).

## Graph expansion was measured and is not built (RG‑35, #191)

`test/calibrate-graph-retrieval.rkt`. Not a suite: it needs a live embedder and
a live chat model, and the build step takes about an hour.

```sh
racket test/calibrate-graph-retrieval.rkt --db /path/rg6.db --build --per-item --window-en 6000 --window-ja 1500
racket test/calibrate-graph-retrieval.rkt --db /path/rg6.db --out result.json
```

- **Result, 20 Nov 2026**: over 122 documents and 28 questions in two
  languages, graph-first retrieval was worse than plain at every k, and
  vector-first expansion was within one or two questions of plain either way.
  The table is under RG‑6 in `docs/design/research-graph-rag.md`. So RG‑6's
  retrieval seam is not built, and an answerer over bookmarks should call
  `repo_retrieve`.
- **Expanding the candidates and ranking by the same similarity cannot change
  the answer**: every added chunk scored below the ones already chosen. An
  expansion only does something if it is given places, which is why the
  vector-first variant reserves half of k.
- **`kg_extract` refuses most real model replies.** One snippet that is not
  character-exact refuses the whole reply, and `qwen2.5:7b` produced one in 361
  of 388 replies. Most are faithful excerpts that cross a hard-wrapped line.
  `--per-item` keeps each valid item and stores the document's own text for the
  snippet. The product does the same since RG‑36 (the next section).
- **A 12,000-character window is far past the model's context for Japanese**
  (about one token per character), so the run used 1,500 for `ja`. The default
  window is now solved from the context and the script (RG‑36).
- `kg-upsert!` now treats a non-string `description` as empty. A model answers
  `null` there, and it used to reach the INSERT and fail in the driver.
- The build is resumable: a document with chunks or an extraction marker is
  skipped. Run it in a staging worktree with its own `--db`, never against the
  demo.

## The graph extractor keeps what passes (RG‑36)

`sift-extraction`, `locate-snippet` and `extract-window-chars` in
`domain/kg/kg-tools.rkt`. **No migration, no route, no permission.**

```sh
raco test test/kg-tests.rkt test/kg-source-tests.rkt   # the five RG-36 cases, three controls
```

- **The check is per item.** An entity or relation that fails is dropped and
  counted; the rest are written. `validate-extraction` is the same rule asked
  for its problems only.
- **A snippet matches across whitespace, and the DOCUMENT's text is stored.**
  `locate-snippet` answers the document's own substring, so a stored snippet is
  still verbatim. Only whitespace is forgiven; the words are quoted literals.
- **A relation needs both ends KEPT**, not merely named in the reply.
- **A document is refused only when no window gave a readable reply** (RG‑37).
  A refusal writes no marker, so the document is offered again. One unreadable
  window among several is counted in `windows_unreadable` and the document is
  still written.
- **Readable replies from which no entity passes are an answer** (RG‑37). The
  document is marked extracted with nothing, the result carries
  `nothing_kept: true`, the step succeeds and there is no retry. It used to be
  refused, and a model that repeats itself then refused the same documents on
  every run. A new version of the document is unextracted again. The cost: a
  document that failed this way once is not retried until it changes.
- **A reply with no entities is an answer**, and the document is marked
  extracted with nothing.
- **The default window is `extract-window-chars`**: half the model's context for
  the document, four characters per token for Latin text and one for CJK, capped
  at `EXTRACT-TEXT-CAP` and floored at 1,000. About 7,200 characters of English
  and 1,800 of Japanese at a 4,096-token window. An explicit `#:window`, and a
  plugin source's declared window, are used as given.
- **English on a default box now costs more model calls** (12,000 became about
  7,200 per window). The old size was past a 4,096-token window with the reply
  included.
- `dropped` and `windows_unreadable` ride on the extraction hash that
  `extract-document` returns; `kg-upsert!` reads only `entities` and
  `relations`.
- A test that depends on a window size passes `#:window`. The default depends on
  `TMACH_MODEL_CONTEXT` and the text.
- **Measured with the shipped code on 21 Nov 2026** (`qwen2.5:7b`, the same 122
  documents, default windows): 115 documents written, 306 model replies, 8
  unreadable; 1,325 entities and 170 relations kept, 1,568 items dropped.
  English: 90 documents, 238 replies. Japanese: 25 documents, 68 replies, one
  unreadable, so the smaller CJK window works. Recall is unchanged from RG‑35:
  neither graph variant beats plain retrieval.
- **Seven documents were refused, and a second run refused the same seven with
  the same replies.** Five had every snippet missing or wrong, two had a single
  window that was not JSON. RG‑37 marks the five as read with nothing in them.
  The two with no readable reply are still refused, and offered, on every run.
- Without `--per-item` the harness calls `kg_extract` and prints what the tool
  kept and dropped (`calib_shipped`).

## A feed, its credential, and what a failure may say (FEED, issue #114 slice 3)

Built 22 Oct 2026 — the configuration half of the external-feed work, on top of
#135/#140 (the clock) and #142 (the one outbound fetcher). Migration
`0056-feeds`; `domain/feeds/feeds.rkt`; `/api/feeds*` behind the new
**`feeds:manage`**. Decisions FEED‑5/‑6/‑12/‑13 and **ENC‑23**.

```sh
raco test test/feed-tests.rkt test/sealed-column-tests.rkt   # 11 + 7 cases, six controls
bash test/server-smoke.sh                                     # the "feed:" block, 33 assertions
```

- **POLLING IS BUILT NOW** (23 Oct 2026, slice 4 — see "The first feed adapter"
  below). `polling` is still in every read and is DERIVED from the schedule the
  feed owns, so it answers honestly for a feed with no cadence; `pollable` says
  whether the KIND has an adapter at all. Configuration shipped first because the
  credential and its rotation are the half that has to be right before a byte
  crosses the network, and the risk of that order — a feed somebody configures
  and nobody polls — was answered by those fields and by the probe rather than
  left to be discovered.
- **`POST /api/feeds/:id/probe` fetches ONCE, synchronously, and stores only the
  outcome.** #85's ping, for #85's reason: a feed nobody can test is a feed
  nobody trusts. It creates no document, which is what keeps "am I configured
  right" free of storage quota and of versioning an item twice — asserted, over
  `repo_objects`, so a future probe that lands an item fails the test.
- **A 200 that is not JSON is not a working feed.** A captive portal or a login
  page answering 200 is the commonest misconfiguration there is, and `ok` on the
  status alone would call it working. The probe answers `json: false` and the row
  says so.
- **`#:credential` ON `define-sealed-column`, and the reason is a LIVE DEFECT it
  found** (ENC‑23). The macro's default seal is conditional on
  `TMACH_ENCRYPT_CONTENT` — right for #83's content columns, because sealing
  extracted text costs content search — and **wrong for a replayable
  credential**. #85's `webhooks.secret` was the first credential declared through
  the macro, so with a key configured and the content switch off, **the
  documented default**, the signing secret was written in the clear while
  `CREDENTIAL-SECRETS` and the module comment both said otherwise;
  `rewrap` sealing it afterwards hid it further. The three credentials #19 sealed
  call `secret-wrap` directly and were never affected, which is why nothing
  caught it. Both webhooks and feeds use `#:credential` now, and the test pins
  BOTH directions — a credential seals with a key alone, and in the same
  environment a content column still does not. Without that control the fix is
  indistinguishable from sealing everything, which would quietly remove content
  search from every instance with a key.
- **`auth: "query"` is supported deliberately, and userinfo in the URL is
  refused outright** (FEED‑13). A token in a query string is exactly what FEED‑6
  is about, but refusing the mode does not make those sources safer — it pushes
  the operator into pasting the token into `url`, where it is unsealed and in
  every read. So the token gets the sealed column and is appended at request
  time, **alongside** the operator's own query rather than instead of it (the
  first version replaced it and `?project=FOO` silently vanished).
  `https://user:pass@host/` is the opposite case: unambiguously a credential,
  with a sealed home available, so it is a 400 — moving it silently would leave
  nobody sure which home was in use.
- **A read returns the URL AS CONFIGURED.** It is behind the same permission that
  wrote it, and an operator who cannot see what they typed cannot maintain the
  feed. That is why the smoke's leak assertions are on `last_error` and the
  probe's own message, not on the whole response — the first version asserted
  over the body and failed on the URL the fixture had deliberately put a token
  in, which is the configuration echoing back, not a leak.
- **FEED‑6 is a LEAK TEST over every copy that outlives the call**: the
  exception's message, its own `url` field, and the stored row. A first version
  redacted only the field and the test only checked the message — **the positive
  control passed, which is how I found the test was weak.** `safe-url` in
  `fetch.rkt` keeps scheme, host, port and path and drops the query, the fragment
  and the userinfo; it redacts on the way INTO the exception, because a call site
  that formats it later has already lost the chance.
- **The fetcher's `bad-url` refusal used to quote the whole URL**, and
  `webhook_deliveries.last_error` stores what that module raises — so #85 had a
  live copy of this the day it merged.
- **A feed names the user its pulls act as, and that user must be an ACTIVE
  member** (FEED‑2). `user_id` is NOT NULL for 0051's reason: there is no system
  principal. A feed acting as somebody outside the team would be a standing grant
  invisible in the membership list, so it is refused at the write.
- **The slug is a key prefix, so it is unique per team and a duplicate is a 409 —
  never a converging create.** Unlike an org (TEN‑2f), re-posting a feed would
  silently adopt whatever URL and credential were already there.
- **`last_ok_epoch` moves only on a 2xx**, so "it last worked at" survives a run
  of failures. The test has to AGE the row to see it: the column is seconds, so
  two probes in one second tie and "it did not move" holds against a version that
  stamps it every time — which the control proved.
- **A probe of a refusing source still answers 200.** The probe ran; whether the
  source answered is in the body. A 502 here would be this instance claiming
  somebody else's failure as its own.
- **The audit meta carries `safe-url`, never the configured URL**, because the
  log is chained, exported off the box and deliberately kept through an erasure
  (DEL‑7) — it outlives every other copy.
- **A python helper server in a smoke needs its environment EXPORTED.**
  `FD_LOG="$FD_LOG" python3 …`: merely setting the shell variable leaves
  `os.environ[...]` raising, the source dies instantly, and it reads as "the port
  is refused" ten assertions later. The `PORT` trap in this file, in Python.
- **`#rx` has no `{n,m}`** — bounded repetition needs `#px`. A slug regexp written
  with `#rx"…{0,62}$"` treats the braces as literals and refuses every valid
  slug, which is what the first test run reported.

## The first feed adapter: GitHub issues (FEED‑14…22, issue #114 slice 4)

Built 23 Oct 2026 — the slice the issue was waiting on. Migration
`0059-feed-items`; `domain/feeds/adapters.rkt` (the registry) +
`adapter-github.rkt` + `poll.rkt`; `POST /api/feeds/:id/poll`; `poll_seconds` on
a feed, and the job kind **`feed.poll`**.

```sh
raco test test/feed-poll-tests.rkt   # 14 cases, nine controls (one cannot bite — see below)
bash test/server-smoke.sh            # the slice-4 "feed:" block, 26 assertions
```

- **THE OWNER NAMED SIX SOURCES, NOT ONE**, which is why the REGISTRY is built
  here rather than after the fourth `cond` arm: GitHub issues, CERT advisories
  against pinned BOM dependencies, Kuma uptime alerts, Discord, Matrix and OTel.
  Five are "JSON over HTTP with a different item shape"; the sixth is a protocol
  (#133). `register-feed-adapter!` takes LAY‑7's ownership rule, a plugin
  contributes one under `x.<id>.<name>`, and **`FEED-KINDS` is DERIVED from the
  registry** — the `available` locales rule, so a kind this build cannot pull
  cannot be configured.
- **AN ADAPTER NEVER FETCHES AND NEVER WRITES.** It composes a request
  (`prepare`) and reads a response (`parse`), which is what makes every adapter
  testable with a byte string and no socket, and keeps the egress policy, both
  quota tiers, `can?`, the dedup rule and the cursor in `poll.rkt` — once, for
  every source anybody adds later.
- **`http.json` is PROBE-ONLY and polling it is a named refusal** (FEED‑15). A
  generic adapter would have to guess where the items are and which field is the
  identity; a wrong guess writes somebody else's data under an identity that is
  not theirs, and the dedup hash then makes it permanent. The message names the
  kinds that CAN be polled, because the operator is one field away.
- **`external-id` is `<owner>-<repo>-<number>`** (FEED‑16). The bare number
  collides the moment the URL is a search, and a collision writes two issues over
  one key — which the hash then reports as a document that changes every poll.
  GitHub's global `id` cannot collide and cannot be found by a person. Composed
  through `safe-id-part`, because a repository name is somebody else's string and
  it becomes part of a KEY.
- **The payload is the item's own JSON and the TITLE rides in the version's
  `filename`** (FEED‑17). `application/json` has no extractor, so without that a
  pulled item is invisible to search — and `0022-fold-documents` already settled
  that a document's title lives there.
- **THE STORED BYTES ARE SORTED, AND THE CONTROL FOR IT CANNOT BITE.**
  `canonical-json` sorts object keys recursively because the dedup hash must be
  stable ACROSS PROCESSES: an unstable rendering re-versions every item of every
  feed for ever and bills the team's storage for it. Racket's own `write-json`
  happens to sort in 9.3, so substituting `jsexpr->string` leaves all 14 cases
  passing — which is the reason the guarantee is stated in `adapters.rkt` rather
  than inherited, and the reason the test pins the sorted form as a LITERAL.
- **The cursor advances only over items that LANDED, and the window stays
  INCLUSIVE** (FEED‑19). Advancing to "now" loses anything that arrived while the
  pages were processed, and loses an item outright when its write was refused —
  which a storage quota will do. So `since` is asked inclusively, the newest item
  comes back, dedup absorbs it, and a crash mid-page costs a re-read, never a gap.
  Positive-controlled: advancing to `current-seconds` fails two cases.
- **An adapter DECLARES the fields its items write, and the poll adds them to the
  team's definitions** (FEED‑20). LAY‑4 refuses an undefined attribute key, so
  without this every item's attributes would be refused and dropping them
  silently would break slice 5's queue, which reads exactly those keys. Additive,
  **never overwriting a team's own label**, all keys namespaced `feed_*`, and over
  LAY‑4's forty-field cap it REFUSES BY NAME — before any request, so a poll that
  could not store cannot spend the fetch budget.
- **`poll_seconds` makes the feed own a `job_schedules` row of kind `feed.poll`,
  and `polling` is DERIVED from it** (FEED‑21). The kind and payload are
  platform-set, so the feed plane cannot schedule arbitrary work; clearing the
  field, or deactivating the feed, stops the thing that actually fires.
- **`feed.fetches` is charged PER REQUEST and BEFORE the request** (FEED‑9), and
  it is in `QUOTA-HOLD-DIMS`. Per request because the dimension protects the
  SOURCE's rate limit too; before, because metering only successes makes a failing
  feed free to hammer somebody's API.
- **`reason` separates "I cannot read this" from "I could not store it".** A
  parse failure is the source doing something unexpected; a refused write is the
  team's budget or a key somebody else owns, and the two have no remedy in
  common. Both are REPORTED in the summary, not raised: a feed is expected to
  fail sometimes and a failing poll must not fail the job that is only polling it.
  `exn:fail:feed-store` is what keeps them apart.
- **The response BODY is never stored.** FEED‑6 redacts the URL we send; an error
  page is the source's own words and a great many of them quote the request back,
  credential and all. The stored error is host, path and status.
- **A deleted pulled document is NOT re-created.** The `feed_items` row outlives
  the object as a tombstone, so deleting an item is an ordinary repository delete
  rather than something only deleting the feed could achieve.
- **`'null` IS TRUTHY IN RACKET**, and it bit again: `(hash-ref it 'pull_request #f)`
  on a fixture carrying JSON null marked every issue a pull request. Ask for the
  shape you need (`hash?`), not for truthiness.
- **GitHub refuses a request with no `User-Agent`** (403, which reads as a
  permission problem), and its default sort is `created DESC`, which cannot be
  walked with `since` — the adapter sends a UA and `sort=updated&direction=asc`.
  The issues endpoint returns PULL REQUESTS too; they are kept and marked
  `feed_type`, because a PR is a work item in #114's sense.
- **A route entry written without its closing paren**, for the fourth time. The
  error names a line 300 lines away; `raco`'s "indentation suggests a missing `)`"
  is the useful half.

## The four remaining feed adapters (FEED‑23…36, issue #193)

Built 29 Oct 2026, which **closes #193**. `domain/feeds/adapter-{cve,kuma,discord,alerts}.rkt`.
**No migration, no route, no permission, no environment variable** — #193's own
reading was right that each is a parser and a registry entry.

```sh
raco test test/feed-adapters-tests.rkt   # 20 cases, no database and no socket
bash test/server-smoke.sh                # the four kinds are configurable and pollable
```

- **OTel IS NOT AN ADAPTER, AND THAT IS THE FINDING** (FEED‑33). OTLP is a PUSH
  protocol — a collector opens a connection and POSTs at this instance — and a
  feed POLLS. It is the same category error #114 found with Matrix ("a protocol
  rather than a shape", which shipped as #133 in the notifying direction). What
  an operator running that stack actually has that is pollable is the thing that
  fires when something is wrong, so `alerts.alertmanager` reads Prometheus
  Alertmanager's `/api/v2/alerts` instead. Recorded rather than quietly
  substituted.
- **OSV CANNOT BE THE CVE SOURCE, and the reason is the adapter contract**
  (FEED‑26): its batch query is a **POST with a body**, and `prepare` answers a
  URL and headers. `fetch` already takes `#:method`/`#:body`, so the gap is the
  contract, not the transport — and widening one four adapters share for a source
  nobody has asked for is the wrong trade. The day a POST source is wanted,
  `prepare` grows a method and a body. `cve.nvd` reads NVD's CVE API 2.0.
- **ONE ADVISORY IS ONE ITEM, NOT ONE PER AFFECTED PACKAGE** (FEED‑24, #193's own
  open question). An advisory is what gets published, revised and withdrawn, so
  it is what has an identity; one item per package would write N documents that
  all change together on every revision and re-version all N. The packages ride
  in `feed_packages`, capped with the count of what was dropped so the attribute
  never lies by omission.
- **NVD'S WINDOW IS 120 DAYS, SO THE POLL WALKS FORWARD** (FEED‑25) — start at
  the cursor, end at the earlier of now and cursor+120d. Clamping the START would
  silently skip a year of advisories for a stale feed; refusing would leave it
  permanently broken. A year's backlog is three polls. A FIRST poll sends no
  window: what "everything" means is the operator's URL.
- **A KUMA ITEM IS A TRANSITION, NOT A HEARTBEAT** (FEED‑27). Kuma beats every 60
  seconds per monitor, so one item per beat is **14,400 documents a day** for ten
  monitors. The transition is computed from the list rather than read off Kuma's
  `important` flag, because the status-page projection is not documented to carry
  it and relying on it would make the adapter silently emit NOTHING on a version
  that trims it. The identity carries the instant (FEED‑28), so a transition is
  immutable and `feed_items` grows with outages rather than with time.
- **AN UNDATED KUMA BEAT IS DROPPED IN ONE PLACE, AND A TEST FOUND WHERE.** It
  cannot be ORDERED, and a transition is entirely about order — so giving it
  epoch 0 to keep the sort total silently makes it the first beat of every list,
  where the "first beat is never a transition" rule then discards it for the
  wrong reason. My refusal at the item was therefore unreachable; the filter
  belongs in `kuma-transitions`, which answers `(epoch . beat)` pairs so the
  instant is computed once for the identity, the title and the cursor.
- **A DISCORD SNOWFLAKE'S TOP 42 BITS ARE A MILLISECOND TIMESTAMP** (FEED‑30), so
  the epoch cursor converts EXACTLY rather than approximately — `after` is
  exclusive, so it goes back one second or a message in the same second as the
  last one stored is never asked for. **And the sort is deliberately left alone**
  (FEED‑31): GitHub needed `direction=asc` because its cursor filtered on a field
  the default sort did not use; here the cursor IS the id and `note-landed!`
  keeps the maximum, so a descending page advances it on its first element.
- **AN ALERTMANAGER ID IS `<fingerprint>-<startsAt>`** (FEED‑35), Kuma's lesson
  again: a fingerprint identifies the LABEL SET, so the same alert next month is
  a different incident and keying on it alone would store one over the other and
  report a document that changes whenever anything flaps. There is **no cursor at
  all** (FEED‑34) — it answers what is firing now. And the adapter sets
  `active=true&silenced=false&inhibited=false`, because the API's default
  includes all three and a bare endpoint would pull in exactly the alerts its
  operator has already acknowledged (FEED‑36).
- **`query-set` IS SHARED NOW**, hoisted out of the GitHub adapter when the second
  one wanted it. Four copies of "which query parameters are the platform's" is
  drift in the hardest place to see it: a copy that APPENDED instead of replacing
  would walk a window the operator chose and the cursor did not, which looks like
  a source re-sending the same items.
- **A CONTROL THAT DID NOT BITE FOUND AN ORDER-DEPENDENCE.** Substituting "the
  first non-empty severity wins" for the rank comparison changed nothing, because
  the scan ran in Racket's hash order over NVD's `metrics` and happened to reach
  `cvssMetricV31` before `cvssMetricV2`. `canonical-json`'s trap in a second
  place, and worse than cosmetic: the severity a trigger routes on could differ
  between two processes reading the same advisory. The keys are sorted now.
- **THE SHAPES ARE FROM PUBLISHED SCHEMAS AND ARE NOT VERIFIED AGAINST A LIVE
  SOURCE** in this build — a fixture written from the same documentation as the
  parser agrees with it by construction. What the 20 cases DO establish is every
  rule each adapter decides for itself. Stated rather than implied, as the
  LibreOffice branch and the SSE round trip are.
- **The smoke's pinned `pollable_kinds` list failed, and that is the gate
  working**: it pins the DERIVED set as a whole, so four new adapters had to be a
  deliberate edit rather than something the suite agreed with silently.

## Which KIND of document is this? (CLS‑1…12, issue #87 slice 1)

Built 23 Oct 2026. `domain/repo/classify.rkt` (the rules, the label set, the
model's refusals — pure of the repository) + `doc_classify` in `doc-tools.rkt`;
the `classify-and-extract` workflow in `plugins/doc-pipeline/`. No migration: the
answer lands in LAY‑4 object attributes and a derived document.

```sh
raco test test/classify-tests.rkt   # 12 cases, ten controls, all of which bite
bash test/doc-pipeline-smoke.sh     # the "== 5b." block, 26 assertions
```

- **THE BACKENDS ARE A CHAIN, NOT A CHOICE** (CLS‑1). `backends` is ordered and
  the first that answers wins; `rules` then `llm` by default, because rules cost
  nothing and answer the same way every time.
- **THE RULES BACKEND HAS NO REGEX** (CLS‑2), and the issue asked for one. A rule
  is operator-authored and runs against the text of a document the operator does
  not control, so a regexp there is a denial of service with the operator's own
  configuration as the weapon — catastrophic backtracking over a 200k-character
  extraction, on the upload path. Same call `fields.rkt` and `bind.rkt` both made.
  `doc_extract_fields`'s `pattern` is NOT a counter-example: that runs against the
  MODEL's reply, which this platform asked for and bounded. **Page count is absent
  for a different reason**: no extractor reports one.
- **A RULE MATCH IS THE CONFIDENCE** (CLS‑3) — 1.0, with the rule's position in
  the rationale. "Short-circuits when confident" has no degrees for a
  deterministic rule, and 0.85 would be a number nothing computed.
- **THE KEYS ARE `doc_type`, `doc_type_confidence`, `doc_type_source`** (CLS‑7),
  not the issue's `doc.type`: **a dot is not a legal LAY‑4 attribute key**
  (`^[a-z][a-z0-9_]{0,39}$`), and that vocabulary is shared with the funnel and
  every `?attr=` filter. The confidence is stored to **two decimals, fixed**
  (CLS‑8), because `?attr=` is an equality filter.
- **`repo-fields-declare!` IS THE ONE DECLARATION RULE NOW.** FEED‑20's additive
  write and its forty-field cap moved from `poll.rkt` into `repo.rkt`, because the
  classifier is its second asker and two copies of the cap arithmetic is
  `executor-can-run?`'s drift. Each caller keeps its own `#:subject`/`#:advice`.
- **A DOCUMENT THIS PLATFORM CANNOT READ IS STILL CLASSIFIABLE** (CLS‑9), which is
  why `text` is optional and why `classify-and-extract` classifies BEFORE calling
  `doc_text`. `doc_text` raises for a photograph or a scan — correctly — so a
  pipeline that reads first cannot reach the documents that most need routing. The
  first version of that workflow had `text` first and its own test found it.
- **A `choice` WITH NO `#:else` DOES NOT END THE RUN** — it falls through to the
  **next step in list order** (`step-next`). So the branch meant to end the run
  has to be the LAST step. Written anywhere else, a photograph went into the
  letter branch and failed with "cannot read mixed/c.jpg as image/jpeg", which
  reads as a broken extractor and is a control-flow mistake.
- **THERE IS NO `switch` STEP KIND, AND THERE MUST NOT BE.** `choice` chains into
  the issue's `switch(doc.type)`, and a new kind is a spec-version change (WF‑10
  refuses an unknown one, deliberately) for sugar over two lines.
- **`(in x y z)` NOW WORKS IN `define-workflow`.** `${input.x.y}` was always in
  the binding grammar and the macro could only spell one segment, so a workflow
  routing on a type had to take each schema as its own input. Additive; every
  existing `(in x)` is the empty-path case.
- **THE ATTRIBUTES GO FIRST, THE RECORD SECOND** (CLS‑11). Reversed, a refused
  attribute write leaves a document beside the source saying the type was decided
  when nothing recorded it — and "Processed by" renders it.
- **A RULES ANSWER BILLS NOTHING**, which the ledger's REQUEST count is what
  proves: `meter!` would record a model request that never happened. Assert
  `ai.requests`, not only `ai.tokens.total`, or an unconditional meter passes.
- **NOT BUILT AT THIS SLICE, by the issue's own numbering**: the embedding
  backend (req 2c — no embedding wire exists, and the backend refusal says so by
  name rather than reading as a typo), trigger conditions on metadata (req 3b),
  the low-confidence review hook (req 4), batch backfill (req 5) and the
  evaluation harness (req 6). Every one of those but req 2c is a section below.

## A person in the pipeline: the review hook (CLS‑13…18, issue #87 slice 2)

Built 24 Oct 2026 — #87's SECOND acceptance criterion. `doc_set_type` in
`doc-tools.rkt`, `(review …)` in `define-workflow`, and the
`classify-review-extract` workflow. No migration, no new route, no spec change:
the `review` step kind, the queue, the verdicts, four eyes and the decision chain
have all been there since LAY‑1.

```sh
raco test test/classify-review-tests.rkt test/flow-tests.rkt   # 10 + 23 cases, ten controls
bash test/doc-pipeline-smoke.sh                                 # the "== 5c." block, 36 assertions
```

- **THE THRESHOLD IS A `choice`, NOT A FLAG ON THE TOOL** (CLS‑13). Only a STEP
  can park a run — LAY‑1's mechanism is that a `review` step writes no job and
  the run stops being advanced — so a tool that wanted to "send this for review"
  would reach into the review subsystem from inside a tool call. `lt` plus a
  declared `number` input already spells "below a configurable confidence". The
  same answer `switch(doc.type)` got in slice 1.
- **`define-workflow` CAN SPELL A REVIEW NOW, AND COULD NOT FOR A YEAR**
  (CLS‑14). The step kind shipped with LAY‑1 and the macro had no form for it, so
  every workflow that parked on a person had to be hand-written JSON — which is
  why the review hook needed the authoring surface first. One keyword per verdict
  (`#:approve` required, as the validator requires it); **an ABSENT verdict ends
  the run**, which is the spec's own null branch, so there is no sentinel to
  spell; `#:end` on a review is REFUSED, because where it goes depends on the
  verdict. `#:checklist ([key "Label" [#:optional]] …)`, `required` defaulting to
  #t as the spec's reader does.
- **A PATTERN VARIABLE NAMED `title` MAKES `'title` EXPAND TO THE TITLE.** In a
  syntax template `'title` is `(quote title)` and `title` is the pattern
  variable, so the emitted hash had the title string as a KEY — "unknown field
  'Confirm the type'". It is `ttl:str` now; the file's existing `nm`/`desc`/`ms`
  were already following that rule and this is why.
- **A PERSON'S LABEL IS HELD TO THE SAME LABEL SET AS THE MODEL'S** (CLS‑15).
  CLS‑5 applied to a human: a checklist answer is a free string by LAY‑1's
  design, so "Invoice", "invoices" and a trailing space are each one keystroke
  away and each is a type no trigger and no `?attr=` filter will ever match. The
  refusal LISTS the types the run offered and says it will not guess. The run
  fails; the decision stands, because the decision was made and it is the
  recording that could not be.
- **AN APPROVAL RE‑RECORDS THE TYPE; A REJECTION WITHDRAWS IT** (CLS‑16).
  `doc_type_source` becomes `"review"` and the confidence `1.00`, because the
  attributes are where this platform says HOW a type was decided — leaving `llm`
  and `0.42` would make an approved document indistinguishable from one nobody
  looked at, and would offer it for review again on the next pass. An EMPTY label
  withdraws: CLS‑6 settled that there is no `doc_type` of `"unknown"`, LAY‑4
  clears an attribute by merging an empty value, and the record is still written
  so "who withdrew it and why" survives. The backend's own guess is the PREVIOUS
  VERSION of `<key>.classification.json` (CLS‑11's history).
- **ONE WRITE PATH, TWO ASKERS.** `record-type!` holds the attributes-then-record
  order for both tools; two copies of a rule is `executor-can-run?`'s drift, the
  argument `repo-fields-declare!` made one line below it. `doc_set_type` is still
  its own TOOL (CLS‑17): "what kind is this" needs a backend, a budget and
  `chat:use`, "record what was decided" needs none of them and must work on a
  team with no model.
- **TWO ROUTING CHAINS, BECAUSE THE BINDING GRAMMAR HAS NO COALESCE** (CLS‑18).
  A revision CHANGES the label, so afterwards the type is in the correcting
  step's output and not the classifier's, and WF‑2 has no default and no
  arithmetic by design. `classify-review-extract` carries one `choice` chain per
  source and SHARES the extraction steps, so the duplication is one step per type
  rather than a second pipeline. On the confident path the second chain's
  predicates compare a string with `'null`, which is false — `eq` tolerates it
  where `lt` would raise — which is why chain one may hand off to chain two
  instead of needing a terminal step.
- **FOUR EYES IS OFF IN THE SHIPPED WORKFLOW, and that is LAY‑3 working.** The
  subject is model-produced, so it has no human author — LAY‑3's NULL-author
  case, anyone with `reviews:decide` may decide it. `#:four-eyes` would name the
  run's initiator as author and then refuse them, so on a team of one the run
  could never finish.
- **`classify-and-extract` IS LEFT ALONE.** Adding an input to a published spec
  is a breaking change — the engine requires every declared input — so the review
  hook is a THIRD workflow rather than a fifth input on the second.
- **`${principal.timezone}` WAS A BINDING NOTHING COULD USE** (found here, fixed
  here). #137 put it in `make-context`, in `bind.rkt`'s header and in these notes
  and NOT in `valid-ref?`, so the one documented way to reach a person's clock
  was rejected at publish time and the macro had no spelling for it. #113's shape
  in the binding grammar. `(timezone)` is the macro's form.
- **The resumed step binds `review_id` now**, so a step after a review can name
  the decision it is acting on — which is what ties an assertion about a document
  to the reviews chain (LAY‑11) without a second mechanism.
- **`assert` IN A SMOKE IS A GREP, SO "equals empty" FAILS AGAINST A CORRECT
  SERVER.** `grep -qF -- ""` over a one-line body matches nothing. Assert the
  ABSENCE of the key with `refute` instead — and assert the document still came
  back, or the refute passes for a failed request.
- **`list-jobs` takes no `#:status`** (`(conn team #:limit)`); filter in Racket.
- **NOT BUILT AT THIS SLICE, by the issue's own numbering**: the embedding
  backend (req 2c) — trigger conditions on metadata (req 3b), the batch backfill
  (req 5) and the evaluation harness (req 6) are the three sections below. Both
  ACCEPTANCE CRITERIA are met as of this slice.

## A trigger on the TYPE, not the prefix (CLS‑19…23, issue #87 req 3b)

Built 24 Oct 2026. `match_attrs` on a trigger (migration `0060-trigger-attrs`)
plus a SECOND firing seam. This is the half of requirement 3 that makes slices 1
and 2 actionable: `triggers.rkt` opened by complaining that matching was a key
prefix and a content type only, and that is now untrue.

```sh
raco test test/doc-triggers-tests.rkt   # 8 cases, seven controls
bash test/doc-pipeline-smoke.sh         # the "== 6b." block, 14 assertions
```

- **A METADATA CONDITION CANNOT BE EVALUATED WHEN A DOCUMENT ARRIVES** (CLS‑20),
  and that is the whole reason this is a slice rather than four lines. At
  `repo-put!` the document has just landed and nothing has classified it, so a
  trigger watching `doc_type` would wait for ever on the one seam the subsystem
  had. `repo-set-attributes!` is the **only** place in the tree where object
  metadata changes, so it is the only place that needs the hook —
  `set-attrs-hook!` in repo.rkt, beside the put and delete ones, and like the put
  hook it never fails the write.
- **EQUALITY ONLY, at most ten keys** (CLS‑19), the `?attr=` vocabulary. A
  condition is operator-authored and runs on the write path of every document the
  team stores — the argument that froze the funnel's validation vocabulary and
  the binding sublanguage. A non-string or empty value is **refused**, because
  LAY‑4 values are strings and either is a condition that can never hold; a
  trigger that silently never fires is the hardest thing on this surface to
  diagnose. Keys go through LAY‑4's own **`field-key?`, now exported** for this
  second asker, so the issue's own `doc.type` is refused for CLS‑7's reason
  rather than accepted and never matched.
- **AN ABSENT ATTRIBUTE NEVER MATCHES** (CLS‑22). That is what makes `doc_type`
  usable before anything has classified a document: at upload the condition is
  simply false and the trigger waits.
- **A TRIGGER WAKES FOR THE ATTRIBUTES IT NAMES, AND ONLY WHEN THEY MOVE**
  (CLS‑23). `repo-set-attributes!` reports the keys it actually MOVED, not the
  keys it was handed, so a write that changes nothing fires nothing. This is the
  compatibility guarantee — a trigger with no `match_attrs` is untouched by the
  new seam, or every existing deployment would start firing on metadata edits —
  and the rule that stops an edit to `project` waking a trigger watching
  `doc_type`.
- **EXACTLY-ONCE PER (TRIGGER, VERSION) IS UNCHANGED, AND IS WHAT BOUNDS THE
  LOOP** (CLS‑21). A workflow that re-records the type on the document that
  started it writes attributes, reaches the seam, and finds the fire row already
  claimed. Nothing new was needed, which is the argument for having put the
  idempotency key on the version in the first place.
- **A TRIGGER IS NOT A BACKFILL.** Creating one does not fire it on documents
  that already match; req 5 is the backfill and is unbuilt. The honest reading of
  a fire is "this document BECAME an invoice", not "this document is one".
- **I WROTE TWO GUARDS WHERE ONE SUFFICED, AND THE CONTROL SHOWED ME.**
  `(positive? (hash-count want))` beside the changed-keys test is strictly
  redundant — an empty `want` cannot contain any changed key — and inverting it
  changed no test at all. #110 r1's rule: a guard duplicating the next one is how
  a reader comes to believe the next one is missing.
- **ONCE A TRIGGER HAS FIRED ON A VERSION, EXACTLY-ONCE HIDES EVERY LATER MISTAKE
  ABOUT WHEN IT WOULD HAVE FIRED.** Three of the first eight controls did not
  bite for that reason. A case that tests the seam's own conditions has to use a
  trigger created AFTER the document already matches — the one state in which
  nothing else is deciding.
## The backlog: a classification backfill (CLS‑24…28, issue #87 req 5)

Built 24 Oct 2026. One tool (`doc_list_unclassified` in `doc-tools.rkt`), one
`repo.rkt` helper (`repo-count`) and one spec (`classify-backfill` in
`plugins/doc-pipeline/`). No migration, no route, no engine change.

```sh
raco test test/classify-backfill-tests.rkt   # 7 cases, eight controls
bash test/doc-pipeline-smoke.sh              # the "== 5d." block, 18 assertions
```

- **A BACKFILL IS A WORKFLOW, NOT A MODE OF THE TOOL** (CLS‑24). The requirement
  says "batch mode"; a `batch: true` flag on `doc_classify` would be one tool
  call doing unbounded work — no per-document retry, no cancel granularity, no
  quota admission between documents, and a step output that is a list of N
  results nothing can route on. `map` has been the fan-out primitive since slice
  46 and `doc-indexer`'s `index-documents` is this spec with one tool swapped.
- **"UNCLASSIFIED" IS THE ABSENCE OF `doc_type`** (CLS‑25) — the marker is the
  thing the backfill itself writes, so a re-run is free, nothing has to be kept
  in step with anything, and no migration was needed. Unlike the indexer's
  version-keyed `repo_text` row, a RE-UPLOAD does not make a document eligible
  again: the assertion is about the document, not about a set of bytes.
- **A DOCUMENT ANOTHER RUN DERIVED IS NEVER LISTED** (CLS‑26), or the next batch
  is the `<key>.classification.json` records the last one wrote — which have no
  type of their own, so it would never converge. The test is the
  `repo_derivations` row, not a key suffix: the extracted JSON, the forms and the
  translations are all somebody's output and a suffix list would have to track
  seven tools.
- **THE SCAN KEEPS PAGING PAST A PAGE THAT YIELDED NOTHING, AND `repo-count` IS
  WHY THAT TERMINATES HONESTLY** (CLS‑27). `repo-list` applies `can?` per row
  AFTER the SQL `LIMIT`, and the batch also skips what is already classified, so
  a page can contribute zero ids while hundreds of documents wait behind it — and
  "this page was short" cannot tell that from the last page. The documents such a
  lister never reaches are exactly the ones behind a colleague's private folder.
  `repo-count` is the same window WITHOUT the filter; it is a count and no
  identity, within one team, behind `files:read`, and it says so where it is
  defined. Two controls, one per filter.
- **`truncated` REPORTS BOTH WAYS OF STOPPING** — more window, or a page that
  found more than a batch. Reporting only the first tells an operator whose last
  page held thirty documents and whose batch kept twenty-five that they are
  finished. It is not a count of what remains: that means scanning the whole team
  under `can?`, which is the work itself (FLEET‑2's `unclaimable`).
- **A BATCH IS 25 WHERE THE INDEXER'S IS 40, AND THE DIFFERENCE IS THE MODEL.**
  Every document here may be a model request against a 200/day `ai.requests`
  default, so 40 would make five runs exhaust a team's day. `backends` is an
  input for the same reason: `["rules"]` is free and deterministic and is how a
  real backlog is drained; a document no rule describes is then refused BY NAME
  on that one document while every other document still lands.
- **THERE IS NO `force`** (CLS‑28), and it is the obvious next flag. The absence
  of `doc_type` is the only progress marker there is, so a forced run has nothing
  to advance through and its second run re-does its own first batch for ever. The
  way to reclassify after changing the label set is to CLEAR the type (LAY‑4
  clears by merging an empty value), which makes exactly those documents eligible
  again. Pinned over HTTP as well as in the unit suite.
- **`ai.requests` COUNTS SCHEDULER JOBS AT THE JOB TIER AND MODEL CALLS AT THE
  TOOL TIER**, and it cost an assertion here. main.rkt's one biller records one
  `ai.requests` per job whatever the job did, so a five-step run moves it by five
  with no model involved; only the tools' own `meter!` counts a model call. So
  CLS‑1's "a rules answer bills nothing, and the REQUEST count is what proves it"
  holds where `classify-tests.rkt` asserts it — at the tool level — and NOT over
  HTTP through the engine, where the smoke asserts tokens instead. Not changed:
  the meaning would change every team's metering, and the ambiguity is what is
  wrong rather than either number.
- **LAY‑4 REFUSES AN UNDEFINED ATTRIBUTE KEY, so a test that seeds `doc_type` by
  hand must declare the fields first** — `repo-fields-declare!`, as
  `record-type!` does. Without it the writes are refused, `repo-set-attributes!`
  answers a STRING rather than raising, and the case passes for the wrong reason.
  It also returns the field list on success, so the check is `(string? …)`, never
  `check-false`.
- **A test helper defined BELOW its first use** cost a run here too, for the
  second time in these notes.
- Still not built, by the issue's own numbering: the embedding nearest-label
  backend (**req 2c** — no embedding wire, store or meter exists, so it is its own
  issue). The **evaluation harness (req 6)** is the section below.

## The calibration: the chunk size is not the lever, the MODEL is (CHUNK‑10, #189 step 3)

Measured 30 Oct 2026, which **closes #189**. The harness is
`test/calibrate-retrieval.rkt` (not a suite, not named `*-tests.rkt` — it needs a
live embedder and takes minutes) and the question set is
`test/calibration-questions.json`: **28 questions, each asked in BOTH
languages**, scored at FILE level against a SET of acceptable files.

```sh
TMACH_EMBED_URL=… TMACH_EMBED_MODEL=bge-m3 racket test/calibrate-retrieval.rkt
TMACH_EMBED_URL=… TMACH_EMBED_MODEL=…     racket test/calibrate-retrieval.rkt --sizes 1024 --overlaps 0.15
```

- **THE TWO CONSTANTS DO NOT MOVE, AND THAT IS THE RESULT.** Over 384→2,048
  characters at 0/15/30% overlap — eighteen cells against the real
  `nomic-embed-text` and this project's own documentation — English recall@3 moved
  **82–93%** and Japanese **37–59%**. One question is 3.6 points, so almost the
  whole spread is noise and **no cell is preferred**. The word *provisional* is
  gone from `chunk.rkt`: they are measured now, and the measurement says the
  parameter is not the lever. What separates the cells is COST (160 embedding
  requests at 384, 102 at 2,048).
- **CHUNK‑2's HYPOTHESIS IS NOT SUPPORTED, and that is worth knowing because the
  reasoning was sound.** It argued a 1,024-char Japanese chunk carries ~4× the
  tokens the English-derived default intends, so Japanese would want a smaller
  size. At **384** — about the English-equivalent of 1,536 — Japanese recall@3 is
  **59%** against English's **86%** in the same cell. Shrinking the chunk does not
  close the gap, so the gap was never the chunk's.
- **SWAPPING THE MODEL DOUBLES JAPANESE RECALL.** One cell, same questions, same
  corpus, only `TMACH_EMBED_MODEL` changed: `bge-m3` takes English recall@3 from
  82% → **93%** and Japanese from 41% → **81%**. The costs are real and are why
  it is a recommendation in `docs/ops/configuration.md` rather than a default
  change: the same ingest is **49s against 19s**, and 1,024 dimensions against
  768 makes the corpus a third larger. **Decide before ingesting** — changing it
  afterwards re-embeds everything (EMB‑8).
- **WHAT THE RUN DID NOT SETTLE, said plainly.** `HELP-SCORE-FLOOR` was set from
  nomic's score distribution and this run recorded recall rather than scores, so
  it is unchanged and still model-dependent. **#163's `EMBED-MARGIN-SCALE` is NOT
  closed by it** — that is the margin between LABEL similarities in
  `doc_classify`'s `embed` backend, expected to be the same sitting and it is not
  the same measurement.
- **The figures are for comparing cells, not for quoting.** 28 questions, written
  by the person who wrote most of the documentation, with the Japanese forms
  translated from the English ones — which is what makes the two languages
  comparable and also means they may not use the words the machine-assisted `ja`
  book chose.
- **Building the measurement was worth more than one of its numbers**: the dry run
  found HELP‑15 below, and `--sizes`/`--overlaps` exists because a model
  comparison wants one cell per model rather than eighteen, which would confound
  the model with the chunking.

## A chunk the embedder cannot place (HELP‑15, found by #189's calibration)

- **AN INGEST WALKS NINETY-TWO FILES IN ONE COMMAND, SO ONE ODD CHUNK USED TO
  STOP ALL OF THEM.** `help-replace-doc!` refuses a vector with no direction
  (VEC‑22, correctly), and `repo_embed_chunks` is the shape where that is fine:
  one document is one STEP, so failing the step IS the retry. A CLI has no step.
  `helpindex.rkt` filters before the store now — the store stays strict — and
  names what was lost **per file**, because "three chunks were dropped" is not
  something an operator can act on and which file is. The ordinals stay dense
  (CHUNK‑5).
- **FOUND BY A DRY RUN OF THE CALIBRATION HARNESS, AND THE FIX WAS UNTESTED BY
  IT.** A Japanese chunk containing no ASCII embedded to zeros under the scripted
  embedder and killed the sweep after the English half of that cell had been
  computed and thrown away. At a different chunk size the offending boundary does
  not recur, so the re-run went green with the new code and nothing had exercised
  the branch — it has its own case, with an embedder that refuses one chunk by
  content.

## Streamed capture: an upload assembled from chunks (STG‑1…6, issue #192 slice 2)

Built 30 Oct 2026, which **closes #192**. `domain/repo/staging.rkt` (extracted
from the S3 listener), `server/api/staged.rkt`, five routes. **No migration.**

```sh
raco test test/staging-tests.rkt test/upload-reap-tests.rkt   # 19 cases, 14 controls
bash test/s3-smoke.sh        # THE proof the extraction preserved behaviour (real aws CLI)
bash test/server-smoke.sh    # the "streamed capture" block, 19 assertions
```

- **THE PROTOCOL ALREADY EXISTED AND WAS REACHABLE ONLY THROUGH SigV4.**
  `repo_uploads`/`repo_upload_parts` have taken numbered parts since slice 52,
  each its own content-addressed blob, assembled at Complete through
  `input-port-append` into the same `repo-put!` a single-shot PUT uses, charged
  on arrival and refunded in one place (S3‑8), reaped on the newest part's clock
  (S3‑7). So #192 requirement 3 is **three routes and no new storage** (STG‑1).
- **THE TABLE OPERATIONS MOVED AND THE LISTENER DELEGATES** — the move
  `release-blob!` already made in that same file, for the reason it records
  there. **`s3-smoke.sh` passing unchanged with the real `aws` CLI is what says
  the extraction was behaviour-preserving**, which is #110 r7's
  characterisation argument: the tests existed before the change.
- **AND THE REAPER MOVED WITH THE TABLES.** `reap-uploads!` lived in a listener
  that is **off by default**; the sweep always rode the pool's reaper seam
  instead (S3‑7's own decision), and now that a second surface stages uploads
  with that listener possibly never instantiated, the sweep lives where the rows
  do. `server/main.rkt` and the test name the new module directly rather than a
  re-export — #110 r3's `SOURCES` lesson.
- **`/api/uploads`, NOT `/api/voice-notes`** (STG‑3). The chunking has nothing to
  do with audio: it is "a thing being recorded or produced while it is uploaded",
  equally a long export or a database dump. Naming it for voice notes would be a
  second upload API the first time anybody wanted one for something else.
- **NO MINIMUM PART SIZE, AND S3's 5 MiB FLOOR IS NOT INHERITED** (STG‑2) — a
  60-second chunk of 16 kbps opus is ~120 KB, so a floor would make the obvious
  client impossible. What needed bounding is the **count**: `max-upload-bytes`
  caps one part and nothing capped their number, and ten thousand 1-byte parts is
  a cheap way to make Complete chain ten thousand ports. 10,000 is AWS's own
  limit, so it is a number a client author has read. A REPLACEMENT is exempt, or
  a client at the ceiling can no longer recover a chunk.
- **THE PART NUMBER IS IN THE PATH** (STG‑5). An append-only `POST .../parts` is
  simpler and wrong for the one failure this exists to survive: with an implied
  position a retry either duplicates the chunk or is indistinguishable from the
  next one. `GET /api/uploads/:id` is the resume read that makes numbering
  usable.
- **THE CLIENT DOES NOT NAME THE ORDER** (STG‑6), where S3 must let it: there
  parts arrive concurrently from parallel workers and only the client knows which
  byte range each was. A streamed capture has ONE writer in time order.
- **THE PERMISSION GATE FLAGGED ALL FIVE ROUTES, AND THE ANSWER WAS NOT TO
  RELABEL THEM.** It refuses a `files:*` route with an `:id` at ROLE scope
  because a grant would stop admitting — and that id is an UPLOAD id, which no
  grant reaches. The only check is the role, **which is the same check
  `repo-put!` makes on its FIRST LINE**, so a staged write and a single-shot PUT
  admit exactly the same callers (asserted against both functions). Exempt BY
  NAME, the shape that file already uses for the prefix delete.
- **STG‑4's key check moved into the module because a control did not bite**, and
  that also fixed the S3 listener: its Initiate did not validate either, so `aws`
  could begin a multipart upload to a key that could never be completed.
- **Two of the three no-bite controls were TEST gaps**, which is the useful half.
  A refused part's released blob is invisible to the quota figure — the charge
  happens after the admission check, so removing the release leaves the number
  right and the bytes leaked, and #122's sweep would never collect them because a
  part is not in `repo_blob_staging`. The case checks the store by digest now.
- **The one control that CANNOT bite is the default ascending sort**: removing it
  fails nothing, with three parts and again with twelve scrambled ones, because
  Racket's `hash-keys` on small integer keys comes back ascending for a hash that
  size. VEC‑13's unpinnable pin, third appearance. The EXPLICIT order is pinned
  and does bite.
- **A completed upload fires the put hook**, because `staging-complete!` writes
  THROUGH `repo-put!` rather than around it — which is what makes a finished
  recording reach `transcribe-documents`' trigger. Asserted, not assumed.

## Voice notes: the third model seam (VOICE‑1…14, issue #192 slice 1)

Built 30 Oct 2026. `transcribe-exchange` in `domain/ai/executor.rkt`,
`domain/repo/{voice,voice-tools}.rkt`, `ai.transcriptions.total`, and the
**Transcribe Voice Notes** workflow. **No migration and no new route.** Design:
`docs/design/voice-notes.md`, which also specifies slice 2 (the streamed capture
API).

```sh
export TMACH_TRANSCRIBE_URL=http://127.0.0.1:8080/v1/audio/transcriptions
export TMACH_TRANSCRIBE_MODEL=whisper-large-v3
raco test test/voice-tests.rkt      # 13 cases, no endpoint
bash test/doc-pipeline-smoke.sh     # §9 — the ONLY end-to-end multipart path
```

- **TWO OF #192's FOUR REQUIREMENTS WERE ALREADY BUILT**, which is the finding
  and why the slice is small. Uploading an offline voice note is
  `PUT /api/repo/<key>` with an `audio/*` type — the repository takes any format
  in and `web-kit/http1` moves it (VOICE‑8). And "a pipeline to converse with
  data" needed NOTHING: once the transcript is in `repo_text` it is read by
  keyword search, the knowledge graph, `?semantic=1`/`repo_retrieve` AND
  `doc_extract_fields` — four existing readers, not a new pipeline. That is the
  whole argument for VOICE‑9, the transcript going in `repo_text` rather than
  into a derived `<key>.transcript.txt`: a derived document would double the
  storage, give search two hits for one recording, and none of those four would
  read it without being told to.
- **IT IS A TOOL, NOT AN EXTRACTOR, AND THE REASON IS METERING** (VOICE‑10).
  LAY‑7's registry is the obvious home — register `audio/mpeg` and a recording
  becomes searchable through the indexing workflow nobody has to change — but an
  extractor's contract is `(port content-type) -> (values text reason)`, with no
  connection and no principal, and a transcription is a model request against
  somebody's budget. `chunkstore.rkt` takes its vectors as an argument for
  exactly this reason.
- **ITS OWN ENDPOINT AND MODEL NAME** (VOICE‑1), EMB‑1 a third time: a
  transcription model is `whisper-large-v3`, never a chat model and never an
  embedding one. **The body is `multipart/form-data`** (VOICE‑2), the one thing
  this seam does not share with the other two — so `http-post-json` is now a thin
  wrapper over `http-post-data` and only the encoding differs. A second copy of
  the open/deadline/dynamic-wind/retry shape would reintroduce the descriptor
  leak `llm.rkt`'s header was written about, for the request kind carrying the
  LARGEST body.
- **WHAT IS LOGGED IS THE FILENAME AND THE BYTE COUNT** (VOICE‑3). `messages` are
  digested (RED‑18) and audio is not a message: a digest of 40 MB of it is an
  HMAC nobody can reproduce or compare, which is the opposite of what a digest is
  for. The transcript stays out too — it is content, and the row is the record
  that a request was made.
- **`ai.transcriptions.total`, COUNTING RECORDINGS** (VOICE‑11). A transcription
  returns **no tokens at all**, so `ai.tokens.total` could not measure it; and
  seconds of audio is worse, because the duration is known only when the endpoint
  reports it, so that dimension would read 0 for every server answering plain
  `json`. No default limit, in `QUOTA-HOLD-DIMS`.
- **TRANSCRIBE FIRST, THEN INDEX, THEN EMBED** — the opposite of the order the
  other two have between themselves, because a recording has NO text until this
  has run. A third workflow for VEC‑24's reason: a step that errors fails the
  run, and `doc_transcribe` refuses without an endpoint that is unset on every
  instance today.
- **`pregexp` HAS NO `\r` OR `\n` ESCAPE, AND IT FAILS AT MODULE
  INSTANTIATION.** `test/mock-llm.rkt`'s multipart reader written with
  `"\\r?\\n"` raises `illegal alphabetic escape` when the pattern compiles — at
  module level, so **the mock server never started**, and what that looked like
  was `connection refused` plus 30 failing assertions across four sections of
  `doc-pipeline-smoke.sh` with nothing to do with voice notes (a knowledge-graph
  block reporting `unextracted: 34` among them). `raco make` stayed green: the
  project's own recorded shape for a module that compiles and will not load. Use
  real CR/LF characters.
- **AND THE PLUGIN BYTECODE WAS STALE, the same lesson from the other side.**
  Changing `executor.rkt`'s exports left `plugins/feeds/compiled/*.zo` linking a
  `run-chat` that no longer existed, so feeds failed to load and nine assertions
  failed naming it. `raco make server/main.rkt` never reaches a
  `dynamic-require`d plugin.
- **Two controls cannot bite and are stated rather than papered over**: the
  boundary collision check (64 random bits, so no fixture can contain one —
  VEC‑13's unpinnable pin) and the fields-before-file ORDER (the fields' presence,
  the file's own headers and the closing delimiter are each controlled and each
  bite; the order is not independently falsifiable by a string patch).
- **No spans, deliberately.** A transcript has positions — every segment carries
  a time — and LAY‑5's span is a page and a bbox, which a renderer DRAWS. A time
  range is not a region, and putting one in `bbox` would make
  `?at=` answer with coordinates something would try to draw on a page that does
  not exist. "Jump to where this was said" is LAY‑5 gaining an optional time
  range, which is its own decision.

## Text to speech, and a device that runs its own conversation (VAG‑19…25)

Built 8 Dec 2026. `speak-exchange` in `domain/ai/executor.rkt` (the fourth model
seam); `ai.speech.total`; the `diana` plugin (`plugins/diana/`), which serves
DianaCardputer, an ESP32 voice assistant, in place of a hosted model. **No
migration and no new permission.**

```sh
raco test test/diana-plugin-tests.rkt                    # the WAV framing, the tool and Gemini translation
scripts/stage-voice.sh start                             # engines + TMach, speech pointed at Kokoro
python3 -I refimpl/racketmaximus/test/diana-smoke.py ~/tmach-stage   # every route, a real model
```

- **`TMACH_SPEECH_URL` / `_MODEL` / `_VOICE` / `_KEY`**, OpenAI's
  `/v1/audio/speech`. It asks for WAV, because the header is the only place the
  sample rate is stated (Kokoro 24 kHz, a Piper voice its own), and refuses a
  200 that is not RIFF. `http-post-data` takes `#:raw? #t` for it, so there is
  still one transport. Metered by characters (`ai.speech.total`) plus one
  `ai.requests`; logged as operation `speak` with the text digested and the
  audio not logged.
- **The device runs the conversation, so it is not `/api/agent`.** Most of its
  24 tools act on the device (IR, AC, music, timers, WiFi, memory). A turn
  carries the device's tool list in, and the model's tool calls go back out for
  the device to run; the results come in on the next turn. Gemini's
  `functionDeclarations` with upper-case types are accepted as sent.
- **Two wires.** `/turn`, `/speak`, `/transcribe` are plain JSON. `/gemini/*`
  answers in Gemini's own request and reply shapes, because the firmware keeps
  its history in that shape: the device changes where it connects, not what it
  says. The device takes its transcript from a `>> what was said` line at the
  head of a voice reply; the plugin writes that line from its own transcription
  and drops one the model wrote.
- **A recording is kept by default** as a private voice note under
  `voice/diana/`, transcribed through the same handler as `doc_transcribe`
  (exported as `transcribe-object!`), so it is searchable like any other.
  `keep_audio: false` keeps nothing; a wake-phrase check is never kept.
- **A plugin route answers JSON only**, so audio travels as base64 both ways.
  The device already streams base64 in and out without holding it in memory.
- **A misconfigured seam is turned into a 400 in the plugin** (`as-refusal`):
  `exn:fail:misconfigured` would otherwise be a plugin route's 500.
- **`content->text` answers two values** (text, problem). Taking one is a
  result arity mismatch, which is what the first smoke run found as a 500.
- **Racket's regexps do not allow `\p{L}` inside a bracketed class.** The wake
  phrase is normalized character by character instead, which also keeps
  Japanese letters.
- **`scripts/check-config-reference.sh` reads `scripts/` too**, so any
  `TMACH_*` name in a script must be a documented operator variable. The stage
  script's own settings are `STAGE_*` for that reason; #333 shipped two
  `TMACH_*` ones and turned main red.
- **A cold first turn is the model, not the network** (VAG‑23). Measured with
  Diana's 1,930-token prompt: a model call is 2.9 s cold and 0.6 s warm, and
  ollama unloads after five idle minutes. `POST /api/x/diana/warm` has it read
  the device's prompt and tools ahead of the turn; the stage loads the model at
  start. **ollama's OpenAI endpoint ignores `keep_alive`** (tested), so only
  `OLLAMA_KEEP_ALIVE` on the server keeps it loaded, and the stage only says so.
- **The warm request and the turns must send the same system prompt and tools**,
  or the cached prefix does not match and the warm-up buys nothing.
- **A local model copies the device's markers into its words** (VAG‑24):
  `tidy-reply` strips them. A format note in the prompt was measured and did not
  help. Which model answers Diana is open (VAG‑25): 7b is fast and often answers
  in the wrong language; 14b is right in English and about 1 s slower.

## A browser tab as a worker, and the bench (VAG‑17, Dec 2026)

`plugins/browser-worker/`: a PUBLIC page at `/beta/bundle/browser-worker/` and
nothing on the server side. **No migration, no route, no permission.**

```sh
raco test test/plugin-csp-tests.rkt        # the models policy, and which plugin may use it
python3 -I test/calibrate-accuracy.py --chat-url … --chat-model …   # the same set, on a server
```

- **The page runs Diana-ai-core's three workers** (WebLLM, Whisper base through
  transformers.js, Kokoro through kokoro-js), loaded from jsDelivr, weights from
  Hugging Face. Bench scores the device on `landing/bench-set.json`; Worker
  claims `infer.chat` over the ordinary wire with a pasted token held in memory.
- **`"csp": "models"` is the third page policy** (`surface/csp.rkt`): strict,
  plus `'wasm-unsafe-eval'`, `worker-src blob:`, and the hosts in `MODEL-HOSTS`.
  A manifest names the MODE, never a host; `plugin-csp-tests.rkt` pins which
  shipped plugin uses it.
- **One model is in memory at a time** (0.2.0): `loadSpeech`/`loadChat` END the
  other workers, because a worker gives its GPU memory back only then. The
  speech test speaks every sentence before it loads the judge.
- **Kokoro's fp16 and q4f16 weights load on WebGPU and speak nonsense** (256%
  and 357% round-trip error, no exception). Score a weight before offering it.
- **A `models` page is cross-origin isolated** (`bundle-headers`), which is what
  gives WebAssembly threads. The headers go on every bundle file, because an
  isolated page refuses a worker script without them.
- **A speech worker takes its library through `import()`, never a static import**:
  in an isolated page Safari refuses these two libraries as static imports of a
  worker, with an `error` event and no message. Chrome loads either, so test a
  header change in Safari too. `plugin-csp-tests.rkt` pins it.
- **`waitForFunction` is refused here too** (no `'unsafe-eval'`): poll with
  `evaluate`.
- **The scoring rules are written twice**, in `score.js` and in
  `test/calibrate-accuracy.py`; the set's `rules` block is what both follow, and
  a change to either bumps the set's version.
- **The docs CLI's plugin projection dropped `csp`**, so `plugins.md` said
  `strict` for every plugin until a plugin asked for something else. Carry a new
  plugin field through that projection, or its column renders the default.
- **Speech jobs are not remote kinds yet**, so a browser worker serves chat only.

## Asking Diana about a corpus, signed in or in public (VAG‑26…30)

`POST /api/x/diana/ask` answers a spoken or typed question from one corpus of
the team's documents, and `plugins/public-diana` publishes one corpus to
strangers. Pages: `/api/x/diana/bundle/` (opened from the console) and
`/beta/bundle/public-diana/?c=<slug>`. Decisions VAG‑26…30.

```sh
python3 -I scripts/load-corpus.py --token-file ~/tmach-stage/token \
  --dir refimpl/racketmaximus/examples/corpora/pickleball --prefix pickleball/ --raise-budget
raco test test/chunksearch-tests.rkt test/diana-plugin-tests.rkt test/public-diana-tests.rkt
python3 -I refimpl/racketmaximus/test/diana-smoke.py ~/tmach-stage   # /ask and the public door
```

- **A corpus is a key prefix, and the scope is the caller's.** `passages-for`
  and `chunks-nearest` take `#:prefix`, applied in SQL through PATH‑9's one
  escaping rule; `can?` per document is unchanged. Needs `TMACH_EMBED_URL`
  (the stage defaults to bge-m3 on ollama).
- **The public door runs as the publisher**, with the row's prefix, never a
  private document, and only while the publisher is an active member. One
  refusal for unpublished, paused and publisher-gone. Questions spend the
  publishing team's budgets, behind per-address and per-corpus throttles.
- **A plugin handler gets `client_ip`** (`client-ip-of`). Do not read
  `X-Forwarded-For` in a plugin: it is whatever the caller wrote.
- **A plugin id may not be a prefix of another's**: `diana-public` was refused
  at load because `x_diana_` would cover its tables. Hence `public-diana`.
- **The page's script is shared**: `plugins/diana/landing/voice.js` and
  `voice.css`, loaded by both pages, because the public page cannot read the
  authenticated bundle. It sends a 16 kHz WAV it builds from raw samples.
- **Whisper answers silence with "Thank you."**, which would then be asked of
  the corpus. The page does not send a recording whose loudest 100 ms is below
  speech level.
- **Chromium's `--use-file-for-fake-audio-capture` delivered silence here**
  (headless and headed, 22 and 48 kHz); the built-in tone worked. A browser
  check replaces `getUserMedia` with a stream playing the WAV instead
  (`page.addInitScript`), which exercises the page's own capture code.
- **`label { display: flex }` beats the `hidden` attribute**; the stylesheet
  carries `[hidden] { display: none !important; }`.
- **The signed-in page walks the knowledge graph** (VAG‑31…34,
  `plugins/diana/graph.rkt`): an answer carries `graph` and the page sends
  `focus` back. The server picks the focus (pinned, named, kept, then the
  answer's); the model never chooses it. The focus entity's relations go to the
  model as numbered passages keyed by the document that states them, corpus
  prefix only. Japanese focus, Japanese facts: English predicates beside
  Japanese passages made qwen2.5:7b answer in Chinese.
- **Navigation is spoken commands answered from the graph** (VAG‑35,
  `graph-command`): back, widen, narrow and "what is X connected to", by phrase
  and with no model call. Back and the hop commands must be short; a long
  sentence is a question. The fold drops Latin accents (U+0300–036F) only:
  dropping every combining mark turns プ into フ.
- **The folder is a drop-down** (VAG‑36, `GET /api/x/diana/corpora`): folders
  with embedded documents the caller may read, not counting `voice/diana/`
  recordings. The route list in `diana-plugin-tests.rkt` is pinned, so a new
  Diana route is a deliberate edit there, plus a `doc.route.*` string in both
  catalogs and a reference re-render.
- **The voice page loads `/console/vendor/d3…` and `/console/21-forcetree.js`**,
  so a change to the force tree changes Diana's picture too. Playwright's
  `waitForFunction` is refused there by `script-src 'self'`; poll with `evaluate`.
- **Answer quality is the model** (VAG‑30): qwen2.5:14b misread "touching the
  line" until the document said it outright, and it cites a passage while
  declining. Write corpus documents with the rule stated, not implied.
- **Synthesis was the slow half of a reply, so the page speaks in pieces**
  (VAG‑37). `speak_first: true` on `/ask` synthesises the first piece and
  returns the rest as `spoken_rest`; the page fetches each from `/speak` while
  the one before plays. `plugins/diana/speech.rkt` decides the pieces and is
  pure (`test/diana-speech-tests.rkt`). Without the flag `/ask` is unchanged,
  which is what the device relies on.
- **The public page speaks in pieces too, from text it never sees** (VAG‑38).
  Its `/ask` takes `speak_first`, keeps the rest of the answer in memory under
  a one-time token and returns `rest_token`/`rest_count`;
  `POST /api/x/public-diana/speak {token, n}` speaks piece n once, for the
  address that asked, within ten minutes, while the corpus is published. A
  `/speak` that took text would be free speech synthesis for anybody, which is
  why it does not. Over an SSH tunnel the first word came after 5.2–5.5 s
  instead of 9.1–18.2 s. `test/public-diana-tests.rkt` pins the store's rules.

## An embedding wire, a label store, a meter (EMB‑1…11, issue #163)

Built 28 Oct 2026 — #87 requirement 2c, split out because this build had no
embedding ANYTHING. `domain/ai/executor.rkt` gains `embed-exchange`;
`domain/ai/embedstore.rkt` is the label-vector cache; migration
`0063-model-request-operation`; the `embed` backend in `classify.rkt`.

```sh
export TMACH_EMBED_URL=http://127.0.0.1:11434/v1/embeddings
export TMACH_EMBED_MODEL=nomic-embed-text
raco test test/embed-tests.rkt   # 17 cases, seven controls, all biting
```

- **THE ENDPOINT AND THE MODEL ARE THEIR OWN, and that is forced.** An embedding
  model is a DIFFERENT model — `nomic-embed-text`, never `qwen2.5:7b` — so the
  name cannot be shared with `TMACH_MODEL`, and once the name is separate the URL
  may as well be. Deriving `/v1/embeddings` from `TMACH_MODEL_URL` is the obvious
  shortcut and is wrong twice: it assumes one server, and it would send the chat
  model's NAME to an endpoint that cannot use it.
- **THE POLICY IS SHARED AND THE BODY IS NOT.** `embed-exchange` lives beside
  `model-exchange` and goes through the same egress refusal, content-logging
  policy, request log and transport-error classification — RED‑16's lesson, where
  `model-exchange`'s own header called itself the one place a request leaves
  while two other paths had their own. A separate module would have needed six
  exports purely to re-implement the preamble.
- **`known-features`' shape, in a different place: KNOWN and DEFAULT ARE TWO
  LISTS.** I first added `embed` to `CLASSIFY-BACKENDS`, which is both the valid
  set AND the default chain — so every existing `doc_classify` call on every
  existing instance would have tried to embed against an endpoint nobody
  configured. `CLASSIFY-BACKENDS-DEFAULT` is `("rules" "llm")`, unchanged;
  naming `embed` is how you ask. A one-word diff that was a behaviour change.
- **CONFIDENCE IS THE MARGIN, NOT THE SIMILARITY** (EMB‑10), and this is the
  decision in the backend. Cosine against a label is uncalibrated: ordinary
  English documents score 0.6–0.9 against everything, so the top similarity
  would report 0.82 for a document that matched nothing and would park nothing
  for review. The GAP to the runner-up is what carries information, so a
  document equally close to two labels scores ~0 — exactly CLS‑13's case.
- **THE RESPONSE IS READ BY `index`, NEVER BY POSITION.** The field exists
  because a server may answer out of order, and pairing the wrong vector with
  the wrong label does not fail — it classifies confidently and wrongly for
  ever, with every figure in the evaluation harness blaming the model. Six more
  shape refusals beside it (count, duplicate index, out-of-range index,
  unusable vector, differing widths), because every one of them is silent.
- **A ZERO VECTOR HAS NO DIRECTION, so `cosine` answers `#f`, not 0.** Zero would
  make it the WORST match, which states something; `#f` lets the caller say it could
  not compare. Providers really do return one for empty input.
- **A MODEL CHANGE INVALIDATES EVERYTHING; A LABEL EDIT INVALIDATES ONE**
  (EMB‑8). Vectors from two checkpoints are not comparable and mixing them does
  not raise — RED‑18's discontinuity, which `digest_key_id` records for the
  request log. The per-label `hash` is the sha1 of the text it was made from,
  the rule `locales/ja.json` and the caption catalogs already live by.
- **THE STORE IS LABEL VECTORS ONLY, AND SAYING SO IS THE DESIGN** (EMB‑7). A
  vector per DOCUMENT is a different subsystem: no vector type in either dialect,
  no index that makes a nearest neighbour anything but a full scan, and no JSON
  SQL in the tree. So this store CANNOT serve document similarity, which forces
  semantic search to answer the storage question rather than inherit an answer
  nobody made on purpose. That also answers #163's fourth question — search
  wants embeddings next, and it needs the half this deliberately does not build.
- **NOT SEALED, and the reason is what the plaintext IS** (EMB‑9). #163 guessed
  `TMACH_ENCRYPT_CONTENT`; that switch seals content the platform retains by
  ITSELF. A label vector is a function of operator-authored configuration that is
  stored unsealed two keys away, so sealing it protects nothing and would add a
  column `rewrap` does not walk — how a sealed value becomes silently
  unrotatable.
- **`ai.embeddings.total`, its own dimension** (EMB‑6, JUDGE‑10's answer to
  JUDGE‑10's shape): an input count with no output cannot share the completion
  budget, and folding it in would make a nearest-label classification silently
  eat the budget the `llm` backend needs. No default limit, in
  `QUOTA-HOLD-DIMS`, and `ai.requests` is charged too.
- **THE SEAMS METER THEMSELVES, and that is forced rather than stylistic.**
  There is no single number `classify-embed` could hand back that its caller
  could bill, because the two backends spend different dimensions — returning
  embedding tokens in the slot `classify` adds to the chat count would charge
  input tokens to the completion budget, EMB‑5's mistake one layer up.

**THE LOGGER BOX IS A CONTRACT, AND BREAKING IT IS SILENT.** Adding
`#:operation` broke every installed logger at once — three test suites and the
server's own — and not one raised, because RED‑17 has the wrapper swallow any
failure so an unwritable log never costs somebody their answer. What it produces
is the log simply not being written: `dump-leak-tests.rkt` reported "the request
really was logged: expected 1, actual 0", which points at the logging and says
nothing about the keyword. **The swallow that protects the model call also hides
a contract change.** The no-op in the box now carries every keyword the wrapper
sends, with a case asserting exactly that — and a second one asserting that a
logger which does NOT take it fails invisibly, which is why the first is needed.

**A CONTROL THAT DID NOT BITE MEANT THE TEST WAS CHECKING THE WRONG PROPERTY.**
Inverting the one-label guard still answered `#f`, because the "fewer than two
comparable vectors" guard below catches the same case — so the guard looked
redundant, CLS‑23's shape. It is not: what it uniquely does is decline BEFORE
calling the two seams, each of which is a metered model request. The case
asserts the seams were never called, and the control bites now.

**`(void (label-vectors …))` is an arity error, not a discard** — third
appearance of that shape in these notes. `call-with-values`.

## Where a document vector would live (VEC‑1…10, issue #189) — DECIDED; steps 1–2 BUILT

#189 asked for "a story and an evaluation", which is what this was:
`docs/design/vector-store.md` plus the **VEC** block in `decisions.md`. **Steps
1 and 2 of its build plan are built now** — the section below — and the schema,
the write path and the read are not. Read this before building retrieval: #183
(in-product help) and #191 (graph‑RAG) are both waiting on it, and the build plan
is at the end of that document.

**The answer is a sealed `BLOB` column, one row per chunk, scanned in process.
No extension, no new service, no ANN index — revisited at 50,000 chunks for one
team.** Measured on this box: 1,000 chunks **8 ms**, 10,000 **74 ms**, 100,000
**759 ms** (one row per chunk, 768 dims, `SELECT` + scan).

Four measurements that decide things, and three of them went against what I
expected:

- **`sqlite-vec` CANNOT BE REACHED FROM THIS PLATFORM.** `db/sqlite3` exports
  `sqlite3-connect` and `sqlite3-available?` and no extension-loading entry
  point, and `select load_extension(…)` through `db` answers **"not
  authorized"** — SQLite's reply when `sqlite3_enable_load_extension` was never
  called. The identical SQLite 3.53.3 in the same closure loads `vec0` from the
  CLI and answers `vec_version()`, so the limitation is **Racket's binding, not
  SQLite**. Reaching it means our own FFI to libsqlite3 beside `db`'s, with a
  second connection to the same file, outside `db-kit/portable` and outside the
  pool, on the request path. Therefore SQLite is served by the full scan whatever
  anyone decides about Postgres, and an index is a SECOND retrieval path rather
  than a replacement for one.
- **`secret-wrap` IS A STRING API, AND SEALING BINARY THROUGH IT COSTS 51× AND
  1.8× THE STORAGE.** 29.3 MiB of packed float32: `aes-256-gcm-decrypt` on raw
  bytes **44 ms** (≈665 MiB/s), `secret-unwrap` + `base64-decode` on the same
  data as a string **2,240 ms**; stored 29.3 MiB against 52.1 MiB. It is base64
  in, UTF‑8 out, UTF‑8 in, base64 out. Nothing had noticed because the largest
  sealed value in the tree is 200 KB of extracted text, 18 ms through that same
  path. **My first reading of this was "sealing makes the scan take 2.3
  seconds", which was true and was about the wrong thing** — batching into pages
  did not help, and that is what said so. Sealed at the BYTES level the whole
  scan costs 4–14% more than unsealed, so the privacy-first default is not the
  slow path.
- **`cosine` in `embedstore.rkt` is 8× slower than a document scan can afford,
  and that is not a defect.** Over boxed `vector`s: **1,272 ms** at 100,000
  comparisons where an `flvector` dot product over pre-normalized vectors takes
  **150 ms** — every component is a heap-allocated flonum and the loop recomputes
  both norms on every comparison. Exactly right for EMB‑7's handful of labels;
  the whole cost of a scan. A scan wants its own primitive, not a faster
  `cosine`.
- **THE CLOSURE OBJECTION WAS WRONG BY THREE ORDERS OF MAGNITUDE.** I had
  declined the extensions partly on "the Nix closure grows": nixpkgs carries
  pgvector 0.8.7 for PostgreSQL 15–18 at **685 KiB unpacked** and sqlite-vec
  0.1.9 with a **343 KiB** closure. They are declined on VEC‑5 and VEC‑6, not on
  size. pgvector itself works here unmodified — `CREATE EXTENSION vector` ok,
  HNSW query **1.7 ms** at 100,000 against a **272 s** build and a 391 MB index.

**The scale that decides it is measurable, so measure it before arguing.**
#183's entire English documentation corpus is 61 files and 189,166 words —
**1,159 chunks** at 256 tokens with 15% overlap, 579 at 512. `EXTRACT-CAP`
(200,000 characters) bounds one document at ~230 chunks, and an ordinary 2–5
page business document is ~9, so a team with ten thousand documents is ~90,000
chunks. The thing actually waiting needs twelve hundred.

**Two prerequisites have their own tests and no behaviour change**, and they are
steps 1 and 2 of the plan for that reason: an `flvector` dot product over a
normalized store, and a bytes-level seal under `sealed.rkt`'s existing AAD rule.
Step 3, the chunker, was called the one decision with no measurement behind it;
that is true of its two NUMBERS and not of its mechanism, so it is **built** and
only the calibration waits on a live `nomic-embed-text` — the same measurement
`EMBED-MARGIN-SCALE` is waiting on. **THE WHOLE BUILD PLAN IS BUILT**, steps 1
through 6 — see the two sections below — and none of it needed a model. What is
left is that calibration, in both languages.

## The vector arithmetic, and a seal that moves bytes (VEC‑11…17, ENC‑24, #189 steps 1–2)

Built 28 Oct 2026 — the first half of `vector-store.md`'s build plan, which is
the two steps it called prerequisites with their own tests and no behaviour
change. `domain/ai/vectors.rkt` is new; `secret-wrap/bytes` /
`secret-unwrap/bytes` join `secretbox.rkt`; `define-sealed-column` gains
`#:bytes`. **No migration, no route, no environment variable, no permission.**

```sh
raco test test/vectors-tests.rkt test/secretbox-tests.rkt test/sealed-column-tests.rkt
# 40 cases; ten positive controls across the three, all of which bite
```

- **NOTHING CALLS EITHER MODULE YET, AND THAT IS THE ORDERING RATHER THAN AN
  OVERSIGHT.** #110 r4's rule is that an export in `domain/` with no consumer is
  a claim the next reader must assume is load-bearing — and its stated exception
  is an export with a test behind it. Step 3 is the chunker, the one decision in
  this subsystem with **no measurement behind it**, because measuring recall
  needs a live `nomic-embed-text`; the arithmetic and the seal have no such
  dependency, so they land first and are measurable on their own.
- **THE STORE IS NORMALIZED AT WRITE, SO THE READ IS A BARE DOT PRODUCT**
  (VEC‑11). For unit vectors the cosine IS the inner product, so one
  normalization per chunk removes both square roots and both norm loops from
  every later comparison — `cosine` computes N+1 norms for one query against N
  stored vectors where one would do. Re-measured with the real module at
  100,000 × 768: boxed `cosine` **1,314 ms**, `flvector` dot **168 ms**, the
  whole scan (decode + dot + bounded top‑k) **784 ms**; 76 ms at 10,000 and 8 ms
  at 1,000. Those land on the prototype's *end-to-end* row, not its bare-decode
  one, which is the honest comparison.
- **`vec-dot` IS ONLY A SIMILARITY WHEN BOTH SIDES ARE UNIT, and it says so**
  (VEC‑12). On un-normalized input it answers the inner product, honestly and
  uselessly, so the invariant is **enforced at the write and asserted**
  (`vec-unit?`) rather than described in a comment. A test pins that
  `(vec-dot (vec-normalize a) (vec-normalize b))` equals `(cosine a b)`, and a
  second pins that it does NOT on un-normalized input — the control against
  somebody "simplifying" the normalization away.
- **`cosine` IS UNCHANGED AND KEPT** (VEC‑14). Two functions with different
  contracts are not `executor-can-run?`'s drift, which is about two copies of
  ONE rule: the general similarity of two arbitrary vectors and the inner
  product of two unit ones are different mathematical objects, and a shared
  implementation would have to be the general — slow — one. EMB‑7's label store
  compares against at most `MAX-LABELS` vectors, where 1,272 ms per hundred
  thousand comparisons is 12 µs a classification.
- **A ZERO VECTOR HAS NO DIRECTION, so `vec-normalize` answers `#f`.** Not a
  vector of zeros, which would compare 0.0 against everything and read as the
  WORST match — a claim where `#f` lets the write path refuse the chunk and say
  why. `cosine`'s own rule, and reachable: a provider answers a zero vector for
  empty input, and a chunker will eventually hand an embedder one whitespace-only
  chunk. `fl>` is false for `+nan.0`, so one test covers a NaN component too —
  a second explicit NaN guard would be #110 r1's redundant guard.
- **FLOAT32 AT REST, LITTLE-ENDIAN PINNED** (VEC‑13), never
  `(system-big-endian?)`: these bytes go into a file that is dumped, restored and
  replicated, and a dump decoded on the other byte order yields plausible numbers
  with no model name to catch it. **The test cannot catch an UNPINNED pin, only
  an inverted one** — every machine anybody runs this on is little-endian — and
  the case says so where somebody might otherwise trust it.
- **A WIDTH MISMATCH ANSWERS `#f` AND NEVER RAISES; the scan skips it and COUNTS
  it** (VEC‑15). By read time such a row survived a model change (the store is
  keyed by model), so it is a survivor rather than a surprise and must not take
  somebody's query down — and a scan that silently returned fewer results would
  be a recall problem nobody could see, which is the shape `truncated` already
  answers for CLS‑27. The width is read off the BYTES, so a foreign row costs a
  remainder rather than a decode.
- **The authorization is deliberately NOT in `vec-nearest`** (VEC‑17): it is
  handed rows and knows nothing about who asked. VEC‑9 stands — the window is
  bounded in SQL, `can?` per row AFTER the scan — and it is the same reason the
  blob store is never handed a principal.
- **`secret-wrap` IS A STRING API, AND THAT IS THE 51×** (ENC‑24). On 29.3 MiB
  of packed float32: **2,240 ms and 52.1 MiB stored** through the string path
  against **44 ms and 29.3 MiB** for `aes-256-gcm-decrypt` on the raw bytes —
  and **none of it is the cipher**, which runs at about 665 MiB/s. It is base64
  in, UTF‑8 out, UTF‑8 in, base64 out: four whole-buffer conversions, two of
  which inflate the stored value by a third. Everything the string path has ever
  sealed is text (the biggest is a 200 KB extraction, 18 ms), so the cost was
  invisible until something asked it to move a vector.
- **A second stored FORM, not a second key, cipher or AAD rule.** Same
  `current-secret-key`, same AES‑256‑GCM, same 12-byte nonce, same `aad-for`,
  and `define-sealed-column`'s `#:bytes` builds the context with the same
  `sealed-context` — so a column declared through it is bound to its row by
  exactly the string every other sealed column is bound by. **The AAD test
  builds that string BY HAND**, which is `sealed-column-tests`' case‑2 rule: a
  test where both sides are generated can pass while both were changed together.
- **THE SNIFF IS THE PREFIX *AND* THE SHAPE, and that is forced by what the
  plaintext is.** `wrapped-secret?` can test a text prefix safely — a TOTP seed
  does not begin `enc:v1:` — but a packed float32 vector may contain any byte,
  so "is this row sealed?" cannot be answered by a prefix. `wrapped-bytes?`
  wants eight magic bytes, then eight that must be **lowercase hex** (the key
  id), then room for a nonce and a GCM tag. One in 2^75 by chance; the remedy if
  that ever matters is a column saying which rows are sealed, which is step 4's
  to decide.
- **`#:bytes` carries the CONTENT gate, not `#:credential`'s unconditional one**
  (VEC‑3 arriving in code): a document vector is a function of
  `repo_text.content`, embedding inversion recovers much of the source text, and
  an unsealed vector column beside a sealed `repo_text` would undo #83 on exactly
  the instance that asked for it. **Both directions are pinned** — a content
  column waits to be asked where ENC‑23's credential seals on a key alone — and
  the unseal is unconditional in both.
- **STEP 4 MUST ADD THE VECTOR COLUMN TO `CONTENT-SECRETS`** in
  `cli/telemachus-secrets.rkt`, in the same commit as its `CREATE TABLE`. It is
  not there now because there is no column; VEC‑3 requires it, and a sealed
  column `rewrap` does not walk is silently unrotatable.
- **`(void (vec-nearest …))` is an arity error, not a discard** — it answers the
  hits AND the skipped count. FOURTH appearance of that shape in these notes,
  and it cost a benchmark run.
- **`sort` and `remq` are in `racket/base`, not `racket/list`**, so
  `(only-in racket/list sort)` is "identifier not included in nested require
  spec" and names the require rather than the mistake.

## A chunker, and the half of step 3 that needed no model (CHUNK‑1…9, #189 step 3)

Built 29 Oct 2026. `domain/ai/chunk.rkt` is new and nothing calls it yet, by the
build plan's own ordering. **No migration, no route, no environment variable, no
permission.**

```sh
raco test test/chunk-tests.rkt   # 17 cases; ten positive controls, all biting
```

- **"THE ONE DECISION WITH NO MEASUREMENT BEHIND IT" WAS TRUE OF TWO NUMBERS,
  NOT OF THE MECHANISM** — which is why this landed rather than waiting on a
  driver upgrade. Where a boundary falls, what an offset MEANS, that the walk
  terminates and that two runs agree are each decidable with a string and no
  model. What is left behind the GPU rig is the **size and overlap
  calibration**, and the defaults say "provisional" at their definition with
  what would change them, because a number that looks decided is
  indistinguishable from one that was measured.
- **THE OFFSETS ARE `repo_text.spans`' OWN COORDINATES, which costs nothing and
  buys step 5** (CHUNK‑1). Both index the string the extractor returned, so
  `spans-covering` resolves a chunk's start to a page and a bbox with **no new
  code** and "cite where this was read" is a lookup. A chunker with its own
  notion of position would need a mapping back, and a mapping can disagree. The
  test asserts it against the real `spans-covering`.
- **THE UNIT IS CHARACTERS BECAUSE THERE IS NO TOKENIZER HERE** (CHUNK‑2), so a
  token count computed on this side is a guess wearing a measurement's clothes.
  1,024 characters with 154 of overlap = the design doc's 256 tokens at ~4
  English characters to the token. **Measured with the real module: 1,227 chunks
  over the 62 English documents in `docs/`** against that document's 1,159
  estimate (within 6%), and **231 chunks for a document at `EXTRACT-CAP`**,
  which is the "about 230" it quotes — now a number somebody checked.
- **AND THE RATIO IS AN ENGLISH ASSUMPTION, WHICH IS A FINDING.** This platform
  ships a complete `ja` catalog, a Japanese book and a Japanese generated
  reference, so Japanese documents are the normal case. The same book chapter is
  **3,342 characters in English and 2,079 in Japanese**, yet Japanese runs near
  one token per character against English's four — so a 1,024-character chunk of
  Japanese carries roughly FOUR TIMES the tokens the default intends, and a
  chunk that overruns the model's context is truncated BY THE MODEL, so the
  failure is a quietly worse vector and never an error. **The recall measurement
  has to be made in both languages.** Nothing here guesses at a locale; a
  per-language default nobody has measured would be the confident wrong answer.
- **THE BOUNDARY WINDOW IS WHAT MAKES A BACKWARD SEARCH SAFE** (CHUNK‑3), and
  the fixture with NO boundary at all cannot see that — which a control showed.
  The case is a document whose only boundary is near the START, then an unbroken
  run (minified JSON, base64, an unspaced CJK line): searching the whole chunk
  splits two characters in and every chunk after is a sliver, which is a recall
  problem and a cost problem that looks like neither. The CJK enders `。！？` are
  in the set because a whitespace search finds nothing inside a Japanese
  paragraph; dropping them fails a case.
- **A TEST FOUND A REAL BUG IN THE PROGRESS RULE** (CHUNK‑4). The overlap
  subtracts from the end, so without an arm that stops once a chunk has reached
  the end of the text the walk steps BACK inside a finished document and
  re-emits its tail until the cap — a hundred-character document answering with
  ten identical chunks and `truncated`, which reads as a cap set too low. One
  rule in one place: three knobs interact, so an argument that the arithmetic
  cannot stall is an argument about all three and the kind that stays true until
  somebody changes one. It promises PROGRESS, not coverage — an overlap within a
  character of the size advances one character per chunk and the cap says so,
  which beats a hang.
- **A WHITESPACE-ONLY CHUNK IS NEVER EMITTED** (CHUNK‑5): `vec-normalize`
  answers `#f` for a zero vector, and not producing one costs no request, no
  budget and no row. The ordinals stay DENSE over what was emitted — a gap would
  be a key with a hole in it for step 4.
- **THERE IS NO PARAGRAPH SCAN, AND A POSITIVE CONTROL REMOVED IT** (CHUNK‑8).
  The first version preferred a blank line over a sentence end, which reads well
  and did nothing: `#\newline` is already a sentence ender, so both scans walk
  back to a newline and on ordinary prose find the same one — dropping it changed
  **no test at all**, #110 r1's shape. Where they differ settles it: on a
  hard-wrapped document the paragraph scan walks back through the whole window
  and gives away a quarter of every chunk, against a coherence argument with no
  number behind it, while the overlap already covers the seam. The
  distinguishing case is a test now, so the question cannot go quiet again.
- **The count is capped INDEPENDENTLY of `EXTRACT-CAP`** (CHUNK‑7), because
  `size` is a caller's argument and a small one turns one document into
  thousands of model requests against a 200/day `ai.requests` default.
  `truncated` answers both ways: a flag that is only ever true tells an operator
  nothing.
- **`keyword-apply` needs `make-keyword-procedure` on the receiving side.** A
  test helper written `(define (f t . args) …)` does not accept keywords at all,
  and the error names the helper rather than the shape — three cases errored on
  it before anything about the chunker was exercised.
- **`path-get-extension` answers `#".md"`, with the dot.** A measurement script
  comparing against `#"md"` finds zero files and reports zero chunks, which
  reads as a corpus that is not there.

## The vector table, the first binary column, and a write path (VEC‑18…25, #189 step 4)

Built 29 Oct 2026 — step 4 of `docs/design/vector-store.md`'s build plan.
Migration `0064-chunk-vectors`; `domain/ai/chunkstore.rkt` (the sealed column and
the write) + `domain/repo/embed-tools.rkt` (two tools); an **Embed Documents**
workflow beside Index Documents in `plugins/doc-indexer/`. **No route, no
permission, no new environment variable** — `TMACH_EMBED_URL` /
`TMACH_EMBED_MODEL` are #163's.

```sh
raco test test/chunkstore-tests.rkt test/embed-tools-tests.rkt   # 26 cases, eight controls
DATABASE_URL="postgres://…" raco test test/chunkstore-tests.rkt  # the BYTEA half
```

- **THIS IS THE SCHEMA'S FIRST `BLOB`/`BYTEA` COLUMN — there were ZERO — and the
  round trip was measured before the migration was written.** The type spelling
  is branched by dialect, and getting THAT wrong is a syntax error at migration
  time, which is the harmless half. The half that would not have been loud is
  the round trip, so a probe pushed all 256 byte values through
  `db-kit/portable` on SQLite and PostgreSQL and read them back identical first.
  A vector that decodes to plausible-but-wrong numbers has no model name to
  catch it — VEC‑13's own argument for pinning little-endian — and retrieves the
  wrong chunk for ever. `test/chunkstore-tests.rkt` runs whole under
  `DATABASE_URL`.
- **`#:bytes`, AND THE AAD IS WHY `id` IS SYNTHETIC** (VEC‑19). A sealed
  column's context is `<table>.<column>:<row-id>` and `telemachus-secrets
  rewrap` walks a column by ONE id column, so the natural key
  `(object_id, version_id, idx)` would have meant teaching the rotation CLI
  about composite keys to satisfy VEC‑3. A uuid costs 36 bytes; the natural key
  is a unique index instead — which is also what makes a mid-insert failure
  testable.
- **VEC‑3 MEANT CHANGING THE REWRAP CLI, and that was not a formality.** `rewrap`
  and `status` were string-path throughout: `wrapped-secret?` is an `enc:v1:`
  PREFIX test, which a packed vector has no prefix for, and **`secret-wrap` is
  TOTAL — it passes non-strings through** — so the CLI would have left every
  vector in the clear and reported having sealed it. Specs now carry an optional
  fifth element, the stored form (`'bytes`), and `wrapped-bytes-key-id` is
  exported from secretbox for the idempotence check, because without it the CLI
  re-seals every vector on every run and `rewrapped 0 secret(s)` — the line an
  operator reads to know a rotation finished — is unreachable.
- **THE ROTATION IS VERIFIED BY HAND WITH THE REAL CLI, because there is no test
  harness for `cli/telemachus-secrets.rkt` and never has been** — stated rather
  than implied, the way §5k's LibreOffice branch and veraPDF are. On a seeded
  row: adopt a key → `repo_chunks.vector chk_fixed`, `rewrapped 1`; re-run →
  **`rewrapped 0`** (the idempotence `wrapped-bytes-key-id` exists for); rotate
  with `TMACH_SECRET_KEY_OLD` → `rewrapped 1` under the new key id; and the
  vector's first component reads `0.18257418274879456` before, between and
  after. `status` under the switch says `repo_chunks.vector: 1 stored, 1 sealed,
  0 in the clear`. A test for this wants a CLI harness, which is its own slice.

- **A POSITIVE CONTROL SHOWED THAT THE ORDER, NOT THE TRANSACTION, PROTECTS THE
  REFUSALS** (VEC‑21). Every validation in `chunks-replace!` runs before the
  DELETE, so with `call-with-transaction` removed the "a refused write does not
  destroy the previous set" case still passed. The transaction's own case had to
  be written: two chunks claiming one `idx`, which the unique index refuses on
  the second insert — the only failure that reaches the inserts at all. The
  first case now says what it does and does not cover.
- **THE DRAIN HAS TO TERMINATE, AND THE BLANK-TEXT FILTER CANNOT BE SQL**
  (VEC‑23). `repo_extract_text` records an unreadable document as
  processed-with-nothing — an EMPTY `repo_text` row — and the chunker answers
  zero chunks for an empty string, so such a document can never acquire a vector
  row and is listed by every run for ever: an operator running the workflow until
  it finds nothing never finishes. And `t.content <> ''` cannot express it,
  because under `TMACH_ENCRYPT_CONTENT` the stored content is a SEALED string, so
  an empty text is not an empty column. The window is bounded in SQL
  (`EMBED-SCAN`) and the test runs in Racket on the unsealed text — CLS‑27's
  shape, for the dialect-divergence reason.
- **A SECOND WORKFLOW, NOT TWO MORE STEPS ON `index-documents`** (VEC‑24). A step
  that errors FAILS THE RUN and `repo_embed_chunks` refuses without
  `TMACH_EMBED_URL`, which is unset on every instance today — so appending them
  would make text indexing start failing everywhere. Controlled by doing it: the
  run errors with `step 'efind' failed: no embedding model configured`.
  `classify-backfill`'s precedent (CLS‑24).
- **The store makes no model call and is handed no principal** (VEC‑25). The
  vectors arrive as an argument, because `embed-exchange` is egress-gated,
  request-logged and metered at the seam in `doc-tools.rkt`, and a second caller
  inside the store is a second place those could be forgotten (RED‑16).
  `meter-embed!` is exported now for its second asker — EMB‑6 is one decision,
  and two copies of it is `executor-can-run?`'s drift.
- **One request per 32 chunks, metered PER BATCH.** `ai.requests` defaults to
  200/day, so one request per chunk lets a single 231-chunk document spend a
  team's day. Per batch rather than at the end is FEED‑9's rule — a run that
  fails on its third batch has spent the first two. A case pins that
  `ai.tokens.total` stays at zero: folding an embedding into the completion
  budget would make a retrieval index eat the budget chat needs.
- **AND IT FOUND THAT THE TEXT INDEXER LEAKED A COLLEAGUE'S PRIVATE DOCUMENT
  INTO A RUN THAT COULD NOT READ IT.** `repo-list` has applied `can?` per row
  since slice 49; `repo_list_unindexed` (slice 54) selects by `team_id` alone, so
  a member running **Index Documents** on a team holding one private document was
  handed its id and `repo_extract_text` then raised `forbidden: files:read` —
  failing the step and the run. The workflow was unusable for anyone but the
  owner on any such team, and what it looked like was a broken indexer.
  `repo-readable?` in repo.rkt is the ONE predicate both listers ask.
  **The first regression case did not bite**: by then alice had already indexed
  the private document, and the lister offers only what is unindexed — the
  "exactly-once hides every later mistake" shape, in a lister. It needs a private
  document created AFTER that run.
- **`flvector` has no `list->flvector`**, which cost a compile.
- **A test that saves and restores an operator variable must pass the NAME as a
  value**, not write `(getenv "TMACH_…")` — ENVN‑2's gate fails on the literal,
  and `content-encryption-tests`' `with-env` is the shape to copy.
- **`sqlite:///:memory:` through `db-connector` creates a FILE called `:memory:`**
  in the working directory. Harmless and easy to commit by accident.

## The nearest-chunk read (VEC‑26…32, #189 step 5)

Built 29 Oct 2026 — step 5 of `docs/design/vector-store.md`'s build plan, and the
last one before the retrieval surface. `domain/ai/chunksearch.rkt` is new.
**No migration, no route, no permission, no environment variable and no model**:
everything it needed had been on disk since step 4, which is the payoff for
having landed the arithmetic and the seal first.

```sh
raco test test/chunksearch-tests.rkt                              # 14 cases, 14 controls
DATABASE_URL="postgres://…" raco test test/chunksearch-tests.rkt  # the whole file, both dialects
```

- **NOTHING CALLS IT YET**, by the build plan's ordering — #110 r4's stated
  exception, an export with a test behind it. Step 6 is the retrieval tool and
  `?semantic=` on search, where #183 and #191 pick it up.
- **IT IS A SEPARATE MODULE FROM `chunkstore.rkt` BECAUSE OF WHAT THAT ONE
  PROMISES.** Its header says it is handed a connection and an object id and is
  never handed a principal — VEC‑17's rule and the blob store's, that a layer
  with no authorization cannot get it wrong. This read is the opposite kind of
  thing: `can?` is the whole of its difficulty, so putting it beside the write
  would make that promise false for the module as a whole.
- **THE WINDOW CAP AND THIS DESIGN'S REVISIT THRESHOLD ARE THE SAME NUMBER, ON
  PURPOSE** (VEC‑26). `vector-store.md` says to look again when one team's chunk
  count passes 50,000 and the measured scan there is ~390 ms, so a team whose
  window TRUNCATES has already crossed the line where the whole approach is meant
  to be reconsidered. A cap chosen independently would be a second number saying
  the same thing, and LIVE‑IN's shape says they would drift.
- **THE JOIN AND THE MODEL FILTER ARE BOTH IN SQL** (VEC‑27). The join on
  `o.current_version_id` is the ONLY thing standing between a query and a
  superseded version's vectors, because a re-upload deliberately does not clear
  the old rows; and `c.model` is filtered in SQL rather than in Racket, because a
  dot product between two unrelated coordinate systems is a NUMBER — it answers
  confidently and nobody can tell — and filtering afterwards would decode every
  foreign row to throw it away. **The test asserts on `scanned`, not only on the
  hits**, so a filter moved into Racket fails it.
- **`can?` PER ROW AFTER THE SCAN, MEMOIZED BY OBJECT, OVER `k × 4` CANDIDATES —
  AND THE HEADROOM IS THE ONE APPROXIMATION HERE** (VEC‑28). The memo is what
  makes VEC‑9 affordable rather than clever: a document is many chunks, so the
  number of `repo-readable?` calls is the number of distinct DOCUMENTS among the
  candidates, and an ordinary business document is ~9 chunks. The headroom is the
  part to state plainly, because the exact version is reachable and was measured
  against. Taking exactly `k` and filtering afterwards has a real recall hole: if
  the top ten chunks all belong to a colleague's PRIVATE document the query
  answers nothing while readable chunk eleven was a good match — **the shape step
  4 found one slice earlier from the other side**, where `repo_list_unindexed`
  selected by `team_id` alone and handed a member what the next step could not
  read. The exact fix is to authorize the whole window BEFORE the arithmetic, and
  that is one query per document in the team: seconds at ten thousand documents,
  on a query path. So the hole is pushed out four-fold rather than closed, and an
  exhausted headroom SAYS SO.
- **`truncated` REPORTS BOTH WAYS OF STOPPING** (VEC‑29) — CLS‑27's rule, and
  here the two have different remedies: the window filled means "past the scale
  this design says to revisit at", the headroom running out means "ask for fewer,
  or you may not read what is nearest". `withheld` and `skipped` are separate
  counts beside it, because a candidate `can?` removed and a row of a foreign
  width (VEC‑15) have nothing in common.
- **A HIT CARRIES WHERE TO READ AND NOT THE TEXT** (VEC‑32). The store holds
  offsets and a vector and no text at all, so text means `repo_text` plus a
  substring — the retrieval TOOL's job, where the model-facing result is
  composed. What makes a hit CITABLE with no new code is CHUNK‑1: the offsets and
  `repo_text.spans` index the same string, so `spans-covering` resolves a hit to
  the page and bbox it was read from. The test asserts that through the real
  function, which is what would fail if a future chunker grew coordinates of its
  own.
- **HOW FAR THE ORDER-BY CONTROL GOES, AND IT IS NOT ALL THE WAY** (VEC‑30). The
  cut is `created_epoch DESC, object_id, idx` so a window that has to cut cuts
  the stalest, and cuts a document's TAIL rather than a scatter — every chunk of
  one `chunks-replace!` shares a `current-seconds`, so within a document the
  tiebreak decides the whole cut. Removing `created_epoch DESC` fails the last
  case on **both** dialects. Removing the whole `ORDER BY` fails **nothing** on
  either — four runs on SQLite, three on PostgreSQL, because both planners happen
  to return the newer document's rows first for that fixture — and substituting
  `c.id` for `idx` fails nothing either, since `chk_<ms>_…` is near-monotonic
  within one write and so is accidentally almost a prefix order. **That is
  VEC‑13's unpinnable pin**: a reason to write the key down, not a reason it is
  redundant. Recorded because the next reader will run that control.
- **A DIRECTIONLESS QUERY IS REFUSED BY NAME** (VEC‑31), and `vec-normalize`'s
  `#f` is what makes it one line rather than a second guard. Scoring a zero or
  NaN vector would compare 0.0 against everything and report the whole corpus as
  equally bad — a claim, where the honest answer is that the question had no
  direction — and an embedder answers one for empty input, so the message says
  the query TEXT is the thing to look at.
- **A POSITIVE CONTROL IS WHAT ADDED THE FOURTEENTH CASE.** The first thirteen
  all asked what a scan ANSWERS and not one asked which rows it looked at, so the
  entire `ORDER BY` could be deleted with everything still green. The case that
  closed it needs TWO documents and the older one's `created_epoch` aged by hand,
  because two writes in the same second tie.
- **`create-team!` ANSWERS THE ID, NOT A HASH** — `(hash-ref … 'id)` on it is
  "expected: hash?" and cost the first run two cases.

## Retrieval: the tool, and `?semantic=` on search (VEC‑33…40, #189 step 6)

Built 29 Oct 2026 — the last step of `docs/design/vector-store.md`'s build plan,
**so the whole of #189's plan is built**. `domain/repo/passages.rkt` (the shared
read), `domain/repo/retrieve-tools.rkt` (the tool `repo_retrieve`),
`search-passages` in `domain/apps/search.rkt`, and `?semantic=` on
`GET /api/search`. **No migration and no new permission.**

```sh
raco test test/retrieve-tests.rkt                              # 13 cases, 10 controls, all biting
DATABASE_URL="postgres://…" raco test test/retrieve-tests.rkt  # the whole file, both dialects
bash test/doc-pipeline-smoke.sh                                # §8 — the only end-to-end embedding path
bash test/server-smoke.sh                                      # the degradation, on an instance with no embedder
```

- **TWO ASKERS, ONE ANSWER** (VEC‑33). The step names a tool AND a search
  parameter, so `passages-for` is the one place the question is embedded, the
  budget is spent and the scan is asked — two copies would be
  `executor-can-run?`'s drift in the worst place available, since one of them is
  a model request against somebody's allowance. Three modules on purpose:
  `chunksearch.rkt` is the scan and the `can?`, `passages.rkt` turns chunks into
  TEXT, and the tool and the search half are each only a surface.
- **THE TOOL REFUSES WHERE THE SEARCH DEGRADES, and both are right for the reason
  each is right where it already appears** (VEC‑34). A tool asked for exactly this
  names the unset variable and stops (`require-embedder!`'s argument: failing at
  step one beats failing twenty-five times for one variable). A search asked for a
  SEARCH answers the keyword half and reports that the other did not run —
  `content_search: false`'s rule, in the very module that rule lives in — because
  the alternative leaves a caller asking for both worse off than one asking for
  neither. `semantic-available?` is exported so the two postures cannot drift into
  one, and it makes neither decision itself.
- **ASKING COSTS A MODEL REQUEST, SO IT IS GATED ON `chat:use`** (VEC‑35). This is
  the only kind of search here that spends the team's AI allowance, because the
  question must be embedded by the same checkpoint the stored vectors are of.
  `search.rkt` already gates translations on that permission one `cond` arm away.
  The registry still declares the tool under **`files:read`** — that is the
  resource permission, and declaring the stricter one there would hide the tool
  from the role that holds both. Metering goes through `current-doc-embed` +
  `meter-embed!`, never `embed-exchange` directly (RED‑16).
- **A PASSAGE WHOSE TEXT HAS MOVED UNDER IT IS DROPPED, NOT CLAMPED** (VEC‑37).
  The offsets are into the string the extractor returned for a PARTICULAR version
  (CHUNK‑1) and `repo-text-for` is keyed by object alone; the scan's join makes
  them agree in every state a workflow can produce, so a mismatch means something
  raced. Both wrong answers are worse than nothing — a clamped substring quotes
  characters the vector was never made from, and an unclamped one RAISES and takes
  a whole search down over one document.
- **THE TOOL ANSWERS STRUCTURE, NOT PROSE WITH CITATIONS** (VEC‑38), and `kg_query`
  is the precedent it is weighed against: that one answers in text with `[key]`
  citations because an entity's answer IS a sentence. A passage's is not. The whole
  point of carrying offsets is that a citation be MACHINE-READABLE, and flattening
  them into prose leaves a model retyping a key it was handed — the one step in a
  citation that can silently be wrong.
- **THE THREE WAYS THE SEMANTIC HALF CAN BE UNAVAILABLE ARE A CLOSED VOCABULARY**
  (VEC‑39): `unconfigured` / `forbidden` / `unavailable`, never an exception
  message — #123's line, and the only form a client can branch on.
  `semantic_reason` appears exactly when the half was ASKED and did not run, never
  when it ran and matched nothing (QUOTA‑3), and a search that did not ask carries
  no `semantic` field at all.
- **A SEMANTIC SNIPPET IS THE PASSAGE'S HEAD, NOT A WINDOW ON A MATCH** (VEC‑40).
  A passage was chosen for its meaning and may not contain one word of the
  question, so there is nothing to centre on and pretending otherwise puts the
  ellipses where they imply a match.
- **AND IT IS THE FIRST CONTENT SEARCH THAT SURVIVES `TMACH_ENCRYPT_CONTENT`.**
  #83 seals `repo_text.content`, so the keyword half's `LIKE` is dropped and
  `content_search` reports false — the standing cost of the privacy-first switch.
  The semantic half compares VECTORS and unseals the text through
  `repo-text-for`, so on a sealed instance it is the only way left to search
  inside a document. One case asserts both halves in one fixture.

**`test/mock-llm.rkt` SERVES `/v1/embeddings` NOW, and §8 of
`doc-pipeline-smoke.sh` is the ONLY place the embedding wire is driven end to end
anywhere.** Every unit test of #189 scripts `current-doc-embed` — the right trade
for a suite that must not need `nomic-embed-text` — which left `embed-exchange`'s
own HTTP path and the whole chain from a question to a cited passage exercised
nowhere. That is #187's lesson, where the one defect that existed only on the
streaming path survived a year for exactly that reason. A request carrying `input`
and no `messages` is an embeddings request; the vector is a deterministic **bag of
words**, so texts that share words land near each other and a gate can assert that
a question about cephalopods retrieves the octopus document rather than the bridge
one. It is NOT a recall measurement.

**Four things the gate cost a red run each, and all four are about fixtures:**

- **THE MOCK'S WIDTH DECIDES WHETHER THE GATE CAN DISTINGUISH ANYTHING.** 32
  dimensions first: words collide into buckets, so a long text covers most of them
  and scores respectably against any query. Measured — a 440-byte JSON
  classification record scored **0.276** against "cephalopods with arms" where the
  sentence actually containing both words scored **0.144**, so the gate ranked a
  machine-generated record above the answer. It is 256 now.
- **BOTH WORKFLOWS HAVE TO BE DRAINED, and what it looked like was a ranking
  problem.** By that section the suite holds well over twenty-five documents (every
  earlier section leaves derived `.classification.json` and `.form.md` objects
  behind) and both listers are bounded — `LIST-BATCH` 40, `EMBED-BATCH` 25 — and
  ordered `updated_at` **ASC**, oldest first. So two documents uploaded a moment
  earlier sit at the BACK of the queue and one run of each never reaches them. The
  retrieval then returned plausible, badly-ranked passages from other sections'
  fixtures, because the right answer was simply not in the index.
- **AND DRAINING BROKE A BLOCK 250 LINES AWAY.** With many more documents carrying
  extracted text, the knowledge-graph extraction's batch spread over a different
  set and "carol sees Acme too" failed — nothing to do with retrieval. This file's
  own lesson, and the same remedy: **the section is last** (§8, not §5m).
- **THE LAST RUN OF A DRAIN REPORTS "no documents", so capturing "the run that did
  the work" means keeping the last NON-empty one.** Asserting on the final run's
  output asserts on the empty one.

**A CORE TOOL WITH NO PLUGIN BEHIND IT IS ABSENT FROM THE GENERATED REFERENCE.**
`cli/telemachus-docs.rkt` lists its tool modules by hand, and step 4's two tools
reach `tools.md` anyway because `doc-indexer` requires `embed-tools` for its
workflows. Nothing owns a workflow over `repo_retrieve`, so it was registered only
by `server/main.rkt` — **live on every instance and missing from the docs, with
the drift gate GREEN because the committed page had been rendered in that same
state.** #110 r3's side-effect-require trap, met from the generator's side. Add
the require to the CLI as well as to main.rkt.

- **`quota-used` is POSITIONAL** (`conn subject-type subject-id dimension window`),
  not keyword — the keyword spelling is "procedure does not accept keyword
  arguments" at the call.
- **`check-true` on `member` fails while printing the list that proves it right** —
  third appearance; `(and … #t)`.
- **There is no route that invokes a tool directly**, by design, so reaching the
  agent-facing half over HTTP means publishing a one-step spec (`pdf-form`'s
  precedent), and a hand-written spec uses the WIRE grammar
  `${steps.<id>.output.*}`, not the macro's sugar.

## The documentation covers the console now (UIDOC‑1…8, issue #237)

Built 7 Nov 2026, which **closes #237**. `docs/ui/`, twenty-three pages, English.
**No code at all** — `help-markdown-files` already walks `docs/` for any `.md`,
so the tree is indexed by re-running `telemachus-help ingest` and nothing else.

```sh
bash scripts/check-config-reference.sh           # docs/ui is in PROSE_DOCS now
bash scripts/build-site.sh                       # + the workflow's own link check
TMACH_EMBED_URL=… racket cli/telemachus-help.rkt ingest   # from a CHECKOUT (HELP‑2)
```

- 🔑 **THE FAILURE IT CLOSES IS ONE NO VERIFICATION CAN REACH.** Asked *"how do
  I ask the documentation a question in the console?"*, the live corpus answered
  **"you would use the `doc_translate` tool"**, cited to
  `docs/reference/tools.md` — and **the citation was GENUINE**. HELP‑16 checks
  that a cited path was among the retrieved passages, which that answer
  satisfies; the passage simply does not answer the question. So the fix is not
  a stricter verifier, it is pages about the console. Measured before and after
  on the same box, which is the only thing that establishes it.
- 🔑 **`static/ui-strings.json` IS THE SOURCE, NOT THE VIEWS.** 617 keys, and
  most of them are already the sentence a reader needs: this console has been
  putting its reasoning in the hint under the card for months
  (`wkexpiredhint`, `jobscope`, `qvstuckhint`, `vishint`, `wkmodelshint`). Each
  page QUOTES the string the reader will see rather than paraphrasing it — a
  paraphrase goes stale invisibly, where a quotation that stops matching is one
  somebody notices. Write a page from the catalog plus the view that renders it.
- **NOT generated from the tour captions**, which was #237's one open question.
  `run-tour.mjs`'s captions and `captions.ja.json` are source-hash gated, so
  generating from them is the drift-free option and the wrong artifact: a
  caption is one sentence about a picture. No page quotes one, so there is
  nothing to drift.
- **A SHARED PART IS DESCRIBED ONCE**: `editor.md` (Notes and Documents) and
  `workers.md` (the two cards Health and Admin compose), because the console
  composes them rather than drawing them twice — QVIZ‑5 and HEALTH‑1's rule
  applied to prose.
- **THE SITE BUILDER ENUMERATES DIRECTORIES BY NAME**, so a new tree is
  silently unpublished and every link into it is rewritten to a GitHub blob URL.
  `docs/ui/` needed its own loop plus a landing-page section generated from what
  is on disk (the design and ops lists' rule). Verified by running
  `build-site.sh` and the workflow's own python: **85 pages, 0 broken links.**
- **ENGLISH ONLY, DELIBERATELY.** HELP‑10 already reads `docs/ui/ja/` as a
  locale, so the Japanese needs no code the day somebody writes it. It is
  deferred because a native reviewer is starting on the machine-assisted `ja`
  book and catalog this week and twenty-three fresh machine-translated pages are
  more for them to undo, not less — #227 slice 3's call. The cost is visible
  where a reader meets it: the panel says `helplocaleempty` rather than
  silently answering in another language.
**THE MEASUREMENT, which is half of #237's scope.** Two throwaway instances on
the demo box, one per corpus, same embedder (`bge-m3`) and same chat model
(`qwen2.5:7b`), bootstrapped fresh so no live corpus was touched. Baseline: 98
documents, 1,842 chunks. With the tree: **121 documents, 1,947 chunks, 23 extra
embedding requests** — and a re-ingest after editing five pages cost **17
requests with 116 documents reported `unchanged`**, which is the sha1 rule doing
exactly what #237 predicted the marginal cost would be.

| question | baseline | with `docs/ui/` |
|---|---|---|
| how do I ask the documentation a question in the console? | *"you would use the `POST /api/help` route"*, cited to `docs/design/in-product-help.md` | the `Docs` button, its position, `⌘/`, the five steps |
| which tab shows the worker fleet? | **"the Queue card"** | *"the `Workers` card, on two tabs: `Health` and `Admin`"* |
| how do I share a note with a colleague? | the HTTP endpoint and `notes:manage`, `unfocused` | the row's dropdown and `Share`, and that it grants READ only |
| where is the character count on the chat screen? | declines, `uncited` | under the prompt box, and what M is |
| what does the Details button on a document do? | declines | what the panel holds, and that it changes nothing |

🔑 **THE BASELINE WAS WORSE THAN #237 RECORDED, in the one row that had been
called roughly right.** "which tab shows the worker fleet" answered *"the Queue
card"* — the wrong card, confidently, with no refusal — where the issue's run
had it answered out of `README.md`. The corpus had moved on (the demo embedder
is `bge-m3` now, not `nomic-embed-text`), which is the argument for
**re-measuring rather than quoting a measurement**: a figure from a live box is
evidence of what that box was doing, not of what the code does.

🔑 **AND THE RE-MEASUREMENT FOUND THREE REAL DEFECTS IN THE PAGES, which is why
it is a step and not a formality.** A note's **`Share` control was missing from
`notes.md` outright** — each row carries a colleague dropdown and a Share
button granting READ only, with no capability picker, and the page did not
mention it, so the answer came back as the endpoint. `workers.md` opened by
saying the cards *appear on* Health and Admin, and the model read the README's
tab list instead and answered **"the Workflows tab"** — it says *which tab*
first now. And `repository.md`'s heading was `## Details`, which without the
word **button** retrieved `documents.md` and `editor.md` and declined; **the
heading is embedded with its chunk**, so a heading that does not contain the
question's own noun is a page that cannot be found by it. Each fix was one
sentence, and none would have been written without asking.

- **Two user-facing strings are stale and were NOT fixed here**, because each
  makes its Japanese stale and so is a catalog edit: `ui.simulatedwhy` and
  `ui.s3off` name operator variables in the OLD `TELEMACHUS_*` spelling while
  `ui.helpunconfigured` beside them says `TMACH_EMBED_URL`, and `agentView`'s
  subtitle is still an English literal — `doSearch`'s shape, which #178 fixed
  for that function and not for this one.

## In-product help: the corpus and its read (HELP‑1…14, issue #183 slice 1)

Built 29 Oct 2026, the first thing to pick up #189's retrieval. Migration
`0065-help-corpus`; `domain/help/{helpstore,helpindex,helpsearch}.rkt`;
`cli/telemachus-help.rkt`. **No route, no permission, no console code, no new
environment variable.** Design: `docs/design/in-product-help.md`, which also
specifies slice 2 (the prompt, the refusal, `POST /api/help`, the panel).

```sh
raco test test/help-tests.rkt                              # 15 cases, 12 controls, all biting
DATABASE_URL="postgres://…" raco test test/help-tests.rkt  # the whole file, both dialects
TMACH_EMBED_URL=… racket cli/telemachus-help.rkt ingest    # from a CHECKOUT (see HELP‑2)
racket cli/telemachus-help.rkt status                      # and what it holds, and whether it is stale
```

- **THE CORPUS IS THE INSTANCE'S, NOT A TEAM'S** (HELP‑3). `repo_objects.team_id`
  is NOT NULL, so putting the shipped manual there would ingest it **once per
  team**, charge each team's `storage.bytes`, list it in each team's documents and
  search and offer it to its knowledge-graph extraction. A plugin was the other
  candidate and cannot be one: a plugin may not add a permission (MTX‑9), own a
  sealed column (FEED‑5), add a quota dimension or add a console tab, and slice 2
  needs three of the four.
- **AND IT IS INGESTED, NOT READ OFF DISK, BECAUSE `docs/` IS NOT IN THE
  PACKAGE** (HELP‑2). `nix/telemachus.nix` sets `src = ../refimpl/racketmaximus`,
  so the documentation is in neither the store nor the container image: a
  boot-time read of `docs/` works in every developer's checkout and finds an
  empty directory on every packaged install, which is #119's shape exactly.
  `telemachus-help` is on the packaged wrapper list so an operator needs no build
  toolchain to fill the corpus from a checkout of the release they are running.
- **AN OPERATOR CLI, AND THE INGEST IS CHARGED TO NOBODY** (HELP‑1) — every
  model-backed workflow here runs as a principal and bills a team, the corpus
  belongs to no team, and there is no instance-tier quota subject. **THE REQUEST
  LOG IS A BOX A CLI DOES NOT FILL**, and that is the trap worth carrying
  forward: `model-request-logger` is filled by `server/main.rkt`, so the first
  working ingest wrote 111 requests to a model endpoint and logged **none** —
  invisible, because `log-model-request!` swallows its own failures (RED‑17) and
  an empty box is not even a failure. The CLI installs a logger; the rows carry no
  team, so they are in `model_requests` and not on `GET /api/model-requests`.
  Any future CLI that makes a model request has the same hole.
- **`help_chunks.vector` IS NOT SEALED, AND THAT IS THE ONE DIVERGENCE FROM
  `repo_chunks`** (HELP‑5). VEC‑3 seals that column because embedding inversion
  recovers much of a chunk's source text and the source is a team's document;
  here the source is the product's **published** documentation, so sealing would
  protect nothing and would add a column `rewrap` must walk — how a sealed value
  becomes silently unrotatable. Pinned by a case that runs with a key configured
  AND `TMACH_ENCRYPT_CONTENT` on, which is exactly when a content column seals:
  without it, the absence of a seal is indistinguishable from a forgotten one.
- **THERE IS NO `can?`, AND VEC‑28's APPROXIMATION GOES WITH IT** (HELP‑7). A
  paragraph of `docs/ops/container.md` is the manual for the software the asker is
  signed in to, so `k` candidates are scored and `k` are answered — no headroom,
  no memo, no recall hole. Spending is slice 2's question and is `chat:use` on the
  route (VEC‑35), which is about the model request and not about the documents.
- **WHAT IS EMBEDDED IS MORE THAN WHAT IS QUOTED** (HELP‑6): the vector is of
  `title / heading / text` and the offsets index the raw chunk, so **a passage can
  be retrieved for a word that appears only in its heading**. Stated because a
  reader comparing the quote with the question would otherwise not see why it
  matched. The first chunk of a document has no heading above it — nothing
  precedes offset 0 — which is the second reason the title is in the composition.
- **THE LOCALE IS AN EXACT SQL FILTER WITH A NAMED FALLBACK** (HELP‑12), and
  cross-lingual retrieval is NOT promised: whether `nomic-embed-text` puts a
  Japanese question near its English answer is unmeasured. The report says which
  locale answered, because a silent English fallback in a Japanese page is worse
  than an obviously untranslated one. The locale of a document comes from a closed
  set — the catalogs this build ships, via `available-locales`, now exported for
  this second asker — matched as a directory segment or a `.ja.md` suffix
  (HELP‑10); a two-letter GRAMMAR would tag any short directory as a language, and
  a mis-tagged document is invisible rather than wrong.
- **AN UNCHANGED FILE COSTS NO MODEL REQUEST** (HELP‑9), the sha1 rule
  `locales/ja.json` already lives by. `--force` exists because changing the chunk
  SIZE does not change the model name and so cannot be detected; a MODEL change
  can be, and `status` warns about it and tells you to `clear` first, because
  vectors from two checkpoints are not comparable and mixing them does not fail
  (EMB‑8).
- **MEASURED AGAINST THE REAL EMBEDDER** on the lab box (`nomic-embed-text`):
  92 documents and **1,605 chunks** (1,427 English over 65 files, 178 Japanese
  over 27), **114** embedding requests and **29.7 s** for the whole corpus from
  empty, **zero** for a re-ingest. A row is 3,072 bytes (768 float32), ~4.9 MB
  for the corpus. `vector-store.md` estimated 1,159 English chunks; CHUNK‑3's
  boundary search ends a chunk early, so there are slightly more and slightly
  shorter ones — within 20%. **The scan is ~55 ms for 1,427 chunks**, end to end,
  which is slower per chunk than #189 step 1's pure arithmetic: at this size the
  ROW READ dominates, so an index is not the thing to reach for first.
- **AND THE FIRST REAL PROBE HANDED #189's CALIBRATION ITS FIRST DATUM.**
  「認可はどのように決まるのですか？」retrieved `docs/book/ja/14-secrets.md` while
  `docs/book/ja/04-authz.md` — the chapter actually titled 認可のモデル — did not
  appear at all. That is CHUNK‑2's prediction arriving as evidence: a
  1,024-character chunk of Japanese carries roughly four times the tokens the
  English-derived default intends, so a Japanese chunk is a much larger span of
  meaning and a short question matches it less sharply. English prose questions
  were answered well (0.61–0.73); a question naming a SYMPTOM found the right
  file and the wrong section (0.576), which is where slice 2's score floor will
  have to sit.
- **The scripted embedder's tokenizer decided whether the Japanese cases could
  exist at all.** `[[:alnum:]]` is ASCII-only here, so a bag of words built by
  splitting on its complement left every Japanese fixture with no words and a
  ZERO vector — correctly refused by the store (VEC‑22), so twelve of fifteen
  cases failed naming the Japanese README. The fixture was wrong and the refusal
  was right.
- `check-true` on `member` again, the fourth appearance: `(and … #t)`.

## In-product help: the answer (HELP‑15…21, issue #183 slice 2)

Built 29 Oct 2026, which **closes #183**. `domain/help/answer.rkt`,
`POST /api/help` (`server/api/help.rkt`), the `ai.help.total` dimension, `help`
on `GET /api/whoami`, and `static/console/17-help.js`. **No migration.**

```sh
raco test test/help-tests.rkt test/console-tests.rkt   # 24 + 32 cases, 13 controls
bash test/server-smoke.sh                              # nine assertions on the DEGRADATION
bash test/e2e/validate.sh                              # §3e — no affordance when nothing can answer
```

- **"I DON'T KNOW" IS TWO LAYERS AND NEITHER IS SUFFICIENT** (HELP‑15/‑16): a
  score floor before any model call, and every cited path resolved against the
  passages actually retrieved afterwards. **The floor cannot be a relevance
  test, and the measurement is why**: the Japanese question that missed its
  chapter entirely still had a top hit at **0.651**, higher than the English
  question that found the right file at **0.576**. So it is 0.35, PROVISIONAL,
  and it answers only "is anything in this documentation near this question at
  all". `#:floor` is an argument because a calibration has to sweep it — and
  because the scripted bag-of-words embedder scores ~0.28 where
  `nomic-embed-text` gives 0.55–0.80, so a suite that pinned the constant by
  accident would turn a calibration into a test failure. Five cases failed that
  way first.
- **A PATH THE MODEL INVENTED IS DROPPED AND REPORTED.** That is the one failure
  this feature cannot have: a reader who follows a citation to a file that says
  something else is worse off than one who got no answer. An answer that cites
  NOTHING is `uncited` and still returned, because that is usually the model
  declining, which is what it was asked to do. The KG extractor can demand a
  verbatim substring because it extracts spans; prose has no such invariant, so
  this is as far as verification honestly goes.
- **PROSE WITH `[path]` MARKERS, NOT A SCHEMA** (HELP‑17), and VEC‑38 made the
  opposite call for `repo_retrieve` — both right for their reader: that one
  answers a MODEL, this one answers a PERSON. A `json_schema` here would be a
  liability, because most local servers ignore `response_format`, so a model that
  cannot produce the object would make help fail outright where one that cannot
  produce a bracket still gives a readable answer and says it cited nothing.
- **`ai.help.total`, AND DELIBERATELY NOT `ai.tokens.total`** (HELP‑21). The
  shipped completion budget is 2,000/day, so a question or three exhausts it and
  #183's own words are that help which stops at lunchtime is worse than no help.
  Its own dimension is EMB‑6's shape; `ai.requests` IS charged, because the
  dimension counts calls to a model and this is two of them. What it does not
  bound is stated: with no `ai.help.total` limit a team can spend provider tokens
  on help without it appearing in the budget an operator reads as spend.
- **AN ANSWER THAT CITES EVERY PASSAGE IT WAS SHOWN HAS CITED NOTHING** (HELP‑22),
  and the only real-model run is what found it. Asked something the documentation
  does not cover, the retrieval's top score was **0.488** — above the floor, by
  design — and `qwen2.5:7b` refused correctly AND THEN named all five passages by
  way of explaining what they were about, so five valid citations turned a refusal
  into a five-source answer. It is `unfocused` now, with the citations dropped and
  the passages kept. **Raising the floor is not the fix**: the genuinely useful
  container-healthcheck answer scored 0.587 against that question's 0.488.
  `HELP-INVENTORY-MIN` is 3 because citing one of one is what a good answer looks
  like — and the test could not fire the rule at all until it got a tree of its
  own, because the shared fixture has two English documents and the locale filter
  meant `k = 3` could never offer three. It passed reporting `#f`.
- **What the same run established, which is why that is a fix and not a retreat**:
  the key-rotation question produced a correct five-step answer out of the secrets
  runbook (0.693), "jobs stay queued and nothing is running" answered "a team out
  of AI budget" (0.768), the container question was accurate (0.587), and the
  Japanese job-queue question answered **in Japanese** out of the Japanese chapter
  (0.805). Warm latency 0.9–3.8 s; 18 s on the first call with the model cold.
- **THE ROUTE-PERMISSION GATE FOUND THE HANDLER'S `require-perm` MISSING ON THE
  FIRST RUN** — `POST /api/help declares "chat:use" — not enforced anywhere
  reachable from ep-help`. Exactly the defect that gate exists for. The
  permission is about the SPENDING, not the documents (HELP‑7), and the smoke
  pins it with a **viewer**: the first version asserted against a MEMBER, who
  holds `chat:use`, so it passed against a correct server and said nothing.
- **The failure vocabulary is closed and the status is 200** (HELP‑19):
  `unconfigured` / `empty` / `locale-empty` / `no-model` / `nothing-relevant` /
  `uncited`, `reason` absent when answered. With no chat model the PASSAGES come
  back instead of an error (HELP‑20) — `content_search: false`'s posture.
- **IT STAYS SYNCHRONOUS, DECIDED (HELP‑23, issue #238, 2 Nov 2026).** A question
  is TWO model calls — the embedding and the chat — and both are inside
  `POST /api/help`. The deciding factor is **the wire, not the latency**:
  0.9–3.8 s warm is inside any request budget, so what would force a job is that
  a pull executor's wire IS a job (`infer.chat`), and that is the day to make it
  one. Against it, `ai.concurrency` defaults to **2** per team, so queueing a
  Cmd+/ panel behind two running jobs is worse than the 3 s call it replaced —
  HELP‑21's objection through a different door. What is given up is stated: no
  job row, no progress, no elapsed time, no cancel. **Two things #238 named are
  NOT built** — a deadline naming the 60 s tailnet cut (which staying
  synchronous does not escape; a cold 18 s answer is within a factor of three of
  it) and showing the `tokens` the reply already carries, without which nobody
  can reason about `ai.help.total`. #233 is the same question for a longer call
  and may legitimately go the other way, because the trade turns on the
  measurement.
- **The overlay is shell-resident, so A LIVE BOX NEEDS A RESTART**, like #182's
  two. It hooks the one delegated `keydown` listener **after** `paletteKey`, and
  the order is asserted rather than commented: the palette owns `Esc` while ITS
  overlay is open and `helpKey` claims it only while its own is. Asking is ONE
  send on #174's shape — the flag is the guard and the pending state, nothing
  awaits between the check and the set, and the `finally` is what stops one
  network error leaving the button dead.
- **The affordance is HIDDEN when help cannot answer**, off `S.me.help.reason`;
  `locale-empty` is NOT hidden, because the corpus exists and the answer arrives
  in another language. `help-any?` is an EXISTENCE test, not a count: whoami asks
  it on every render pass.
- **A python-scripted edit ended a bash literal with a DOUBLED QUOTE** and bash
  swallowed the remaining 40 lines of the smoke in silence — five passing
  assertions and then no verdict line at all. `bash -n` catches it in
  milliseconds, and the missing `server-smoke: PASS` is the tell.
- **A class that matches no rule fails nothing** (#178 again): `.sec` is scoped
  to `.bx-ed` and `.small`/`.plain` do not exist. Grep the stylesheet first.

## How good is it? the evaluation harness (CLS‑29…33, issue #87 req 6)

Built 25 Oct 2026 — the last piece of #87 this build can hold. One tool
(`doc_classify_eval`), the scoring in `classify.rkt` pure of the repository, and
a one-step spec (`classify-eval`). No migration, no route, no engine change.

```sh
raco test test/classify-eval-tests.rkt   # 15 cases, ten controls
bash test/doc-pipeline-smoke.sh          # the "== 5e." block, 36 assertions
```

- **THE GROUND TRUTH IS AN OBJECT ATTRIBUTE** (CLS‑29), `doc_type_expected`, one
  namespace along from the three keys the classifier's own answer lands in. A
  manifest of (object id, label) pairs passed to the call was the alternative and
  is a file somebody has to keep in step with the repository; an attribute makes
  the fixture set a thing the team curates in place, grows one document at a
  time, and lists with `?attr=doc_type_expected:invoice` for nothing. **The
  harness DECLARES the field itself**, additively, through the same
  `repo-fields-declare!` `record-type!` uses — LAY‑4 refuses an undefined key, so
  without that nobody can label a fixture at all and the tool would answer "no
  fixtures" for a reason the operator cannot act on. The first run is the setup,
  and the smoke pins it.
- **A FIXTURE'S OWN LABEL IS HELD TO THE LABEL SET** — CLS‑5 and CLS‑15 pointed
  at the third party who can get it wrong. "Invoice" or a trailing space is one
  keystroke away and no backend can ever agree with it, so an accuracy figure
  computed over it blames the classifier for somebody's typing. Excluded from the
  counts and named in `excluded`; refusing the whole run would let one typo make
  the report unobtainable.
- **A BACKEND THAT DECLINES ABSTAINED; IT WAS NOT WRONG** (CLS‑30), and the whole
  report turns on it. The rules backend is designed to answer only when a rule
  matched (CLS‑1 puts it first because it is certain when it speaks), so scoring
  silence as an error makes a careful rule set look worse the more careful it is
  and sends an operator to loosen the rules that are carrying the load. Accuracy
  is over what it ANSWERED, `coverage` over the set, and **both are needed**: a
  backend that answers one document perfectly is 100% accurate and useless. An
  **error** is a third outcome, because a model that refused twenty of
  twenty-five fixtures is the finding and "abstained" would read as caution.
- **EACH BACKEND IS RUN SEPARATELY, WHICH PRODUCTION NEVER DOES.** In a chain the
  second backend is only asked about what the first declined, so a chain run
  measures the rules backend fully and the model on a biased remainder. **The
  chain is reported too and costs nothing** (CLS‑31): it is "the first backend
  that answered", derived from the outcomes in hand, so no second pass and no
  second copy of the chain rule. It is already showing something neither column
  does — rules answered one of three and was right, the model answered two and
  was right about one, and the chain got both.
- **THE TWO CONFIDENCE MEANS CALIBRATE THE REVIEW HOOK** (CLS‑32).
  `classify-review-extract` parks a run below `min_confidence`, and that knob is
  worth setting only when wrong answers arrive less confidently than right ones.
  Both means at 0.9 means the threshold cannot separate them, which no accuracy
  figure can say.
- **AN EVALUATION WRITES NOTHING** (CLS‑33), and it is the decision the tool
  turns on. Writing would overwrite the type on a document a run had already
  classified — measuring by destroying what was measured — **move `doc_type`,
  which since CLS‑23 WAKES A TRIGGER**, so evaluating a fixture set would start
  pipelines over the fixtures, and leave the second run scoring the first run's
  output. So the permission is `files:read`. No report DOCUMENT either: a derived
  document needs a source to derive FROM, and a report is about a set.
- **ONE STEP AND NO `map`**, the opposite shape from req 5 one slice earlier.
  `map` fans out work done to each of N documents; this produces ONE AGGREGATE
  and the engine has no reduce step kind, so a `map` would scatter the report
  across N children with nothing to add them up. The spec exists to make the tool
  REACHABLE — no route runs a single tool — and to get it quota-admitted.
- **THE SCAN IS NOW ONE FUNCTION WITH TWO ASKERS.** `scan-objects` in
  doc-tools.rkt owns the paging, the two caps and `truncated`'s two meanings;
  req 5's lister and req 6's fixture walk pass a page filter. Requirement 6 was
  written with a loop of its own first, and that is `executor-can-run?`'s drift in
  miniature — two copies of a termination rule, one with no test behind it. A
  positive control on the shared loop now fails req 5's two CLS‑27 cases.
- **A NESTED `status` FIELD BROKE EVERY RUN READER IN THE SUITE.** The report's
  per-document rows first carried `status`, and `wait_run` read a run's state with
  `grep -oP '"status":"\K[^"]+' | head -1` — so the FIRST status in the document
  became a backend's, every run read as "answered", and four blocks polled to the
  end of their patience while still passing their figure assertions. `ocr-smoke.sh`
  records the same lesson from the other side ("match the RUN's status, not a
  substring"). The field is `outcome` now AND `wait_run` parses JSON; the other
  smokes still grep, and they get away with it because the top-level key sorts
  first.
- **`(* 1000.0 0)` IS AN EXACT 0 IN RACKET**, so a ratio of
  nothing-out-of-something came back as `0` where every other figure in the column
  was a decimal. Both are legal jsexprs, so nothing failed. `exact->inexact`
  first. A ratio with an empty DENOMINATOR is `'null`, never 0 — 0 reads as "it
  got everything wrong" where the truth is "it was never asked".
- **A ROW'S `answers` IS KEYED BY SYMBOLS, because the report is a jsexpr.**
  `jsexpr->string` refuses a string key, and the first version failed three steps
  away inside the engine naming neither the tool nor the field.
- **`(last pipeline:workflows)` IN A TEST IS A LANDMINE.**
  `classify-backfill-tests.rkt` registered the plugin's last workflow and then
  looked the backfill up by slug; appending a fifth workflow made it register the
  EVALUATION, and the failure named a materialization that was working perfectly.
  Both suites find their workflow by slug now.
- **A POSITIVE CONTROL FOUND THE WRITES-NOTHING TEST WAS WEAK**, which is the one
  that matters most here. Patched to write `doc_type`, the tool still passed —
  because LAY‑4 refuses an undefined key and `repo-set-attributes!` answers a
  STRING rather than raising, so on a team with no `doc_type` field the control's
  write was silently refused. The case declares `CLASSIFY-FIELDS` now, making it
  the team a real write would land on. Req 5's suite paid for the same shape from
  the other side.
- `differ()` had to be added to `doc-pipeline-smoke.sh` — it existed only in
  `server-smoke.sh`, and "these two must not be equal" written with `refute` is a
  grep that passes the moment one value is a prefix of the other. Grep for a
  helper before using it; third appearance of that shape.
- Still not built, by the issue's own numbering: the embedding nearest-label
  backend (**req 2c**), which needs an embedding wire, store and meter this build
  does not have and belongs in its own issue. Everything else on #87 is done.

## What the model is NOT told: redaction (RED‑1…9, issue #91 req 1)

Built 25 Oct 2026 — requirements 1 and 5 of #91. `domain/repo/redact.rkt` (the
detectors, pure of the repository), `domain/repo/redactions.rkt` (the sealed row),
`doc_redact` in doc-tools.rkt, migration `0061-redactions`, and a one-step
`redact-document` spec. Requirements 2, 3 and 4 — `redact: true` on the AI steps
with rehydration, executor request logging, and the per-org block on unredacted
text reaching a disallowed executor — are later slices.

```sh
raco test test/redact-tests.rkt test/dump-leak-tests.rkt   # 16 + 7 cases, eleven controls
bash test/doc-pipeline-smoke.sh                            # the "== 5f." block, 26 assertions
```

- **THE DETECTORS ARE NAMED, NOT WRITTEN** (RED‑1). The requirement says "regex
  (emails, phones, SSN-like, …)" and those are the CLASSES to find, not a
  facility for writing patterns: an operator-authored regexp run against the text
  of a document the operator does not control is a denial of service with the
  operator's own configuration as the weapon — CLS‑2's call, `fields.rkt`'s and
  `bind.rkt`'s. Here it costs the caller nothing: nobody wants to write an email
  pattern. The refusal says WHY it is closed, because "let me write my own" is the
  obvious next request. **An NER backend is requirement 1's optional third
  detector and is not built** — it would make redaction cost a model request,
  which is what redaction exists to make safe.
- **`dictionary` TERMS ARE LITERAL STRINGS**, `regexp-quote`d, so a term with
  metacharacters in it is a term. And **its token is keyed on the TERM, not the
  matched text**: a term matches case-insensitively, so "Lee" and "LEE" are one
  person, and keying on the match gave them two tokens — the model shown two
  people where the caller named one. The test found it.
- **A TOKEN IS STABLE WITHIN ONE DOCUMENT AND DELIBERATELY NOT ACROSS THEM**
  (RED‑2). Within, because that is the whole reason a span becomes a token rather
  than a black box — the model can see one person appears three times. Across,
  never: a token meaning the same person everywhere is a PSEUDONYM, and a
  pseudonym is a join key, so two redacted documents would tell their reader they
  concern the same person.
- **THE DETECTOR LIST IS THE PRIORITY ORDER, LOOSEST LAST** (RED‑3), with overlaps
  settled by the longest match and ties by that order — never by the order the
  caller named them, or the same document redacted by two callers would come back
  differently. `phone` is last because it is loose by a wide margin, and with it
  first the fixture's `2026-10-14` came back `<PHONE_1>` and its `078-05-1120`
  `<PHONE_3>`: the redaction was complete, and the **quality report** was wrong
  about a letter whose dates requirement 5 exists to count.
- **TEXT ALREADY CONTAINING A TOKEN IS REFUSED** (RED‑4), not escaped. A literal
  `<PERSON_1>` in the source makes the model's reply ambiguous between a span this
  redaction replaced and a string that was always there, and rehydration would
  then write a real name where the document had no identifier — the one failure
  mode here that INVENTS data rather than losing it. A per-redaction nonce was the
  alternative and makes every token unreadable to the model.
- **THE MAP IS SEALED WHENEVER A KEY EXISTS** (RED‑5) — `#:credential`, never
  gated on `TMACH_ENCRYPT_CONTENT`. The flag is named for #85's signing
  secret; the property it names is "seal whenever a key is configured", and a
  column holding `<PERSON_1> -> Arun Patel` for every redacted document needs that
  more than anything else in the schema. Under the content switch, whose default
  is OFF, the ordinary instance would store the identifiers in the clear — a
  feature doing the opposite of its name on the documented default, #119's shape.
  It is in `CREDENTIAL-SECRETS` too: a sealed column `rewrap` does not walk is
  silently unrotatable, and an unopenable map is a document that can never be
  rehydrated.
- **THE WHOLE-DATABASE SCAN IS WHAT CHECKS THAT**, not a list of sites — #83's
  lesson, where the scan beat the enumeration twice. `dump-leak-tests.rkt` gained
  a redaction probe and the pair that makes it mean something: with **no key** the
  scanner finds the map in the clear, with a key and the content switch off it
  does not.
- **NOTHING SERVES THE MAP** (RED‑6). `routes.rkt` gained nothing, which is how
  "never leaves the instance" is kept by construction. The same rule applies to
  what IS served: the tool result carries the TOKENS and never the values, because
  a tool result reaches a step's stored output, the agent transcript and a console
  pane — three more copies than the sealed row has.
- **OPENING A MAP NEEDS `files:read` ON THE SOURCE** (RED‑7) and nothing more: the
  map is a strict subset of that document's text, so a stricter rule protects
  nothing and would stop rehydration. A refusal and a miss are ONE answer,
  collapsed in one place (`readable`) — that somebody redacted a document you
  cannot see would itself say it exists and had identifiers in it.
- **THE REDACTED TEXT IS A DOCUMENT** (RED‑8), `<key>.redacted.txt` through
  `derive!`, because "show me what you would have sent" is the only way a person
  can audit a redaction. The DOCUMENT goes first and the row second — CLS‑11's
  order read the other way round, since the row is the only copy of the map.
- **A DOCUMENT WHOSE TEXT CANNOT BE READ IS A REFUSAL, NOT AN EMPTY REDACTION.**
  `doc_classify` classifies a photograph from its content type (CLS‑9); this
  cannot, because a redaction of nothing reads as safe to send. So it goes through
  `doc_text`, which refuses by name including the scan that needs OCR.
- **WHAT IT DOES NOT PROTECT, STATED** (RED‑9): the dictionary terms are the
  caller's own input, and the engine stores every run's input and hands it back on
  `GET /api/runs/:id` to anybody with `workflows:read` — so the names somebody
  asked to have redacted are visible to colleagues. FEED‑13's line. Requirement 2
  is where the terms stop being a run input. Asserted in BOTH suites, so the
  refutations beside them cannot be read as "the run is clean".
- **A CONTROL HARNESS THAT GREPS FOR "failure" ALWAYS AGREES WITH YOU.**
  `dump-leak-tests.rkt` prints "(control, failures) the needle is in: …" as
  ordinary output, so every control against that file reported that it bit —
  including the RED‑5 one, which is the only check that the map is sealed at all.
  Read the verdict off `raco test`'s summary line. The same fix exposed a control
  that genuinely did not bite: the longest-match case used two spans beginning at
  DIFFERENT offsets, so the position sort settled it and the length comparator
  never ran.
- **`check-true` DEMANDS EXACTLY `#t` while `member` answers a TAIL**, so
  `(check-true (member x xs))` fails while printing the list that proves it right.
  Second appearance; `(and … #t)`.
- **`repo-open` ANSWERS TWO VALUES, the OBJECT then the port.** Taking one is
  "result arity mismatch"; taking them the other way round hands `port->string` a
  hash. One test case made both mistakes in turn.
- **NEVER RUN TWO UNIT SUITES AT ONCE: four test files BIND FIXED PORTS.**
  `federation-tests` (8921), `mcp-tests` (8913), `model-transport-tests`
  (8932–8934) and `model-routing-tests` (8941) listen on hardcoded ports, so a
  `nix build` racing a `DATABASE_URL=… raco test` fails **8 of 1565** with
  `Address already in use` and `Connection refused` in four files that have
  nothing to do with whatever is being built. It reads exactly like a real
  regression and it is a scheduling mistake. The same rule the S3 and server
  smokes already carry ("run them one at a time"), and it applies to the unit
  suite too.

## A step that redacts before it asks (RED‑10…14, issue #91 req 2)

Built 26 Oct 2026 — requirement 2. `doc_extract_fields`, `doc_classify`,
`doc_translate` and `POST /api/ai/chat` take `redact`, build their request from
the redacted text and put the values BACK before anything is stored. The
plumbing is `apply-redaction` / `rehydrate` in `redact.rkt`, shared by all four.

```sh
raco test test/redact-tests.rkt   # 26 cases, eleven controls
bash test/server-smoke.sh         # the chat `redact` block, 12 assertions
bash test/doc-pipeline-smoke.sh   # the "== 5g." block, 12 assertions
```

- **THE ISSUE'S ACCEPTANCE CRITERION IS THE TEST**: a fixture letter goes to a
  stub executor, the stub receives only tokens, and the stored extraction
  contains the real values. Both halves asserted one value at a time, because
  "the redaction worked" is exactly the claim a single grep makes vacuously.
- **REHYDRATION IS ONE REGEXP PASS WITH A LOOKUP** (RED‑10), never a replacement
  per map entry. The obvious implementation is wrong as soon as a document has
  ten of anything: replacing `<PERSON_1>` first rewrites the first eight
  characters of `<PERSON_11>`. Sorting longest-first fixes that collision and
  leaves the general hazard — a VALUE containing a token-shaped string would be
  rewritten by a later pass. One pass cannot do either.
- **AN INVENTED TOKEN IS LEFT VERBATIM AND REPORTED** (RED‑11). Guessing the
  nearest would put a real name into an answer about somebody never mentioned;
  failing the step would throw away a whole extraction over one hallucinated
  string in a rationale. Left alone it is VISIBLY wrong to whoever reads the
  field, and `unknown_tokens` comes back.
- **THE VALUES GO BACK BEFORE THE SCHEMA IS APPLIED.** The schema is the
  CALLER's and describes real values, so a `pattern` on a telephone number would
  refuse `<PHONE_1>` — and the refusal would quote the token. `extract-fields`
  returns THREE values now (the third is the unknown list), which is a breaking
  change to an internal export; two call sites needed a line.
- **THE MAP IS NOT PERSISTED WHEN REDACTION IS INTERNAL** (RED‑12), and that is
  the point of doing it inside the step. `doc_redact` stores one because its
  output is a document something later may rehydrate against; a step redacts and
  rehydrates in one call, so a stored map would be a concordance of identifiers
  kept FOR NO READER. Asserted over `repo_redactions` in both suites.
- **`doc_classify` REDACTS FOR THE MODEL AND MATCHES ITS RULES ON THE REAL
  TEXT** — the one place requirement 2 cannot just swap the input. A rule is
  deterministic, local and never leaves the process, so matching it on tokens
  buys nothing and costs correctness. `classify` gained `#:llm-text`, defaulting
  to `#:text`, so existing callers are unchanged. A **rules-only** chain redacts
  nothing and reports `applied: false`: claiming otherwise would claim a
  protection no model needed. Only the RATIONALE can carry a token back — the
  label is held to the set by an `enum`, so a token there is refused earlier.
- **`doc_translate`'s ROW AND ITS DOCUMENT DELIBERATELY DIFFER.**
  `translations.source_text`/`.result_text` hold the REDACTED pair — what crossed
  the wire, strictly less content at rest than before — while the derived
  document is the rehydrated translation, which is what a reader wants.
- **`redact` TAKES A STRING PROMPT AND REFUSES CONTENT PARTS** (RED‑13): a parts
  prompt may carry an IMAGE no detector can read, so redacting the text beside it
  would claim more than it did.
- **THE STREAM REFUSES `redact` RATHER THAN IGNORING IT** (RED‑14). A token can
  be split across two SSE events, so putting values back means buffering the
  whole answer — the one thing a stream exists not to do. Half-rehydrated text is
  worse than a refusal: a name beside a token, with no way to tell which parts
  were put back.
- **THE PUBLISHED PIPELINES ARE UNTOUCHED and the smoke publishes its own spec**
  — `pdf-form`'s pattern, because adding an input to a published spec breaks
  every caller. **A hand-written spec uses the WIRE grammar**
  `${steps.<id>.output.*}`, not the macro's `(out text result)` sugar; the first
  version wrote the sugar and the validator refused it while naming every form it
  accepts.
- **TWO OF ELEVEN CONTROLS DID NOT BITE, AND BOTH WERE REAL TEST GAPS.** Nothing
  exercised a rule that depended on text redaction destroys, so matching rules on
  the redacted text passed everything; and nothing exercised a schema a token
  would fail, so swapping validate-and-rehydrate passed too. A third case then
  found its own trap: with `phone` as the only detector the fixture's ISO date is
  also a phone match, so `<PHONE_1>` there is `2026-10-14`.

## What is logged about a model request (RED‑15…23, issue #91 req 3)

Built 25 Oct 2026 — requirement 3. Migration `0062-model-requests`;
`domain/ai/egress.rkt` (pure: where a backend is and what it declares) +
`domain/ai/requestlog.rkt` (the row); a logger BOX in `executor.rkt`;
`GET /api/model-requests` behind `audit:read`.

```sh
raco test test/requestlog-tests.rkt test/dump-leak-tests.rkt   # 17 + 8 cases, fifteen controls
bash test/pull-smoke.sh                                         # the "== 3c." block, 15 assertions
```

- **THERE WAS NO MODEL-REQUEST LOG AT ALL** (RED‑15). The requirement reads like
  a narrowing of one; `ai.requests` is a COUNTER in the quota ledger and can
  never answer what was sent, where it went, whose call it was, or whether it was
  refused. The table is defined by what is not in it: no prompt column, no reply
  column, no excerpt.
- **THREE PATHS LEAVE THIS PROCESS, NOT ONE** (RED‑16), and `model-exchange`'s
  own header saying it is "the ONE place" is true only of non-streaming push and
  local calls. `run-chat-stream` calls `openai-llm-stream` directly, and a PULL
  executor's content leaves by the JOB ROW to another host. A log covering only
  `model-exchange` would be silent about exactly the two paths somebody would
  check, so `transport` is `push` / `stream` / `pull`. **The SIMULATED echo is
  NOT logged**: nothing left the process, and a row would make the log answer
  "yes, this was sent" about a call nobody made. A `pull` row claims **no
  endpoint** — the platform does not know which model URL a worker will call, so
  it says nothing rather than guessing, and the row consequently reads as
  off-this-box, which is honest.
- **"PROMPT HASH" IS THE RIGHT SHAPE AND A BARE SHA‑256 IS THE WRONG PRIMITIVE**
  (RED‑18). `sha256("Arun Patel")` is the same digest on every machine in the
  world, so a bare hash makes this table a confirmation oracle over the exact
  identifiers requirement 1 keeps out of a prompt. `secret-digest` is an HMAC
  under the instance key, and **it lives in `secretbox.rkt` beside the key** —
  exporting the bytes so a caller could HMAC with them would give the key two
  homes, which is the one thing that module exists to prevent. With no key it is
  a plain SHA‑256 and `digest_alg` SAYS so; a rotation makes earlier digests
  incomparable and there is nothing to re-wrap, so `digest_key_id` records which
  key answered rather than letting a reader conclude the text changed.
- **A FAILURE AND A REFUSAL ARE ROWS TOO** (RED‑19). A 502 from somebody else's
  gateway, and a call this instance would not make, are what an operator auditing
  a hosted backend came to read; a log of successes agrees with every happy path.
  `error_kind` is a short CLOSED label and never an exception message — #83 r4's
  reason, and the diagnostic already has a sealed home on the job row.
- **`no_content_logging` IS AN ASSERTION NOTHING CAN VERIFY, AND WHAT IS ENFORCED
  IS THAT SOMEBODY MADE IT** (RED‑20). `TMACH_REQUIRE_NO_CONTENT_LOGGING=1`
  refuses a model request to a backend that is not on this box until its own
  operator has declared, per executor, that the backend does not log content —
  raised BEFORE the body is composed, because a check after the POST is a report
  and not a policy. **Off by default**, every default-bearing knob's rule; unset,
  the hosted backend is still used and the row says `content_logging:
  "undeclared"`, so the gap is VISIBLE rather than assumed. The declaration rides
  in the LAY‑9 capability document, so it needs **no migration and no new code to
  set** and `observe-capabilities!`'s additive merge preserves it. An absent LAY‑9
  capability means unknown-and-permissive, which is right for "can you tool-call"
  and is NOT what this field means: here the absence is the thing being reported.
- **"HOSTED" IS THE LOOPBACK PREDICATE, NOT A NEW ONE** (RED‑21).
  `loopback-bind?`'s normalizing wrapper is hoisted into `peer.rkt` as
  `loopback-host?` and all three askers use it — a fourth copy would drift from
  the three that agree. Loopback is not hosted, so the ordinary single-box
  instance talking to ollama is outside the policy entirely; `10.x` IS hosted
  (peer.rkt's own rule), and **an endpoint nobody can parse is hosted too** —
  the policy is for backends nobody can place, so an unreadable one must not be
  exempted by its own unreadability.
- **The log is `audit:read`** (RED‑22) — the team's own trail of its own calls,
  so admin and the company stewards and never a plain member, because the digest
  is information about CONTENT (#84's rule, where who-read sits behind
  `files:manage` because it is information about people). The stored endpoint is
  the HOST only, never the key and never the query (FEED‑6).
- **TWO CLOSED VOCABULARIES, AND THIS TIME THE WRITER ENFORCES THEM** (RED‑23).
  `READ-DOORS` and `QUESTION-TYPES` are gated by a static source scan because a
  `read-context` is built on the path of every read, where raising would 500 a
  download. Here a raise is right, and the difference is the one property this
  writer has: its caller already swallows a failure, so an invented status costs
  a row and a named line on stderr and can never cost anybody their answer.
- **A CONTROL THAT CANNOT BITE IS A GAP, AND BOTH OF MINE WERE REAL.** `timeout`
  and `unreachable` sat in `ERROR-KINDS` with nothing producing them — this
  slice's own #113 — until the classifier read `llm.rkt`'s
  `exn:fail:model-retryable` reason, PULL‑14's seam. And the logger's handler was
  a catch-all, so narrowing it to `exn:fail?` could not fail a test until a case
  raised a non-failure and asserted it ESCAPES: the model deadline shuts a
  custodian down and the drain stops the server with a break, so a logger
  catching either turns a stop into a hang.
- **`rackunit`'s `test-case` HANDS ITS BODY'S LAST VALUE BACK when the body has
  internal definitions**, and `putenv` answers `#t` — so a case that restored an
  environment variable last printed a bare `#t` into the suite output, which
  reads like a leak and is not one. Restore through a wrapper answering void.
- **`test/pull-smoke.sh` had no `refute`**, the fourth file caught by that shape:
  it runs as an unknown command, nothing sets `fail`, and the suite reports PASS
  with the assertion silently absent.
- **The whole-database leak scan has nothing new to say here, and that IS the
  property**: the table has no content column, so #83's strong pair cannot be
  written — there is nothing to switch off that would make the scanner find a
  prompt. `dump-leak-tests.rkt` establishes that the scan is LIVE and that no
  `model_requests` column is among its hits; the row-by-row scan over `SELECT *`
  in `requestlog-tests.rkt` is what catches a column added later.
- **#91 is COMPLETE as of requirement 4** — the section below.

## Where a labelled document's text may go (RED‑24…33, issue #91 req 4)

Built 26 Oct 2026 — the teeth of #91, and the last of it. `domain/ai/sensitivity.rkt`
(the policy, two `instance_settings` documents); a second box in `executor.rkt`
filled by main.rkt; `GET/PUT /api/executor-policy` and
`GET/PUT/DELETE /api/org/executor-policy`. **No migration.**

```sh
raco test test/sensitivity-tests.rkt   # 21 cases, twenty controls, all biting
bash test/doc-pipeline-smoke.sh        # the "== 5h." block, 24 assertions
```

- **THE LABEL IS THE LAY‑4 OBJECT ATTRIBUTE `sensitivity`**, so a team defines
  the field exactly as it defines `project` — and the platform does NOT declare
  it for them, because nothing in the AI path sets it. The policy names labels;
  the team's field definition makes a label settable; the refusal names the
  labels the policy lists when the two have drifted. The key is fixed, like
  `doc_type` (CLS‑7).
- **OFF UNLESS CONFIGURED, and the two absences differ.** No policy document at
  either tier → nothing is refused, whatever a document is labelled (a team
  already using an attribute called `sensitivity` for something of its own must
  not have every AI step refused by an upgrade). With a policy: **no label** is
  allowed (nobody asserted anything), a label **no tier mentions** is REFUSED.
  The second is the opposite of LAY‑9's permissive unknown, deliberately — the
  only way to reach it is to remove a label from the policy while documents still
  carry it.
- **THE ALLOWLIST IS FOR UNREDACTED TEXT**, as requirement 4 is written.
  Tokenised text may go to a backend that is not on the list, because making that
  safe is what requirements 1 and 2 are for; `allow_redacted: false` on a label
  puts the list back in charge of everything. A **loopback** backend is outside
  the policy entirely (`content-logging-refusal`'s exemption, for its reason), so
  the ordinary single-box instance talking to ollama is unaffected. A **pull**
  executor has no endpoint and counts as hosted — its content leaves by the job
  row.
- **The unnamed configured model is `default_model: true`, never a reserved name
  in the list** — a member spelled `"default"` would collide with an executor
  somebody legitimately called that, invisibly.
- **The tiers TIGHTEN WHERE BOTH SPEAK**: for a label both documents name, the
  executors are the INTERSECTION and both flags are ANDed; a label only one tier
  names is that tier's to decide. An unmentioned label meaning denial would make
  the instance operator enumerate every company's own vocabulary first.
- **THE GATE IS `egress-refusal` IN executor.rkt**, one function the three
  transports share, asking a BOX `main.rkt` fills — RED‑16's reason, since
  `model-exchange` is not the only place content leaves and all three sites had
  to be gated by hand one requirement ago. The label reaches it through
  `current-egress-document`, bound by **`with-document-egress`, one binder with
  four askers**, which also carries the `current-utility-executor` parameterize
  each of those four tools used to spell itself. In `doc_classify_eval` it is
  bound **per fixture**: the label is a property of each document.
- **`make-egress-policy` lives in the domain, not inline in main.rkt**, because
  the acceptance test installs the same decision the server does — a copy would
  agree with any change to it. Its request context is a THUNK, because
  `current-request-principal` is in `server/kit.rkt` and a domain module
  requiring kit instantiates the connection pool (#123's rule).
- **The ORG is the DOCUMENT's**, not the caller's: on a cross-team share the two
  differ, and the owning company's policy governs its own documents.
- **A refusal is AUDITED** (`ai.egress.refused`, the DOCUMENT's team — the eighth
  appearance of that `#:team-id` shape) with the label, the executor, the
  backend's HOST and the reason, and **never the text or the object key**. A
  failed audit write does not rescue the request.
- **A typo in the executor list fails CLOSED, so it is REPORTED and not refused**
  (`unknown_executors` on the read) — the opposite call to `PUT /api/model-roles`,
  where a typo was silent. **A policy that cannot be READ refuses**, unlike the
  request log, which swallows its failures: only a labelled request ever asks, so
  a broken database cannot stop every model call.
- **What is outside the policy, stated**: text with no document —
  `doc_extract_fields` given `text` and no `object`, `POST /api/ai/chat` with a
  free prompt, the agent's tool results. Requirement 4 governs documents, and any
  caller can paste content it read elsewhere.
- **A control that does not COMPILE has not bitten**, and one of mine did not:
  removing the binder's argument left `src` unreferenced and the run failed with
  a Racket error rather than a red assertion. And `default_model`'s tightening
  was declared and exercised by nothing until a control could not bite — this
  slice's own #113.
- **`doc_classify`'s tool RESULT calls the answer `label`; `doc_type` is the
  attribute it writes.** Two cases asserted the wrong key and failed for a reason
  with nothing to do with the policy.
- **`PUT {"labels": {}}` IS STILL A CONFIGURED POLICY**, so it refuses every
  label it does not mention — which is every label. `DELETE /api/executor-policy`
  is the only way OFF at the instance tier (RED‑34), and it exists because a
  smoke fixture left an empty policy and a labelled document behind and the
  knowledge-graph section 150 lines later stopped being able to read it. The org
  tier always had its `DELETE`; the asymmetry is how the hole hid.
- **`audit-list` STILL does not project `meta`, and this is the second time that
  has bitten.** The smoke's first version asserted the label inside it — which
  failed — and the two `refute`s beside it, for the text and the document's key,
  **passed vacuously**, because the field is not in that response at all. Assert
  a meta's contents over the ROW; what HTTP can answer about an entry is the
  action, the result, the resource and the actor.
- **A smoke block that follows another one inherits its MOCK REPLY FILE.** §5g
  leaves the mock answering `MOCK` to anything but an extraction prompt, so §5h's
  positive control — a step that must SUCCEED — failed on a classification the
  model never scripted. The needle is the classifier's own system prompt, `You
  classify a document`.
- **An unroutable address blackholes rather than refusing**, so a test that
  proves a request was NOT stopped by letting it try costs the whole
  `TMACH_MODEL_TIMEOUT`. Assert the refusal (which precedes any socket), and
  the not-stopped half against `egress-refusal` directly.

## The operator's own names: `TMACH_*` with the old ones still working (ENVN‑1…9, #128 job 2)

Built 27 Oct 2026. `tmach-env` in `config.rkt` is the ONE place an
operator-facing variable name is composed. **No migration, no new variable, and
nothing anybody has deployed stops working.**

```sh
raco test test/env-names-tests.rkt          # 11 cases, and the gate
bash scripts/check-config-reference.sh      # 93 variables, both directions
```

- **A DUAL READ, NO FLAG DAY, NO DEADLINE** (ENVN‑1). `TMACH_<name>` is the name;
  the old spelling still answers; the new wins when both are set; an empty value
  is absent under either, so setting the new one to `""` falls THROUGH rather
  than masking the old. There is deliberately no horizon: a deprecation with a
  date is a promise to break somebody later, and two reads cost one `cond` arm.
- **THE SUFFIX IS THE ARGUMENT** (ENVN‑2) — `(tmach-env "PORT")`, never the full
  name. This is the whole design, because **a missed site goes on working**: the
  old name is the fallback, so a miss surfaces only for the operator who sets the
  new name and nothing else. Composing the name once is what makes a miss
  impossible rather than unlikely.
- **THE NUMERIC HELPERS TAKE THE VALUE** (ENVN‑4): `(pos-env (tmach-env
  "OCR_TIMEOUT") 20)`. So every variable is spelled exactly once in the tree and
  no gate has to know which helpers forward to the accessor.
- **AN `unset` MUST CLEAR BOTH SPELLINGS** (ENVN‑7). The harnesses unset
  `PLUGINS`/`PLUGINS_LINKS` because a developer exports them in their own shell;
  with a fallback in place, clearing only the new name lets the old one leak a
  downstream plugin into every harness. A regression this change would have
  INTRODUCED — caught by reading the diff, not by a test.
- **THE SUITE SETS THE NEW NAMES; ONE FILE KEEPS THE OLD** (ENVN‑6). A suite
  setting only the old names exercises the fallback every run and the primary
  read never, which is how a dual read rots into a single one pointing the wrong
  way. `test/env-names-tests.rkt` is the only file that may mention the old
  spelling, besides `config.rkt` which defines it.
- **EIGHT COPIES OF THE SAME HELPER BECAME ONE** (ENVN‑9) — `env*` plus seven
  local `env` definitions, all treating `""` as absent. That property is
  load-bearing: CI's sqlite leg sets `DATABASE_URL` to the empty string (#123).
- **Not in this change**: the `X-Telemachus-*` headers (the CLIENT picks the
  spelling there, so it is a different dual-read question), the
  `cli/telemachus-*` command names (muscle memory and every unit's `ExecStart`)
  and `data/telemachus.db` (a path inside a volume — a migration, not an alias).
  Four surfaces half-done would be worse than one verified.

**THE GATE HAS BEEN DEFEATED FOUR TIMES, AND EVERY FIX MADE THE RULE LESS CLEVER.**
This is the part worth reading before writing another source-scanning gate:

- **It followed a `result` symlink into the Nix store** and read a PACKAGED COPY
  of the source from before the change — reporting offenders already fixed.
  `grep` said zero; the gate said twelve. Use `#:follow-links? #f`, and anchor
  the root with `define-runtime-path`, never `current-directory`.
- **It enumerated the helpers it knew about** (`getenv`, `env`, `env*`) and three
  more existed (`pos-env`, `env-int`, `env-num`). What caught it was the OTHER
  gate: `check-config-reference.sh` reported six variables documented-but-read-
  nowhere, by name. Two gates on adjacent properties caught what neither would.
- **It matched fully-quoted literals only**, so operator-facing MESSAGES naming
  the variable inside a longer format string sailed past — three suites failed on
  `"…(<old>_MAX_JOB_SECONDS=~a)"`. 64 lines across 30 files; the rule is now "no
  mention on a non-comment line".
- **A SINGLE RAW CONTROL CHARACTER IN A RACKET SOURCE FILE TURNED THE GATE'S OWN
  OUTPUT INTO ITS ANSWER** (found 4 Nov 2026). `test/research-tests.rkt` held a
  literal NUL inside a `#px"[\\\u0000-\u001F]"` class — the only file in the
  whole tree with a control byte in it — which makes the file BINARY to grep, and
  with `-o` grep prints `Binary file <path> matches` INSTEAD of the matches. The
  gate read those four words as variable names and failed naming them. **It
  failed on macOS while CI's grep happened to survive it**, which is the wrong
  way round and is this file's own rule about a gate only CI running. Two fixes,
  both kept: the literal is escapes now (an identical string, asserted
  character by character) and both sweeps pass **`-a`**. **`-I` is the WRONG
  remedy** — it SKIPS such a file, so a variable read there reads as
  documented-and-read-nowhere and the gate fails in the other direction instead.
  Positive-controlled both ways with a probe file carrying a NUL and a
  `TMACH_*` name.
- **AND IT CORRECTS THIS FILE'S OWN ADVICE ONE LAYER DOWN.** "`pregexp` has no
  `\r` or `\n` escape — use real CR/LF characters" is true and safe for CR and
  LF, which no tool calls binary. It is NOT safe for NUL or the other C0
  characters, which is what a `[\x00-\x1f]` class is made of: there, spell them
  `\uHHHH` in the Racket string.

### Job 3: the documents an operator FOLLOWS (ENVN‑10/11, #128)

Built 28 Oct 2026. 96 `TELEMACHUS_*` names across `docs/ops/*.md` and
`docs/deploy-tailnet.md`, the two READMEs and the screenshot catalogs — plus a
gate so it cannot rot back.

```sh
bash scripts/check-config-reference.sh    # both halves; four positive controls
```

- **THE ASYMMETRY WAS THE DEFECT, not the stale names.**
  `docs/ops/configuration.md` is GATED and was fully `TMACH_*`; the six runbooks
  beside it were not gated and named 96 old variables. So the page nobody could
  break was the reference and the pages anybody could break were the
  instructions. Job 2 renamed the code and left the prose, which is the half an
  operator actually reads.
- **VERIFIED AGAINST THE REFERENCE BEFORE THE SWAP, not after.** All 28 distinct
  names were checked for an existing `TMACH_` row in `configuration.md` first,
  so a blanket prefix swap could not invent a variable that does not exist. The
  only non-match was the bare prefix in one sentence describing the gate — which
  the swap also fixed, because the gate really does check `TMACH_*` now.
- **The gate refuses a name an operator could COPY INTO A COMPOSE FILE**, which
  is why `TELEMACHUS_*` and `TELEMACHUS_<name>` are allowed: a glob and a
  placeholder cannot be pasted anywhere and have an effect, and the compatibility
  section has to talk about the family to be about it. **It found its own
  author** — my first draft of that section used `TELEMACHUS_BIND` as its
  example and the gate failed on it.
- **BOTH DIRECTIONS, or the allowance rots into a list of excuses.** The second
  half asserts the compatibility section still EXISTS: deleting it would leave a
  gate happily enforcing silence about a dual read every existing deployment
  depends on. In `check-config-reference.sh` rather than a new script, so
  `ci.yml` needed no change at all — the `telemachus-docs check --locale` rule.
- **I DOCUMENTED A `NOTE:` I HAD NOT READ, AND THE CODE CORRECTED ME.** The new
  section first said there is "no deadline and no deprecation warning". There IS
  a one-time boot note (`legacy-env-warning` in `config.rkt`, printed by
  `main.rkt`) listing every variable read under its old spelling — which is the
  migration checklist for a deployment you did not write, and far more useful to
  an operator than the sentence I nearly shipped.
- **THE COMMITTED MANIFEST WAS STALE AGAINST ITS OWN GENERATOR.**
  `beta-tour.mjs` already said `TMACH_HOME`; `docs/screenshots/beta/manifest.json`
  still said `TELEMACHUS_HOME`, because the manifest is only rewritten by a real
  browser tour and nobody had run one since. The two strings were asserted to
  differ by the PREFIX ALONE before the manifest was touched by hand — editing a
  generated file is only safe when its generator already says the new thing.
  Then the ja caption's `hash` (sha1 of the ENGLISH title + "\n" + caption) was
  restamped, or the Japanese README would have fallen back to English loudly.
- **`README_ONLY=1` reported no stale captions**, which is the check that the
  hash was right: a wrong one is not an error, it is a silent English fallback in
  the Japanese README.
- **Not renamed, deliberately**: `docs/design/*` keeps what it was written with
  (a decision records the variable that existed when it was made, and the old
  names still work).

### Job 3 finished it: the book, the guide, and this file (ENVN‑12, #128)

```sh
cd docs/book && bash build.sh ja --record   # stamps, builds nothing
bash build.sh && bash build.sh ja           # both editions, committed with the source
bash scripts/check-config-reference.sh      # now covers the book and the guide too
```

- **EDITING AN ENGLISH CHAPTER IS EDITING A TRANSLATION.** The source-hash rule
  makes every translated copy of that chapter stale, so the two move in one
  commit. `build.sh ja --record` is a **whole-book** operation — it restamps all
  nineteen chapters — so the thing to check is the DIFF: exactly the chapters you
  edited may change their stamp. Any other one that moves was already stale and
  you have just blessed it. Three moved here; sixteen were already in step.
- **The book now says the old names still work**, one paragraph in chapter 02 in
  both languages. It is the document somebody reads front to back, and it was the
  one place an operator with a working compose file could not learn that it keeps
  working.
- **A BLANKET `sed` OVER THIS FILE WOULD HAVE LIED.** 93 of its 96 mentions were
  the live name of a variable; **five are statements ABOUT the old spelling** and
  are kept — the dual-read rule at the top, the gate's allowance for
  `TELEMACHUS_*` and `TELEMACHUS_<name>`, and the narrative naming
  `TELEMACHUS_BIND` and `TELEMACHUS_HOME` as what a draft and a stale manifest
  once said. A prefix substitution turns the compatibility rule into "`TMACH_*`
  falls back to `TMACH_*`", which **no gate can catch**, because the gate hunts
  the old prefix and there would be none left. Protect this section and line 8,
  swap the rest, then read the diff for any line that is about a NAME rather than
  using one.
- **The gate covers the book's chapter sources in both languages**, `TRANSLATING.md`
  and `docs/integrators-guide.md`. Controlled in all four: the refusal must NAME
  THE FILE, or a reader who cannot find the offending line disables the gate.
- **#204 ANSWERED THE ONE THING #128 LEFT OPEN: THE ALIASES ARE NEVER DROPPED.**
  The dual read is **permanent** (decided 4 Nov 2026) — TMach is the marketing
  name and the alias is a convenience, so dropping it would break every untouched
  compose file, unit and reverse proxy to gain one fewer thing to explain. Which
  is ENVN‑1's own argument, now settled rather than deferred. So: the boot
  `NOTE:` stays information and does not become a deprecation warning, and the
  compatibility section in `docs/ops/configuration.md` stays **gated to exist**
  as a permanent guarantee rather than a holding position. The surfaces #128 left
  alone are untouched and each its own decision if anybody ever wants it.

## The feed work queue, and a proposal that does not act (QUEUE‑1…9, #114 slices 5–6)

Built 27 Oct 2026 — the last two slices of #114's own plan. `plugins/feeds/`:
one table, three tools, two workflows, two routes and a bundle screen, plus ONE
platform change — `derive!` became `repo-derive!` in `repo.rkt`, because this
plugin is its second asker.

```sh
raco test test/feed-queue-tests.rkt   # 20 cases, ten controls (see below)
bash test/doc-pipeline-smoke.sh       # the "== 5l." block, 38 assertions
```

**A PLUGIN, NOT A CORE CONSOLE TAB** — the owner's answer to #114 question 2.
FEED‑8 had assumed it, so the design did not move; what it settles is that a core
tab is a separate decision nobody waits on.

- **A TYPED TABLE, because `repo-list` cannot answer the queue's question**
  (QUEUE‑1): ordering by priority, comparing a due date, filtering by status —
  and LAY‑4 attribute values are strings with no JSON SQL in both dialects. The
  `x_feeds_` prefix is enforced by the loader, which is what makes a plugin's DDL
  safe to accept as data (#121).
- **IT IS AN INDEX, NOT A POLICY** (QUEUE‑2). Priority, due date and skills are
  ARGUMENTS the customer's triage passes. A plugin reading "critical" out of a
  GitHub label would be guessing at somebody's conventions and **wrong quietly**.
- **THE DOCUMENT IS AUTHORIZED, NOT THE ROW** (QUEUE‑3): every listing re-reads
  each object under `can?` after the SQL window, so a row confers nothing and the
  count is "what you may read" (CLS‑27's consequence).
- **THE NULL DUE DATE IS COALESCED, and that is not cosmetic** (QUEUE‑4): the two
  dialects sort NULLs opposite ways under ASC, so without it an item with no
  deadline comes first on one engine and last on the other. The route REPORTS its
  own ordering, because "the first actionable task" is a promise about element one
  and a reader cannot see a sort.
- **A SKILL IS STORED DELIMITED (`,racket,ops,`)** (QUEUE‑6), or `LIKE '%racket%'`
  matches `racketeering`. **And the `%` wildcards are what make it a LIKE at
  all** — the first version built `,racket,` with none, which is an equality test,
  so every skill filter answered nothing. The unit case found it.
- **A STATUS CHANGE IS SCOPED TO THE ROW'S OWN TEAM** as well as the document
  (QUEUE‑8), because an object id is instance-global — `org-team-resolve`'s
  lesson.
- **`derive!` IS NOW `repo-derive!`** (QUEUE‑9). DWF‑4's order — the source's
  visibility at the put, THEN `repo-inherit!` — lived behind a comment saying "do
  not reorder that". A second asker makes a comment insufficient.
- **A PROPOSAL IS A DOCUMENT AND NOTHING ACTS ON IT** (FEED‑10, confirmed as the
  answer to #114 question 3). `<key>.proposal.md` derived from the item, carrying
  a standing note that nothing was carried out — the person reading it in a month
  has no other way to know — and the tool's result says `acted: false` rather
  than leaving it to be inferred. **Every verdict ends the run**, because there
  is no acting tool; a unit case asserts the `approve` branch is `null` today, so
  the day somebody adds one is the day it is noticed. Four eyes is OFF (LAY‑3's
  NULL-author case: the subject is model-produced, so a team of one can finish).
- **THE MODEL IS A PARAMETER** (`current-feed-chat`), as it is for every other
  model-backed tool here. The first version called `run-chat` directly, which
  made the whole proposal path untestable without a live model — so the case that
  matters most, "a proposal is a document and nothing acts on it", could not have
  been written at all.

**Three things that cost a run, and two of them are about the tests:**

- **`raco make` EXITING 0 DID NOT MEAN THE PLUGIN LOADED** — the documented trap,
  and #48's plugin-failure surface is what made it loud: `plugin: feeds: FAILED —
  invalid workflow spec: step 'decide': checklist[0]: needs a non-empty 'label'`.
  A checklist item's field is **`label`**, not `title`. Boot the server after
  touching a plugin; a compile proves nothing about a `dynamic-require`.
- **A GUARD CAN BE UNTESTED WHILE LOOKING TESTED.** "Another team's queue is not
  this team's" passes with QUEUE‑8's team clause removed, because `can?` refuses
  the document before the SQL is reached. The guard needed its own case, on a row
  built by hand — no code path produces that state, which is what defence in
  depth means.
- **A CONTROL THAT DOES NOT BITE MAY MEAN THE ASSERTION IS WEAKER THAN IT
  READS.** Patching `repo-derive!` to put a proposal at `team` visibility leaves
  the inheritance case green, because `repo-inherit!` corrects it afterwards. The
  put's `#:visibility` closes a WINDOW no test at that level can observe, so the
  test now says what it does and does not cover rather than implying more.

## A filled DOCX, converted to PDF (OFFICE‑1…5, issue #88 req 3)

Built 26 Oct 2026, which **closes #88**. `domain/repo/docxpdf.rkt` plus one more
member of `RENDER-ENGINES`. **No migration, no environment variable, no route, no
permission, and nothing added to the shipped image.**

```sh
raco test test/docxpdf-tests.rkt   # 7 cases on a box with no LibreOffice, 8 with
bash test/doc-pipeline-smoke.sh    # the "== 5k." block, 10 assertions
```

`doc_render` has filled DOCX templates since slice 59 and refused to turn one
into a PDF ever since. **That refusal is still the default**; `engine:
"libreoffice"` is how an integrator who installed it says so.

- **OFF UNLESS INSTALLED, AND NOT IN THE IMAGE** (OFFICE‑1). `soffice` is found
  at call time, so a box without it behaves exactly as before. It is ~1 GB, the
  trade `container.md` declines twice already, so it belongs in `extraPath` as
  the OCR engine does — **and the refusal says so**, because "needs LibreOffice"
  with no hint where it comes from is how somebody concludes the feature is
  broken.
- **THE SANDBOX IS NOT A FLAG HERE, and that is the honest difference from the
  HTML engine** (OFFICE‑2). The timeout is the same (`run-bounded`, 180s — a
  whole office suite starts up). The sandbox cannot be: weasyprint takes
  `--allowed-protocols data`, soffice has no equivalent and no argument will give
  it one. So the constraint goes on the **INPUT** — a template that DECLARES an
  external relationship, which is how Word stores a linked image, is refused by
  name before anything converts. **It is not a proof, and the module says so**: a
  field code (`INCLUDEPICTURE`) is not covered, and headless soffice not updating
  links is the ENGINE's behaviour, not something enforced here. Overclaiming
  would be #119's shape.
- **The check FAILS CLOSED** (OFFICE‑3): it looks for `TargetMode="External"`
  anywhere in a relationship element, so a shape it does not understand is
  refused rather than converted.
- **THE INPUT IS CHECKED BEFORE THE BINARY IS LOOKED FOR** (OFFICE‑4). A template
  that will not convert whatever is installed should say so on every box — and
  that ordering is what makes the refusal testable where LibreOffice *cannot* be
  installed, which is this project's own development platform. Six of eight unit
  cases and eight of ten smoke assertions therefore run everywhere.
- **A PRIVATE PROFILE PER CALL, not optional** (OFFICE‑5):
  `-env:UserInstallation=file://<temp>`. The container's HOME is `/data` and
  under `--read-only` there is no writable home at all; and two conversions
  sharing a profile collide with "another instance is already running", which is
  how this tool fails under any concurrency at all. The suite converts twice in
  succession to say so.
- **THE EXIT CODE IS NOT THE VERDICT HERE EITHER, for a different reason than
  weasyprint's**: soffice exits 0 having converted nothing when it dislikes the
  input, printing its complaint and writing no file. The OUTPUT is checked — the
  file's existence and its `%PDF-` header — never the status.

**LIBREOFFICE IS UNSUPPORTED ON `aarch64-darwin`** (`nix build` fails inside the
derivation's own `assert`), so the conversion cannot be exercised on the Mac at
all. It is verified by hand on **red5buntu** ([[red5buntu-test-lab]]): 658 MiB of
substitutable closure, then the unit suite with `soffice` on PATH (8 cases) and
the whole `doc-pipeline-smoke.sh` including §5k's conversion branch, with the
PDF's text read back through `pdftotext` — a converter that wrote a blank page of
the right size passes every other assertion. **CI does not install LibreOffice
and should not**, so §5k's conversion branch skips there and the refusal branch
runs; that gap is stated rather than papered over.

**Three things the controls and the first red run taught:**

- **A CONTROL WHOSE PATCH DOES NOT APPLY IS NOT A CONTROL.** The harness printed
  "patch did not apply" for the `TargetMode` test — a mis-escaped Racket regexp
  literal — which is easy to read past as if it had passed. A harness must
  distinguish "did not bite" from "did not run".
- **THE STRICT TEMPLATE RENDERER RUNS BEFORE ANY ENGINE**, so a placeholder the
  spec's `data` does not bind fails the step first — which made three smoke
  assertions green for a reason with nothing to do with LibreOffice ("a template
  with an external reference is refused" passed because the run had indeed
  errored). Assert the REASON beside the status, every time.
- **`assert` IS A GREP AND THE RUN JSON ESCAPES ITS QUOTES**, so a needle
  containing a double quote can never match: `engine "libreoffice"` is
  `engine \"libreoffice\"` in the body. Assert the prose around it.
- **A CHECKOUT ON ANOTHER BOX CARRIES STALE BYTECODE.** The first Linux run died
  with `reference to a variable that is not exported` from `extract.rkt` into
  `index-tools.rkt` — the documented trap, because that checkout was many commits
  behind. `find . -name compiled -type d -prune -exec rm -rf {} +` before
  anything, `plugins/*/compiled` included.

## A branded, paged document out of HTML and CSS (HPDF‑1…8, issue #88 req 1)

Built 26 Oct 2026, on top of the AcroForm slice. `domain/repo/htmlpdf.rkt` (the
engine, pure of the repository) plus two arguments on `doc_render` — `engine` and
`pdf_variant`. **No migration, no environment variable, no route, no permission.**
This is the requirement a downstream customer actually sees: a logo, a table
whose cells wrap, running headers, a page count.

```sh
raco test test/htmlpdf-tests.rkt   # 12 cases, eight controls, all biting
bash test/doc-pipeline-smoke.sh    # the "== 5j." block, 29 assertions
```

- **THE ENGINE IS WeasyPrint AND CHROMIUM WAS DECLINED** (HPDF‑1), on six
  measurements — the first two being the requirement itself. **CSS paged media**:
  `@page`, `position: running()` and `counter(page)`/`counter(pages)` are native,
  measured at 6 pages with a running header on every one; Chromium headless
  implements none of them (running headers are `--header-template` over CDP,
  which is not CSS, and `counter(pages)` has no equivalent). **PDF/A**:
  `--pdf-variant pdf/a-2b`, put through veraPDF 1.30.2 at 144 rules passed, 0
  failed; Chromium cannot emit PDF/A at all. **No JavaScript engine**, which for
  an operator- or customer-authored template is the property worth having.
  **The sandbox is a flag.** Determinism already (below). And a browser in the
  image to render an invoice. The Python objection is answered by how it
  arrives — a pinned nixpkgs derivation, like pandoc.
- **MEASURE THE MARGINAL CLOSURE, NOT THE STANDALONE ONE.** `weasyprint`'s own
  closure is **1,506 MiB**, which would have been a reason to decline it and
  means nothing: **82 of its 105 store paths are already in the image**, because
  pandoc, tectonic and poppler-utils brought cairo, pango, harfbuzz and the font
  stack along. The real cost is **173 MiB**, 116 of them the Python interpreter.
  The standalone figure was nine times the truth.
- **`weasyprint` IS NOT A TOP-LEVEL NIXPKGS ATTRIBUTE.** It is
  `python3Packages.weasyprint`, so `callPackage ./nix/telemachus.nix { }` cannot
  find it by name and `flake.nix` passes it in explicitly at both call sites.
- **`latex` IS NAMED, so the second engine is an addition** (HPDF‑2).
  `RENDER-ENGINES` is a closed `("latex" "weasyprint")` with `latex` the default,
  so `format: "pdf"` keeps meaning pandoc → tectonic for every existing caller.
  Found at CALL time, so a box without weasyprint boots and only that one call is
  refused.
- **The HTML engine REQUIRES an HTML template** (HPDF‑3) — what it adds is the
  template's OWN `@page` CSS, and a Markdown template carries none. Converting
  Markdown first would hand the caller paged media somebody else invented.
- **A template reaches a repository document as `repo:<object id>`, and that is
  what makes the sandbox complete** (HPDF‑4). Each reference is read **as the
  caller** — so `can?` decides whether a template may inline it — and rewritten
  to a `data:` URI; `--allowed-protocols data` then leaves nothing else fetchable.
  A template that could reach any object by id would be a way past the
  repository's own gate. Capped at 20 documents and 16 MiB.
- **THE EXIT CODE IS NOT THE VERDICT** (HPDF‑5), and this is the one thing about
  this engine that must be handled rather than trusted: weasyprint logs a
  resource it could not load as an `ERROR` and **exits 0**, leaving a hole where
  the logo was. The log is parsed; a refused resource is a refusal that names what
  a template MAY reach and never quotes what it wanted.
- **ONE PDF variant, because one was validated** (HPDF‑6). `pdf/a-2b` alone;
  offering a member nobody checked would be a conformance claim wearing a flag's
  clothes. **And the limitation is measured**: with a RASTER logo the same
  document fails exactly one veraPDF rule — ISO 19005‑2 clause 6.2.8, because
  weasyprint marks images `/Interpolate true` — while with an **SVG** logo it is
  compliant. So for an archival document, use a vector logo; the tool's
  description says so. veraPDF is a ~300 MB Java validator and is deliberately
  not a suite dependency.
- **THERE IS NO `deterministic` FLAG, because there is nothing to pin** (HPDF‑7).
  WeasyPrint 69 embeds no creation date and derives the document `/ID` from the
  content, so the same input already gives byte-identical output — verified
  across two different `SOURCE_DATE_EPOCH` values, which is what establishes
  there is no clock in it rather than that two runs a second apart agree. A flag
  would be #113's shape.
- **The metadata block is the TEMPLATE's own** (HPDF‑8): `<title>`,
  `<meta name="author">` and `--custom-metadata`, so `{{title}}` in `<title>`
  composes with `data` and no second argument is needed.
- **The output key is unchanged**, `<key>.form.pdf` through `derive!` — same
  document, different engine, so "Processed by" and re-run versioning behave
  exactly as before.

**Three things the controls taught, all of which cost a red run:**

- **A CONTROL HAS TO CHANGE WHAT THE RENDERER DRAWS.** The determinism control
  first injected a clock into an HTML **comment**, which is not rendered and so
  never reached the PDF — it reported "no bite" against a sound test. Moved into
  visible content it fails the case immediately.
- **A `refute` FOR A PLAINTEXT AGAINST AN INLINED DOCUMENT PASSES VACUOUSLY.**
  The smoke's authorization case had read a private document and base64'd it into
  the HTML; the refusal quoted the `data:` URI, so the needle was present,
  encoded, and the refutation was green. Refute the ENCODED form beside the plain
  one.
- **THE RUNNER OF AN AUTHORIZATION FIXTURE MUST NOT BE THE OPERATOR.** That case
  first made the private document bob's and ran as alice — the bootstrap
  operator, who passes everything team-tier — so the document really was read,
  exactly as designed, and the case failed against correct code. Alice owns the
  private document now and the run is bob's.

**Requirement 3 (DOCX → PDF via LibreOffice headless) is NOT built, and the
reason is verifiability**: `libreoffice` is unsupported on `aarch64-darwin` —
`nix build` fails in the derivation's own `assert` — so its happy path cannot be
exercised on this box at all, and it is ~1 GB in an image whose size the
container notes already guard twice. Shipping a conversion nothing has run is
#119's shape. When it is built it should follow the OCR plugin's pattern: opt-in,
not in the image, added through `extraPath`, and verified on Linux. **#88 has
that one requirement outstanding; everything else on it is done.**

## Filling a PDF form somebody ELSE wrote (FORM‑1…9, issue #88 req 2)

Built 26 Oct 2026. `domain/repo/pdfform.rkt` (the engine, pure of the
repository), `doc_fill_form` in `doc-tools.rkt`, and
`GET /api/repo-obj/:id/form-fields`. **No migration, no environment variable, no
new permission.** `doc_render` fills a TEMPLATE this platform's user authored;
this fills an AcroForm that ARRIVED, which is the half of #88 with no workaround
at all today.

```sh
raco test test/pdfform-tests.rkt   # 17 cases, ten controls, all biting
bash test/doc-pipeline-smoke.sh    # the "== 5i." block, 28 assertions
python3 -I test/make-acroform.py out.pdf            # the fixture
python3 -I test/make-acroform.py --plain out.pdf    # …and a PDF with no form
```

- **TWO BINARIES, each for the half it is good at** (FORM‑1). `pdfcpu` lists
  (`form list --json`) and fills (`form fill`) — its export already names every
  field with its kind, value and options, so nothing has to be composed in FDF,
  which is what made `pdftk` the usual answer and would have brought a JVM.
  `qpdf` flattens (`--generate-appearances --flatten-annotations=all`), because
  **pdfcpu 0.15 has no flatten of any kind**. Both are in the devShell and on the
  packaged wrapper's PATH.
- **Found at CALL time, and SEPARATELY** (FORM‑2) — DWF‑6's rule. A box with
  neither boots and every other tool works; a box with pdfcpu and no qpdf fills
  perfectly well and only `flatten: true` is refused, which the discovery read
  says in `can_flatten` rather than leaving a caller to find out from a refusal.
- **NOT `-q` ON A pdfcpu CALL.** It suppresses stdout, which is where
  `form list --json` writes the export — the first run of the suite reported
  "the form export was not a JSON object" against a perfectly good PDF. Every
  call does carry `-c disable` (it otherwise CREATES a config directory under the
  server's `HOME`, which in the container is `/data` and under `--read-only` does
  not exist) and `--offline`.
- **THE UNMATCHED LIST IS COMPUTED HERE, because pdfcpu exits 0 on a field name
  no field carries** (FORM‑3) — measured, not assumed. So "reports unmatched
  fields" cannot be delegated, and without it a misspelled field hands back a
  document that looks filled with nothing saying which half was ignored. A
  PARTIAL match is a report; EVERY name wrong is a refusal that lists the fields
  the form does have (FORM‑4, CLS‑15's shape).
- **A value is held to its field's kind, and a choice field to its OWN options**
  (FORM‑5). The second is the one worth the code: a `/V` the form's own reader
  cannot interpret renders **blank** while the document claims it was filled. A
  read-only field is refused rather than skipped (FORM‑6) — filling it silently
  lies either way.
- **A PDF with no form answers an EMPTY LIST; a document that is not a PDF is a
  400** (FORM‑7). Whether a document is a form is exactly what the discovery
  endpoint is asked, so failing there would make every ordinary PDF read as a
  broken server — and the smoke's first version conflated the two, asserting the
  empty list against a TEXT file and failing against a correct server.
  `doc_fill_form` refuses by CONTENT TYPE before the engine is reached for the
  same reason: without that guard a text document comes back as `xref table: no
  header version available`, which names pdfcpu's internals rather than the
  caller's mistake. The control showed exactly that.
- **A CHECKBOX WITH NO `/AP` CANNOT BE TOGGLED BY ANYTHING**, and pdfcpu says
  `corrupt form field: missing entry "AP"`. It is a property of the FORM, not of
  the request, so the message says which and the remedy is to fix the form. The
  fixture has a deliberate no-`/AP` mode so the refusal has a subject.
- **`run-bounded` kills the subprocess after 60 seconds**, because these parse
  somebody else's bytes on the request path (FORM‑9). `render-pdf` has no bound
  and that is NAMED rather than fixed: tectonic legitimately spends a minute
  fetching TeX packages on a cold cache, so a bound there needs its own number.
- **THE FIXTURE IS HAND-BUILT, not produced by pdfcpu's own `create`.** A form
  filled by the program that wrote it proves only that the program agrees with
  itself; the documents this exists for come out of Acrobat, LibreOffice and a
  government website. There are two copies — Racket for the unit suite, Python
  for the smoke, which has no Racket to hand. Two fixtures, not two rules.
- **THE FLATTEN ASSERTION HAS TO DECOMPRESS TO MEAN ANYTHING.** "No fields any
  more" passes against a version that threw the answers away, so the case also
  reads the filled text back out of the page content, through qpdf's own QDF
  mode. Do not drop that half because the literal is not findable in the raw
  bytes.
- **Not built, by the issue's own numbering**: req 1 (an HTML/CSS Chromium or
  WeasyPrint engine, paged media, PDF/A‑2b, a metadata block), req 3 (DOCX → PDF
  through LibreOffice headless) and req 6's determinism flag. Req 4 and req 5 are
  satisfied for this half by `derive!` and by the content-addressed store, which
  keys every blob by its SHA‑256 already.

## A worker token expires, and a rotation overlaps (PULL‑15, issue #60)

Built 22 Oct 2026 — the last of #54's four deferred questions. Migration
`0055-worker-token-rotation` adds `executors.prev_token_id`;
`GET`/`POST /api/workers/token` is the worker's own credential plane and
`POST /api/executors/:id/rotate-token` the operator's. Decisions PULL‑15a…i.

```sh
raco test test/pull-tests.rkt   # 6 cases, five of them positive-controlled
bash test/pull-smoke.sh         # sections 8e and 8f, 29 assertions
```

- **IT IS OFF UNLESS CONFIGURED** (`TMACH_WORKER_TOKEN_DAYS`, 90
  recommended, `never` by default). The retention rule's call: a real default
  means an upgrade silently starts expiring credentials everywhere, including
  the third-party workers that cannot rotate themselves. Pre-existing rows carry
  a NULL `expires_at`, which `resolve-token` reads as never, so nothing anybody
  has deployed stops working.
- **`#:ttl (or (worker-token-seconds) 'never)`, NEVER `#:ttl #f`** at the create
  site. `#f` is `issue-token!`'s "the default for this kind", which is 30 days —
  so the obvious spelling of this change would have expired every worker token
  on every instance. A unit case pins the NULL.
- **Two slots and no more.** A rotation mints a new token, moves the current one
  to `prev_token_id`, and `executor-by-token` resolves EITHER — during the
  overlap a host may still be presenting the token it is replacing, and refusing
  it there turns the rotation into the outage the overlap exists to prevent. A
  third rotation revokes the oldest outright; a keyring would let a leaked
  credential survive behind "but something might still hold it".
- **The overlap ENDS by the token's own expiry, not by a second rule.**
  `resolve-token` has already refused an expired row before `executor-by-token`
  is reached. The outgoing token is SHORTENED to `WORKER-TOKEN-OVERLAP` (1 h) and
  never extended: a token with a year left does not get a year more because
  something replaced it, and one already inside the window keeps the earlier
  horizon.
- **The platform says WHEN, and it says it on a read.** `rotate` on
  `GET /api/workers/token` is the platform's decision, so every worker in every
  language takes the same one. It is not a field on the claim because **an idle
  worker's claim answers 204, which carries no body** — the host with no work
  whose token lapses tonight is exactly the one that needs telling.
- **A worker that cannot persist a new token MUST NOT rotate.** It would receive
  one, forget it, and work on the outgoing credential until the overlap ended.
  `TMACH_WORKER_TOKEN_FILE` is the durable home (`TMACH_WORKER_TOKEN`
  is the bootstrap; a start reads the file when it exists); it is written and
  renamed BEFORE the in-memory token is swapped, and with no file configured the
  worker says once that an operator has to rotate for it.
- **The five-minute floor never applies to a rotation the platform ASKED for.**
  That exception is the rule, not a softening of it: a floor that can refuse the
  renewal the platform is requesting is a scheduled outage with a rate limiter in
  front of it. **The smoke found it** — a short test lifetime puts a token inside
  its renewal window while it is still younger than the floor, so the reference
  worker was told to rotate and then refused. A 429 with `Retry-After`, never a
  409: nothing is in conflict, the caller is asking too often.
- **The new token is the OLD ROW's** user, team and scopes, not the rotating
  caller's — otherwise the next audit entry about that host names the operator
  who pressed the button and `can?` answers about the wrong team.
- **`executor-retire!` revokes BOTH slots**, or a retired host keeps a live
  `jobs:execute` credential.
- **The rotation audit entry needs `#:team-id`** (the token's team) — FIFTH
  appearance of that shape: `audit-list` filters `WHERE team_id = ?`, so the
  first version wrote every rotation into a log where nobody could see it. The
  smoke caught it, again.
- A worker-token lifetime under three minutes is permanently inside its own
  renewal window (the window is `max(60, ttl/3)`), so it rotates on every check.
  The knob is days, so only a deliberately absurd value gets there; the smoke
  uses one on purpose.

## A worker says whether it is taking work (PULL‑11, issue #58)

Built 14 Oct 2026 — the last open item from #54. Executor health was derived
from `last_seen_at` alone, so a busy box, a drained one and a crashed one were
indistinguishable.

- **`worker_state` is a SECOND column, not a better `status`** (migration
  `0040-executor-state`, plus `state_epoch`). `status` answers "is this host
  alive", which only the platform can know; `worker_state` answers "is it taking
  work", which only the worker can. A paused host is **alive and refusing**.
  Folding them is the mistake SCHED‑8 had to undo on `jobs.status`, which
  answered "is this live" and "may its result land" at once and could not
  express a cancellation until they diverged. Nothing that switches on `status`
  changed.
- **`WORKER-STATES` is CLOSED**: `ready` / `busy` / `paused`, like
  `EXTRACT-REASONS` and `REVIEW-VERDICTS`. `draining` was left out — the job rows
  already say what a paused worker is still finishing.
- **`POST /api/workers/state` is the authoritative channel**, and `state` is also
  accepted on claim and heartbeat so the normal loop needs no extra request. The
  claim alone cannot carry `paused`, which is the whole point: a drained worker
  has stopped claiming and holds no job to heartbeat, so it would just go stale.
- **A call that names no state leaves the stored one ALONE.** No backfill, no
  default: a third-party worker written against the old wire keeps reading as
  "never reported" rather than asserting `ready` on every poll.
- **An unknown state is refused on `/api/workers/state` (400) and IGNORED on a
  claim.** Asymmetric on purpose — on the state endpoint the state IS the
  request; on a claim it rides along with the call that fetches work, and failing
  that over a cosmetic field would stop the queue.
- **A stale row's reported state is WITHDRAWN, not repeated.** `worker_state` and
  `state_at` are `null` unless `status` is `active`: a worker that said `busy` an
  hour ago and vanished is stale, and a field a reader learns to distrust is
  worse than no field. Same rule as QUOTA‑3's absent hold reason.
- The reference worker reports `ready` on each claim, `busy` on each heartbeat,
  and `paused` from a **plumber flush** on the way out — best-effort, because a
  host being torn down may have no network left and failing the shutdown over a
  status update is the worse failure.

```sh
raco test test/pull-tests.rkt   # the closed vocabulary, silence, the stale withdrawal
bash test/pull-smoke.sh         # section 6, 10 assertions over HTTP
```

## Containers, Postgres in CI, and an unattended boot (DEPLOY, issue #89)

Built 19 Oct 2026. Decision block **DEPLOY‑1…12** in `docs/design/decisions.md`;
operator docs are `docs/ops/container.md` and `docs/ops/configuration.md`.

```sh
nix build .#container && docker load < result   # LINUX ONLY (see below)
bash scripts/container-smoke.sh                 # 24 assertions, starts its own Postgres
bash scripts/check-config-reference.sh          # the config-doc drift gate
raco test test/migration-tests.rkt test/startup-tests.rkt
scripts/compose-env.sh && docker compose up     # app + Postgres + a model stub; .env holds the secrets
```

### The image

- **Built from the same derivation `nix build` produces** (`nix/container.nix`,
  `dockerTools.buildLayeredImage`) — no Dockerfile, so there is no second
  dependency pin to drift from the flake. **`packages.container` is Linux-only**
  (`optionalAttrs isLinux`): an image's contents are Linux store paths, so a Mac
  has to build it on a Linux host or a remote builder. `nix eval` on darwin
  reporting "does not provide attribute" is that, working.
- **`git add` a new Nix file before building.** Nix only sees git-tracked files —
  `nix/container.nix` evaluated to "does not provide attribute" until it was
  added, with a message that points at the wrong thing.
- **There is NO SHELL in the image**, and that is load-bearing: `docker exec … sh`
  does not work, debugging is `docker logs` plus the API, and the `HEALTHCHECK`
  must be the **exec** form (`["CMD" "curl" …]`). A `CMD-SHELL` healthcheck
  reports unhealthy for ever. The exec form hardcodes port 8835, so overriding
  `PORT` means overriding the healthcheck.
- **`/tmp` is deliberately not in the image.** Under `--read-only` the container
  cannot create one, so the caller passes `--tmpfs /tmp` (compose, the k8s
  manifests and the smoke all do). Omitting it fails at the first upload, not at
  boot.
- Non-root uid/gid **65532** (the distroless convention, so an existing
  `runAsUser` matches), `/data` the one declared VOLUME, `HOME=/data` because
  Racket wants a writable home and the package wrapper derives the data dir from
  it, and an SBOM at `/share/telemachus/sbom.json` (the Nix runtime closure,
  verifiable with `nix path-info -r`).
- **1.74 GB, and Racket is 750 MB of it.** glibc-locales is 233 MB and the
  OPTIONAL PDF toolchain (pandoc/tectonic/biber/librsvg) about 400 MB. A slim
  variant is possible — `doc_render`'s toolchain is `find-executable-path`'d at
  CALL time (DWF‑6) — and was not built: a second image to maintain for a 23%
  saving against a floor that dominates anyway.

### Graceful shutdown

- **The drain hangs off a PLUMBER FLUSH, not a break handler.** Measured:
  `serve/servlet #:command-line? #t` installs its own break handler and exits
  cleanly, so `with-handlers ([exn:break? …])` wrapped around `serve` **never
  fires** — a container stopped with `docker stop` exited 0 having drained
  nothing, which is indistinguishable from a clean shutdown. The flush runs on
  SIGTERM, on SIGINT and on a normal exit (also measured: Racket delivers both
  signals as `exn:break` and flushes run for both). Same seam
  `cli/telemachus-worker.rkt` uses to hand its job back. The break handler is
  kept too, and a `drained?` latch makes the pair idempotent.
- **The pool keeps a REGISTER of its own in-flight attempts**
  (`scheduler-inflight-count`, maintained in a `dynamic-wind` around
  `run-claimed!`). The jobs table cannot answer "which are mine": an in-process
  claim leaves `executor_id` NULL, so `status='running' AND executor_id IS NULL`
  is **every replica's** pool work, and requeueing by that query would steal a
  sibling's jobs the moment one replica restarted.
- **A drained job costs nothing** — neither `attempt` nor `releases` moves.
  Without the drain a restart left jobs `running` until the reaper requeued them
  with attempt+1, so three ordinary deploys could push a healthy job to `error`.
  `releases` is deliberately unused as well: its ceiling FAILS the job, so a
  crashlooping deployment would mark every job it touched broken. Nothing bounds
  a restart loop, on purpose.
- **The drained attempt cannot land its result** — `drain-scheduler!` clears the
  `claim_token` and `finish!` names it (issue #24), so the handler that finishes
  afterwards is fenced out. `test/scheduler-tests.rkt` asserts exactly that.
- `TMACH_DRAIN_SECONDS` defaults to **25**, to fit INSIDE the orchestrator's
  patience (k8s 30s, systemd 90s, `docker stop` only 10 — pass `-t`). A drain
  SIGKILLed halfway is worse than none. `0`/`never` hands work back at once; a
  typo falls back to the default.

### Startup checks (`server/startup.rkt`)

Its own module so the rules are unit-testable without a live server — peer.rkt's
move, for the same reason: a harness on localhost with a writable data dir
satisfies every check by construction and can only exercise the allowed side.

- **Always fatal**: the blob store is not writable (probed by actually writing
  AND reading back — a missing directory, a root-owned one and a read-only mount
  cannot be told apart by a permission bit, and all three surface as a 500 on the
  first document save); migrations still pending; **the database was migrated by
  a NEWER build** (old code against a new schema writes rows the new code
  misreads — the remedy is to deploy that version, so continuing corrupts data).
- **Warnings by default, refusals under `TMACH_STRICT_STARTUP=1`**: no
  secret key (plaintext at rest is the supported trusted-database position), and
  a non-loopback bind with no TLS (the demo box does exactly this across a
  tailnet). Making these fatal unconditionally would break every existing
  deployment.
- **`loopback-bind?` DELEGATES to peer.rkt's `loopback-address?`** rather than
  re-implementing it — the compiler caught the duplicate on the first build. A
  bind address only adds spellings a connected peer never arrives as
  (`localhost`, `[::1]`), which it normalizes first. Two predicates would drift
  and the TLS warning would start disagreeing with the identity-header gate about
  what is private.

### CI

- **A matrix over `db: [sqlite, postgres]`, `fail-fast: false`.** "It passed on
  SQLite" is the state that let two Postgres bugs reach the HTTP smokes.
- **Each HTTP smoke needs its OWN database on the Postgres leg.** `bootstrap!` is
  first-run-only, so three smokes sharing one database leave the second and third
  holding an **empty token**, failing in ways that say nothing about Postgres.
- The docs/localization/config gates run on the **sqlite leg only** — they read
  the source, not the database.
- **The e2e job stays single-dialect** and says why: it drives a browser and
  asserts on rendering and CSP, so doubling the slowest job buys a second opinion
  on the part of the stack with no SQL in it.
- **`test/migration-tests.rkt` upgrades from EVERY prefix** of the migration
  list, on both dialects — stronger than "from the previous release" and needing
  no old checkout, because the release tags' ids are a prefix of today's. 1.2s on
  SQLite, 4.5s on Postgres for all 44 points, so it does not sample: sampling is
  how the one migration that assumes a later table stays hidden. A from-empty run
  (which `nix build` already does) cannot catch that class at all.

### The configuration reference

`docs/ops/configuration.md` is **hand-written with a CI gate**
(`scripts/check-config-reference.sh`): 62 variables are read through plain
`getenv`/`env*` calls across the tree, so a registry would be a large refactor
for a page read once. The gate fails in BOTH directions — read-but-undocumented,
and documented-but-read-nowhere. It caught a stale row on its first run.
`TMACH_MODEL_<ROLE>` is built at runtime, so the script carries a
`RUNTIME_PREFIXES` allowlist with the reason. **No associative arrays**: macOS
ships bash 3.2, where `declare -A` becomes an indexed array and the subscript is
evaluated as arithmetic, failing under `set -u` on the key itself.

### MinIO is deliberately absent from compose

Issue #89 asks for it. TMach **serves** an S3 API but cannot yet **store**
blobs in a bucket — that is issue **#82**, unbuilt — so a MinIO container would
be a service nothing talks to, which reads as a broken example rather than a
staged one. The k8s manifests are `replicas: 1` for the same reason, and it is a
STORAGE limit, not a concurrency one: the scheduler is safe in several processes,
which is what the in-flight register exists for.

## One sealed column, declared once (#110 r1)

`domain/authz/sealed.rkt` — `define-sealed-column` replaces five hand-written
copies of #83's sealing rule.

```racket
(define-sealed-column "jobs.payload" (seal-payload unseal-payload) (id))
(define-sealed-column "jobs.error"   (seal-error unseal-error) (id) #:forgiving)
(define-sealed-column "doc_trigger_fires.error"
                      (seal-fire-error unseal-fire-error) (trigger-id version-id) #:forgiving)
```

```sh
raco test test/sealed-column-tests.rkt   # 6 cases, AAD compatibility first
```

- **THE AAD IS THE COMPATIBILITY SURFACE.** The context string is authenticated
  data in every sealed row ever written (`<table>.<column>:<row-id>`), so
  changing one by a character means every existing row for that column stops
  opening. `test/sealed-column-tests.rkt` pins all thirteen strings AND seals a
  fixture the OLD way — `secret-wrap` with the hand-built literal — then opens it
  through the generated unseal. That second case is the one that cannot pass
  vacuously.
- **`workflow_runs.cursor` is the context for the `cursor_json` column.** The
  mismatch is history now, because rows exist with it. Pinned.
- **The key names are written by the CALLER** (`(id)`, `(trigger-id version-id)`)
  rather than generated, which keeps the arity checked — a two-key column called
  with one argument fails at the call instead of building a context with a hole —
  and documents what the row id is at the declaration.
- **`#:forgiving` is ENC-21**, and the two cases are genuinely different: a
  payload that will not open must RAISE, a stored error message must not take the
  row it describes down with it.
- **The four `(string? v)` guards were REDUNDANT, not divergent.** `secret-wrap`
  and `secret-unwrap` are both total — they pass a non-string, and an unwrapped
  value, straight through — so the fifth copy omitting the guard behaved
  identically. They are dropped rather than preserved: a guard duplicating its
  callee's is how a reader comes to believe the callee lacks one. (My audit first
  called this a live divergence; it is not, and the corrected reading is in
  sealed.rkt.)
- `run.rkt`'s two-step `(seal (ctx id) v)` became `(seal-run-input id v)` at all
  20 call sites — one shape everywhere, no context plumbing.

## Encrypting derived document content (ENC, issue #83 slice 1)

Built 20 Oct 2026. `TMACH_ENCRYPT_CONTENT`; seams in
`domain/repo/extract.rkt`; decisions **ENC‑1…7**.

```sh
export TMACH_SECRET_KEY=$(openssl rand -hex 32)
export TMACH_ENCRYPT_CONTENT=1
raco test test/content-encryption-tests.rkt   # 4 cases, read off the RAW row
```

- **It is a SEPARATE switch from `TMACH_SECRET_KEY`, and must stay one.**
  Sealing `repo_text.content` makes content search impossible — the match is a
  SQL `LIKE` over that column — so riding on the key, which every instance
  should set, would silently remove a capability from everyone.
- **Search DROPS the content clause and reports `content_search: false`.** A
  `LIKE` left over ciphertext returns no content matches, so a search quietly
  stops looking inside documents and the answer reads as "no such document". The
  flag is what distinguishes "not found" from "not looked for".
- **The switch with NO key refuses to start**, and it is the one startup problem
  that is fatal regardless of `TMACH_STRICT_STARTUP`: `secret-wrap` passes
  the value through without a key by design (#19), so that combination writes the
  plaintext it was turned on to prevent AND costs search, while reporting healthy.
- **Unsealing is never conditional on the switch.** A row sealed while it was on
  must open after it is off, or flipping it back loses every document's text.
- **`spans` is sealed too** — r1 names OCR page structures, and a bbox list with
  page numbers is a map of where the words are.
- **`rewrap` touches the content columns ONLY when the switch is on**, unlike the
  three credentials. Sealing content costs search, so an unconditional rotation
  would remove it from an instance that had deliberately kept it; `status` lists
  them separately because the switch being off is the documented default, not a
  leak.
- **A failed unseal must not quote the plaintext, the ciphertext OR the key.**
  The real failure is a rotated key or a restored dump, and a message echoing
  what it could not read puts in the log exactly what the column was sealed to
  keep out of the database.
- **Slice 2 sealed `jobs.payload` and `jobs.result` too** (decisions ENC‑8…12),
  so acceptance criterion 1 now holds for the paths a job and a document take.
- **The work was found by a WHOLE-DATABASE SCAN, not by enumerating SQL sites.**
  `test/dump-leak-tests.rkt` walks every table and column the schema has and names
  what still contains the fixture text, with a CONTROL case proving the scanner
  finds the needle when encryption is OFF — without that control the encrypted
  case proves nothing. Write that test first for any future column; auditing your
  own list of eleven sites is the check that passes because it never looked.
- **A worker always receives PLAINTEXT.** It holds no key; `worker-claim!`
  unseals before answering, so the wire is unchanged and a third-party worker
  needs no change. `pull-smoke` passes with the switch on — run it that way after
  touching the claim path.
- **THREE read sites SWALLOW a parse failure, so "a missed unseal raises" is
  false for them.** `run-claimed!` returns `(hasheq)` on a bad parse, so a missed
  unseal hands the kind an EMPTY payload and the job runs on nothing; PULL‑9's and
  PULL‑13's warrant checks answer `'not-in-job`, refusing a worker a document its
  own job names. The leak scan cannot see either — which is why the same test also
  asserts a job's RESULT is correct with encryption on.
- **`server-smoke` is mode-aware** (`assert_content`): with the switch on it SKIPS
  the three content-search assertions and says which capability is off, rather
  than producing red lines an operator has to triage. The default mode still runs
  them. `requirements` is deliberately not sealed — a claim filters on it in SQL
  and it holds no document content.
- **Slice 3 sealed the run bindings and the translations table** (ENC‑13…18), so
  **r1 is complete**: `repo_text`, `jobs`, `workflow_runs.input`/`output`/
  `cursor_json`, `workflow_steps.input`/`output`, and
  `translations.source_text`/`result_text`.
- **The scan beat the enumeration twice.** Slice 3's list did not include
  `workflow_runs.output`; the scan found it. And `translations` was classified
  with `notes` as user-facing content, which was WRONG — `doc_translate` calls
  `translate!`, so a document's text lands in `source_text` on every pipeline
  translation. The scan missed THAT because the probe did not translate: a scan
  sees exactly what its fixture does, so extend the fixture before trusting a
  green result.
- **The line is: content the platform retains BY ITSELF is sealed; a tool's
  deliberate product is not.** `notes.title` stays plaintext because a note
  exists only when a workflow was told to write one. So #83's acceptance
  criterion as literally written is unachievable — any tool can write content
  anywhere — and what the test asserts instead is that no column the platform
  fills by itself retains it.
- **`cursor_json` is sealed although the scan cannot see it**: a completed run
  wipes it to `'{}'`, so the scan only observes it empty, but mid-run it holds the
  bound values and a dump taken then is the case this protects.
- **Unsealing lives in `row->run` and `row->step` only.** Thirteen writes, two
  reads — every caller goes through those projections, which is why the WRITES
  are what the scan has to police.
- **`object-processing` loses only hand-started runs with no derived document**
  (it also finds runs via derivation rows and `doc_trigger_fires`), and reports
  `runs_complete` rather than returning a silently short list.
- **`doc-pipeline-smoke` passes with the switch on**, and the leak test checks a
  run reached `done` BEFORE scanning — a broken engine writes fewer columns and
  would pass a scan for the wrong reason.
- **`(require "/abs/path.rkt")` is a bad module path**; an absolute path needs
  `(require (file "/abs/path.rkt"))`.
- **Slice 4 sealed the four `error` columns** (ENC‑19…22), which completes r4 and
  with it all of #83. `jobs.error`, `workflow_runs.error`, `workflow_steps.error`
  and `doc_trigger_fires.error` are `(exn-message e)` from an ARBITRARY handler,
  and this platform's own tools quote what they choked on BY DESIGN — the strict
  renderer names the placeholder, DWF‑5's extraction names the path, the KG
  extractor refuses a snippet that is not a verbatim substring. #59 already said
  so (it clears `error` on a purge for exactly this reason) and the column was
  plaintext until that purge, which for a failed job may be never.
- **The worst copy was in `audit_log.meta`.** A failing trigger wrote the exn
  message there — the one table a retention sweep deliberately never clears
  (DEL‑7) — so it outlived every other copy including the fire row #59 purges.
  The entry now carries `object_id`/`version_id` and no prose: ONE home for the
  diagnostic (sealed, purgeable), one for the event. Sealing the audit log
  instead would fight #84's export.
- **A stored message that will not open reads as a note saying so**, where a
  payload RAISES. Asymmetric on purpose: a handler running on an unreadable
  payload is worse than a refusal, but a rotated key must cost a person the
  diagnostic and never the job's STATUS.
- **The three existing leak cases could not see any of this**, because every job
  they run SUCCEEDS — the scan walked four `error` columns finding nothing and
  said so. The new probe FAILS a job and a workflow step quoting the needle, and
  r4's log half captures `current-output-port`/`current-error-port` and searches
  them: a message sealed in the database and printed to the console is not
  protected, and a container's log is the copy most likely to be read by a
  person. Both halves are positive-controlled.
- **r6 is answered in `docs/ops/secrets-at-rest-runbook.md` §2b**: volume
  encryption is necessary and not sufficient, because a running database
  decrypts for anyone it answers — `pg_dump`, a read replica, a restore onto a
  shared-key host, any account with `SELECT`. The column is the layer that
  survives being `SELECT`ed.

## A feature switch above the team (FEAT‑1…6, issue #63)

Built 20 Oct 2026. `domain/features/features.rkt`; `GET/PUT
/api/instance-features` (`instance:manage`), `GET/PUT /api/org/features`
(`org:read`/`org:manage`). **No migration** — the two upper layers are
`instance_settings` documents.

```sh
raco test test/instance-features-tests.rkt   # 11 cases, the resolution order first
bash test/server-smoke.sh                     # the feature-switch block, 15 assertions
TMACH_MULTITENANT=1 bash test/multitenant-demo.sh   # section 8d, the org layer
```

- **TIGHTEN ONLY — SESS‑4's rule, not branding's.** A feature switch governs
  whether an endpoint ANSWERS, so the instance owns the floor: a team cannot turn
  on what the instance or its company turned off, and that is a **409 naming the
  layer**, never a stored row that resolution ignores. Branding is deliberately
  the opposite (a company's look replaces the instance's) because branding is
  cosmetic.
- **Turning a feature OFF is allowed at every layer**, including under a layer
  that already says no — that is a team recording its own intention, and it
  SURVIVES the instance switch being flipped back. Asserted, because silently
  re-enabling an opted-out team would be the obvious bug.
- **Absence means enabled everywhere**, so an instance that configured nothing
  behaves exactly as before. Only an explicit `false` blocks: a stored `true` is
  "this layer does not object", which is not "I have not decided". `hash-ref`'s
  default is `#f` and a stored `false` is also `#f` — ask whether the KEY is
  there first.
- **`disabled_by` names the FURTHEST layer that objects**, because that is the
  one the reader cannot change from where they are standing. "Why is this tab
  missing" should not need three documents diffed by hand.
- **An unknown feature is refused at every layer**, including the per-team route,
  which did not validate at all before.
- **Nothing that already asked `feature-enabled?` changed.** The layers resolve
  inside that predicate, so every existing gate is covered untouched — the smoke
  pins the UNCHANGED `Forbidden: search` wording to prove it rather than a new
  message.
- **`features.rkt` now requires `authz.rkt`** (for `team-org`) and
  `settings.rkt`. Both directions checked: neither requires features, so no
  cycle.

### …and the operator can finally see them (FEAT‑7…11, issue #177)

Built 28 Oct 2026. An Admin card for the instance tier plus three statuses on the
team card. **Console only** — no route, no migration, no permission, nothing in
`docs/reference/`; the routes have existed since #63 and were reachable only by
HTTP, which left the layer that means "this deployment does not do that" as the
only one with no UI.

```sh
raco test test/console-tests.rkt   # 13 cases; the three new ones have five controls
```

- **THE PUT REPLACES THE WHOLE DOCUMENT, and that is the trap.** There is no
  per-feature route at the instance tier — `feature-problem` validates the
  document as a unit — so `doInstFeature` sends `Object.assign({}, S.instFeat.features)`
  with the one key changed. A card that sent only the switch that moved would
  wipe every other switch the operator had set, silently, and nothing would fail.
- **TWO states at the instance tier, not the three the issue asked for.** The
  document stores only `false`: absence and a stored `true` both mean "this layer
  does not object", and there is nothing above the instance to object to, so an
  explicit `true` computes nothing — offering a control that wrote one is what
  FEAT‑6 refuses for an unknown key. **"Allow" REMOVES the key.** A `true`
  written by hand over HTTP still reads as allowed and is normalized away the
  first time it is toggled.
- **The team card has no Enable control under a layer above it.** FEAT‑1 is
  tighten-only and the attempt is a 409, so that button's only outcome is a
  refusal. The deciding layer is its own column (the API's own `instance`/`org`/
  `team` vocabulary, unlocalized like the feature names beside it) and the locked
  row says why instead. **Disable stays** — a team recording its own intention
  survives the instance switch being flipped back, which is the whole reason the
  team row is kept.
- **`S.features` IS DERIVED FROM THE ROWS NOW, in one place.** `GET /api/features`
  has always carried `disabled_by` and the console dropped it on the floor, which
  is why the team card could only ever show two states. `S.featRows` is what the
  server sent and the map is `Object.fromEntries` of it on the next line — two
  independently built maps is LIVE‑IN's shape.
- **A switch moving calls `render()`, not `renderTab()`.** Turning a feature off
  hides its tab for every team on the box including the operator's own, and the
  tab list is built in `render()`; the existing `S.features[S.tab]===false` guard
  then moves them off a tab that just vanished.
- **FIVE features are gateable and the console's filter names TWELVE.**
  `known-features` is `chat agent translate search workflows`, which is exactly
  the set `server/routes.rkt` carries a `#:feature` for — measured, not assumed.
  For the other seven `S.features[x]` is `undefined`, so `!== false` holds and
  the tab always shows; `reviews`, `localize`, `beta` and `admin` are spliced in
  AFTER the filter and are gated by permission instead. The filter is kept over
  the whole list on purpose (it is how a tab starts hiding the day its feature
  becomes switchable) and `known-features` was NOT widened: a key for a feature
  no route gates would switch nothing off, which is FEAT‑6's own objection.
- **`.badge.bad` was grepped for before it was used**, #178's lesson — a class
  that matches no rule fails nothing and ships a bare user-agent element.
- **`t('on')` with no `ui.on` key returns the string `"on"`**, because `t` is
  `k => S.cat['ui.'+k] || k` and a miss shows the bare key. So `t('on')||'on'`
  reads like a fallback and has none; the key is `ui.featon`, really in both
  catalogs.
- **I WROTE TWO ENGLISH LITERALS INTO THE TOAST AND CAUGHT IT READING MY OWN
  DIFF.** `doSearch` shipped exactly that for months — a Japanese operator told
  "no results" in English — and the new toast went in right beside the existing
  `doToggleFeature` one, which still has it. It is `ui.featallowdone` /
  `ui.featoffdone` with a `{f}`, and a case pins it.
- **The read joins the Promise.all it does not depend on**, rather than becoming a
  FOURTH sequential await on the console's slowest tab (`adminView` already does
  three in a row before its parallel round). The sign-in slice measured what that
  costs: 300ms a call.
- The eleven new `ui.*` strings are in `en.json` and `ja.json`, ja at 849/849 with
  zero stale. **`extract` writes `en.json` in neither the source's order nor
  sorted**, and adding nine keys MOVED one unrelated entry (`ui.l10nall`) six
  lines — verified byte-identical across two separate processes before the diff
  was trusted, so it is a deterministic rehash and not churn.

## Idempotency keys (IDEM‑1…9, issue #90)

Built 20 Oct 2026. `domain/idem/idem.rkt`; migration `0048-idempotency`;
`Idempotency-Key` (or `idempotency_key` in the body) on `POST
/api/workflows/:slug/run` and `POST /api/jobs`, plus `dedupe: true` on a run.

```sh
raco test test/idem-tests.rkt   # 8 cases: canonicalization, the window, the race
bash test/server-smoke.sh       # the "idempotency keys" block, 15 assertions
```

- **The stored RESPONSE is replayed, not a recomputed one** — including its
  status code, so a 202 comes back as a 202. For a run that has since finished,
  "the same answer again" is a DIFFERENT answer, which is the confusion a
  retrying client cannot afford.
- **The key is scoped to (team, key), NOT (team, key, endpoint).** One key is one
  request; the endpoint is in the FINGERPRINT, so the same key on two endpoints
  is a 409 rather than two records claiming one key.
- **The fingerprint CANONICALIZES first** (keys sorted, recursively). A
  fingerprint over `jsexpr->string` of a hash would differ between replicas —
  `hasheq` order again — and a load-balanced instance would 409 an honest retry.
  A LIST's order stays meaningful: it is the caller's sequence.
- **The row is written AFTER the work succeeds.** Written first, a crash mid-request
  is permanent: the retry gets a stored answer for work that never happened. The
  remaining window is the pre-existing double execution, and narrowing it needs a
  two-phase record — not built, and said so.
- **A failure is not stored.** The retry after a 500 is the retry this is for;
  freezing the 500 would make a key a way to guarantee failure.
- **Past the 24h window is a MISS, never a conflict** — after a day the client is
  making a new request, and a conflict would make the key permanently poisonous.
- **`dedupe: true` derives the key from (slug, definition VERSION, input)**, so an
  EDITED workflow legitimately re-runs. That is why r3 now exposes `version` on
  the run. An explicit key always wins.
- **`idempotent_replay: true` is added on the way out**, so a replay and a fresh
  success are distinguishable; the STORED bytes stay exactly the first answer.
- **Token create is deliberately NOT covered**: replaying it would store a bearer
  token in the clear for 24 hours, and #19's rule is that a token is a hash and
  never itself. Two tokens one of which you revoke beats a credential at rest.
  The raw-body object PUT is not covered either — fingerprinting a 32 MiB input
  PORT means buffering it, which is what the http1 data plane exists to avoid.
- **Keys are reaped on their own 24h window** (r4), the fourth thing on
  `set-reaper!`, not by a team's retention rule: a key past the window is dead
  weight, and a team with no policy would accumulate it for ever.
- **`server-smoke.sh` had no `ok`/`bad`** — only `assert`, `assert_content` and
  `refute` — so two branches written with them ran as unknown commands and were
  silently absent. THIRD time this shape appeared in this file. `differ()` now
  exists for "these two ids must not match"; grep for a helper before using it.

## Who read a document (AUD‑1…9, issue #84 slice 1)

Built 20 Oct 2026. `domain/audit/reads.rkt`; migration `0046-audit-reads`;
`GET /api/repo-obj/:id/reads`. Reads were audited NOWHERE.

```sh
raco test test/audit-read-tests.rkt   # 6 cases, including the one-seam claim
bash test/server-smoke.sh             # the "audit reads" block, 11 assertions
bash test/s3-smoke.sh                 # the presign round trip: issuance + redemption
```

- **ONE SEAM: `repo-open`.** Every door that hands out bytes arrives there — the
  console download and the API GET, S3 GetObject / HeadObject / CopyObject
  source, LAY‑6's `repo.get`, PULL‑9's worker read, the indexer, `doc_text` in a
  workflow step. Nine call sites would be nine chances to forget and the tenth
  would be silent. `current-read-context` says WHICH door; it is tested,
  not asserted — a read through a door taught nothing about auditing still
  appears.
- **A metadata GET is NOT a content read**, and the absence is asserted (the
  entry count does not move). `repo-get` answers listings and dialogs; auditing
  it would bury the reads that matter under rows about rendering a table.
- **A refused read is recorded, and has to be CAUGHT** — `repo-get` RAISES on a
  permission failure while answering `#f` for a miss. The entry is written even
  where the API collapses the two into one answer (the KG's rule, PULL‑9's): the
  caller is told one thing, the record keeps them apart.
- **The actor can be a MACHINE while the principal stays the person.**
  `actor_type`/`actor_id` name the executor or the run; `can?` still answered for
  the job's user. `tool-run!`'s `#:run` is the one place a step invokes a tool,
  so it is the one place that carries it.
- **Never the object key** (r2) — it routinely carries a name or a national id.
  Ids only, joined from `repo_objects` under that table's own gate. BOTH halves
  are asserted: the key is absent AND the id still resolves.
- **Reading the record needs `files:manage`**, not `files:read`: who looked is
  information about the PEOPLE. On a private object the refusal comes one step
  earlier and names `files:read`, which is honest.
- **`org_id` is denormalized onto the entry**, because the export is by org and
  DEL‑7 keeps the log through an erasure — it cannot depend on a join to a
  deleted team.
- **`presigned-auth` is ONE predicate with two askers** (the verifier picks the
  signature rule, the handler records a redemption rather than a read). Deriving
  it twice is `executor-can-run?`'s drift.
- **`test/fold-tests.rkt` needed `0046-audit-reads` in `also-required`** — the
  documented trap: it builds a half-migrated database and `audit!` now writes the
  new columns on every entry.
- Two mistakes of mine worth the line: conditional SQL with a fixed argument
  list (again), and a test helper defined BELOW its first use.

### The chain and the export (AUD‑10…16, slice 2)

Migration `0047-audit-chain`; `GET /api/admin/audit/{verify,export}`
(`instance:manage`); `domain/audit/chain.rkt`.

```sh
raco test test/audit-chain-tests.rkt   # 9 cases, incl. 10k events and 3 tamperings
bash test/server-smoke.sh              # the chain/export block, 12 assertions
```

- **The chain is sealed in a SWEEP, never at insert.** Two reasons and the first
  is a requirement: r6 caps a read at one indexed insert, and linking at insert
  means a head SELECT before every write on the path of every audited read. The
  second is correctness — at insert time it would **FORK**, two concurrent
  writers both claiming the same head, which no lock fixes across replicas. One
  sweep in `at_us` order cannot fork. It rides `set-reaper!` (the third thing on
  that seam) every 60s, the shortest of the three intervals.
- **The window is REPORTED**: `audit-chain-status` gives `sealed`/`unsealed`, and
  verify and export both seal first, so an operator never sees an unsealed tail
  reported as a gap.
- **The digest names every column one by one, `at_us` included.** A field not in
  it could be edited without breaking the chain, so the list IS the statement of
  what is protected: a new `audit_log` column means a new line here AND a
  `CHAIN-VERSION` bump, which re-seals rather than silently protecting less.
- **Verify checks the hash AND the link.** A row whose `chain_prev` was rewritten
  to skip a deleted predecessor would otherwise verify — which is exactly what
  somebody who understood the scheme would try. It has its own test.
- **The canonical form is an ordered LIST** — the fourth appearance of the
  hash-order trap. `meta` is exported VERBATIM as the stored string for the same
  reason: re-serializing it would reorder its keys and the digest covers the
  stored bytes.
- **An entry with no org is chained in its own bucket (`-`)**, which on a
  single-tenant box is the whole log. Leaving it unchained would make those
  entries deletable without trace.
- **The claim is the narrow one, as LAY‑11 states it**: it catches an entry
  altered in place, one removed from the middle, and a rewritten link. It does
  NOT catch a rewrite by anyone who can WRITE the table — they recompute every
  later link — and that is the party an audit most defends against. Closing it
  needs an EXTERNAL anchor; the export is what makes that possible without
  further code, and is the most this can honestly claim.
- **The export audits itself** (`audit.exported`): taking a copy of the log off
  the box is exactly the event a later reader wants to find.

### The external anchor for BOTH chains (ANCHOR‑1…10, issue #66)

Built 22 Oct 2026. Migration `0058-anchor-receipts`; `domain/authz/signing.rkt`
(Ed25519 over libcrypto) + `domain/audit/anchor.rkt`; `GET /api/admin/anchor`,
`POST /api/admin/anchor/emit`, `GET /api/admin/anchor/{receipts,export}`;
`cli/telemachus-anchor.rkt`. It closes the gap BOTH chains stated and neither
could: LAY‑11's review chain per team and AUD‑10…16's audit chain per org.

```sh
racket cli/telemachus-anchor.rkt keygen        # then set TMACH_ANCHOR_PQ_KEY (ANCHOR-16)
raco test test/anchor-tests.rkt test/signing-tests.rkt   # 13 + 7 cases, ten controls
bash test/server-smoke.sh                       # the "external anchor" block, 24 assertions
racket cli/telemachus-anchor.rkt verify receipts.jsonl --public-key <hex>
```

- **THE PLATFORM EMITS A RECEIPT; IT NEVER CALLS A NOTARY** (ANCHOR‑1). A
  timestamping authority would be a network dependency AND a disclosure on a
  self-hosted, privacy-first, air-gapped-capable platform — the head hash is
  low-information, but the existence and cadence of a team's decisions is not —
  and it would be one mechanism per remote in the core. So the artifact is
  produced here and **where it is retained is the deployment's decision**: a
  second instance, a git repo, a bucket in another account, paper. #66 says that
  choice IS the feature, so it is recorded in `decisions.md` before the code.
- **ONE receipt covers BOTH chains** (ANCHOR‑2), as a list of
  `(chain, scope, head, entries)` rows — so a third chain adds a **row**, not a
  mechanism, which is the risk #66's second comment names. `review-chain-heads`
  (review.rkt) and `audit-chain-heads` (chain.rkt) each live with the table they
  read, so neither re-derives the other's "find the head" SQL.
- **THE SERIES IS ITSELF CHAINED, and that is what makes SILENCE detectable**
  (ANCHOR‑3). Without it the whole feature is defeated by *not publishing*: a
  writer who controls delivery stops emitting and a missing receipt looks like a
  quiet instance. `seq` + `prev_hash` make a gap visible without the server, and
  make a reused seq carrying different heads — deleting rows here and re-emitting
  — visible too. This is the property the audit export, the nearest thing that
  already existed, does not have.
- **Ed25519, NOT an HMAC** (ANCHOR‑4). With a shared secret the verifier could
  have produced the receipt, so it is evidence to nobody but the operator — no
  better than unsigned retention. `TMACH_ANCHOR_KEY` is **64 hex and a
  passphrase is REFUSED**, unlike `TMACH_SECRET_KEY` which stretches one: a
  signing key is machine-generated once, and stretching a phrase would make the
  instance's published identity guessable, which rotating afterwards cannot undo.
- **`verify` NEEDS NEITHER THE SERVER NOR THE DATABASE** (ANCHOR‑5), and that is
  the point: an anchor is worth something precisely when the instance is the
  suspect, and a verifier that asks the instance whether the instance is honest
  is not one. It reads a retained file and a public key given out of band.
- **A receipt carries its own public key, and the CLI REFUSES to call that
  `verified`** (ANCHOR‑6). A key taken from the file it is checking proves
  nothing — a forger supplies both — so without `--public-key` it reports
  `self_consistent` and says which check it skipped. Saying what was NOT checked
  is the honest failure.
- **`anchor_receipts` IS NOT THE ANCHOR** (ANCHOR‑9), and the migration says so
  where somebody reads the schema: it is in the same database as the chains it
  measures, so whoever can rewrite those can delete from here too. It exists to
  continue the sequence and to hold what has not yet been retained. **The
  retained copy is the anchor**, which is why the status read reports what was
  EMITTED and never says anything was retained — the platform cannot verify
  that somebody else kept something (PULL‑11e's withdrawn-field rule).
- **The heads are read AFTER a seal** (ANCHOR‑8). The audit chain is sealed by a
  sweep, so a head read mid-window is a value the next sweep legitimately
  changes, and a receipt naming one would make an honest instance fail its own
  later verification. `audit-chain-heads` seals first.
- **OFF unless a key is configured** (ANCHOR‑7), DEL‑9's and PULL‑15a's call.
  `TMACH_ANCHOR_EVERY` defaults to a day, `never` means manual only, and an
  unparseable or non-positive value falls back to the default, **never 0** —
  which would emit every tick and bury the series. EIGHTH thing on `set-reaper!`,
  and `last-anchor` is seeded to NOW so a box that restarts hourly does not
  produce an hourly series.
- **The test that justifies the slice performs the attack** (case 3): rewrite an
  audit row, relink the whole chain, assert `audit-chain-verify` still says
  **ok** — the gap, asserted rather than assumed — then catch it with the
  retained receipt. A test that only checked that receipts verify would pass
  against a feature protecting nothing.
- **TAKE A CRYPTO VECTOR FROM AN ORACLE, NEVER FROM MEMORY.** A probe agreed with
  a recalled RFC 8032 "test 1" signature for its first 53 bytes and diverged
  after — impossible for a deterministic signature, so the FFI was right and the
  RECOLLECTION was wrong. `test/signing-tests.rkt` pins tests 2 and 3,
  reproduced with the `openssl` CLI in the same closure (the command is in the
  file's header); test 1 signs the EMPTY message, which `openssl pkeyutl`
  refuses, so it is covered by a round-trip property instead of a literal nobody
  can reproduce.
- **`audit!` applies its `'null` coercion to only FOUR of its eleven keywords**
  (`org-id`, `ip`, `user-agent`, `request-id`). Passing `'null` for `#:actor-id`
  or `#:team-id` reaches the driver raw: "cannot convert given value to SQL
  type". Use `sql-null`. A third variant of the `audit!` keyword trap, after the
  missing `#:team-id` (now its SEVENTH appearance, and this slice pays it again)
  and `#:resource-type` vs `#:target-*`.
- **`audit-list` does not project `meta`**, so an assertion about an entry's meta
  has to read the row — #59's rule, where asserting over an API that never
  carried the field passes for the wrong reason.
- **THE SMOKE FOUND TWO BUGS THE UNIT TESTS COULD NOT.** The verifier's failure
  report omitted `last_seq`, which the CLI printed unconditionally, so a verdict
  became `hash-ref: no value found for key` — the unit tests had only ever read
  `ok`, `broken_at` and `problem`. And a series truncated at the FRONT was
  accepted silently, though a first receipt whose `prev_hash` is non-null
  *proves* an earlier one existed: `complete` is the answer now, the verdict
  stays `ok` (a sub-chain is sound — a retainer may have started later), and the
  note says the file cannot tell late retention from suppression.
- **AN EMPTY RETAINED FILE IS NOT A PASS.** `anchor-verify-series` calls a series
  of nothing vacuously sound, and `verify` exits **1** anyway: the library is
  asked "is this series internally consistent" and the command is asked "is my
  retained copy good". Exiting 0 there would be a monitor reporting success for
  retaining nothing at all. The "no receipts" message is read off the FILE, not
  off `checked` — which is also 0 when the walk broke at the first receipt, and
  reading it off the walk made a two-receipt file signed by the wrong key report
  "this file contains no receipts".
- **A missing schema is a message, not a stack trace.** `telemachus-anchor` against
  a fresh data directory used to die with `query-maybe-row: no such table`, which
  reads as a broken build rather than "wrong database"; `with-db` names the
  `DATABASE_URL` and says to start the server once. #123's rule, applied to a CLI.
- `member` answers the TAIL from the element onward, so `check-true` wants
  `(and (member …) #t)`. Second appearance in this tree.
- **Not built, deliberately**: automatic delivery anywhere (that is ANCHOR‑1's
  whole argument — a plugin or a cron line with `curl` is the right shape for a
  specific remote), and a console card, for #116's reason.

## Retention rules on a schedule (DEL‑9…16, issue #86 r3)

Built 20 Oct 2026. `domain/retention/retention.rkt`; migration `0045-legal-hold`;
`GET/PUT /api/retention`, `GET /api/retention/plan`, `GET/PUT /api/org/retention`,
`POST /api/repo-obj/:id/legal-hold`. The sweep rides `set-reaper!` hourly.

```sh
raco test test/retention-tests.rkt   # 6 cases, safety properties first
bash test/server-smoke.sh            # the "retention rules" block, 12 assertions
```

- **This is where #83 and #59 converge.** #59 built the per-job lever and left the
  policy open; #83 asked for a horizon. The sweep calls `purge-job-content!` and
  `repo-delete-tree!` — it reimplements neither.
- **AN UNKNOWN AGE MEANS NEVER STALE.** The first version used
  `COALESCE(created_epoch, 0)`, which reads a version written before 0045 as
  *infinitely old*. The migration backfills nothing, so the first instance to
  configure a policy would have **deleted every document it already had**. It is
  `IS NOT NULL`, and the test fails against the `COALESCE` version — the same
  rule applies to `jobs.created_epoch` from 0041.
- **Nothing applies unless configured.** A deliberate deviation from #83's
  "default 7 days": a real default means an upgrade silently starts deleting on a
  timer everywhere. 7 days is the recommendation, and the value you get when you
  enable payload purging without naming a horizon.
- **The hold ships WITH the engine, not after it** (r4's flag). A schedule that
  deletes is a one-way door and a hold is the only brake; shipping the engine
  first leaves anyone who configures a rule in between unable to exempt a
  document under litigation. A hold blocks the RULE, never the object's own
  steward — otherwise nobody could release it by deleting on purpose.
- **The layers tighten: SHORTEST per field, `null` loses.** SESS‑4's rule, where
  tighter means shorter. A team may shorten what its org allows and never extend
  it. `retention-sources` says which layer won.
- **The sweep acts as the team's own owner/admin**, so every deletion still
  passes `can?`. There is no "system deletes anything" principal.
- **0 days is refused rather than defaulted** (it would delete on arrival), and an
  unknown FIELD is refused rather than dropped.
- **`?lifecycle` still answers 501** and the mapping is documented as NOT thin:
  S3 lifecycle is prefixes and storage classes, these rules are a team's objects,
  its derived objects and its job payloads — two with no S3 equivalent.
- **`repo_versions` had no epoch column** before 0045, and the membership table is
  `memberships`, not `team_members`. Both were guesses that cost a compile.
- **A `with-mt` + `with-auth` handler needs FIVE closing parens** (define, with-mt,
  lambda, with-auth, lambda); four gives 207 paren problems and a confusing
  `read-syntax` at the top of the file.

## Deleting a document and everything it produced (DEL, issue #86 slice 1)

Built 20 Oct 2026. `domain/repo/repo.rkt`; `?cascade=`/`?detach=`/`?dry_run=` on
`DELETE /api/repo-obj/:id`, `DELETE /api/repo?prefix=`, and
`GET /api/repo-obj/:id/traces`. Decisions **DEL‑1…8**.

```sh
raco test test/repo-tests.rkt test/upload-reap-tests.rkt
bash test/server-smoke.sh    # the "cascade and prefix delete" block, 13 assertions
```

- **ONE blob-release rule now, and there were two.** `blob-referenced?` /
  `release-blob-if-unreferenced!` in repo.rkt is the only one; the S3 listener's
  `release-blob!` delegates. The old pair were each wrong differently:
  `repo-delete!` **never consulted `repo_upload_parts`**, so deleting an object
  whose digest a live multipart upload had also staged destroyed the bytes that
  upload needed (reachable on the normal dedup path — re-uploading an existing
  document is exactly when a part and a version share a digest); and
  `release-blob!` counted parts GLOBALLY, so one tenant's upload pinned another
  tenant's copy for ever. Reaching the listener's table from the repository is
  deliberate: a multipart upload BECOMES a repository object.
- **`detach` removes the derivation rows, it does not merely spare the child.** A
  derived document still recording a source that is now a tombstone is provenance
  that lies, and "Processed by" renders it.
- **A cascade is all-or-nothing on permission**, refused by name. A
  half-cascaded tree cannot be told from a finished one, and rerunning — the
  obvious recovery — is what partial failure makes unsafe.
- **`DELETE /api/repo?prefix=` is a DRY RUN unless `confirm=1`**, and an empty
  prefix is refused rather than read as "every object in the team". It deletes
  through `repo-delete-tree!` per object, so the permission check, the
  blob-release rule, the cascade and the storage refund are not reimplemented.
- **The closure walk is cycle-safe and deepest-first.** DWF‑3 stops a trigger
  firing on its own output, but a hand-run workflow can derive A from B and later
  B from A and nothing in the table forbids it. Deepest-first is correctness:
  releasing a parent's bytes before its children are gone lets a child's
  surviving version row keep them alive.
- **`traces` reports `audit` and that is NOT a trace to drive to zero** — an
  erasure deliberately keeps the audit log (TEN‑2g). The field exists so an
  operator can see that it is the one thing left.
- **`member` returns the tail from the element onward**, so in a deepest-first
  list a DEEPER element has a LONGER tail. An ordering assertion written the
  other way round fails against a correct ordering — it did here.
- **The grants table is `resource_grants`, not `repo_grants`**, and it is shared
  with notes, so a count needs `resource_type = 'repo'` as `repo-grants` does.
- **Building SQL conditionally while passing a fixed argument list is how a
  clause and its parameter come apart.** `blob-referenced?`'s `#:except-object`
  was written that way first and would have failed with an arity error on exactly
  the cascade path the argument exists for. Two statements, not one with an
  interpolated clause.
- **When adding a route, check the paren balance before compiling.** Three route
  entries in this slice and the last were written as `(R … #:doc "…"` with the
  closing paren missing; `racket-parens.p` names the line in ~7 ms, and
  `raco`'s own "indentation suggests a missing `)` before line N" is good here too.

## Purging a job's content (PURGE, issue #59)

Built 20 Oct 2026. `DELETE /api/jobs/:id/content`; `purge-job-content!` in
`domain/sched/scheduler.rkt`; migration `0044-job-purge`; decisions
**PURGE‑1…8** in `docs/design/decisions.md`.

```sh
raco test test/scheduler-tests.rkt   # the two purge cases
bash test/server-smoke.sh            # the "purge:" block, 10 assertions
```

- **It is the LEVER, not the policy.** The horizon and what evaluates it are
  #86's retention rules; a scheduled sweep calls `purge-job-content!` per row and
  needs nothing new. #59 was open as a *decision* and the answer came from a
  caller: an application honouring a deletion request can clear its own rows, and
  the document text stays in `jobs.payload` for ever.
- **`error` is cleared too**, not just payload and result: a handler's message can
  quote the input it choked on, so leaving it leaves the copy most likely to be
  read by a human.
- **The row is NOT deleted.** Status, timings, attempts, executor and audit
  references survive — the audit log is the record (QUOTA‑3, FLEET‑1), the job row
  need not be. A DELETE would also take FLEET‑1's lease-trail anchor and make a
  team's own history lie about how much work it ran.
- **`purged_at` exists because `'{}'` is ambiguous.** `payload` is `NOT NULL
  DEFAULT '{}'`, so a purge sets it to exactly what a job with no payload looks
  like. Without the marker nothing can show that a deletion request was honoured,
  a sweep cannot skip what it has done, and two concurrent purges cannot settle to
  one audit entry. The guard is `purged_at IS NULL … RETURNING id`.
- **Only `done`/`error`/`canceled`.** A queued or running job's payload is the
  input a handler is about to read; clearing it mid-flight fails the job as if it
  were corrupt. `canceled` IS purgeable — the work stopped, so its input can go.
- **Owner-ok OR `jobs:purge`**, cancel's shape with its own permission: stopping a
  colleague's work loses nothing, destroying what it recorded does. Admin holds
  it; a member needs neither for their own.
- **The audit entry carries no content.** The point of the call is that the
  content stops existing; a row quoting it would be the copy left behind.
- **`GET /api/jobs/:id` reports `purged_at` and has never reported `payload`.**
  So "the text is gone" is a ROW-level property and is asserted in
  `test/scheduler-tests.rkt` over `SELECT *`, not over the API — an HTTP
  assertion for it passes because the field was never there, which is worse than
  no assertion. The smoke pins the surface instead: if `payload` ever joins that
  response, it fails.
- **`test/server-smoke.sh` had no `refute`** until this slice, so a `refute`
  written in it ran as an unknown command — bash said "command not found" on
  stderr, nothing set `fail`, and the suite reported PASS with the assertion
  silently absent. It is defined now; check a helper exists before using it.

## Document bytes in a bucket (BLOB, issue #82)

Built 20 Oct 2026. `domain/s3/client.rkt` + `plugins/s3blobs/` +
`cli/telemachus-blobs.rkt`; decision block **BLOB‑1…9** in
`docs/design/decisions.md`. IAM policy and migration notes in
`docs/ops/container.md`.

```sh
export TMACH_BLOB_STORE=s3        # with the endpoint/bucket/keys set
raco test test/s3-client-tests.rkt     # 8 cases, no network
bash test/s3-blobstore-smoke.sh        # 23 assertions over a real socket
racket cli/telemachus-blobs.rkt plan   # then `migrate --verify`, then `verify`
```

- **The signer is NOT new code.** `domain/s3/sigv4.rkt` was built to VERIFY what
  clients send us, and every primitive a signer needs was already exported and
  already pinned to AWS's own vectors. The client composes them, so ONE
  implementation faces both directions — and `test/s3-client-tests.rkt` hands
  what it signs to our own verifier, with a tampered-request control so the test
  cannot pass vacuously. Never write a second SigV4 here.
- **The payload hash is FREE, and that is why a PUT can stream.** A signed S3 PUT
  must carry `x-amz-content-sha256`; normally you buffer the object to compute it
  or give up signing the payload. In a content-addressed store the digest IS that
  hash, so the body streams once, unbuffered, fully signed. It also means a blob
  whose bytes disagree with its digest is refused by the far end
  (`XAmzContentSHA256Mismatch`) rather than stored under a name that lies.
- **A raw socket, not `net/http-client`.** Its `#:data` takes bytes (buffer
  everything) or a procedure, which makes the request chunked — and S3 rejects
  chunked unless it is `aws-chunked` with per-chunk signatures, which sigv4.rkt
  deliberately does not implement.
- **Encryption is checked on the RESPONSE.** What we asked for and what the
  bucket did are different claims; a policy that strips the header is invisible in
  the request. The object has already landed when the check fires and is **left in
  place deliberately** — deleting it would destroy the evidence of what the bucket
  actually did.
- **`s3-host-header` is the ONE place the Host is computed.** It is a SIGNED
  header, so two copies drifting would fail every request with
  `SignatureDoesNotMatch` and nothing in the message would name which copy was
  wrong. `s3-object-url` calls it rather than recomputing.
- **The boot health check is `blob-store-probe` in `domain/repo/blobs.rkt`, and
  for most of this feature's life it did not exist while THIS NOTE SAID IT DID.**
  Reported from outside as #119. The old check, `blob-store-problem`, takes a
  filesystem PATH and writes a probe FILE into it; `main.rkt` passed
  `(blob-root)`, the local rs3 root, computed without reference to
  `TMACH_BLOB_STORE`. It never obtained a store, so it could not call
  `s3-put!`. **#82's requirement 5 was recorded as satisfied "with no new code"
  on the strength of the claim** — the #113 shape, and worse, because the false
  declaration was the argument for not writing the check. Fixed: the probe is a
  function of the ACTIVE STORE's put/get/delete (patching the call site to pass a
  different path would not have fixed it), it runs after `load-plugins!` because
  a plugin registers the store, and a failure REFUSES TO SERVE. Positive control
  is the reporter's own repro: `TMACH_BLOB_STORE=s3` with no endpoint now
  prints `blob store s3: s3blobs: TMACH_S3_BLOB_ENDPOINT is required` and
  exits, where it used to start healthy and 500 on the first upload.
- **The probe compares the DIGEST of what comes back**, not merely that
  something did: a store that answers a GET with the wrong object is worse than
  one that answers nothing, and digest equality is the only check this seam can
  make without knowing anything else. It deletes the probe blob in a
  `dynamic-wind`, including when the read failed — otherwise a write-only store
  accumulates one per boot.
- **`startup-problems` takes a THUNK (`#:blob-probe`), not the store.**
  `server/startup.rkt` is deliberately free of the domain so it stays
  unit-testable without a live server (peer.rkt's move), and `blobs.rkt` pulls
  the scheduler in for `current-plugin`. Same seam `#:conn`/`#:migrations` use.
- **Both checks run.** The path check still gives the better message for a
  missing or root-owned data directory; the probe is the one that exercises the
  store. The path one is no longer the thing said to cover a bucket.
- **`register-blob-store!` refuses a name another plugin owns** (#120), naming
  both plugins and telling the integrator to pick another name and select it with
  `TMACH_BLOB_STORE`. It was a bare `hash-set`, and the reported direction is
  the one that reads worst: a downstream plugin registered `s3`, the platform's
  own s3blobs registered `s3` later in directory order, **the platform's won**,
  and every upload failed with an error naming configuration the integrator never
  set — a collision that reads as a platform bug rather than as their own clash.
  Ownership comes from `current-plugin`, so a plugin may re-register its OWN name
  (the loader may run twice in one process): `register-extractor!`'s rule, and the
  reason it tracks the owner rather than just the name. Job kinds and plugin ids
  already refused; this was the only plugin-owned registry that did not.
- **The migration moves NO database rows**, because `repo_versions` stores the
  digest and the store is addressed by it. That is what makes it resumable and
  safe on a live instance. It **re-hashes every blob**: rs3 takes the digest from
  the PATH, so a rotted file looks correct until something hashes it, and a
  corrupt blob is reported and left alone rather than copied under a name that
  lies about it.
- **`TMACH_S3_PORT`/`_S3_REGION` are the listener's; the blob store's names
  all carry BLOB.** One instance can legitimately serve an S3 API and write to a
  bucket at the same time.
- **Do not write a bare `TMACH_S3_BLOB` prefix in a comment.**
  `scripts/check-config-reference.sh` greps `TMACH_` tokens out of the
  source, so a prefix in prose reads to it as an undocumented variable — it
  reported exactly that, twice, while that note was being written.
- **MinIO's images are no longer freely pullable** (docker.io and quay.io both
  answer `unauthorized`; `:latest` unpublished, checked 20 Oct 2026), and
  `localstack/localstack:latest` now needs a licence. So the acceptance criterion
  as written in #82 cannot be met: CI drives the suite against THIS server's own
  S3 API instead, and section 5 uses a real bucket only when `S3_TEST_ENDPOINT`
  is set (vendor-neutral on purpose — these knobs were `MINIO_*` at first, which
  named the one target a reader cannot obtain). **The SSE round trip is unproven against a real bucket**; what is covered
  is the refusal when a bucket does not report encryption.
- Multipart is **not** built: a single signed PUT handles anything up to S3's
  documented 5 GiB ceiling, and multipart would need each part buffered to hash
  it, so the free-hash property does not extend to it. The case that reaches that
  ceiling is an inbound **S3-listener multipart upload**, which assembles and
  calls `repo-put!` — not the 32 MiB front door. A write above it fails rather
  than truncating, because Content-Length and the payload hash both go with the
  request; the specific `EntityTooLarge` code is AWS's documentation, not
  something measured here.

## Reading scans and photographs (OCR, issue #92)

Built 19 Oct 2026. `plugins/ocr/` + `tesseract`; decision block **OCR‑1…10** in
`docs/design/decisions.md`. The first thing that fills LAY‑5's spans.

```sh
export TMACH_OCR=1          # OFF by default — see below
raco test test/ocr-tests.rkt     # 8 cases, generated fixtures, no server
bash test/ocr-smoke.sh           # 19 assertions: a photo and a scan, end to end
```

- **It is OPT-IN, and that is not timidity.** Registering `application/pdf`
  REPLACES the platform's PDF reader for the whole instance (LAY‑7's purpose),
  so a reader that took over because a binary happened to be on PATH is the
  mistake the blob-store check exists to refuse. With the switch unset nothing
  registers and a scan still reports `'needs-ocr`: the full unit suite is
  **1135 tests, unchanged**.
- **Enabled with no `tesseract` on PATH, `init!` RAISES** — reported by the
  plugin-failure surface, escalated to a refusal to start by
  `TMACH_PLUGINS_STRICT=1`. Answering `'missing-tool` on every scan while
  the boot log says nothing is how a deployment concludes the feature is broken.
- **The text layer is tried FIRST; only a PDF with none is rasterised.** A
  born-digital PDF carries exact text where OCR guesses. The order is
  load-bearing, and the test pins it from the other side: a text-layer read must
  produce **no spans**, because spans would prove the page had been rasterised.
- **The text is built FROM the TSV, in one engine run.** Never a `txt` run for
  the text and a `tsv` run for the regions: the two can segment a page
  differently, and LAY‑5's offsets index into "the text this same call returned",
  so mixing them is a provenance record pointing at the wrong characters. The
  test asserts every span's `substring` is its own word.
- **The image goes in on STDIN**, as the built-in pipes to `pdftotext`. A temp
  file is not an option: handed a path, leptonica picks its decoder from the
  FILENAME, and a suffix-less temp file exits 1 with the PNG's own magic bytes
  appearing where a filename belongs — having failed to decode it, tesseract
  falls back to reading the file as a LIST OF IMAGE PATHS. Adding `.png` fixed
  that and the open still failed for a file Racket had written into the nix-shell
  `TMPDIR`, which `file` called a valid PNG and a shell read fine.
- **Orientation is `--psm 1`, not EXIF** — and that is better, not easier:
  leptonica does not apply an EXIF rotation, and a page scanned sideways has no
  EXIF to read. Content-based OSD covers both.
- **An image with no text is an honest EMPTY, never `'needs-ocr`** — that reason
  means "a reader that can do OCR would get further", and it just has. Returning
  it would offer the document to the indexer forever.
- `pdftoppm` (poppler-utils, already pinned) renders a scan's pages, so there is
  no `ocrmypdf` and no new Python application. The nixpkgs tesseract bundles
  **129 language files**, so `TMACH_OCR_LANGUAGES=eng+spa` needs no
  override; `tesseract --list-langs` is the authority.
- **Writing a test that polls `/api/runs/:id`: match the RUN's status, not a
  substring.** `case "$RUN" in *'"status":"done"'*)` breaks as soon as any
  status in the document is done, and the run JSON embeds every STEP with its
  own — so the loop exits while `extract#0` is mid-OCR and the next assertion
  reads an index that has not been written. It passed for the photograph, whose
  OCR takes under a second, and failed for the rasterised PDF, which takes
  several: a timing-shaped failure that looked like a broken extractor.
  `ocr-smoke.sh`'s `wait_run` reads the status as JSON. (`grep -oP
  '"status":"\K[^"]+'`, which the other smokes use, is right only because the
  top-level key sorts before `"steps"` — and `-P` is GNU-only.)
- **Two fixtures in one suite need DIFFERENT words.** The photo and the scan
  started out carrying identical text, and a search then could not say which
  document had been read — the scan's assertion failed while the scan had been
  OCR'd perfectly.

## A worker stops taking work while its model is down (PULL‑14, issue #93)

Built 18 Oct 2026. Both halves are **worker-side** — `cli/telemachus-worker.rkt`
only: no route, no migration, no wire field, so a third-party worker needs no
change and an unset `TMACH_WORKER_READY_URL` means none of it does anything.

- **PULL‑12 defined `busy` and nothing ever sent it.** The reference worker
  released only on shutdown, so a model outage went to `/fail` — and
  `worker-fail!` is **TERMINAL** (`status='error'`, no requeue). The live
  behaviour was therefore worse than issue #93 describes: one outage did not
  cost the job one of three attempts, it killed the job on its first try. Only a
  LEASE EXPIRY spends an attempt.
- **A model call that cannot be served RELEASES with reason `busy`.** Cannot
  connect, timed out, or 502/503/504. A **4xx, a 500, or a reply that cannot be
  read still FAILS** the job: those are the job's problem, and sending a
  genuinely bad job round the fleet only reaches "no executor would run it" ten
  workers later. `llm.rkt` already separates `malformed` from
  `network`/`timeout`, which is the seam this reads — never widen it to "any
  model error is the host's".
- **A timeout counts as the host's**, though #93 did not list it: a card another
  process is thrashing answers by timing out, which is the commonest shape of
  this outage.
- **`exn:fail:unavailable` is its own struct and its clause comes BEFORE
  `exn:fail?`** in `run-job`'s `with-handlers` — the first matching clause wins,
  so reordering them silently restores the old failing behaviour.
- **A release alone cannot cover a longer outage**, which is why the readiness
  gate exists: the cool-off is 30 s for the releasing worker and `MAX-RELEASES`
  (10) fails a job, so one host busy for five minutes failed every queued job it
  touched. `TMACH_WORKER_READY_URL` is GETted **before each claim**, 2xx =
  ready. What readiness means stays the operator's (VRAM, memory, load, a
  schedule), so the platform needs no knowledge of GPUs.
- **`paused` is reported ONCE per outage, not once per check.** A row every
  fifteen seconds tells an operator nothing the first one did not, and makes the
  executor's own history useless for finding when the outage began — PULL‑11e's
  rule. Coming back needs no post: the claim already carries `ready`.
- **`TMACH_WORKER_READY_INTERVAL` defaults to 15 s**, and an unparseable or
  non-positive value falls back to the default, **never to 0** — the platform's
  rule for every interval knob, and here a 0 would be a hot loop against the
  operator's own endpoint.
- **After a `busy` release the worker waits** (`BUSY-BACKOFF`, 30 s). The
  server's cool-off protects THIS job from THIS executor and says nothing about
  the next one, so without it a worker whose model is down claims the whole queue
  and releases all of it.
- **The readiness GET opens and closes its own connection**, not `http-sendrecv`
  — the measured descriptor leak documented above `http-post-json` in
  `domain/agent/llm.rkt`. This runs before every claim, so it is the call that
  would hit the 1024-descriptor limit fastest.
- `test/mock-llm.rkt` takes **`MOCK_STATUS`** so a caller can see what a worker
  does against a model endpoint that is refusing.

```sh
bash test/pull-smoke.sh   # section 8d, 14 assertions: the two releases, the two failures, the gate
```

## A worker writes back a derived document (PULL‑13, issue #62)

Built 15 Oct 2026 — the write counterpart of PULL‑9, and LAY‑6's asymmetry closed
for remote workers. `POST /api/workers/jobs/:id/derive`; `worker-derive!` in
`domain/exec/pull.rkt`; decision block PULL‑13 in `docs/design/decisions.md`.

- **There is no standalone put.** `source` must appear in the job's own payload —
  the derivation IS the warrant for the write. A worker token is not a key to the
  team's repository, for a write exactly as PULL‑9 said for the read.
- **The write happens as the JOB'S user**: `can?` (files:write), the storage
  quotas and the org gate decide, no new authorization code. A refusal from the
  write itself (an invalid key, a quota) comes back VERBATIM as the 403 — the
  target is the worker's own new object, not somebody's secret. A forbidden
  SOURCE and a missing one stay one answer (`no-such-document`), as in the read.
- **`derive!`'s rule to the letter**: `repo-put!` takes the source's visibility,
  THEN `repo-inherit!` copies the grants and writes the derivation row — never
  reorder — and `#:derived?` is set so an opted-in trigger cannot fire on a
  worker's own output.
- Bytes are base64 on the existing wire, capped at `TMACH_MAX_UPLOAD` — a
  worker is not a way past the front door's ceiling. Too big for that is what the
  S3 listener is for.
- Audited `job.document.derived` (actor the executor, team the job's): the
  derivation row cannot say a MACHINE wrote the document, or which one.
- The fence is the attempt (lease + `claim_token`), and a `canceling` job writes
  nothing — SCHED‑8's rule for results, applied to outputs.
- This is JUDGE‑8's missing half: a `judge.typed` worker can write its verdict
  back as a document beside the material it judged.

```sh
raco test test/pull-tests.rkt   # the fence, the anchor, inheritance, can?
bash test/pull-smoke.sh         # section 8b, 7 assertions over HTTP
```

## The worker fleet, seen (FLEET‑2, issue #70)

Built 15 Oct 2026. `GET /api/admin/workers`, `instance:manage` —
`domain/exec/fleet.rkt`. What each executor IS stays on `GET /api/executors`;
this is what the fleet is DOING.

- **Its own instance-wide route, not a wider `GET /api/jobs`.** That one is
  team-scoped by contract (`list-jobs` takes a team, `job-waiting` computes
  *that* team's hold reason); widening it to cross teams would make a team-tier
  route answer past the org gate, which is step 0 of `can?`.
- **`unclaimable` is the point of the whole read**: queued remote jobs no live
  executor's capabilities satisfy. A stalled fleet and a busy one look identical
  from a depth count. It asks **`executor-can-run?`**, extracted from
  `worker-claim!` — one policy, two askers. Never re-derive the matching rule
  here; the drift is invisible until it misleads.
- **A job a QUOTA holds is NOT unclaimable.** "Nothing can run it" and "nothing
  may run it yet" have different remedies, and conflating them sends an operator
  to buy hardware for a budget. QUOTA‑3's `waiting` already explains that case.
- **A claim now RECORDS what the worker declared** (`observe-capabilities!`),
  merged into `executors.capabilities` beside LAY‑9's `tools`/`json_schema`.
  `capabilities` was written once at create and was usually `{}` while the worker
  told us its kinds and models on every poll — an aspirational record cannot
  answer the question above. An EMPTY declaration leaves the stored value alone
  (a worker naming no models means "any"); the write is skipped when nothing
  changed, because this is the hot path. **Behaviour change** on
  `GET /api/executors`.
- **Two sources, and they must stay two.** Outcomes come from the jobs row —
  `executor_id` survives a terminal write, so the row names the executor that
  *finished* the job and can never name an earlier holder, because the requeue
  nulls it. Lease expiries come from FLEET‑1's trail, which names every holder.
  Reading outcomes from the trail too would double-count the last attempt.
  `started_epoch` is the clock; `finished_at` is TEXT and differs by dialect.
- **Migration `0041-job-queued-age`** adds `jobs.created_epoch`, stamped in
  `enqueue-job!`, no backfill. `created_at` is TEXT `CURRENT_TIMESTAMP` — the
  trap 0038/0039/0040 each name — so an age from it is wrong on one dialect. A
  pre-0041 job reports `oldest_queued_seconds: null`, never a guess.
- Counts over the window come from `meta LIKE '%"executor_id":"<id>"%'`, the
  trick `object-processing` uses: `jsexpr->string` writes no spaces, and the two
  dialects do not spell a JSON operator the same way.
- `?hours=` (default 24, clamped to 720, nonsense falls back) — a lifetime total
  would call a box unhealthy for ever over last month's failures. `unclaimable`
  scans at most 200 jobs and reports `scanned` and `truncated` beside the count.
- **HTTP only, deliberately.** The console's Workers and Queue cards and the
  operator drain are FLEET‑3/‑4.

```sh
raco test test/fleet-tests.rkt   # the entries, the two sources, the queue, unclaimable, the org gate
bash test/pull-smoke.sh          # section 7, 11 assertions over HTTP
```

## Draining a host, and the Workers card (FLEET‑3, issue #70)

Built 15 Oct 2026. `POST /api/executors/:id/drain` and `/resume`,
`instance:manage`, plus the console's **Workers** card, which replaced Compute.

- **`executors.admin_state` is a THIRD column** (migration `0042`), beside the
  derived `status` and the reported `worker_state`. Three questions, three
  answers, and all three can be true at once: alive / taking work / *should* it
  be taking work. **A drained box reporting `ready` is not a contradiction** —
  it is a healthy machine held back, which is what a drain creates. NULL reads
  as `active`; nothing is backfilled.
- **Intent is NOT withdrawn when the row goes stale**, unlike `worker_state`
  (PULL‑11e). A reported state is something the worker can no longer stand behind;
  intent is a standing instruction that does not decay. Withdrawing it would let
  a host return to rotation by going offline and coming back.
- **A drained worker keeps polling and is answered 204.** It therefore keeps
  being *seen* — the operator watches a live box taking nothing instead of one
  gone stale, which is the gap #58 opened. 204 is a meaning the wire already
  has, so a third-party worker is drainable with no change.
- **Draining leaves a held job running.** It says "start nothing new"; stopping
  work in flight is cancel (SCHED‑8). Releasing a claim without spending an
  attempt is #61, and this is the reason that issue matters.
- **`retired` is not an `admin_state`.** A retire revokes the token and is
  irreversible; the two differ in kind, and a shared vocabulary would invite a
  console to offer them as peers.
- **The drained check lives in BOTH `executor-can-run?` and `worker-claim!`'s
  short-circuit — do not "simplify" either away.** The predicate is
  authoritative, because it is what keeps FLEET‑2's `unclaimable` honest; the
  short-circuit is the same answer without scanning the queue, which keeps a
  drained fleet's polling free. Both carry a comment saying so.
- **The card replaced Compute rather than joining it.** The old table showed
  name, model and endpoint — a pull worker has no endpoint, so every worker drew
  an empty cell, and it displayed none of `status`, `worker_state` or
  `last_seen_at`, which the API already answered.
- **The worker token is parked in `S.wkToken` and shown until dismissed**, with
  the `telemachus-worker` command line beside it. A toast scrolls away and there
  is no second chance; the copy says so rather than implying a recovery that
  does not exist. The retire confirmation names draining as the reversible
  alternative, because the destructive button was the only one for so long.
- 42 new `ui.*` strings, hand-translated into `ja` in the same commit.
- **A config-file push executor must still appear on the card.** The fleet read
  lists DB rows only — what a drain or a retire can act on — so building the
  table from it alone made every `executors.json` entry vanish from the console.
  They are merged back in from `GET /api/executors` (`source: "config"`) and
  shown with no actions, since the file owns them. **The screenshot tour is what
  caught this**: `run-tour.mjs` asserts `gpu-sim` is visible, and it waited on
  the `Compute` heading, so replacing that card broke the tour in CI while
  `validate.sh` passed locally. A console change that renames or removes a card
  means grepping `test/e2e/*.mjs` and updating the shot's caption, the manifest,
  `captions.ja.json`'s hash and the README regions (`README_ONLY=1`).

```sh
raco test test/fleet-tests.rkt   # reversibility, liveness, the closed vocabulary, both audits
bash test/pull-smoke.sh          # section 8, 10 assertions over HTTP
bash test/e2e/validate.sh        # the card renders under the console CSP
```

## The queue, job by job (FLEET‑4, issue #70)

Built 15 Oct 2026. `GET /api/admin/queue`, `instance:manage`, plus the console's
**Queue** card (`#qcard`, beside `#wkcard`). The last of #70.

- **`waiting` and `runnable` are two answers and must never merge.** `waiting`
  is the platform holding admissible work behind a cap or budget — it clears on
  its own, and QUOTA‑3 says so on the job too. `runnable: false` means no live
  worker can run it at all, and only an operator clears that. One field would
  make a quota look like missing hardware.
- `waiting` comes from **`team-hold`, memoized per team** — the seam
  `GET /api/jobs` asks. It is a property of the team, so a cross-team listing
  asks once per team, not once per row. Absent when nothing holds the job.
- **`runnable` appears only on a queued REMOTE row.** No worker claims an
  in-process kind, and a running row has already been answered.
- **No `payload`, no `result`.** This read crosses every team and org on the
  instance; a queue is managed by kind, age, team and holder. The team-scoped
  `GET /api/jobs/:id` still carries them. An operator permission is not a reason
  to widen a payload.
- **`order` is reported, not assumed.** `status=queued` gives the claim's own
  `priority DESC, created ASC`, so row 1 really is next; anything else is
  newest-first. A list that looked like drain order while mixing in finished
  jobs would mislead about what runs next. `COALESCE(created_epoch, 0)` — a
  pre‑0041 row has none, and the dialects sort NULLs opposite ways under ASC.
- **Read-only.** `cancel-job!` is team-scoped and its rule is team-tier
  (SCHED‑8); an operator cancelling another company's job is its own decision.
- The kind dropdown is built from the fleet read, not from the current page — a
  filter assembled from the page would vanish the moment it was used.
- **Give a console card an `id` before asserting on it.** A `.card` locator with
  `hasText: 'Queue'` matched the WORKERS card, whose summary reads "queued for
  workers". Every other asserted card on this tab is found by id.
- **A test that sets process-global state restores it in a `dynamic-wind`.**
  `set-cap-for!` was overridden to prove the hold reason with the restore after
  the assertion; a failing check raises, so the restore never ran and a cap of 0
  leaked into every later test in the file, failing an unrelated one.

```sh
raco test test/fleet-tests.rkt   # drain order, the two answers, the filters, paging
bash test/pull-smoke.sh          # section 7b, 7 assertions over HTTP
```

## A command palette, and the first keyboard route in (PAL‑1…8, issue #182)

Built 29 Oct 2026. `static/console/16-palette.js`. Cmd/Ctrl+K opens a palette
over the current view; `?` lists what is bound. No migration, no route, no
permission.

```sh
raco test test/console-tests.rkt   # 28 cases; five new, structure and ORDER
bash test/e2e/validate.sh          # §3d — real key events, 11 assertions
```

- **IT HOOKS THE ONE DELEGATED LISTENER, BEFORE THE ELEMENT LOOKUP** (PAL‑1).
  A second document listener is where #27's handler-leak and double-fire risks
  would start over, and a global shortcut is not about an element, so the
  element-scoped dispatch cannot carry it. The test asserts the ORDER of the
  two calls in `01-base.js`, not merely that both appear.
- **THE ASYMMETRY IS DELIBERATE** (PAL‑3): `Cmd/Ctrl+K` works everywhere
  including inside a text field, because a held modifier is unambiguous; a bare
  `?` fires only when focus is NOT in a field, or it eats a question mark —
  the one way a help shortcut leaves a console worse than it was. The gate types
  `a ? in a note` and asserts both halves: the overlay stayed shut and the
  character arrived. (`isComposing`, #174, is the neighbouring lesson.)
- **`Esc` FALLS THROUGH when nothing of the palette's is open** (PAL‑4), because
  Esc already leaves the editor's focus mode (ED‑6). Taking it unconditionally
  would break that.
- **`visibleTabs()` WAS EXTRACTED FOR THIS, and the drift would have been the
  palette's** (PAL‑5). `appShell` built the tab list inline; a second copy would
  eventually offer a tab a feature switch had turned off or a permission did not
  allow, and the wrong one would be the palette's, because the shell's is the
  one somebody looks at. The test asserts the list is spelled exactly ONCE in
  the whole console.
- **The records' authorization is somebody else's** (PAL‑6): `GET /api/search`
  already filters per row with `can?`, so the palette cannot offer a record its
  user may not read by construction rather than by a check here. The search is
  sequence-counted, `renderTab()`'s rule.
- **Every action in the map is a function that already exists** (PAL‑7) — an
  entry that merely looks plausible is a button that 404s — and the map is a
  handful per tab, because a palette that lists everything is a menu.
- **THE OVERLAYS LIVE IN THE STATIC SHELL** (PAL‑8), so a tab re-render cannot
  take the palette down mid-interaction. The cost is the documented one: **the
  shell is cached at startup, so a live box needs a RESTART** to pick this up,
  where the console's own `*.js` is read per request and does not.

## One editor, two surfaces (ED‑1…10, issue #180)

Built 29 Oct 2026. `static/console/15-editor.js`; Notes and Documents share it.
**No migration, no new route, no new permission and no new write path** — every
endpoint it uses has existed as long as the route table.

```sh
raco test test/console-tests.rkt   # 23 cases; six new, structure only
bash test/e2e/validate.sh          # §3c — the sanitiser, on the real page
```

- **ONE component, and the issue's own words are the argument** (ED‑1): "three
  bare textareas becoming three different editors is the outcome to avoid." The
  funnel's template editor stays OUT deliberately — its content is HTML, not
  Markdown, and it already has a live preview of its own, so folding it in means
  one component serving two languages and two previews.
- **THE CONSOLE COULD NOT EDIT A NOTE, AND NEVER HAD BEEN ABLE TO** (ED‑2). The
  body was an `<input>` — not even a textarea — and both Notes and Documents
  could be created and deleted and never changed, while `PUT /api/notes/:id` and
  `PUT /api/documents/:id` have existed as long as `routes.rkt`. **#113's shape
  on the console's side.** The e2e gate had been editing a document over the API
  directly since the blob-write fix, which is exactly how the gap stayed
  invisible: the write path was proven and the way to reach it was not.
- **WHAT MAKES THE PREVIEW SAFE IS THE ORDER, NOT A SANITISER** (ED‑4). Escape
  first; the block and inline rules then run over escaped text and emit a closed
  set of tags, so nothing from the source is ever passed through as markup. The
  tell is that the blockquote rule matches `&gt;` rather than `>`. `script-src
  'self'` is the backstop and explicitly NOT the defence — a preview relying on
  it would be one policy change from a stored XSS.
- **AND IT IS TESTED AT RUNTIME, because a source assertion cannot establish
  it.** A Markdown renderer is effectively a sanitiser and "does it escape" is a
  question about what it COMPUTES, so `demo-validate.mjs` §3c calls the real
  function on the real page with an `<img onerror>`, a `<script>`,
  `[click](javascript:…)`, its entity-encoded variant and a fenced block whose
  asterisks must stay literal. `console-tests.rkt` pins only the structure.
- **LINE NUMBERS TURN SOFT WRAP OFF — a correctness tie, not a preference**
  (ED‑6). A wrapped logical line takes several visual rows, so a gutter of
  logical numbers stops aligning the moment one wraps, and a subtly wrong gutter
  is worse than none. With wrap off the textarea is auto-sized to its line
  count, so there is **no internal scroll to synchronise** — as well, because a
  `scroll` event does not bubble and the delegated dispatcher could not have
  carried one.
- **The four view preferences are stored; the TEXT is not** (ED‑7). `preview`,
  `wrap`, `mono`, `nums` go in `localStorage` with every access wrapped (the
  accessor throws in a private window); the text lives in `S` so a render pass
  does not lose it — `paintAuth()`'s rule. `edRead` prefers the DOM and falls
  back to `S`, which covers a programmatic set and `preview: only`, where the
  textarea is `display:none` but still holds the text.
- **The textarea KEEPS the id the field it replaced had** (ED‑8): `#nb` and
  `#dc` are filled by `demo-validate.mjs`, the screenshot tour and the funnel
  harness. Renaming to tidy would break three harnesses for nothing.
- **"Save to the repository" needed no code** (ED‑10). A text document IS a
  repository object since `0022-fold-documents`, so the issue's "one `repo-put!`
  away" is zero away — it is `POST /api/documents`.
- **Export is a Blob and an `a[download]`, and the CSP question is answered in
  the browser** (ED‑9), not argued: `default-src 'self'` governs the page, the
  gate fails on any console error, and it also asserts a download event really
  fired. That is how every other CSP claim in this console was established.
- **The screenshots are NOT refreshed by this slice.** The Notes caption
  describes visibility and RBAC rather than the body field, so it is still
  accurate and only the image is dated; refreshing needs a live model and
  regenerates both READMEs' tour regions, and re-stamping a `captions.ja.json`
  hash for text that did not change is churn with no reader.

## Is this instance healthy? one screen (HEALTH‑1…8, issue #179)

Built 29 Oct 2026. Five facts on `GET /api/admin/status` plus a **Health** tab.
No migration, no new route, no new permission.

```sh
raco test test/console-tests.rkt   # 17 cases; the four new ones are source assertions
bash test/server-smoke.sh          # the status block, 6 more assertions
bash test/e2e/validate.sh          # §7b — the one check that it RENDERS
```

- **IT COMPOSES THE WORKERS AND QUEUE CARDS** (HEALTH‑1). The issue asks for a
  fleet section and a queue section and both already existed on Admin; drawing
  those figures again is two renderings of one answer — `executor-can-run?`'s
  drift, LIVE‑IN's shape. `healthView` calls `workersCard`/`queueCard` with the
  same two responses, and the test asserts both halves: that it calls them, and
  that `14-health.js` contains none of `unclaimable`, `held_by_paused`,
  `oldest_queued_seconds` or `leases_expired` itself.
- **`instance:read`, NOT `S.me.is_operator`** (HEALTH‑2) — #124 made that
  permission exist so a monitoring credential need not also be able to reset a
  password, and a dashboard is the case that justified it. Gating on the
  operator flag, the way Admin is gated, would have left the narrower permission
  useless for the one screen it is for.
- **NOTHING POLLS, and that is a security answer** (HEALTH‑3, QVIZ‑6 one slice
  early). #38's idle clock counts from the last REQUEST and the console polls
  nothing but a live workflow run, so a screen refreshing itself every ten
  seconds would hold a session open for as long as the tab was left up — an idle
  timeout disabled by something that looks like polish.
- **NO PROBE RESULT, which is the field a dashboard obviously wants**
  (HEALTH‑5). `blob-store-probe` writes, reads back and deletes a blob, so a
  field here is a PUT/GET/DELETE against somebody's bucket per refresh — on a
  route that is `instance:read` and must not write. The existing signal is
  stronger: **startup refuses to serve on a failed probe, so an instance that is
  ANSWERING has already proven its store once.** Asserting that from this module
  would be a statement about main.rkt made elsewhere (#119's shape), so the console
  says it in prose. What it cannot tell you is whether the store has gone away
  SINCE boot, and that is stated rather than implied. The smoke `refute`s the
  field, so it cannot quietly appear.
- **The pending migrations are NAMED, not counted** (HEALTH‑4): migration runs
  at boot, so a pending one means one FAILED and the id is the only actionable
  part. A plugin's `x.` ids are included here — unlike `schema-problem`, which
  must ignore them to decide whether to boot, this is a report.
- **The server's own drain LATCH is not reported.** It lives at most
  `TMACH_DRAIN_SECONDS` and the process exits straight after, so the field would
  be blank in every reading anybody takes. The knob — how long a stop takes — is
  what an operator about to restart wants; a HOST's drain is FLEET‑3's and is on
  the Workers card.
- **The budgets are the caller's OWN team's** (HEALTH‑7) and the card says so:
  `/api/usage` is team-scoped and there is no instance-wide roll-up. The
  instance-wide version of "what is being held" is the queue's own `waiting`,
  two cards below.
- **THE BOOT CALL MOVED TO `99-boot.js`, for a bug that had not happened yet**
  (HEALTH‑8). `render()` was the last line of `13-kg.js` and worked only because
  it is async and yields at its first `await`, letting the remaining `<script>`
  tags parse before it reached `renderTab()`'s dispatch table. A view added in a
  file that sorts AFTER the booting one is undefined at that moment — a
  `ReferenceError` at load that only a browser sees. #179 added the first such
  file. The test pins that exactly one file calls `render()` at top level and
  that it sorts last.
- **`all-migrations` IS A LIST, NOT A THUNK.** `(all-migrations)` is "not a
  procedure" at request time, not at compile time. #123 is what made it one
  read: the 500 carries a request id and the message is on stderr beside it.
- **`sync-locale ja` REWROTE THE WHOLE CATALOG — 862 insertions, 750 deletions
  — for 28 new strings.** `ja.json` is NOT in `en.json`'s order (this file said
  they were key-for-key aligned; that is stale), so the tool's base-order write
  renumbers everything. Append the new entries TEXTUALLY instead: 112 added
  lines, nothing else touched. And `git checkout`ing the catalog to undo that
  churn also reverts any hand edit made earlier in the same session — the
  re-stamped `doc.route.*` hash had to be applied twice.

## The security sweep, first pass (SEC‑1…5, issue #186)

Started 30 Oct 2026, after the performance sweep as #186 itself orders. **Two
defects fixed, three surfaces audited and recorded.** #186 stays open: this is
one pass over five candidate areas, not the whole thing.

```sh
DATABASE_URL="" raco test test/error-response-tests.rkt   # the SSE rule, in CI's own condition
raco test test/saas-tests.rkt                             # the activation token's storage
```

- **SEC‑1 — #123 CLOSED THE 500-BODY LEAK AND THE STREAMING PATH KEPT IT.**
  `sse-response` emitted `(exn-message e)` verbatim, to the client, for every
  failure. #83 r4 sealed four stored `error` columns because this platform's own
  code quotes what it choked on — the strict renderer names the missing
  placeholder, DWF‑5's extraction names the path AND the value, the KG extractor
  quotes the snippet it refused — and that reasoning applies unchanged to an SSE
  event. **By then the 200 and its headers have gone**, so there is no status
  code left to carry the distinction a non-streaming refusal gets, which is why
  the rule has to be in the event's shape. `sse-error-event` mirrors `handle`'s
  classification, including its ORDER (`exn:fail:user` is a subtype and the
  first matching clause wins — PULL‑14, met in a second file): a deliberate
  refusal keeps its message, everything else is `{error: "internal error",
  request_id}` with the message on stderr.
- **SEC‑2 — TWO MORE REQUEST-SCOPED FACTS DID NOT CROSS THE SSE BOUNDARY.**
  #187 found three readers of `current-request-principal` running outside the
  handler's extent and carried the principal. `current-request-id` and
  `current-localizer` were not carried, so a stream's diagnostic could not be
  joined to the answer the caller got, and a refusal inside a stream was in the
  instance default's language. Captured as VALUES while the extent still holds,
  never re-read — #187's rule: where a value can be passed, pass it. **The
  enumeration is worth keeping**: there are seven request-scoped parameters
  (`current-plugin`, `current-job`, `current-read-context`,
  `current-utility-executor`, `current-egress-document`, `current-request-id`,
  `current-request-principal`), and the egress document's context is a THUNK over
  the principal, so carrying the principal fixes it transitively.
- **SEC‑3 — ONE CREDENTIAL FAMILY KEPT THE PRE-#13 HASHING SCHEME, and its own
  comment said so.** `activation_tokens.token_hash` was bare SHA‑1 over a
  **compiled-in** salt (`"prototype pepper; swap with the KDF seam"`), in a
  clean-MIT tree published on GitHub, while #13 moved `api_tokens` to a peppered
  HMAC‑SHA‑256. Two token-hashing rules, and the weaker one was the one nobody
  looked at. `hash-token` is the only rule now, with #13's legacy dual-read and
  rewrite-on-use so an unclaimed link in somebody's inbox survives the upgrade.
  **THE CLAIM IS NARROW AND SAYING SO IS THE POINT**: `random-token` is 24 bytes
  of `crypto-random-bytes`, so guessing one over the network was never feasible
  and neither was recovering one from a leaked hash, whatever the digest. What
  the pepper buys is that **rotating `TMACH_TOKEN_PEPPER` retires every
  outstanding activation link**, which a compiled-in salt cannot do. Defence in
  depth and a one-home rule, not a hole that was being walked through.
- **SEC‑4 — THE WORKER WARRANT HOLDS, AND IT IS BROADER THAN IT READS.**
  `worker-document`'s rule is `holder-check` first, then the object id must
  appear in **that job's own payload**, then the read happens as the job's user
  so `can?` decides. Adversarially: a member may set a payload via
  `POST /api/jobs`, so a worker can be handed ids — but the read is still the
  enqueuer's own, so there is no escalation, and `holder-check` first means a
  stranger learns nothing. Two observations recorded rather than changed:
  `jsexpr-strings` walks EVERY string in the payload, so an id merely MENTIONED
  in a free-text field (a prompt somebody pasted) is a warrant — deliberate
  ("the payload's shape is the kind's business") and wider than "the inputs this
  kind declares"; and `#:version` is unconstrained, so a worker may read a
  SUPERSEDED version of a document whose id is in the payload, which the job's
  user can also read through the ordinary API.
- **SEC‑5 — `bxSan` IS A BLOCKLIST WHERE `theme-problem` IS AN ALLOWLIST.** The
  console's theme is validated SERVER-side, token by token, against narrow
  patterns, with WCAG contrast enforced. The beta funnel's theme goes through
  `bxSan`, which strips `; " { } < >` from a value interpolated into a `style`
  attribute. No breakout found — without `;` no new declaration, without `"` no
  attribute close, `expression()` is dead and a `javascript:` url does not
  execute — and the exfiltration case (a remote `url()`) is blocked by
  `img-src 'self' data: blob:`, which EVERY response carries including the
  baseline. What is left is defacement by an unterminated `/*`, by an operator,
  on their own funnel. **The fix is to give the funnel the console's validator —
  one rule, two askers — and it is its own slice, because it would start refusing
  themes that work today.**
- **Rate limits, surveyed:** 23 public routes. `/api/login` is throttled per
  account and per address (#116–#118); `/api/beta/signup` has the funnel's own
  anti-abuse; `/api/bootstrap` is loopback-or-secret (#40/#41) and
  first-run-only. **`/api/activate` has no throttle**, which is defence in depth
  only at 192 bits of token — recorded, not built. **`GET /api/i18n/catalog` is
  an unauthenticated amplification** (a tiny request for a whole catalog) and is
  uncapped; it must stay public, because the sign-in screen picks its language
  before anyone has a token, so a cap there is a real decision rather than an
  oversight.
- **`provision!` ANSWERS FOUR VALUES**, so `(void (provision! …))` is an arity
  error and not a discard — the fifth appearance of that shape in these notes.

### What this pass did NOT reach

`style-src 'unsafe-inline'` and the style attributes behind it (SEC‑11 measured
and declined it); the `/derive` half of the worker surface (SEC‑9 — it had a real
defect); a systematic sweep of every refusal that names what it choked on (SEC‑1
was found by enumerating parameters, not refusals — the second pass did that
class); and the threat model per surface that #186 asks for as the method rather
than the finding (the third pass is that).

## The security sweep, second pass: the refusals (SEC‑6…8, issue #186)

The first pass named this as the richest lead left and it was: **#186's fourth
bullet, swept by enumerating every refusal in the tree that interpolates a value
— 442 sites, 46 of them formatting something in.** Four defects fixed, two of the
project's own standing examples corrected, and the rest recorded.

```sh
raco test test/dbkit-tests.rkt test/flow-tests.rkt \
          test/doc-pipeline-tests.rkt test/requestlog-tests.rkt   # 57 cases, four controls
DATABASE_URL="postgres://…" raco test …                            # the same five files, both dialects
```

- **THE METHOD FINDING, AND IT IS WHY THIS PASS EARNED ITS PLACE: #123 AND SEC‑1
  BOTH MOVED THE MESSAGE RATHER THAN REMOVING THE VALUE.** #123 stopped
  `(exn-message e)` reaching a 500 body and sent it to **stderr** instead; SEC‑1
  did the same for an SSE event. Both are right and neither touches the string,
  so every refusal that quotes what it choked on still quotes it — into a sealed
  `error` column and into the container log, which #83 r4 names as *the copy most
  likely to be read by a person*. **Only the raise site can remove the value**,
  and that is what this pass does.
- **AND IT CORRECTED THE EXAMPLES THE SEALING WAS JUSTIFIED WITH.**
  `domain/tools/jsonschema.rkt` quotes **no value anywhere** — all thirteen of its
  problem strings name a path, a constraint and a TYPE — so
  `got string "444-55-6666"`, which `server/errors.rkt`'s header gave as DWF‑5's
  own message, is one the validator cannot produce. The knowledge-graph extractor
  does not quote its refused snippet either; it names the entity. Of the three
  examples that header offered, one was true (the renderer's placeholder, which is
  the caller's own template). **The real leaks were elsewhere**, which is the
  argument for sweeping by enumeration rather than by reputation — and the reason
  `jsonschema.rkt` is now the tree's one home for the type vocabulary a refusal
  may use, with `type-of` exported FOR its two new askers.
- **SEC‑6 — `redact-db-url` HAD THREE CALLERS THAT BYPASSED IT, AND ITS OWN HEADER
  IS THE RULE THEY BROKE**: "never print or error on the raw string". `sqlite-path`
  errored on the raw URL, and `telemachus-anchor`'s and `telemachus-help`'s
  "this database has not been migrated" message printed `DATABASE_URL=` in full to
  an operator's terminal. **`sqlite-path`'s is the sharpest, because the only URL
  that can REACH that refusal is a non-sqlite one** — i.e. exactly the
  `user:PASS@host` case — so of the places a DATABASE_URL is formatted into a
  message, the one that could only ever be handed a credential was the one that
  did not mask it. ENC‑23's shape (a rule stated in a header and bypassed by one
  path) and FEED‑6's. The test asserts the host and database SURVIVE: a redaction
  that dropped the string would pass the refutation and leave nobody able to see
  which URL was wrong.
- **SEC‑7 — `compare` IN `bind.rkt` PUT BOTH WHOLE OPERANDS IN ITS MESSAGE, AND
  `resolve-value` HAD JUST RESOLVED THEM OUT OF THE RUN'S BINDINGS.** So each one
  is a step's OUTPUT, which under the document pipeline is extracted document
  content — the class #83 r4 sealed four columns over, reaching
  `workflow_steps.error` and the log. The renderer had the same shape:
  `{{#each x}} needs an array, got ~a` formatted the whole bound value. **Both
  name the TYPE now and quote nothing**, and that is not a compromise: the author
  wrote the predicate and owns the data, so which type each side turned out to be
  is the whole of what they did not know. **A truncation is the tempting middle
  answer and is the worst one** — it still quotes content, and quotes it
  misleadingly. The test refutes even a PREFIX of the fixture's value.
- **SEC‑8 — THE MODEL, EMBEDDING AND TRANSCRIPTION SEAMS SPELLED ONE RULE THREE
  TIMES, UNBOUNDED.** Each formatted `(hash-ref resp 'error)` whole.
  `provider-detail` is the one home and it **keeps the detail** — unlike bind.rkt's
  operands, a provider's own `invalid_api_key` or `context length exceeded` is the
  single most useful thing an operator has for a backend that will not answer, and
  dropping it makes a misconfiguration opaque. What was never bounded is its
  LENGTH, and FEED‑6 records that many gateways echo the request back inside that
  field, credential and all. **The distinction from SEC‑7 is the point and is
  stated at the definition**: there the value was content the caller already held
  and the type was the information; here the text IS the answer, so a cap bounds
  the exposure without removing it. 400 characters, and it says it was cut — a
  sentence that merely stops is one a reader trusts.
- **The sweep is CLEAN on secrets**, which is worth recording as a result rather
  than an absence: no refusal anywhere interpolates a key, a token, a password or
  a sealed plaintext. The two places a credential is printed on purpose are
  `telemachus-anchor keygen` and SEED provisioning's activation token, each of
  which exists to show it once.

### Recorded, not changed

- **`domain/mcp/client.rkt` is `provider-detail`'s fourth asker** and is outside
  the model seam, so it still formats a remote server's `error.message` whole. One
  home across two subsystems needs a shared place to live (`fetch.rkt`, beside
  `safe-url`, is the candidate) and that is a refactor, not a security fix.
- **`domain/feeds/poll.rkt:330`** passes a field-validation refusal about a THIRD
  PARTY's item value straight to the caller. The operator configured that feed and
  the items land in their own repository, so this is their own data arriving — the
  weakest member of the class.
- **Repository KEYS are quoted in several `doc_*` refusals** ("cannot read ~a as
  ~a"), and a key routinely carries a name. AUD‑2 keeps the key out of the READ
  LOG because that record has a different reader; a refusal answers the caller
  about a document they just asked for by id, so these stay.
- **`config.rkt`'s `call-with-app-db` calls `sqlite-path` unguarded** and has no
  caller in the tree. With SEC‑6 the credential no longer leaks, but on a
  PostgreSQL instance it still refuses with a message about sqlite URLs rather than
  about the dialect. #110 r4's rule says an unconsumed export in the app tree
  should be narrowed; that is an export slice's call, not a security pass's.
- **Still not reached from the first pass's list**: `style-src 'unsafe-inline'` and
  the ~250 style attributes; the `/derive` half of the worker surface; and the
  per-surface threat model #186 asks for as the METHOD. Two passes have now each
  been one enumeration — parameters, then refusals — and that is what a threat
  model would have told us to do in a planned order.

## The security sweep, third pass: the METHOD (SEC‑9…13, issue #186)

`docs/design/threat-model.md` — ten surfaces, each with what is enforced, what is
NOT, and when to re-read it — plus `test/threat-model-tests.rkt`, which fails
when a surface grows. One defect fixed, one item re-priced and declined with
numbers.

```sh
raco test test/threat-model-tests.rkt   # 4 cases, four controls, all biting
raco test test/pull-tests.rkt           # 37 cases; SEC-9's two are controlled
raco test test/requestlog-tests.rkt test/mcp-tests.rkt   # SEC-12, three controls
bash test/server-smoke.sh               # the "redeem:" block LAST — it exhausts the allowance
```

- **THE ARGUMENT FOR A METHOD IS A MEASUREMENT, NOT A PREFERENCE.** The public
  surface grew from **23 routes to 25** between the first pass and this one, and
  **the two new ones are in the exact class the first pass flagged and left
  open** — a public endpoint redeeming a mailed token with no throttle
  (`POST /api/password-reset/confirm`, beside the recorded `POST /api/activate`).
  Nothing re-ran the survey, because nothing said when to. Two passes had each
  been one enumeration chosen from the previous one's leftovers.
- 🔑 **SEC‑9 — `/derive` WARRANTED THE READ AND BOUNDED NOTHING ABOUT THE WRITE.**
  PULL‑9 says "a worker token is not a key to the team's repository" and PULL‑13
  says "the derivation IS the warrant for the write" — and the warrant was only
  ever checked against the SOURCE, while `key` was whatever the worker said. So a
  worker holding a claim on ANY job of a team could name the key of ANY document
  that job's user may write and replace its current version. **Measured, not
  supposed**: the control answers `ok: #t, key: documents/contract.md, version:
  2, derived_from: <an unrelated levee scan>`, and the derivation row then says
  the new version came from that scan, which "Processed by" renders. An existing
  object at the key must now already derive from THIS source.
  **AND THE SEVERITY IS BOUNDED, BY THE SAME CONTROL.** `repo-put!` has always
  checked an overwrite against the PRIOR resource, so a document the job's user
  may NOT write was never reachable — the second case comes back `forbidden:
  files:write` with the check removed. No privilege escalation beyond the job's
  user; what was broken is the module's own contract. An unreadable clash
  collapses into the SAME refusal, so the key is not an existence oracle.
  The wider bound (`key` must sit under the source's key, which every in-tree
  deriver does) was **declined**: it would refuse a third-party worker's naming
  scheme to prevent untidiness rather than harm.
- **SEC‑10 — THE SURFACES THAT GROW BY ACCIDENT ARE PINNED WHOLE**, as LITERALS,
  never re-derived from `ROUTES` — a test that rebuilt the list would agree with
  any change whatsoever (`vocabulary-tests.rkt`'s rule). Both directions, naming
  what was added or removed, plus a check that the DOCUMENT still carries a
  section per pinned surface, or the lists are a pin with nothing behind them.
- **SEC‑11 — `style-src 'unsafe-inline'`: MEASURED AND DECLINED, and the first
  pass's own framing of it was wrong.** It listed "~250 style attributes"; there
  are **392, of which exactly FIVE interpolate anything** — a rounded number, a
  percentage, two CSS variable NAMES and the funnel's theme. CSP blocks the style
  ATTRIBUTE wholesale while `element.style.setProperty` is not blocked at all, so
  the work is moving 392 static attributes to classes.
  **What re-prices it is that CSS injection needs HTML injection first**, so the
  pass enumerated THAT: **1,499 interpolations across nineteen console files —
  373 through `esc()`, 550 a known-safe shape, and of the 576 left, the ones
  touching a server-supplied string are almost all inside `H(…)`**, which returns
  an INDEX and keeps the value in a closure. #27's delegated-handler change
  paying off exactly as its notes predicted. The three helpers that do put server
  data in markup are `esc`, `iv` (`value="${esc(…)}"`) and `mdRender`, which
  escapes FIRST (ED‑4). **No path to HTML injection was found**, so the CSP item
  is defence in depth on top of a control that holds — and the thing to re-run is
  the ENUMERATION, not the attribute count.
- **A CONTROL THAT TESTS THE WRONG PROPERTY IS NOT A CONTROL THAT DID NOT BITE,
  and the two look identical in a harness.** "The document is deleted outright"
  reported no bite because the patch changed its TITLE rather than removing the
  file; `file-exists?` bites immediately when the file really goes. Third
  appearance of this shape, after a patch that did not apply at all and a `sed`
  whose replacement contained `{}`.

- 🔑 **SEC‑12 — WRITING THE ONE HOME IS WHAT FOUND THE DEFECT, which is why it
  was not the cosmetic refactor SEC‑8 ranked it as.** SEC‑8 left
  `domain/mcp/client.rkt` recorded as `provider-detail`'s fourth asker, "a
  refactor rather than a security fix". Doing it turned up a FIFTH spelling and
  three that did not agree: `provider-detail` capped and did NOT strip control
  characters; `mail/transport.rkt`'s `clip` + `printable` capped AND stripped
  them; the MCP client did neither. **The mail pair was right, and its own
  comment said why** — "no forged log lines is a property every message wants" —
  which bites HARDEST on the model seam, because `provider-detail`'s output
  becomes an exception message and so reaches a sealed `error` column AND stderr,
  #83 r4's "copy most likely to be read by a person". **A provider that put a
  CRLF and a plausible line in its own `error` string was writing into this
  instance's container log.** Nothing had noticed because the three model seams
  were only ever compared with each other and the subsystem holding the answer
  was never in the comparison. `domain/net/remote-detail.rkt` is the one home,
  with the halves SEPARATE because they are two decisions — what is printable has
  no knob, how much to keep is a number with a different right answer per caller.
  **Control characters are REPLACED, not dropped**: a value whose length changes
  silently cannot be compared with what the far end claims it sent, and two
  different strings would compare equal. The FIELD PATH stays the protocol's
  business; the bound and the printability are not.
- **SEC‑13 — THE THROTTLE IS NOT ABOUT GUESSING THE TOKEN, and saying so is what
  makes it worth doing.** 24 bytes of `crypto-random-bytes` was never guessable,
  which is how the first pass priced `/api/activate` and why it left it. What is
  real is that an unauthenticated caller could make the instance do **unbounded
  peppered-HMAC and indexed-SELECT work** on a public route — `i18n/catalog`'s
  shape — and that a second route of the same class
  (`POST /api/password-reset/confirm`) arrived in between with nothing
  re-checking. **ONE limiter for both**, because the resource is one, and the
  smoke asserts it by showing activation already over the bound with no loop of
  its own, which only holds if the budget is shared. Keyed on the address,
  because the token is the only other identifier and is exactly what an attacker
  varies. **30 in fifteen minutes, generous on purpose, with the shared-NAT cost
  stated** — an onboarding day of twenty people behind one address must not be
  locked out — and the window self-clears, so unlike #116's lock there is no
  state only an operator can clear. The clause is FIRST in both handlers, or the
  cheap half stays free. `client-ip-of` moved to `server/kit.rkt` with three
  askers: "which address is calling" decides a peer gate, an audit entry and now
  a throttle, and two copies must never answer it differently.
- **THE SMOKE'S THROTTLE BLOCK GOES LAST AND THE BUDGET WAS COUNTED FIRST.** It
  exhausts the per-address allowance for fifteen minutes, so nothing after it can
  redeem — the rule the reset-request throttle already follows. The whole suite
  makes FIVE redemption calls, counted before the bound was chosen, which is why
  30 changes nothing earlier.

### What three passes have NOT reached, ranked

**TWO OF THE FOUR WERE CLOSED THE SAME DAY THEY WERE RANKED** (SEC‑12, SEC‑13),
and both had been recorded earlier as "a refactor" and "defence in depth" — true
descriptions, both wrong about the size of what was behind them. That is the
argument for ranking leftovers in a document rather than leaving them at the end
of an issue comment. What is left: the **`GET /api/i18n/catalog` cap**, which is
a decision about a public read the sign-in screen depends on and so is the
owner's; and **re-running the console interpolation enumeration** whenever a
renderer is added, which is what keeps SEC‑11's answer about `style-src` true
rather than merely recorded.

## The measured performance sweep (PERF‑1…6, issue #185)

Built 30 Oct 2026. `test/bench-platform.rkt` (server-side) and
`test/e2e/bench-handlers.mjs` (browser) are the harnesses; **two fixes landed,
each with a before and after**, which is #185's own method. No migration, no
route, no permission.

```sh
racket test/bench-platform.rkt --scale 20000            # SQLite, everything
DATABASE_URL="postgres://…" racket test/bench-platform.rkt --scale 20000
racket test/bench-platform.rkt --only claim --scale 20000
cd test/e2e && BASE_URL=… node bench-handlers.mjs        # needs a FRESH server (it bootstraps)
```

**Neither harness asserts, deliberately.** A threshold here is a performance test
that fails on a loaded CI runner and teaches everybody to re-run it, which is
worse than no check. The numbers live in the issue and a regression is caught by
re-running against them.

- **PERF‑1 — A POLL THAT FINDS NOTHING COST 60 ms AND THE FIX WAS A MEMO
  `job-waiting`'s OWN COMMENT ALREADY PRESCRIBED.** `worker-claim!`'s window is
  `LIMIT 64` and the comment says the limit bounds the scan rather than the
  answer — true of the SQL and **false of the `for/or` after it**, which asked
  `team-hold` once per CANDIDATE: a `COUNT(*)` over the team's jobs plus a quota
  check, each time. Under the cap candidate 1 wins and the loop stops, so the
  cost was invisible; **at** the cap every candidate is rejected and one poll runs
  64 of each to return nothing. The default cap is 2, so that is the ordinary
  state of a busy team, not an edge. Measured on a 20,000-row queue, SQLite:
  **2.3 ms under the cap, 60.4 ms at it, and 1,888 ms for one round of thirty
  workers** through the single claim semaphore. After `make-hold-cache`:
  **2.4 ms and 70.6 ms** — at-cap now costs the same as under-cap, which is the
  right shape, because the hold is one question either way.
  `job-waiting` has said why since QUOTA‑3 ("the answer is a property of the
  team, not of the job"), `fleet.rkt` built its own copy, and the claim path was
  the one caller doing it per row in the hottest path there is. The memo lives in
  `scheduler.rkt` beside `team-hold`, with three askers.
  **It is created per pass and thrown away, never a cache with a lifetime**: a
  hold that outlived its request would report a budget as exhausted after the
  window reset.
  A CONCURRENCY hold now reaches `on-hold` where only a quota one did;
  `note-deferred!` returns early unless the reason is `"quota"`, so nothing new
  is written — but it is a seam widening and a test double will see the call.
- **PERF‑2 — THE HANDLER TABLE'S OWN ESTIMATE WAS WRONG BY FIFTY TIMES, AND
  #184's AUTO-REFRESH IS WHAT MADE IT REACHABLE.** `01-base.js` said "a render
  pass adds a few dozen… a long session accumulates a few thousand — tens of
  kilobytes". Right for navigation on an empty box and wrong twice over: these
  cards grow with ROWS (measured per pass: Health is `6 + 2·executors +
  1·queue-rows`, Admin 19 more — 6/pass empty, **45/pass** with six workers and a
  full queue page), and the auto-refresh turns a navigation cost into a timer.
  At 15 s with a 30-worker fleet that is ~91 a pass, 21,800 an hour, **~175,000
  over a shift**, each closing over its row. Measured: **120 Admin passes
  retained 14,963 closures before, 128 after.**
- **PERF‑3 — THE SWEEP IS RANGE-BRACKETED AND THE OVERLAYS OPT OUT BY NAME.**
  `H()` is also called BETWEEN passes — the palette and the help overlay write
  their markup when they OPEN, `jobTrail`/`kgOpen`/`repoOpenDetail` on a click —
  and those elements are on screen while no pass is running. `hPassStart()` /
  `hPassEnd()` bracket a pass and only entries inside a bracket are freed, two
  passes later; `Hk()` is the shell-resident overlays' registration and is never
  swept. **A swept entry is a HOLE, never a splice**: the index IS an element's
  identity, sitting in a `data-h-click` attribute, so compacting would re-point
  every attribute on screen — and a hole reaches the dispatcher's existing
  `typeof fn !== 'function'` guard, which is what a bad index has always done.
  What is NOT reclaimed, stated: the array's LENGTH. ~175,000 empty slots over
  that shift, about a megabyte, against tens of megabytes of closures.
- **THE BRACKET MUST CLOSE WHEN THE PASS FINISHES PAINTING, AND MY FIRST VERSION
  CLOSED IT AT THE NEXT PASS'S START** — so "between passes" fell INSIDE the
  previous range and the palette's own input was swept two passes after it
  opened. **The e2e assertion caught it on its first run**, which is the whole
  reason §3f exists: without a case that leaves an overlay open while passes run
  behind it, the sweep could take the Send button out from under somebody typing
  and nothing would fail. Both brackets close in a `finally`, because both render
  functions return early.
- **AND SPLITTING `render()` INTO A WRAPPER HID AN EXISTING TEST.**
  `console-tests` asserts that `render` itself contains `await renderTab()` (the
  #210 CI-only race), and hoisting the body into `_render` moved that out of the
  function the test names — it failed, correctly. The body is wrapped in place.
  Do not weaken a test to suit a refactor.
- **PERF‑4 — THE METRIC I CHOSE FIRST COULD NOT SEE THE FIX.** The harness
  measured `HANDLERS.length`, which by design never shrinks, so the first run
  after the sweep reported figures identical to the before. It reports `length`
  AND `live` now. A measurement that cannot distinguish the two states of the
  thing it is measuring is not a measurement.
- **PERF‑5 — SEARCH: USABLE TO ~20k DOCUMENTS, AND A KEY SEARCH CANNOT USE ITS
  INDEX.** 1 KB of text per document, a tenth of them private so the per-row
  `can?` does work. SQLite: 0.4 ms at 100, 1.1 at 1,000, **19.9 at 20,000**.
  PostgreSQL is ~5× slower throughout: 1.2 / 4.9 / **105.5**. Linear, so ~100 ms
  and ~500 ms at 100,000 — which is #185's "where it stops being usable",
  answered. **And "by key" is as slow as the content search** (26.8 ms SQLite,
  117.1 ms Postgres at 20,000) because `search-all` matches `o.key LIKE '%q%'`
  with a LEADING wildcard, so `idx_repo_objects_key` cannot serve it. Named, not
  fixed: prefix-matching a query with no wildcard is a behaviour decision, not
  something to slip into a measurement slice.
- **PERF‑6 — THE QUEUE AND FLEET READS ARE FINE AND THE BOUNDS ARE WHY.**
  At a 20,000-row queue, SQLite: `fleet-report` 15.2 ms, `queue-listing` 4.9,
  `queue-flow` 5.9, `queue-breakdown` 7.8; Postgres 19.0 / 7.5 / 6.3 / 4.5. The
  one superlinear shape is **the OFFSET scan** — the last page of 20,000 costs
  15.8 ms against 4.9 for the first — which is paging a lot to return little,
  CLS‑27's shape, and it is bounded by `QUEUE-PAGE-MAX` and nobody's hot path.
  Postgres pays ~8 ms for a round of 30 idle polls where SQLite pays 0.6: a local
  socket round trip per query, under 1% of a core at one poll a second, recorded
  rather than acted on.

## The sweep killed the tab bar (SWEEP‑1…3, reported from outside)

PERF‑2/‑3 bounded the delegated-handler table and **broke every tab button after
two clicks**. Reported from outside: "once I click on a few of the tabs (try
agents, then translate), none of the tabs stay responsive."

```sh
raco test test/console-tests.rkt   # 42 cases; the two new ones are controlled
bash test/e2e/validate.sh          # §3g — real CLICKS on the tab bar, five of them
```

- **THE SWEEP'S PREMISE IS FALSE FOR THE SHELL, AND THE SHELL IS THE BIGGEST
  THING ON SCREEN.** `01-base.js` says entries are freed "once two further
  passes have completed, so the DOM on screen and the two passes behind it are
  always live". True of a tab's markup, which `renderTab()` replaces wholesale
  every pass. False of `appShell()`: **`go()` calls only `renderTab()`**, so one
  shell paint stays on screen across every later tab change while its handlers
  sat inside `render()`'s bracket. After H_KEEP further passes the range was
  swept and the tab buttons, logout, ⌘K and Ask all went dead.
- **IT FAILS SILENTLY, WHICH IS WHY IT SURVIVED A FULL GREEN SUITE.** A swept
  slot is a hole, so a click reaches the dispatcher's `typeof fn !== 'function'`
  guard and returns: no error, no request, no console warning, and a page that
  looks perfectly healthy. The e2e gate fails on any console error and there was
  none to fail on.
- **AND THE COMMENT ABOVE THE DEFECT DESCRIBED IT.** `Hk()` exists for "an
  overlay that the shell keeps on screen while render passes run behind it", and
  the shell itself — the largest instance of that class — was not given it. The
  one risk the design wrote down is the one it then took.
- **`Hk()` WOULD STILL HAVE BEEN WRONG HERE.** The shell is REPAINTED on every
  `render()` (a language switch, a brand apply, a sign-in), so keeping each paint
  for ever leaks a set per render with nothing freeing the shell it replaced.
  `hShell()` is a SINGLE SLOT: the shell on screen is kept, the shell it replaces
  is freed in the same breath, bounded at one shell's worth. The ranges cannot
  overlap, because the new indices are all above the old range's end.
- **THE BRACKETS NEST AND WERE NOT DEPTH-COUNTED** (SWEEP‑2). `render()` opens
  one and then awaits `renderTab()`, which opens its own — so the inner
  `hPassEnd()` closed the OUTER range and the outer `finally` became a no-op,
  leaving anything registered after `await renderTab()` outside every bracket.
  Nothing is registered there today, which is exactly why it needed fixing now
  rather than when something was.
- **§3f COULD NOT HAVE SEEN IT, AND THAT IS THE TESTING LESSON.** That case
  proves an OVERLAY survives passes behind it — the design's own stated risk —
  and nobody had asked whether the SHELL is swept, because the shell is not an
  overlay. A positive control written against the real page is what settled it:
  §3g clicks the tabs by **dispatching on the button**, never by calling `go()`,
  which would work fine against the broken version. The control reports
  `DEAD:chat,agent,translate,…` **before any click at all**, because the gate has
  already run many passes by then — so the live reach was wider than the report:
  any three render passes from any source, not specifically three tab clicks.
- **A `\\s` IN A PYTHON STRING IS AN `\s` IN THE FILE IT WRITES.** A quoted
  heredoc stops bash touching the text and does nothing about Python's own
  escapes, so every `#px"\\s*"` landed as `#px"\s*"` and the test file would not
  `read` at all. Use a raw string, or `[(]`-style character classes.

## A refresh is not a re-render (CARD‑1‑6, reported from outside)

"The queue on the admin page should stream in updates, not full page refresh …
its pagination should have a numbered pagination, not just left and right, and
shouldn't reload the entire page."

```sh
raco test test/console-tests.rkt   # 46 cases; three new blocks, controlled
bash test/e2e/validate.sh          # §3i — the pager's arithmetic, in the browser
```

- **`renderTab()` PAINTS A `…` PLACEHOLDER BEFORE IT AWAITS, so using it as a
  refresh blanks the screen.** That is right for a tab CHANGE and wrong for
  everything else, and three things were using it as a refresh: the queue's
  filter, its pager, and — **mine, from one slice earlier** — the 2-second jobs
  poll, which therefore flashed the whole tab on every tick. On Admin it is worse
  than a flash: that tab opens with EIGHT requests, so changing page re-read the
  metrics, the session policy, the executors, the fleet and the instance features
  to show twenty-five different rows of one table.
- **`cardSwap(id, build)` IS BRACKETED, AND THAT IS NOT OPTIONAL** (CARD‑2). The
  markup it paints registers handlers through `H()`, and a registration made
  outside a bracket is NEVER swept — so a card refreshing every 2.5s would
  accumulate closures for the life of the session, which is the leak #185
  bounded, reintroduced by the thing meant to be cheaper than a render. With the
  bracket the card's handlers live two further passes, by which time this card's
  DOM has been replaced by a later refresh or by a tab render.
- **THE ELEMENT IS LOOKED UP AGAIN AFTER THE AWAIT.** The tab may have changed
  under it, and writing into a card that is no longer on screen paints over
  whatever replaced it — `renderTab`'s own `renderSeq` lesson, one layer down.
- **THE PAGE SIZE HAS ONE HOME** (CARD‑4). `queueQuery` asks the server for
  `QPAGE` and the pager computes the page count from it; two literals would
  disagree the day one changed and the symptom is a pager offering a page the
  listing never fills — LIVE‑IN's shape. `const QPAGE` is declared ABOVE its
  first use: it does not hoist, and while nothing calls these during script
  evaluation, #110 r6 paid for that assumption once already.
- **FIRST AND LAST ARE ALWAYS REACHABLE AND THE ELLIPSIS IS NOT A BUTTON**
  (CARD‑5). A control whose destination a reader cannot predict is worse than
  none. A page number out of range is CLAMPED rather than refused: the only way
  to produce one is to type it, and the useful answer to "page 900 of 6" is page
  6.
- **THE PAGER'S EDGES ARE TESTED IN THE BROWSER, not by a source assertion**
  (§3i). The window, the two ellipses and the clamp are a pure function with
  interesting edges, so the gate CALLS the real one with fabricated totals —
  §3c's rule for the Markdown sanitiser: a question about what code COMPUTES
  cannot be answered by grepping it.
- **AND THE PROPERTY THE REPORT WAS ABOUT IS ASSERTED DIRECTLY**: `renderSeq`
  before and after a filter change. Controlled — put `renderTab()` back in
  `qSet` and the gate fails with `renderSeq 27 -> 28`.
- **A CONTROL WHOSE PATCH DID NOT APPLY IS NOT A CONTROL, for the second time in
  these notes.** `sed` refused the substitution (`bad flag in substitute
  command: '{'` — the replacement contained `{}`), printed its complaint, and
  the gate then passed against UNCHANGED code, which reads exactly like a control
  that did not bite. Patch with something that ASSERTS the old text was found.
- **TRUE STREAMING IS STILL NOT THIS, and the reason is the idle clock.** There
  is no event channel for job or queue state, and an SSE stream would be worse
  than a poll here rather than better: it holds a connection open by design,
  which is QVIZ‑6's objection in its strongest form. Both tickers therefore run
  only while there is live work — queued, running or canceling — and a settled
  queue schedules nothing, so an idle console really does go idle.

## Three usability reports (UX‑1‑4, reported from outside)

```sh
raco test test/console-tests.rkt   # 48 cases; the Hk scan now reads CODE
bash test/e2e/validate.sh          # §3k and §5b — nine assertions, all controlled
```

- **"WHEN YOU CLICK ON DETAILS IT SEEMS LIKE NOTHING HAPPENS"** (UX‑1), and it
  was true: `#rdetail` sits AFTER the object table, so on a repository of any
  size the panel is painted below the fold and the click produces no visible
  change at all. The work happened; the result was off screen.
  **A scroll rather than a modal**, for two reasons: the panel is not a dialog
  (it is a detail of the row you came from, read alongside the list, with its own
  Close), and a modal means an overlay — `Hk()`, a focus trap, and Esc ordered
  against the palette's and the help overlay's (#182/#183). It scrolls only when
  the panel is NOT already in view, because `repoOpenDetail` is re-called after a
  visibility change, a share and a revoke, and a jump on every checkbox is its
  own annoyance. `prefers-reduced-motion` is honoured: the point is to arrive.
- **AND PLAYWRIGHT'S `click()` SCROLLS ITS TARGET INTO VIEW FIRST, WHICH MADE THE
  FIRST TEST MEASURE PLAYWRIGHT.** The control passed with `repoRevealDetail()`
  REMOVED: the click's own auto-scroll brought the panel along with it. The test
  calls `repoOpenDetail(id)` directly now and the control fails by name
  (`681 of 320`). **A real person clicking Details half way down a long list does
  not get that favour** — which is the case the report is about.
- **THE VIEWPORT IS SHRUNK TO 320px FOR THAT TEST, and without it the assertion
  is vacuous.** The gate's repository holds ONE object, so at full height the
  whole page fits and the panel is in view whether anything scrolled or not. The
  comment claiming `window.scrollTo(0,0)` guarded against this was wrong —
  scrolling to the top does nothing when the page does not overflow. The guard
  that makes it mean something is an assertion that the panel **starts** below
  the fold.
- **AN EXPANDING PROMPT BAR** (UX‑2). Chat and Agent were `rows="3"` and fixed,
  in the one place in this console where people paste a lot of text. `growTA`
  measures `scrollHeight`, and that is **not** the editor's `edRows`, which
  counts newlines: ED‑6 turns soft wrap OFF so the line gutter stays aligned,
  which makes a line count exact there and wrong here, because a wrapped line
  occupies several visual rows no newline count can see. Two functions with
  different contracts are not `executor-can-run?`'s drift — that is two copies of
  ONE rule — and a shared implementation would have to be the wrong one for one
  of them.
- **IT IS CAPPED AT 14 ROWS, and the control shows why**: uncapped, 400 lines
  grow the bar to **9,018px** and push Send off the bottom of the screen, which
  is worse than a scrollbar. The control to keep is that the button you are
  reaching for stays reachable.
- **`growAll()` RUNS AFTER A RENDER**, because both prompts ship with example
  text and a grow-on-input handler never sees a prefilled value.
- **A DURATION FOR A JOB THAT HAS NOT FINISHED** (UX‑3). CARD‑3's version
  answered only for a settled job, so the column was blank for exactly the rows
  somebody is staring at. A running job's second end is NOW, and it is MARKED —
  "14s" and "14s so far" are different facts, and a reader who cannot tell them
  apart reads a stalled job as a fast one. A QUEUED job still gets nothing: it
  has no duration, and showing its age there would duplicate the `when` column
  while looking like a run time. The jobs card's live poll re-renders every 2s,
  so the figure ticks without a second timer.
- **A TEXT SCAN OVER THE CONSOLE READS ITS OWN COMMENTS — FOURTH APPEARANCE, AND
  IT IS FIXED IN ONE PLACE NOW** (UX‑4). `repoRevealDetail`'s header explains in
  prose why a modal would mean `Hk()`, and the sweep test reported `09-repo.js`
  as using `Hk(` outside the two overlay files. The fix is the SCAN, not the
  wording: `console-code` strips comment lines and both askers share it — the Hk
  test and ROUTE‑3's one-seam count, which had the same defect against the
  router's own header. Controlled: a real `Hk(` in code still fails by name, so
  the stripper is not a hole.

## Linkable URLs: the hash mirrors the view (ROUTE‑1‑8, issue #230)

`static/console/19-route.js`. **No route, no permission, no migration, no server
change at all** — which is the whole argument for a fragment.

```sh
raco test test/console-tests.rkt   # 48 cases; the one-seam rule is controlled
bash test/e2e/validate.sh          # §3j — 12 behaviour assertions in a browser
```

- **NOTHING WAS LINKABLE AND IT WAS AN OMISSION, NOT A DECISION.** `history` was
  touched ONCE in the whole console — `bxSetLang`, which keeps `?lang=` in the
  funnel's URL because ONB‑8 decided a funnel is a page people are LINKED to —
  plus one `replaceState` to strip the activation token from the bar. Everything
  else lived in `S` alone, so a reload always landed on Chat and Back did
  nothing. The exceptions show the need had been met one case at a time:
  `?lang=`, `?login=1`, the `/login` route, `/activate?token=`.
- **HASH, NOT PATHS, FOR A SERVER-SIDE REASON** (ROUTE‑1). `routes.rkt` has four
  HTML entry points and **no catch-all**, so `/jobs` would 404 rather than serve
  the console. A catch-all turns every typo into the console instead of a 404 and
  has to be reconciled with `/console/*path`,
  `/beta/bundle/:plugin/*path` and `/api/x/:plugin/bundle/*path`.
- **THE HASH IS A MIRROR OF STATE, AND THE ASYMMETRY IS THE DESIGN** (ROUTE‑2).
  `navigate()` writes it FROM `S`; a hash that DISAGREES with `S` is an inbound
  navigation. Nothing else reads the URL, so there is no write/read loop to
  guard — and `pushState` fires no event, which is why this needs no re-entrancy
  flag at all.
- **ONE SEAM, AND IT IS `renderTab()`** (ROUTE‑3). Every view change passes
  through it — `go()`, `wfOpen`, `repoOpenDetail`, `qSet`, `qGo`, the palette —
  so not one call site had to learn about the address bar. **Controlled**: adding
  a second writer in `go()` fails the test by name. A second writer is how a view
  and its URL start disagreeing.
- **AN UNCHANGED ROUTE WRITES NOTHING, and that is load-bearing** (ROUTE‑4). A
  live run re-renders every 1.5s, so an unconditional push leaves a history entry
  per tick and Back needs a hundred presses. The control measures it:
  `30 -> 35` over five re-renders, **and Back then breaks too** — which is the
  real-world consequence a count alone would not show.
- **THE FIRST WRITE REPLACES.** Booting must not leave an entry you press Back
  through to leave the page.
- **AN UNREACHABLE HASH FALLS BACK AND THE BAR IS PUT BACK** (ROUTE‑5).
  `visibleTabs()` is decided by permissions AND feature switches, so a link may
  come from somebody who holds more than the reader does; painting a tab that is
  not in the bar is worse than landing on the default. Leaving the URL describing
  a view that is not on screen is worse again, so `routeChanged` rewrites it.
- **THE ROUTE IS APPLIED AFTER `S.me` AND `S.features`** (ROUTE‑6), because the
  tab list is not knowable until both have arrived. Earlier and every pasted link
  would be judged against an empty tab list.
- **NO CREDENTIAL AND NO UNSAVED TEXT, BY CONSTRUCTION** (ROUTE‑7).
  `routeFromState` reads five fields and none is a token: `S.newToken` and
  `S.wkToken` hold a credential shown ONCE, and a URL is pasted into chat, logged
  by proxies and kept in history — which is why `/activate` already strips its
  own. Unsaved editor text is out for a different reason: a link promising
  content that was never saved is a link that lies, and `go()` already abandons
  an edit on leaving a tab (#180). Asserted over the function's own source AND in
  the browser against a state carrying a fake token.
- **BOTH EVENTS, deliberately**: Back and Forward fire `popstate`, a hash typed
  into the bar fires `hashchange`, and some engines fire both. The handler
  compares and returns early, so a duplicate costs nothing.
- **A SHARED LINK CANNOT LEAK**, which is why encoding a FILTER is safe: every
  list in the console is already `can?`-filtered per row, so the recipient sees
  their own view of it rather than the sender's.
- **A SOURCE ASSERTION THAT COUNTS A LITERAL MUST SKIP COMMENTS.** The one-seam
  check first counted `navigate()` across the tree and got 4 against an expected
  2 — one was this router's own header prose, and there are legitimately two
  CALLS (the seam, and the put-the-bar-back path). Third appearance of that trap;
  the check now strips comment lines and asserts WHICH file calls it.

## A write updates the screen in place (issue #321, first slice)

"Deleting a note shouldn't reload the entire page." The browser never reloaded.
`renderTab()` blanked the tab to a `…` placeholder, refetched everything and came
back scrolled to the top, and 56 of the console's 84 write handlers end in it.

```sh
raco test test/console-tests.rkt   # the "#321" case, two controls
bash test/e2e/validate.sh          # §3c5b, controlled
```

- **A same-tab render keeps the old content until the new content lands.** The
  placeholder is only for a tab change. The painted tab is recorded on
  `#main` (`data-tab`), so a shell repaint, which builds a fresh `#main`, still
  gets the placeholder. The scroll position is put back afterwards.
- **The old content is inert while it waits** (`aria-busy`, styled
  `pointer-events:none` in the shell), or a button pressed twice sends its
  request twice. The mark is cleared in the `finally`, by the newest pass only:
  a thrown view function must not leave the tab dead to clicks, and a superseded
  pass must not un-mark a screen a later pass is still loading.
- **Note delete refreshes the list, not the tab** (`notesListRefresh`, a
  `cardSwap` of `#nlist` that steps back a page when the delete emptied this
  one). It still re-renders the tab when the deleted note was open in the card
  above the list. The tag filter is not refreshed by it, so a tag that only the
  deleted note carried stays offered until the next tab render.
- **A failure toast stays 8 seconds and a click dismisses it**; a success stays
  2.6. Each toast cancels the previous one's timer, which used to hide a failure
  shown just after a success. A hidden toast no longer catches clicks in its
  corner (`.toast{pointer-events:none}`).
- **An e2e wait can now match the OLD screen.** Before, the placeholder removed
  the element, so `waitForSelector` after an un-awaited render waited for the new
  one. Now the element may already be there. `goTab` checks `aria-busy`, and
  `settled(page)` is the wait for any other call that starts a render without
  awaiting it. `page.evaluate(() => renderTab())` needs neither: it awaits the
  promise.
- **Second slice: four cards refresh themselves.** Mail (9 handlers,
  `mailCardRefresh` over `MAIL_CARDS`, one read per card), workers (`wkRefresh`,
  two reads instead of Admin's eight, plus `qRefresh` after a drain, resume or
  retire, since those change what the queue can run), Team (`teamRefresh`; the
  members, tokens and audit cards have ids now, and `teamView`'s three reads go
  out together) and triggers (`trgRefresh`, `#trgcard`; the workflow list for
  its form is cached in `S.wfDefs`). Each falls back to `renderTab()` when its
  card is not on screen.
- **A builder that reads a LIVE field now sees the old one.** A same-tab render
  builds the new HTML while the old DOM is still there, so
  `emailPendingDraft()` (which prefers `#mlad`'s value) typed a just-saved
  address back into the box. `mailAddressClearDraft()` clears the field with
  the state. Any builder that reads `document.getElementById(...).value` has
  the same exposure.
- **The trigger Disable button never disabled anything.** It sent
  `enabled: 'false'`, a string, and the server's flag helper reads any
  non-null value as true. It sends a boolean now, and the e2e gate reads the
  trigger back from the server.
- **Third slice: documents, the repository and research.** A document delete
  and a page change swap `#dlist` (`docListRefresh`, back to the first page when
  a delete emptied this one, since that listing reports no total). An upload
  into the folder on screen and a delete swap the object list and the usage line
  from one read (`repoRefresh`, `#robjs` and `#rusage`); an upload into another
  folder is a navigation and still re-renders. S3 key create and revoke swap
  `#s3card`. A bookmark add, re-fetch or delete swaps `#rslist` and the detail
  panel (`rsRefresh`), and the add form is cleared in place.
- **Fourth slice: localization, reviews, workflow runs, usage and the
  glossary.** The Localize tab is two cards (`#l10ncov`, `#l10nmsgs`) from one
  read, and a save, review, import, filter or page swaps both (`l10nRefresh`).
  A review decision swaps `#revbody`. A run's live poll, Cancel and Refresh swap
  `#wfrun` instead of rendering the tab every 1.5s. A quota and a tool toggle
  swap `#uquota` and `#utools`. A glossary term swaps `#gltable`, which keeps the
  source text a tab render used to throw away.
- **THE REVIEW QUEUE'S BUTTONS HAD NEVER WORKED FROM THE CONSOLE.** `doDecide`
  was declared in `08-reviews.js` and again in `10-flow.js` for the beta funnel.
  Classic scripts share one global scope, so the later file's declaration
  replaced the earlier, and every Approve, Revise and Reject posted to
  `/api/beta/prospects/[object Object]/decide`. The beta one is `betaDecide`
  now, and `console-tests.rkt` fails on any top-level name declared twice across
  the console's files. Nothing caught it because every review test drives the
  HTTP API, never the button.
- **Left as tab renders on purpose**: note create, save, import and auto-tag,
  and document create and save, change the form, the list and the filters
  together. Starting a workflow run and Knowledge > Extract are navigations.
  Seeding the samples changes several cards at once. Admin's language and
  session-policy saves call `render()`, because they change the shell.

## A PARTIAL UPDATE IS NOT A PASS EITHER (SWEEP‑4‑6, reported from outside)

"If I click on refresh, I can no longer submit a chat from the jobs page."

```sh
raco test test/console-tests.rkt   # 47 cases
bash test/e2e/validate.sh          # §3h2 — four real Refresh clicks
```

- **THE SWEEP'S PREMISE FAILS FOR ANY PARTIAL UPDATE, and `cardSwap` was one.**
  It opened a render-pass bracket, so every refresh counted as a pass — and the
  UN-SWAPPED siblings, painted by the tab render and then left alone, were swept
  two refreshes later. The Jobs tab's submit form was the victim. **A live poll
  makes ONE click enough**, because the tick is the second pass: reproduced in a
  harness, the submit handler dies on refresh #2.
- **This is the SHELL bug one layer down**, found three slices after it. The
  shell survives because `go()` only re-renders the tab; a sibling card survives
  because a refresh only replaces its neighbour. Both outlive the pass that
  painted them, and the fix is the same — so `hShell` is now the first instance
  of a general `hKeepSlot(key, html)` and a card swap is the second.
- **THE KEPT SET IS READ OFF THE MARKUP, not off a range of the table.** A tab
  render completing while a swap awaits its fetch registers handlers that would
  fall inside a naive `[start, end)` and be wrongly kept — or freed on the next
  swap. `hIndicesIn` scans for `data-h-*` indices, so a slot can only ever keep
  or free what its own markup names.
- **`H_EVENTS` IS ONE HOME, because two lists would drift silently.** The
  dispatcher installs one listener per name and `hIndicesIn` scans for the same
  set; a fifth event added to one and not the other is a region whose handlers
  are quietly not kept. LIVE‑IN's shape in the dispatcher.
- **§3g COULD NOT HAVE SEEN THIS, for the same reason §3f could not see §3g.**
  Each assertion covered the region the previous bug was in: §3f the overlays,
  §3g the shell, and the victim here is an ordinary sibling card inside the
  tab's own pass. **Three bugs, one root cause, three separate assertions** —
  the lesson is that "which regions outlive a pass?" is the question to enumerate
  rather than to discover one report at a time.
- **What a slot does NOT free, stated:** the last generation in a slot whose
  region was replaced by a TAB render rather than by another swap of the same
  card. One card's worth per card id, freed the next time that card is swapped.
  Clearing every card slot on a tab render would be wrong — the shell's slot must
  survive exactly that.

## A button has to share the form controls' box (CSS‑1/‑2)

"On every page, there are some issues with buttons alignment with the content.
Buttons are staggered oddly."

- **MEASURED BEFORE CHANGING ANYTHING, across every tab**: 12 of 22 control rows
  misaligned, the worst by 23px. `input,textarea,select` carry
  **`margin:4px 0 10px`** and a **1px border**; `.btn` had NEITHER — so in a
  `.row` a button sat **10px below** the field beside it and was **2px shorter**.
  The transparent border is what makes the heights match. After:
  **7 of 22, worst 13px.**
- **MY FIRST TWO HYPOTHESES WERE BOTH WRONG AND THE MEASUREMENT SAID SO.** I
  read the rule as `margin:4px` (a wrapped line truncated by grep — it is
  `4px 0 10px`) and guessed `.row{align-items:end}` would help, which it could
  not: the rows that stagger ALREADY set it inline, where a stylesheet cannot
  reach. Injecting a candidate and re-measuring is what settled it — 32→28 for
  the wrong fix, 23→13 for the right one.
- **AND THE METRIC ITSELF OVER-REPORTED BY ~20px** until it stopped counting
  CHECKBOXES. A 13px checkbox inside its label cannot share a 43px text-field
  box, so every row containing one looked catastrophically broken. A measurement
  that flags something unfixable will send you looking for a cause that is not
  there.
- **`.btn.sm` NEEDED THE OPPOSITE RULE IN TWO PLACES**: no margin in a table cell
  or the pager, which set their own spacing, and the control margin when it
  really is in a form row (`.row > * > .btn.sm`). Zeroing it everywhere left the
  small buttons 10px low; the pager opts back out by name, or its own `gap` is
  doubled.
- **WHAT IS LEFT, AND IT IS NOT CSS:** a `select` is 3px shorter than an `input`
  because Chromium forces `line-height:normal` on it and ignores the author's;
  and a `.btn.sm` beside a full-size field is genuinely 11px shorter, which is a
  per-view MARKUP choice (use `.btn`, not `.btn.sm`, next to a full input) rather
  than a rule. Stated rather than claimed as fixed.
- **The shell is cached at startup, so a CSS change needs a RESTART** — unlike
  `static/console/*.js`, which is read per request.

## A timestamp has to come from the EPOCH (CARD‑3)

"Jobs screen needs a timestamp and still doesn't show what worker handled the
job."

- **THE TEXT COLUMNS CANNOT BE PARSED BY THE CONSOLE.**
  `created_at`/`started_at`/`finished_at` are TEXT `CURRENT_TIMESTAMP` and the
  format differs by dialect (`2026-08-21 04:16:09` against
  `2026-08-21 10:12:10.225696-07`) — but the sharper problem is that
  **`new Date("2026-11-01 05:15:17")` is read as LOCAL time by most engines while
  the value is UTC**, so a parsed timestamp is silently out by the viewer's own
  offset with nothing anywhere to catch it. `created_epoch`, `started_epoch` and
  `finished_epoch` (0041/0038/0066) exist for exactly this and each migration
  records the trap; the age is arithmetic on integers and the absolute time is
  formatted by the browser in the viewer's own zone.
- **RELATIVE IS THE TEXT AND ABSOLUTE IS THE TITLE.** "4m ago" is what answers
  "is this moving?", which is why somebody is looking at the column; the
  wall-clock time is one hover away for when it is not. `{age} ago` is a sentence,
  so the word order is the catalog's — `ja` is `{age}前`.
- **The duration is a separate fact and is only shown once there is one**:
  `finished_epoch - started_epoch`, both from the same clock, so it is a duration
  and not a difference between two differently-formatted strings.
- **"STILL DOESN'T SHOW THE WORKER" WAS A BARE DASH BEING READ AS MISSING DATA,
  AND THAT IS A FAIR READING.** The column was correct — 50 of 50 rows carried a
  name — and the two cases with no worker rendered `–` with the explanation in a
  `title`. A tooltip is invisible, so under a column headed `worker` it reads as
  broken rather than as "no worker was involved, by design". Both cases say so in
  WORDS now (`unclaimed`, `in process`), which is the same argument #178 made for
  the fleet figures.
- **AND THE KINDS ON THAT TAB'S OWN FORM CANNOT HAVE A WORKER AT ALL.** `chat`
  and `translate` are in-process scheduler kinds, so a job submitted there runs
  in the pool and reports none; work that reaches a GPU host is `infer.chat`,
  which a chat routed to the fleet creates as a SUB-JOB. The form now says so,
  because otherwise the honest answer looks like the defect.

## Only one worker showed a model (FLEET‑5, reported from outside)

"Why does only one model show up in the workers page, and not for all workers,
only for red5buntu?" Because **there are TWO records of a worker's model and the
card read the one that governs nothing.**

```sh
raco test test/console-tests.rkt   # 43 cases; the new one is controlled
```

- **`executors.model` IS SET ONCE AND NEVER AGAIN.** It is a static column filled
  from a value an operator typed at create time (`executor-create! #:model`),
  nothing updates it, and **`executor-can-run?` does not read it** — matching is
  against `capabilities.models`, which `observe-capabilities!` rewrites on EVERY
  claim. So the card was rendering intent and ignoring observation.
- **FLEET‑2 ADDED THE OBSERVED RECORD FOR EXACTLY THIS REASON AND THE CONSOLE
  WAS NEVER MOVED OVER.** Its own note says `capabilities` "was written once at
  create and was usually `{}` while the worker told us its kinds and models on
  every poll — an aspirational record cannot answer the question above". It fixed
  the DATA and left `05-fleet.js` reading the field it had replaced. #113's shape
  with the halves swapped: the right value was being recorded and nothing showed
  it.
- **WHAT MADE IT VISIBLE WAS A FLEET BUILT THE DOCUMENTED WAY.** The GPU-fleet
  runbook creates a worker and sets its models in the UNIT
  (`TMACH_WORKER_MODELS`), because that is what governs matching and what the
  worker declares; it never passes `#:model`. So all three oddriggo workers had a
  NULL column and a correct declaration, while red5-ollama — created by hand,
  earlier, with a model typed in — had both. One worker with a model and three
  with dashes, on a fleet where all four were declaring correctly every poll.
- **OBSERVED FIRST, THE COLUMN AS A MARKED FALLBACK.** A value nobody has
  confirmed and one observed on the last claim are different claims about the
  world, so the fallback renders muted with a `*` and says in its title that it
  governs no matching — PULL‑11e's rule that a field a reader learns to distrust
  is worse than an honest absence. It is only reachable for a worker that has
  never claimed, which is the one state in which it is the only thing there is.
- **THE DECLARED LIST IS JOINED AS DECLARED, NEVER SORTED.** The FIRST entry is
  what the worker answers with when a job names no model — the GPU-fleet runbook
  calls `TMACH_WORKER_MODELS` "the setting that fails QUIETLY" for that reason —
  so the order carries information and `json-out`'s sort rule would be actively
  wrong here, as it is for the judge wire.
- **A PUSH BACKEND IS THE EXCEPTION AND NOT A SPECIAL CASE:** we CALL it, so it
  never claims and has nothing to declare. Its own column is the answer, and the
  helper branches on `mode` rather than on whether capabilities happen to be
  empty — which would have made a push row's correct value look like a fallback.
- **The header is `models`, plural.** A worker may declare several and the column
  said "model", which is how a reader concludes the first of two is the only one.

## The jobs list names its worker, and refreshes only while work is live

- **"WHICH WORKER RAN THIS" IS THE FIRST QUESTION ASKED OF A FLEET, and the
  listing answered with a uuid.** `executor_id` was projected and the NAME was
  not, so on a multi-host fleet the column was unreadable. `JSELECT` LEFT JOINs
  `executors` now. It discloses nothing new: `executor-list` already shows every
  own-org and every shared (NULL-org) executor's name to any authenticated
  caller, so this joins a name the caller can already read to a job that is
  already theirs.
- **THE JOIN MUST BE A `LEFT` JOIN AND THE TABLE MUST BE ALIASED.** An inner join
  drops every in-process job, which on a single-box instance is all of them —
  controlled, and the control names it. And `executors` has a `team_id` column of
  its own, so an unqualified `WHERE team_id = ?` becomes ambiguous the moment the
  join exists; both call sites qualify.
- **AN ABSENT NAME MEANS TWO DIFFERENT THINGS and the console says which.** A
  queued job has not been claimed by anybody; a job that has RUN with no holder
  ran in the server's own pool, because an in-process claim leaves `executor_id`
  NULL by design (the pool mints no executor row). Rendering one dash for both
  reads as "unknown" for a case that is perfectly well known.
- **THE REFRESH TICKS ON LIVE WORK, NOT ON A CLOCK** — QVIZ‑6's objection is
  what rules out an interval: the idle clock counts from the last REQUEST (#38),
  so a screen refreshing itself for as long as it is left open holds a session
  alive indefinitely, which is a security control switched off by a convenience.
  This is `wfRunView`'s live-run poll: it ticks only while some job is queued,
  running or canceling, and the last settling job stops it, so an idle console
  really does go idle. A generation counter (`S.jobPoll`, bumped by `go()`) stops
  two polls overlapping after a tab change.
- **True STREAMING is not this** and would be a platform slice: there is no event
  channel for job status, and a persistent stream makes QVIZ‑6's problem worse
  rather than better, since it holds the connection open by design.

## Research over a knowledge graph (RG‑1…14, issue #191) — DESIGNED, NOT BUILT

`docs/design/research-graph-rag.md` plus the **RG** block in `decisions.md`.
Bookmarked URLs, archived against link rot, distilled into the knowledge graph
that already exists, drawn, and asked questions of. **No migration, no route, no
code.** Read it before building any of it — and read **RG‑14** before starting
slice 3, because that is a question for the owner and not a technical call.

- **THE EXPENSIVE HALF IS ALREADY PAID FOR, and the RSCH block says so from the
  other side.** It closed with *"RSCH‑3 is the expensive one, because an
  SSRF-safe fetcher is the whole cost of the research surface and the rest of
  that loop is assembly"* — and `domain/net/fetch.rkt` was built three weeks
  later for #142 and #114, with `'untrusted` as the default policy (FEED‑4) and
  the socket's real **peer** vetted before a byte is written, which is RSCH‑3's
  property without RSCH‑3's own broken mechanism (EGR‑3: connecting to a
  resolved literal breaks TLS verification and SNI). Add #189's retrieval stack,
  #183's citation verifier, #135/#140's schedule and `repo-derive!`, and #191 is
  **assembly plus one table, one renderer and one retrieval seam**.
- **`research:use` IS GRANTED TO MEMBER AND NOTHING READS IT**, and
  `test/route-perm-gate-tests.rkt` carries it in `UNREACHABLE-BY-DESIGN` reasoned
  "no research surface is built". That list fails in BOTH directions, so **the
  first slice that enforces it must delete the entry in the same commit**. #113's
  shape with #113's own gate now pointed at it.
- **PERMANENCE — the issue's actual motive — NEEDS NO NEW MECHANISM** (RG‑2). A
  re-fetch is a **new version of the same key**: blobs are keyed by SHA‑256, the
  old bytes remain, and "what did this say when I bookmarked it" is a version
  read. Identical bytes dedup, so watching a stable page costs no storage. Two
  traps already paid for: the same KEY (a new object per fetch is N documents
  nobody can diff) and `#:derived?` on the put (DWF‑3's trigger that fired 50
  times on its own output). **It archives what the FETCHER got, not what a
  browser renders** — a single-page app archives as a loader shell, and a
  headless browser has been declined three times now.
- **A BOOKMARK IS `'untrusted` WITH NO ESCAPE HATCH, NOT EVEN FOR AN OPERATOR**
  (RG‑3). FEED‑4's rule is that the policy attaches to WHO CHOSE THE URL: a feed
  is operator-authored behind `feeds:manage`, the same trust as
  `TMACH_MODEL_URL`, which is why #114 could ask for feeds inside the network. A
  bookmark is **member**-authored, so it is the first URL an ordinary member
  makes this server fetch, and being authenticated does not make
  `http://169.254.169.254/` safe to request. An internal page that should be
  archived is a FEED.
- **GRAPH‑RAG IS A JOIN THIS SCHEMA ALREADY SUPPORTS** (RG‑6): `kg_mentions`
  carries `(object_id, version_id)`, `repo_chunks` is keyed by object and
  version, so the retrieval is a **window restriction on `chunksearch`** plus a
  composer. The SEED is an argument because two questions want opposite
  directions — "what do we know about Acme" is graph-first, "what have we read
  about X" is vector-first then expand — and one seam keeps the budget, the
  `can?` and the citation rule in one place (VEC‑33). **The expansion is the
  whole claim and it is UNMEASURED**, exactly as chunk size was before #189 step
  3, so the plan ends in a calibration and nothing claims an improvement until
  there is a recall number. CHUNK‑10 is the precedent: sound hypothesis,
  disconfirmed.
- **THE DRAWING IS A DETERMINISTIC RADIAL LAYOUT, NOT A FORCE SIMULATION**
  (RG‑9), and the three reasons are not taste: an animation loop on a console
  that deliberately polls nothing (QVIZ‑6, #38's idle clock); non-determinism,
  so no screenshot and no e2e assertion can pin a node — and this project's
  gates are its evidence; and a library or ~200 lines of physics for a few dozen
  nodes. It is a **neighbourhood** view, not a whole-graph map, which is
  unreadable at five thousand entities under any layout. The drag-and-arrange
  canvas is a plugin's (LAY‑12).
- **THE CITATION RULE MOVES TO ONE HOME WITH TWO ASKERS** (RG‑10). `answer.rkt`
  holds #183's two layers including the one only a real-model run found —
  HELP‑22, where an answer that cites every passage it was shown has cited
  nothing. A second copy is `executor-can-run?`'s drift where the failure is a
  reader following a citation to a page that says something else.
- **NO SECOND GRAPH STORE, and that one has a measurement** (RG‑13): #189
  measured a full scan over `repo_chunks` at 8 ms for 1,000 chunks and 759 ms
  for 100,000 and says to revisit at 50,000 for one team — a team's bookmarks
  are an order of magnitude under it. Web SEARCH stays RSCH‑1's plugin tool;
  **wiki-links are declined for now and that is a product question** (Obsidian's
  graph is AUTHORED, this one is DERIVED).

## A picture of the queue (QVIZ‑1…13, issue #184) — DESIGNED, THEN BUILT

Built 30 Oct 2026, which **closes #184**. Migration `0066-job-finished-age`;
`queue-flow` / `queue-breakdown` / `job-trail` in `domain/exec/fleet.rkt`;
`GET /api/admin/queue/flow` and `GET /api/admin/jobs/:id/trail`, both
`instance:read`; `static/console/18-queueviz.js` on #179's Health tab.
**No new permission, no new environment variable, no counter table.**

```sh
raco test test/queue-viz-tests.rkt                              # 7 cases, four controls, all biting
DATABASE_URL="postgres://…" raco test test/queue-viz-tests.rkt  # the whole file, both dialects
bash test/pull-smoke.sh                                         # §7c, 23 assertions over HTTP
bash test/e2e/validate.sh                                       # §7c — four SVGs under `script-src 'self'`
```

- **THE DESIGN SAID TWO TERMINAL WRITES AND THERE ARE ELEVEN** (QVIZ‑10):
  `finish!`, `cancel-job!`, `settle-canceling!`, the reaper's exhaustion arm,
  four in `pull.rkt` and the two wait-timeout arms in `run-chat` and `judge`. So
  `finished-set` in `scheduler.rkt` is the clause and every site that stops a job
  uses it — #110 r1's shape, where a rule written eleven times gains a twelfth
  copy that forgets. **The control is what proves it matters**: stamped in
  `finish!` alone the series looks like it works and is silently missing every
  job a worker completed. **The epoch is INTERPOLATED, not bound**, because each
  of those eleven sites has its own fixed argument list and "a conditional SQL
  clause with a fixed argument list" is a bug recorded four times in this file.
  The value is an exact integer from our own clock, never a caller's input.
- **THERE IS NO RETENTION DECISION TO MAKE, and that was the design's whole
  claim** (QVIZ‑1): all three series come off `created_epoch` (0041),
  `started_epoch` (0038) and `finished_epoch` (0066), so how far back the picture
  reaches is bounded by what already bounds the rows — #59's purge keeps the row,
  #86's rules delete it on the team's own horizon. It survives a reload and a
  restart, and it cannot disagree with the queue read because it is the same
  table.
- **THE PRECEDENCE IS ORDERED BY WHO CAN CLEAR IT** (QVIZ‑11): `unclaimable`
  (only an operator), `held_by_paused` (fifteen seconds, or a card that has
  gone), `waiting` (clears itself, QUOTA‑3), `queued`. Reversed, a job nothing
  can run whose team is also over budget reads as a budget problem and the
  operator raises a limit that changes nothing. **The control did not bite until
  a case produced the state where two apply at once** — the fixture never had
  one, so the ordering was untested while looking tested. One scan, so the bar is
  one instant.
- **A LONG WINDOW WIDENS THE BUCKET** (QVIZ‑12): 720 hours is 43,200 minutes.
  Shrinking the window would answer a question nobody asked, so the bucket goes
  to half an hour and `bucket_seconds` says so — #178's rule.
- **THE LEGEND IS DRAWN WHEN THE QUEUE IS EMPTY AND THE BAR IS NOT** (QVIZ‑13).
  Four zeros beside their colours say what the picture would show; a zero-width
  `<svg>` says nothing and `n/0` is NaN. The e2e gate asserts the two separately,
  because its own queue is usually empty by the time it reaches that screen.
- **A CONTROL THAT COULD NOT BITE SHOWED A GUARD WAS REDUNDANT.** The series
  skipped a NULL clock twice, in SQL and in Racket, and `COALESCE(col, 0)`
  changed nothing — epoch 0 is outside every window this read can be asked for.
  The Racket guard is gone; what bites is removing the SQL clause, which hands
  `quotient` an SQL NULL and raises, loudly.
- **A `refute` ON A BARE KEY NAME REFUTED A FIELD THAT BELONGS THERE.** The
  smoke's "the trail carries no result" failed against a correct server: each
  EVENT carries a `result` and it is the AUDIT entry's verdict (`requeued` /
  `exhausted`), not the job's. A grep for a key cannot tell two meanings of one
  name apart — `differ()`'s shape from the other side — so it asserts on values.
- **A ONE-DIRECTIONAL CATALOG TEST CANNOT CATCH A LITERAL TYPED IN PLACE.**
  "Every `t('…')` key is in `ui-strings.json`" passes when a label becomes an
  English string, because the key leaves the scan — which is exactly what
  `doSearch` shipped for months. Both directions now: every `ui.qv*` the catalog
  ships must also be ASKED for, so an orphan says somebody hard-coded it.
  #110 r6's `src`-tags rule, applied to strings.
- **`extract --help` IS NOT HELP AND IT WIPED `locales/en.json`**, exactly as
  this file says two sections up. `git checkout locales/en.json`, then run it
  with the surface list CI uses.
- **The trail opens IN PLACE, under the row** (`insertBefore`), because
  `queueCard` is rendered on Admin as well as on Health — a trail that rendered
  into a Health-only region would be a button that does nothing on the other tab
  and nothing would fail.

### The design, which shipped on its own first

`docs/design/ai-queue-visualization.md` plus the **QVIZ** block in
`decisions.md`. #184 asks for a design with the retention question answered
before any rendering code; this is that and nothing else — no migration, no
route, no console code. **Read it before building any of it.**

- **THE RETENTION QUESTION HAS A THIRD ANSWER, and the table already holds it.**
  The issue offers client-side sampling (nothing on reload) or a counter table.
  `jobs.created_epoch` (0041) gives arrivals and `jobs.started_epoch` (0038)
  gives claims; completions need **one column**, because `finished_at` is TEXT
  `CURRENT_TIMESTAMP` whose format differs by dialect — bucketing on it is wrong
  on one engine and invisible on the other, the trap 0038/0039/0040/0041 each
  name. `jobs.finished_epoch` is the fifth instance of that shape.
- **WHICH MEANS THERE IS NO RETENTION DECISION TO MAKE.** How far back the
  picture reaches is bounded by what already bounds the rows — #59's purge keeps
  the row, #86's rules delete it on the team's own horizon — so an operator who
  asked to keep seven days gets seven days of flow, with nothing to configure.
  It also survives a reload and cannot disagree with the queue read, being the
  same table.
- **THE ATTEMPT PATH IS ALREADY RECORDED (QVIZ‑3), and that is FLEET‑1 paying
  off.** "Attempts as a path, not a counter" reads like a new table until you
  re-read why the reaper writes `job.lease.expired` naming the executor BEFORE
  the UPDATE: the requeue clears `executor_id`, so afterwards nothing in `jobs`
  says which machine dropped the work. What is missing is only a way to ask for
  ONE job's trail — `audit-list` filters by team and does not project `meta`,
  where the name lives.
- **A SELF-REFRESHING DASHBOARD WOULD SWITCH OFF THE IDLE TIMEOUT** (QVIZ‑6).
  #38's clock counts from the last REQUEST, and the console polls nothing but a
  live workflow run, so a screen that refreshed itself would hold a session open
  for as long as the tab was left up. The refresh is explicit and defaults to
  off.
- **Inline SVG, not a chart library** (QVIZ‑2): `script-src 'self'` blocks a CDN
  and a vendored library is a third-party dependency for four small shapes, each
  of which this codebase already draws by hand.
- **It belongs on #179's Health screen and COMPOSES the Workers and Queue cards**
  (QVIZ‑5) rather than re-rendering their figures — two renderings of one set of
  numbers is LIVE‑IN's shape.

## A releasable claim (PULL‑12, issue #61)

Built 15 Oct 2026. `POST /api/workers/jobs/:id/release` — the blameless
hand-back, and the last of #54's four deferred questions.

- **`attempt` is UNTOUCHED.** That is the issue: a worker that finds it lacks the
  model has told us about itself, and the old ways out (fail it, or go quiet and
  be reaped) each charged the job one of its three lives. Three blameless
  hand-backs retired a job nothing was wrong with.
- **Two bounds, because `attempt` can no longer be one.** `released_by` +
  `release_after` (30 s) stop the spin — the releasing executor is not offered
  THIS job again, while every other worker may take it in the same second, so one
  box short of VRAM cannot delay a fleet with capacity. `releases` stops the
  pathology: past `MAX-RELEASES` (10) the job fails, naming the hosts that let it
  go. Migration `0043-job-release`, all nullable, no backfill.
- **The cool-off is tested in the claim's WHERE clause**, not in Racket after the
  `LIMIT 64` — issue #54's trap, which would bound the answer instead of the scan
  and show a worker an empty queue it had just emptied itself.
- **An unknown reason is recorded as `other`, never refused.** PULL‑11f's
  asymmetry pointing the other way: here the RELEASE is the request and the
  reason rides along, so a 400 would leave the worker holding a job it has
  already said it cannot run. `RELEASE-REASONS` is `busy` / `unsupported` /
  `shutdown` / `other`.
- **A release during cancellation settles the job**, as `worker-fail!` does
  (SCHED‑8). Fenced by `claim_token` like every other post-claim write.
- **Audited before the write** (FLEET‑1's rule — the re-queue clears
  `executor_id`), and the FLEET‑4 queue row carries `releases`, because the field
  a reader would check is by design unchanged.
- **The reference worker releases on shutdown**, from the same plumber flush that
  reports `paused`, the release first in case the host dies between the two
  requests. A worker stopped mid-job was the most ordinary way an attempt got
  spent on nothing. `held` is cleared in a `dynamic-wind` at the call site so it
  is right however `run-job` exits.
- A third-party worker that never calls `release` behaves exactly as before.

```sh
raco test test/pull-tests.rkt   # the untouched counter, the cool-off, the ceiling, the fence
bash test/pull-smoke.sh         # section 6b, 7 assertions over HTTP
```

## The reaper leaves a record (FLEET‑1, issue #70)

Built 14 Oct 2026 — the first slice of the worker-fleet surface. A lease expiry
is the central failure event of the pull subsystem and was recorded **nowhere**.

- **The audit entry is written BEFORE the UPDATE.** The requeue sets
  `executor_id = NULL` — the job is nobody's again — so afterwards nothing in
  the `jobs` table says which machine dropped the work. A job one flaky box
  failed three times and a job three boxes each tried once were the same row.
  Never reorder this; there is nothing left to derive from.
- `job.lease.expired` per attempt (`result` `requeued` or `exhausted`), naming
  the executor in `meta`; `job.attempts.exhausted` once at the end carrying
  `holders`, oldest attempt first. Two actions because two readers: a count of
  the first is the fleet signal, the second is one job's story.
- **`team_id` is the JOB's team**, `actor_type` `system`. `audit-list` filters by
  team, so an entry without one is invisible to the people whose work stopped —
  QUOTA‑3's rule, and the gap `user.2fa.reset` still has.
- **No dedup**, unlike `quota.exhausted`: that is re-decided for every queued job
  on every tick; an expiry happens once per attempt, bounded by `MAX-ATTEMPTS`.
- **The stored error names the holders**, composed by reading the trail back
  (`lease-holders`, `exhausted-message`). "no executor completed it in 3
  attempts" was true and useless. An attempt with no executor reads as **in
  process**, never as a guessed name.
- **Do not write `(>= (add1 attempt) MAX-ATTEMPTS)`** when naming the negation of
  the original `(< attempt MAX-ATTEMPTS)`. It is off by one and costs every job
  an attempt; it is `(>= attempt MAX-ATTEMPTS)`. The existing MAX-ATTEMPTS case
  in `test/pull-tests.rkt` is what catches it.
- Still unaudited, deliberately and noted rather than folded in: a `canceling`
  job the reaper settles, and `reap-orphans!`'s boot sweep.

```sh
raco test test/pull-tests.rkt   # the trail, the ordering, the in-process case
```

## The beta judge's verdict is validated (JUDGE‑6, 14 Oct 2026)

From the issue #31 exploration (decisions JUDGE‑1…6 in
`docs/design/decisions.md`): the prospect judge was the ONE judgment call in the
platform that did not go through `domain/tools/jsonschema.rkt`.

- `VERDICT-SCHEMA` in `beta.rkt` goes through `validate-json`, the same validator
  DWF‑5's extraction uses. A model answering `"score": "high"` used to be scored
  0 and **silently reject the prospect**; it is now a refusal naming the path.
- **`parse-verdict` answers three distinct things** — the verdict (a hash), a
  LIST of problem strings, or `#f` for no object at all — because the caller says
  something different about each: nothing to read, read but malformed, usable. A
  caller that only asks `(hash? …)` still behaves correctly; one that treats a
  truthy answer as a verdict will now get a list.
- **The schema is OPEN** (`additionalProperties`), unlike the pipeline's closed
  object: the judge prompt is operator-authored and an operator may legitimately
  ask for a field we do not know about.
- **`valid` and `score` are both required, and that is a behaviour change.** A
  judge prompt producing only a score used to yield a verdict the decide path read
  as invalid — a silent rejection — and now yields a named refusal. One existing
  case in `test/beta-tests.rkt` was missing `valid` incidentally (it is about
  braces inside strings) and had to gain it.

**The rest of #31 is design, not code**, and the design was REVISED on 15 Oct
2026 (JUDGE‑7…12, issue #57) because its premise changed. `IoTone/poplog`'s
`packages/laya` self-hosts an open-weight decision model that takes JEV's own
`POST /v1/systemone` request, so:

- the first backend is laya, not a chat model behind a schema (that becomes the
  second, and is the only one that runs in CI);
- it needs **no new wire and no plugin** — a remote job kind `judge.typed` plus a
  pull worker on the Mac inherits quota, the org gate, cancel, the lease, the
  fence, PULL‑11's state, PULL‑12's release and all of FLEET‑1…4;
- **option and question order is part of the question** — measured: 1 of 6
  orderings agreed with the written order, one probability moved by 0.54. So
  ordered lists, never `hasheq`, and **never sorted**: this is the third place
  the hash-order trap appears here and the first where `json-out`'s sort would be
  actively wrong;
- `output_tokens` is always 0, so `ai.tokens.total` cannot bound it — a judgment
  needs its own dimension;
- a stored verdict must carry the checkpoint, the dtype and the batch policy, and
  LAY‑11 must hash it AS GIVEN: 50% of answers move in the 4th decimal with their
  batch-mates unless `batch_size=1`;
- **the request travels as COMPOSED BYTES** (JUDGE‑13): `questions` and a
  choice's `criteria` are JSON objects whose KEY order is part of the question,
  which no jsexpr can carry — `request_json` is written once by an ordered
  writer and never re-serialized, and the verdict is stored as received;
- **no new laya API is needed** (JUDGE‑14): `laya_serve.py --port` already
  speaks `POST /v1/systemone` + `GET /v1/health` on loopback with the flags
  JUDGE‑11 pins; the bridge is a pull worker on the same host, run with
  `--batch-size 1`.

The analysis is FINISHED (JUDGE‑1…14): the build plan, in order JUDGE‑9+13 →
‑8 → ‑10 → ‑11 → ‑7, is at the end of the decision block. Read it before anyone
writes an integration.

## The typed-judgment wire (JUDGE‑9 + JUDGE‑13, issue #57 slice 1)

Built 15 Oct 2026 — the first slice of the judge, and the one that was expensive
to retrofit. `domain/judge/wire.rkt`: question constructors
(`judge-noul`/`judge-choice`/`judge-score`, mirroring poplog's `ts_*`), the
request composer (`judge-request` → JEV's own `POST /v1/systemone` body), and
`verdict-problem`, the validator a remote kind's `#:validate` will wrap.

- **The request is COMPOSED BYTES.** `questions` and a choice's `criteria` are
  JSON objects whose KEY ORDER is part of the question, which no jsexpr can
  carry. `judge-request` answers a STRING, written once by `ordered-json`;
  nothing downstream may parse-and-re-serialize it. `json-out`'s sort rule is
  actively wrong here — keep this wire away from it.
- **An ordered object is `(jobj (list (cons key value) …))`** — a struct, not a
  bare list of pairs, because a pair whose cdr is a list IS a list and the two
  shapes would be told apart by luck.
- **`verdict-problem` takes both strings** (request, verdict), parses COPIES,
  and answers `#f` or ONE problem naming the path. It requires `model` (a
  judgment without its checkpoint is unauditable — JUDGE‑11), every question
  answered with its own type, and a choice pick that is one of the question's
  own options; it is OPEN to fields it does not know (`probabilities`, `action`,
  `order`, `legend` — laya says more than JEV).
- Nothing here touches the DB, the routes or the catalogs.

```sh
raco test test/judge-wire-tests.rkt   # 6 cases: order, bytes, determinism, the paths
```

## The typed-judgment seam (JUDGE‑8, issue #57 slice 2)

Built 15 Oct 2026. `domain/judge/judge.rkt`: `judge` (JUDGE‑1's one entry
point) enqueues remote kind **`judge.typed`** and waits, the pull-dispatch
pattern — so quota admission, the org gate, cancel, lease, fence, PULL‑12's
release and the FLEET surface are all inherited from the job row. No new route:
the worker wire is PULL's, and the kind is registered at boot in `main.rkt`
beside `infer.chat`.

- **Payload `{request_json}`, result `{verdict_json}` — both bytes, never
  re-serialized** (JUDGE‑13). The job row ends up holding exactly what crossed
  the wire, both directions.
- **Validation is split in two, deliberately.** The kind's `#:validate`
  (`judge-result-problem`) holds the WORKER to the half it controls:
  `verdict_json` is a string parsing to an object with a checkpoint and
  answers. The SEAM runs the full `verdict-problem request verdict` at the
  read, where the request is in hand — a worker cannot be failed over a
  question it never saw, and a well-shaped verdict that does not answer THIS
  request is refused by path, never handed to the caller.
- `judge` returns `(values verdict-jsexpr verdict-json)` — the values a caller
  branches on AND the received bytes JUDGE‑11 stores and hashes.
- **The dispatch is audited** (`judge.dispatched`, the job's team, naming the
  job and the request's size — JUDGE‑4: state left the process for another
  host; the entry says so without copying it).
- **The reference worker is the laya bridge** (JUDGE‑14):
  `TMACH_WORKER_LAYA_URL` (a loopback `laya_serve.py --port`, run it with
  `--batch-size 1`) adds `judge.typed` to its kinds; the chat endpoint becomes
  optional, so a Mac can be a judge host and nothing else. It POSTs
  `request_json` RAW (`http-sendrecv`, not `http-post-json`, which would
  re-encode) and returns the body as received.
- laya itself never runs in CI (JUDGE‑12): the tests drive the seam with a
  worker double that answers like laya, extra fields and all.

**JUDGE‑7 (slice 5): the chat-and-schema backend, behind the SAME validator.**
`judge-via-chat` — the only backend CI runs end to end, and the fallback for an
instance with no Apple Silicon host. Same request bytes (the model is SHOWN the
composed `request_json`), same `verdict-problem`, same kept document via the
shared `keep-judgment!`. `#:chat` is positional `(chat text sys)` (translate!'s
seam; tests script it); `#:model-name` is REQUIRED — a chat verdict still names
what answered, or it is unauditable. The reply is read with `outer-json` (prose
or a fence around the JSON is fine), a refusal is retried ONCE (the pipeline's
rule), and the verdict is CONSTRUCTED once — the model's answers plus the model
name — then held to the request. The chat path meters its own
`ai.judgments.total` (`tenant-quota-record!`): no job row means the scheduler's
biller never sees it; the TOKENS are the caller's chat seam's to meter. A
failed judgment bills nothing.

**JUDGE‑11 (slice 4): the kept judgment is a DOCUMENT.** `judge #:source <id>`
writes the settled verdict as `<source key>.judgment.json` (or `#:key`),
DERIVED from the judged material — derive!'s rule to the letter (visibility at
`repo-put!`, THEN `repo-inherit!`), written as the caller in-process so `can?`
and the storage quota decide; an unreadable source and a missing one are ONE
answer, refused BEFORE anything is enqueued. The content is the kept pair
`{request_json, verdict_json}` as composed/received — both strings come back
byte-identical, which is what LAY‑11 hashes, and the verdict's `model` string
(checkpoint+revision+dtype) rides inside. `judge` returns THREE values now
(verdict, verdict-json, doc-or-#f). The job row holds the same strings, but a
row is #59's to purge — the document is the home for a judgment somebody means
to keep, and "Processed by" finds it through the derivation row.

**JUDGE‑10 (slice 3): a judgment bills its own dimension.** `output_tokens` is
always 0 on this wire, so the token meter cannot see it. `judgments-in-result`
(judge.rkt) counts the verdict's `answers` — one per question answered, `#f`
for every other kind's result — and main.rkt's ONE biller (the `#:record!`
lambda both `run-claimed!` and `worker-complete!` call) records
**`ai.judgments.total`** at both tiers. The dimension is in `QUOTA-HOLD-DIMS`
(a set limit holds the team's queue, like tokens) and on `GET /api/usage`. No
default limit: a local judgment costs ~10 ms, and the hold only exists where
an operator set one. Remember `quota-check` reports `used: 0` with no limit
set — the smoke sets a limit before asserting the ledger.

```sh
raco test test/judge-tests.rkt   # the round trip, the two validation halves, the audit, the meter
bash test/pull-smoke.sh          # section 8c, 8 assertions over HTTP
```

## A deferred job says why (issue #55, built 14 Oct 2026)

An over-budget team's jobs stay `queued` — right, and until now invisible.
Decision QUOTA‑3 in `docs/design/decisions.md`.

- **The admission seam answers with a REASON, not a boolean.** `#:hold-reason` on
  `start-scheduler!` (`*hold-reason*`, `scheduler-hold-reason`) returns `#f` to
  admit or a hash to defer-and-explain, because one policy now has two askers:
  the claim, which must decide, and `GET /api/jobs`, which must explain. Two
  implementations of one policy would drift. **It must stay PURE** — the job
  listing calls it on every read — so the audit entry is a SECOND hook,
  `#:on-hold`, fired only where a claim was really deferred. `set-admit?!` and
  `scheduler-admit?` are gone; a caller passing `#:admit?` now gets an
  unknown-keyword error, which is the point.
- **`waiting` on a job is DERIVED, never stored.** A column would be a second
  copy of a decision the next tick re-makes — raise the budget and the row would
  still say "quota" for a job about to run. Same rule as `missing`/`stale` in the
  Localization Manager and executor health. No migration.
- **The order mirrors `claim-next!`**: the concurrency cap before the budget, so
  a team that is both at its cap and over its budget is told about the cap — the
  one that clears on its own.
- **The key is ABSENT, never `{"reason":"worker"}`,** when nothing holds the job.
  Nothing here can know whether a worker for a remote kind exists, and a reason
  nothing stands behind is how a reader stops trusting the field.
- `job-waiting` computes the reason **once per listing**, not per row: the answer
  is a property of the team. A sub-job is cap-exempt at claim, so it is asked
  with `#:sub? #t`.
- **The audit entry is once per window per (scope, subject, dimension)**, deduped
  by asking the AUDIT LOG (`at_us >= the window's start`) rather than a table of
  its own — the log is already the record, and an in-memory set would forget on
  restart and re-announce what the operator has read. Every pool tick re-tries
  every queued job, so a per-claim entry writes dozens in seconds. `team_id` is
  the DEFERRED job's team even when the ORG's budget holds it: `audit-list`
  filters by team.
- **`resets_at` is asked of the DATABASE** (`window-bounds` in `quota.rkt`),
  because it must agree with `window-clause`, and the two dialects do not mean
  the same thing by "day": SQLite's `date('now')` is UTC, PostgreSQL's
  `CURRENT_DATE` follows the server's timezone. The two smoke runs report
  boundaries **seven hours apart** on the same day and each is right about its
  own dialect — a value computed in Racket would be right on one and hours out on
  the other. Not on the admission path: `quota-check` is unchanged, and the two
  reporting sites (`GET /api/usage`, the hold reason) pay for it.
- **A sliding window answers nothing.** `"minute"` loses its oldest second every
  second, so there is no instant at which it resets; `"total"` never does. Both
  answer `null`, and the console only renders the sentence when the server named
  a boundary.
- Console: the Usage tab carries the ⏸ card (`quotaHeldCard`, from `held` on
  `GET /api/usage`) and a "Resets" column; the Jobs tab badges a held job
  (`jobWaitBadge`). An ORG-tier limit is not the team operator's to raise, so the
  card does not promise it.

```sh
raco test test/scheduler-tests.rkt   # the reason, the cap-before-budget order, the report
bash test/server-smoke.sh            # 8 assertions after "job quota-gated"
```

## Capability records, the accuracy report, the decision chain (LAY‑9…12)

Built 12 Oct 2026. **All twelve LAY items are now built**, each with its limits
written down in `docs/design/layered-operations.md` rather than implied.

**LAY‑9 — what a backend can actually do.** The capability document a pull
executor already carried for claim matching (`{kinds, models}`) is the same place
a push backend declares `tools` and `json_schema` — one document, not a second
mechanism. `model-exchange` takes `#:needs` and refuses **by name** before the
request leaves the process; `run-chat` asks for `json_schema` only when a format
was requested, the agent always asks for `tools`.

- **An undeclared capability is UNKNOWN and unknown is PERMISSIVE.** Only an
  explicit `false` refuses, so nothing that works today starts failing.
- **The local model declares its own** via `TMACH_MODEL_CAPS`
  (`"tools=false,json_schema=true"`). It has no executor row and is the path most
  calls take — without it the operator who most needs the warning gets none.

**LAY‑10 — the accuracy signal is a query.** `GET /api/reviews/stats` groups the
decisions LAY‑2 already records by workflow and step: approved / revised /
rejected, the approval rate, the mean time to decide.

- **Not per model, and the reason matters.** `jobs.executor_id` IS recorded — but
  only when a WORKER claims; the pool's in-process jobs leave it NULL. A
  per-model breakdown would cover the pull-executed subset *while looking
  complete*. The fix is to keep the model `model-exchange` already resolves and
  returns as its third value, which both call sites discard.
- `approval_rate` is an **inexact real**: `jsexpr?` takes exact integers and
  inexact reals, so an exact rational would pass a test and throw in `write-json`.

**LAY‑11 — the decision chain.** Each decision hashes its fields plus the previous
decision's hash, per team; `GET /api/reviews/verify` names the first break.

- **The canonical form is an ordered LIST, never a hash** — `hasheq` iteration
  order is not stable across processes, the trap `json-out` sorts to avoid.
- **State the claim narrowly.** It detects a record altered in place or removed
  from the middle. It does **NOT** detect a rewrite by anyone who can write the
  table, who can recompute every link after it — and that is the party an audit
  most defends against. Same shape as secrets at rest defending a DUMP and not a
  HOST. Closing it needs an external anchor; not built.

**LAY‑12 — where review appears.** Satisfied by LAY‑1…3 (the queue is a core,
permission-gated tab) and LAY‑6 (the canvas is an authenticated plugin bundle).
**This does not mean manual annotation is done** — annotation STORAGE was its own
item and nothing stores a region yet.

- Route order: `/api/reviews/stats` and `/verify` sit **above** `/api/reviews/:id`
  in the table, or the pattern swallows them. First match wins in list order.

```sh
raco test test/review-tests.rkt test/model-routing-tests.rkt   # the chain, the report, the refusals
bash test/server-smoke.sh                                       # 7 more assertions in the reviews block
```

## Team-defined object metadata, and where text came from (LAY‑4/‑5, 12 Oct 2026)

Migration `0036-object-metadata` adds both columns at once: `repo_objects.attributes`
and `repo_text.spans`.

**LAY‑4 — what the team ASSERTS about a document.** `repo_objects` carried org,
team, owner, visibility and key and nothing a team could define, so project /
location / period / status had nowhere to live and Layer 3 had nothing to
aggregate over.

- Definitions are a **team setting** (`repo-fields:<team>`, beside branding in
  `instance_settings`); values are a **blob** on the object. Adding a field needs
  no migration — the call the prospect attributes model already made.
- **The validation vocabulary is literally the funnel's.** `field-problem` moved
  to `domain/fields/fields.rkt` and `beta.rkt` re-exports it, so there is one
  implementation rather than two that drift. Still `required` / `digits` /
  `minlength` / `maxlength` and deliberately **not a regex**.
- **A key the team has not defined is REFUSED, not stored** — the call an unknown
  theme token makes. A value nothing can display or filter on is how a team
  concludes the model is broken.
- Setting attributes MERGES, so writing one field cannot drop another, and an
  empty value clears one. `required` is checked on the merged result, so clearing
  a required field fails.
- **`?attr=key:value` on `GET /api/repo` is repeatable and applied AFTER the
  per-row `can?`** — a filter can only narrow what a caller may see, never widen
  it. `query-params` (plural) exists for this: `query-param` answers with the
  first value, which is right for a scalar and wrong for a stackable filter.
- The knowledge graph is NOT a substitute: it extracts what a document *says*,
  this is what the team *asserts*, and for an inspection record the second is
  authoritative.

**LAY‑5 — where the extracted text came from.** The one decision with a deadline:
adding it later means re-processing every document ever ingested.

- **An extractor may answer with two values or three**, the third being spans of
  `{start, end, page, bbox}`. Provenance is ADDITIVE — `extract-text` still
  returns two values for every existing caller, `extract-text/spans` returns
  three, and every plugin extractor written before LAY‑5 keeps working. That
  arity-tolerance is what stops LAY‑7's contract from breaking.
- `start`/`end` are character offsets into the text the SAME call returned; the
  bbox is in the extractor's own page units and the platform carries it without
  interpreting it, because only the renderer knows whether they are PDF points or
  image pixels.
- **A malformed span is dropped and the text is kept.** Provenance is an
  enrichment; losing a region must never cost a team the document. Spans past
  `EXTRACT-CAP` are dropped too — they could never resolve.
- **No built-in fills it yet** (`pdftotext` would need `-bbox-layout`; the reader
  that will have regions is an OCR plugin). The column exists before anything
  fills it, which is the whole point — the seam was the expensive half.
- `GET /api/repo-obj/<id>/spans?at=<offset>` resolves an offset to a region, which
  is how a reviewer jumps from an extracted value to where it was read.

```sh
raco test test/object-metadata-tests.rkt   # 10 cases: the vocabulary, the filter, span hygiene
bash test/server-smoke.sh                  # the "== object metadata ==" block, 11 assertions
```

## A plugin can claim a FILE FORMAT (LAY‑7, built 12 Oct 2026)

`kind-of` in `extract.rkt` was a fixed `cond` over text / markup / docx / pdf, so a
plugin could add a tool, a route, a workflow and a job kind — but not a reader.

- **`register-extractor!` from a plugin's `init!`**, keyed by content type, with
  the ownership rules `register-job-kind!` already had: two plugins cannot claim
  one type, re-registering your own is fine (the loader may run twice in one
  process). Ownership comes from `current-plugin`, which lives in the scheduler
  because job kinds needed it first; both registries read it.
- **A registration REPLACES the built-in for that type.** That is the point —
  claiming `application/pdf` is how a local OCR engine takes over from
  `pdftotext`.
- **An extractor is IN-PROCESS Racket** with the platform's own contract,
  `(in content-type) -> (values text-or-#f reason-or-#f)`. Reaching a non-Racket
  engine is its own business and shelling out is the established way — the
  built-in PDF reader is a pipe to `pdftotext`. Shipping bytes TO a subprocess is
  the other seam (LAY‑6's `repo.get`), for a plugin that is a tool, not a reader.
- **`EXTRACT-REASONS` is a CLOSED vocabulary**: `unsupported` / `missing-tool` /
  `needs-ocr` / `failed`. `doc_text` branches on two of them for named refusals
  and the indexer records any of them as processed-with-nothing, so a plugin
  inventing a fifth would arrive as a refusal naming something nothing explains.
  Anything else collapses to `failed`.
- **A plugin that raises, or answers with the wrong shape, is `'failed`** — never
  an exception. One plugin must not wedge a team's indexing, which is the rule the
  indexer already lived by for a bad FILE.
- **The cap stays the platform's** (`EXTRACT-CAP`): this feeds a search index, not
  an archive.
- `GET /api/plugins` reports each plugin's `extractors`. Worked example: an RTF
  reader in `plugins/example-tools/` — RTF because the platform genuinely cannot
  read it, and an unreadable document is invisible to search.

```sh
raco test test/extractor-registry-tests.rkt   # 9 cases: replacement, ownership, containment
```

## Out-of-process plugins reach the repository (LAY‑6, built 12 Oct 2026)

A sandboxed plugin could reach `notes.create` and `notes.list` and nothing else,
so a Python OCR or CV pipeline could read no bytes and write no result — while an
in-process Racket tool read blobs freely. **The asymmetry was the bug**, and every
domain pipeline the platform is for is out-of-process.

- `repo.get` (`files:read`), `repo.text` (`files:read`), `repo.put` (`files:write`)
  in `domain/oop/host.rkt`, behind the same **double gate** the notes capabilities
  use: the plugin must have DECLARED the scope and the caller must hold the
  permission. Neither half alone.
- **Bytes are base64 over the existing pipe.** Not a path — that would couple a
  plugin to the local store and leak its layout, and the blob store is
  deliberately never handed a principal. Not a presigned URL — that needs the S3
  listener and a second credential. Capped at `TMACH_MAX_UPLOAD`: a plugin is
  not a way past the limit the front door enforces.
- **`repo.text` reports a scan as an ANSWER**, `{text: null, reason: "needs-ocr"}`,
  not an error — that is the branch an OCR plugin exists to take, and it should
  not have to match on an error string to find it. (The `'needs-ocr` reason itself
  is LAY‑8.)
- **`repo.put` with `derived_from`** passes the source's visibility to `repo-put!`
  and THEN inherits the grants — do not reorder — and sets `#:derived?` so an
  opted-in trigger cannot fire on the plugin's own output.
- **`GET /api/plugins` gained a `sandboxed` key** with each plugin's declared
  scopes. They were absent entirely, so after granting repository access there was
  no way to audit who holds `files:write`. Kept as its own key because
  `loaded-plugins` is what `docs/reference/` is generated from.
- **`raco make` exiting 0 does not mean the module loads.** A definition that
  references a helper defined *below* it compiles and then dies at module init
  with "cannot reference an identifier before its definition". Load the module,
  don't just build it.
- Worked example: `oop-plugins/doc-reader/`, registered in `oop.json`. The
  capability table is documented in `docs/integrators-guide.md` §7b.

```sh
raco test test/oop-tests.rkt   # 8 cases: the double gate, provenance, the ceiling, end to end
```

## Offboarding and password hygiene (issue #54, built 5 Oct 2026)

Before this, `/api/members` had only `POST` and `GET`: a team could be joined and
never left, no role could be changed, and a password change revoked nothing. You
could not offboard somebody — and the one thing a person does when they think
their password is known did not help.

- **A password change revokes every SESSION, including the one making the call**,
  so the caller signs in again. **This is a behaviour change**: `server-smoke.sh`
  changed alice's password and kept using the same token, and had to re-login —
  the same shape as enforcing `required` on the funnel's fields.
  Machine credentials (`api`, `worker`) are deliberately spared: they are not
  reachable with the password, they are listed and revocable on their own, and
  killing a customer's worker because somebody rotated a password is the worse
  failure. A fresh token is NOT issued in exchange — that would let a narrowly
  scoped API token trade itself for a full `*:*` session.
- **`DELETE /api/members/:id` deactivates and revokes.** The membership row stays
  (an audit needs to know the person was there, and what they own still points at
  the user); `status = 'inactive'` yields no role, and `user-permissions` already
  returned `'()` without one, so the deny is the path that existed rather than a
  new one. Their tokens **for that team** are revoked in the same call: removing
  somebody whose credentials go on working is not removing them.
- **The last owner can be neither demoted nor removed** (409). A team with no
  owner cannot grant anybody the permission to fix it.
- **`POST /api/admin/users/:id/password`** (`instance:manage`) is the way back in
  for someone locked out — there is no mail transport, so an operator-assisted
  reset is the honest answer rather than a reset-link flow that cannot be sent.
- **Every one of these audits**, and the admin reset is attributed to the ACTING
  operator's team: `audit-list` filters `WHERE team_id = ?`, so an entry with no
  team is invisible. (`user.2fa.reset` has the same gap and was left alone —
  noted, not fixed, in this slice.)
- `GET /api/members` lists only ACTIVE memberships now.

```sh
raco test test/membership-tests.rkt   # 5 cases: roles, the last owner, revocation
bash test/server-smoke.sh             # the "== members and passwords ==" block, 21 assertions
```

## Human review in a workflow (LAY‑1…3, built 4 Oct 2026)

A workflow can park on a person. `domain/review/review.rkt` owns the decision
record; `docs/design/layered-operations.md` has the reasoning.

- **A `review` step never becomes a job.** `start-review!` writes the step row
  `waiting`, opens the review and sets the run `waiting`; nothing is queued, so a
  parked run holds **no concurrency slot** however long the specialist takes (the
  smoke asserts the queue is empty while it waits). `flow-advance!` only acts on a
  `running` run, so "parked" needs no timer and no in-memory queue — the rows are
  the state, as they already were.
- **`resume-from-review!` is installed as review.rkt's resume hook**, the same
  seam shape `repo-put!` uses for triggers, so the review module never learns what
  a workflow is. The dependency runs one way: run.rkt → review.rkt.
- **The verdicts are FROZEN** (`REVIEW-VERDICTS` in `spec.rkt`): approve / revise /
  reject. Same call as the binding sublanguage — the console renders each one, and
  a spec that invented `escalate` would be a verdict nothing can show. `on` names
  a step per verdict and `approve` is required; a null branch ends the run.
- **Four eyes (LAY‑3) generalises `l10n-review!`'s rule.** `author_user_id` NULL
  means the subject was model-produced — nobody's work — so anyone with
  `reviews:decide` may decide it, which is the machine-draft case and what lets a
  one-person team run a pipeline. With `four_eyes: true` the author is the run's
  initiator, who is then refused (403, not 400: the request is fine, the person is
  wrong for this item).
- **A rationale is required for `revise` and `reject`, not for `approve`.**
  Demanding one for a plain approval buys a field full of "ok"; sending work back
  is the case Layer 3 has to explain later.
- **A decided review is terminal.** Deciding again is a 409. A wrong decision
  wants a superseding record, not a rewrite — the grants table's rule.
- **`reviews:read` + `reviews:decide` go to MEMBER**, unlike `localization:review`
  which is an admin act. Reviewing is the specialist's job here; integrity comes
  from four_eyes, not from the role.
- Checklist **shape** is validated by `spec.rkt` (it is part of the spec);
  **answers** are validated at decision time by `review.rkt`. Unknown answer keys
  are refused rather than dropped.
- Cancelling a parked run cancels its pending review — no question left hanging.
- `reviews.run_id` is nullable so a standalone review needs no migration later,
  but only a run opens one today.

```sh
raco test test/review-tests.rkt   # 9 cases: parking, all three verdicts, four eyes, cancel
bash test/server-smoke.sh         # the "== reviews ==" block, 16 assertions
```

## Layered operations (LAY‑1…12) — all built

`docs/design/layered-operations.md` — a gap analysis from a civil-engineering RFE.
**All twelve are built**; each one's sections above carry the detail, and each
one's LIMITS are written down in the design doc rather than implied. What this
document is still worth reading for is the boundary it draws: the platform grows
SEAMS, a domain supplies CONTENT through them, and the test of the design is that
no civil-engineering requirement needs a core change.

One thing it named is deliberately NOT built and must not be: the `approve` step
kind (see the issue #54 section). And LAY‑12 does not mean manual annotation is
done — annotation STORAGE was its own item and nothing stores a region yet.

## The integrator's guide (`docs/integrators-guide.md`)

The document a downstream team follows to put THEIR product on TMach: theme
the console (branding tokens), ship tools, serve their own screens
(`plugins/<id>/bundle/`), back them with their own routes (`/api/x/<id>/…`), add
job kinds, and skin the funnel. `plugins/integrator-demo/` is the worked example
— one tool, two routes, a namespaced job kind, and a bundle screen that reads
`GET /api/branding` and maps the same theme tokens, which is how a customer's
palette reaches their own screens. `test/server-smoke.sh` asserts all four seams,
so the example cannot rot silently.

The guide states the gaps rather than papering over them: a plugin cannot add a
tab to the core console, individual TOOLS switch per team only
(`POST /api/tools/<name>`), and there is no hot reload. **Feature flags are NOT
per team only** — that line was stale from #63, which added the org and
instance layers, and #177 gave the instance layer a console card.

## Plugin routes and artifact results (slices 63–64, issue #15)

- **A plugin may `(provide routes)`**: `(list method path perm handler [doc]
  [auth])` per entry — five elements as it always was, with an OPTIONAL SIXTH,
  the auth. `'bearer` is the default and is what every route was; `'public`
  serves a caller who has no principal, which is what a calendar feed, an OPML
  URL somebody pastes into a reader, or a webhook receiver needs and what a
  plugin otherwise could not build. `'public` is DECLARED, never inferred from a
  path, so a route that does not say is authenticated rather than open. The
  handler is `(conn principal args) -> jsexpr` with `args` = `(hasheq 'params …
  'query … 'body …)`, and a PUBLIC handler is `(conn args)` — two arguments, so
  it cannot be handed a principal and cannot serve one team's data by accident.
  A public route also may not name a permission: there is no principal to check
  one against, and a declaration nothing enforces is #113's shape. Both refusals
  fail THAT plugin's load. The loader validates each entry at load (a bad one
  fails the plugin, not a request later) and the server mounts them at
  **`/api/x/<plugin-id>/<path>`** — the prefix is platform-fixed, so a plugin
  can never shadow a core route or another plugin's. A bearer route is wrapped
  in `with-auth` and its declared permission is checked through `require-perm`
  before the handler runs; a handler may of course check more. A
  `raise-user-error` is the caller's 400 on either door.
  Matched AFTER the core table (`match-routes` over `PLUGIN-ROUTES`, built by
  `install-plugin-routes!` after `load-plugins!` in main). They appear in
  `docs/reference/api.md` under "Plugin routes", with an Auth column, and in
  `GET /api/plugins` (`public_routes`). `plugins/example-tools` ships
  `word-count` as the worked example and `GET /ping` as the public one; the
  smoke pins GET/POST, 401, 400, the prefix and that an undeclared route is
  still 401.
- **A tool may return an artifact** (`domain/agent/artifact.rkt`): a hash with an
  `artifact` key `{kind, title, summary, content_type?, object_id?, version_id?,
  url?}` plus any keys a workflow step should bind. The three surfaces agree by
  construction: the model gets ONE line (`artifact->text`), the console gets the
  hash on the `tool_result` event and renders `artifactCard` (opens the document
  or follows the link), a workflow step keeps the whole value. Every
  document-pipeline output is one now (`obj-summary` in doc-tools.rkt), and
  `(out form result object_id)` still binds because the plain keys ride beside
  the artifact. `dispatch-tool` (string for the transcript) and
  `dispatch-tool/artifact` (text + the artifact for the event) share the checks.
- Kinds: document, table, text, link, image. An unknown kind is an error at
  construction — the console switches on it.
- **An out-of-process tool may answer with STRUCTURE** (issue #46): the protocol's
  `result` message takes an optional `result` jsexpr beside `text`. Returning only
  `text` made every such answer a JSON *string* by the time a workflow bound it,
  so a step needed an in-process shim to parse what the platform had just
  stringified. The platform never guesses that a string was meant to be JSON — the
  plugin says so by sending `result`.
- **A plugin may register a JOB KIND** (issue #21), through `init!` — the
  documented route, not a fourth `(provide …)`. The loader binds the plugin's id
  while `init!` runs, and the kind must be named **`x.<plugin-id>.<name>`**, the
  same platform-fixed prefix routes get; a violation fails THAT plugin's load.
  Re-registering your own kind is fine (the loader may run twice in one process);
  a name someone else owns is not. The registry records the owner, so
  `GET /api/plugins` and `plugins.md` report kinds per plugin — do not go back to
  a before/after diff in the loader, which makes a kind look like nobody's on a
  reload. A **remote** kind now REQUIRES `#:validate`: there is no in-process
  handler to be strict for it. A plugin kind inherits everything from the row
  (team, user, cap, quota admission, org gate, cancel, lease) and nothing from
  the plugin. Worked example: `x.example-tools.word-count`.
- **An authenticated page needs a TICKET to be opened** (issue #43). The bundle
  route wants a bearer and a browser navigation carries none, so
  `POST /api/x/<id>/bundle-ticket` mints a short-lived ticket bound to (principal,
  plugin); `?ticket=` opens the page and the response sets it as a cookie scoped
  to `/api/x/<id>/bundle/` so sub-resources load. Deliberately NOT a session
  cookie issued at sign-in: the JSON API keeps its no-cookie, no-CSRF-surface
  property. The console links a plugin with a `bundle/` directory from the Usage
  tab (`pluginOpen`, which opens the window BEFORE awaiting — a popup blocker
  refuses one opened after).
- **`query-param`'s default is `""`, and an empty string is TRUE in Racket.** `(or
  (query-param req 'x) fallback)` therefore never reaches the fallback — which is
  how every bundle sub-resource 401'd on its cookie the first time.
- **Two bundle directories, and the difference is who may read them** (issue #20).
  `plugins/<id>/landing/` is PUBLIC at `/beta/bundle/<id>/` (the funnel a prospect
  is linked to, `public, max-age=300`). `plugins/<id>/bundle/` is the
  AUTHENTICATED one at **`/api/x/<id>/bundle/*path`** — bearer required,
  `private, no-store` + `Vary: Authorization`. `bundle/` is reserved by the
  platform under every plugin's prefix and core routes match first, so a plugin
  cannot claim it. The bundle is code, one copy for everyone; anything per-org
  comes from the plugin's API routes. Assets ship IN the bundle — `CONSOLE-CSP`
  is same-origin, so a CDN script or font is blocked.
- **A `..` segment is a SYMBOL, not a string.** Racket's URL parser gives `'up`
  (and `'same` for `.`), so joining or matching a path as strings raised — the
  public bundle route answered **500** instead of its intended 404, invisible for
  a year because curl collapses `../` unless you pass `--path-as-is`. `request-path`
  in `pkgs/web-kit/main.rkt` normalizes both to `".."`/`"."`; keep traversal
  assertions on `--path-as-is`, and add the percent-encoded (`%2e%2e`) and nested
  (`a/../../`) forms — the plain one alone proves nothing.

## A project is a key prefix (PATH‑1…10, issue #239)

Built 2 Nov 2026. `repo-prefixes` + the one prefix-window spelling in
`repo.rkt`; `#:key` reaching `documents-create`; `?prefix=`/`?immediate=1` and a
`folders` field on two listings; `pathNav` in the console. **No migration, no new
route, no new permission.** Decisions PATH‑1…10 in `docs/design/decisions.md`.

```sh
raco test test/document-paths-tests.rkt                              # 8 cases, four controls
DATABASE_URL="postgres://…" raco test test/document-paths-tests.rkt  # the dialect half — see below
bash test/server-smoke.sh                                            # the "#239" block, 16 assertions
bash test/e2e/validate.sh                                            # §5c — the folder strip, in a browser
```

- **THE STORAGE ALREADY DID THIS AND TWO SURFACES DID NOT**, so the honest first
  sentence is never "the repository cannot do paths". `valid-key?` has taken any
  `/`-separated key since slice 49 and `?prefix=` has filtered on it since.
  **`put-doc!` has taken `#:key` since the fold and BOTH layers above it dropped
  it** — #113's shape, a capability one level down that nothing could reach.
- **A PROJECT IS A PREFIX AND NOTHING IS STORED ABOUT IT** (PATH‑1). The folder
  list is DERIVED from the keys that exist, which is `available` locales' rule, so
  a project cannot be empty and stops existing with its last object. A named row
  was declined on direction rather than cost: a prefix can later gain a row, a row
  cannot be un-invented.
- **A KEY ENDING IN `/` IS A FOLDER** (PATH‑3), because the console sends the
  project it is looking at and `levee-7/` as a literal key is REFUSED for its
  empty last segment — so the obvious spelling of "put it here" had to mean
  something. Absent or blank still composes `documents/<slug>-<id8>.md`.
- **`escape-like` HAD BEEN PRODUCING A PATTERN THAT MATCHED NOTHING ON SQLITE**
  (PATH‑9), and #239 is the feature that would have met it on day one. Escaping a
  prefix means nothing unless the statement NAMES an escape character, and the
  dialects differ in OPPOSITE directions — PostgreSQL's LIKE takes backslash with
  no clause, SQLite has none unless named — so every prefix holding an `_`
  answered empty on the default dialect, in `repo-list`, in `repo-count` (a page
  that reads as the last one) and in `DELETE /api/repo?prefix=` (deletes nothing,
  reports success). `voice-tools.rkt` had a third spelling that escaped nothing.
  **Measured on real SQLite before writing anything**; one home now,
  `LIKE-ESCAPED` + `prefix-pattern` + `deep-pattern`. Never write `key LIKE ?`
  over a user prefix again.
- **THE DOCUMENTS WINDOW IS THE CONTENT TYPE NOW** (PATH‑4), which follows from
  freeing the key rather than being a separate choice: a prefix-keyed window
  loses every filed document, so the tab's default view would hide half of them.
  So an uploaded `.md` appears there (it IS a text document — the fold's own
  point) and a DERIVED one does not, because `doc_render` writes `<key>.form.md`
  — `REPO-NOT-DERIVED`, CLS‑26 at a third lister.
- **`type` ON A SEARCH HIT DECIDES AN AFFORDANCE, NOT A CATEGORY, AND A TEST SAID
  SO** (PATH‑5). The console offers Download only on a `file` row and uses the
  title as the download filename, so swapping the prefix test for the content type
  alone would have **silently removed the download button from every uploaded
  `.md`** — `index-tests.rkt` reported it. The question is *does this row have a
  human TITLE to show instead of a path?*, and `title-like?` answers it from the
  row: markdown, non-empty filename, no `/` in it (`repo-put! #:filename key` is
  what several callers do), and not the key's own basename. Four clauses, four
  shapes that really occur, all pinned.
- **THE FOLDER LIST APPLIES `can?` WHERE `repo-count` DOES NOT** (PATH‑6): a
  count is a count, a folder NAME is somebody's words (`legal/acme-dispute/`).
  What makes it affordable is that ONE READABLE OBJECT SETTLES A FOLDER — "may I
  see anything in here", not "how many" — so an ordinary tree costs one `can?` per
  folder. `truncated` reports BOTH bounds (the key window, and the probe budget).
- **`?immediate=1` IS WHAT MAKES A FOLDER A FOLDER**, and it has a cost worth
  knowing: at the root it correctly hides everything inside a folder, so **an
  upload into a folder lands invisibly** unless the view follows it. It does now
  (PATH‑10) — found by the e2e gate, two screens from the cause.
- **A FIXTURE THAT CHANGES GLOBAL STATE PUTS IT BACK, IN A BROWSER TOO.** This
  slice's own e2e block left both tabs standing in a folder and failed five
  assertions in the pipeline section. Same shape as the smoke fixture that minted
  a second team owner and broke a membership block 300 lines below.
- **There is NO MOVE** (PATH‑8): in a content-addressed store it is a new object
  plus a delete, which breaks every grant, derivation row and presigned link
  pointing at the old id. The edit form says so rather than offering a field that
  cannot work.
- **`pregexp` HAS NO `\n` ESCAPE, and a doubled backslash in a Racket string
  reaches the engine as backslash-then-n** — `read-syntax: illegal alphabetic
  escape`, at READ time, before any case runs. Third appearance; a SINGLE
  backslash in the string literal is a real newline and is what a character class
  wants.
- `file-name-from-path` is `racket/path`, not `racket/base` — `directory-list`
  already answers relative paths, so it was not needed at all.

## Tags on a note (TAG‑1…10, issue #245)

Built 2 Nov 2026. Migration `0068-note-tags`; the tag rules and the one write
path in `domain/notes/notes.rkt`; `domain/notes/note-tools.rkt` for the model
half; `?tag=` on `GET /api/notes`, `GET /api/note-tags`, and
`POST /api/notes/:id/autotag`. **No new permission** — tags are part of a note,
so `notes:read`/`notes:write` already govern them. Decisions TAG‑1…10 in
`docs/design/decisions.md`.

```sh
raco test test/note-tags-tests.rkt                              # 20 cases
DATABASE_URL="postgres://…" raco test test/note-tags-tests.rkt  # the whole file, both dialects
bash test/server-smoke.sh                                       # the "#245" block, 21 assertions
bash test/e2e/validate.sh                                       # §3b — the tag UI in a browser
```

- **IT IS #239's QUESTION ABOUT THE OTHER TABLE, so it is answered the same way**
  (TAG‑1): a tag is a ROW binding a word to a note, and the team's tag list is
  DERIVED (`SELECT DISTINCT`) rather than stored. A tag cannot be empty and stops
  existing when its last note drops it. A curated `tags` table buys renaming and
  a description and cannot be un-invented; a prefix could later gain a row and so
  can this.
- **A JOIN TABLE, AND PERF‑5 IS WHY** (TAG‑2). The feed queue's `,racket,ops,`
  with a `LIKE` (QUEUE‑6) is the other precedent and it earned that shape by
  needing to order on its own columns. Here the operations are "list this team's
  tags" and "filter by tag", and the delimited column answers the second with
  `LIKE '%,x,%'` — a LEADING wildcard, which PERF‑5 MEASURED as unable to use its
  index at all.
- **NOT LAY‑4's `field-key?`** (TAG‑3): `^[a-z][a-z0-9_]{0,39}$` cannot express a
  Japanese tag and this console ships `ja`. The rule is the knowledge graph's
  dedup — downcase, collapse whitespace — minus its company-suffix list. Stored
  normalized, because a tag is a FILTER KEY and not prose (CLS‑15 at a third
  asker). A control character is REFUSED, never stripped: stripping stores a
  different tag from the one somebody asked for.
- **`?tag=` READS THROUGH `query-params`, PLURAL** (TAG‑5) — `query-param`
  answers the FIRST value, which is right for a scalar and wrong for a filter
  meant to stack. LAY‑4's `?attr=` paid for that distinction already. Applied
  AFTER the per-row `can?`, so a filter can only narrow.
- **THE DERIVED LIST APPLIES `can?` WHERE `repo-count` DELIBERATELY DOES NOT**
  (TAG‑6, PATH‑6 at a second asker): a count is a count, but a tag is somebody's
  words, so a tag living only on a colleague's private note must not appear in
  your list. One readable note settles a tag. The same rule governs what the
  MODEL is shown.
- **THE WRITE PERMISSION IS CHECKED BEFORE THE MODEL IS CALLED, and the HTTP
  smoke found it** (TAG‑8). The call sits between a read and a write, so the
  first version let a viewer spend a model request and the team's budget and then
  refused them — with a message about the model rather than about their
  permission. **Asserted with a VIEWER**: a member holds both permissions, so the
  same assertion against one passes against a server that checks nothing, which
  is HELP‑7's lesson with `chat:use`.
- **A PROPOSAL ADDS AND IS HELD TO THE SAME RULES A PERSON'S TAGS ARE** (TAG‑7).
  **The reply's schema requires an ARRAY and says nothing about its ITEMS, and a
  test established that**: with `items: {type: string}` one number makes the whole
  reply invalid, four good tags are thrown away for the fifth, and the per-item
  check that exists to drop exactly that element is unreachable dead code. The
  schema is OPEN (JUDGE‑6), so a model that adds `"reasoning"` keeps its tags.
- **`exn:fail:misconfigured` IS A 500 UNDER #123, SO THE ENDPOINT TRANSLATES IT.**
  "No model configured" is raised that way for WF‑14's reason — a fan-out must
  fail on its FIRST child rather than report it once per note — and on a
  synchronous endpoint #123 answers `{"error":"internal error"}`. An operator one
  variable away from a working feature must not be told that. Translated in
  `ep-notes-autotag` and nowhere else.
- **`note-autotag!` ANSWERS THREE VALUES ALWAYS**, `(values #f '() '())` for a
  note that is not there. A bare `#f` for the miss and three values otherwise is
  a result arity mismatch at every destructuring call site — the trap this file
  records five times, and the HTTP smoke caught it as a 500 on all three autotag
  assertions.
- **THE DOCS CLI NEEDED THE TOOL MODULE BY HAND**, the `repo_retrieve` trap
  again: `note_autotag` is registered by `note-tools.rkt`, which the SERVER
  instantiates through `server/api/content.rkt` and no plugin owns, so without a
  line in `cli/telemachus-docs.rkt` it is live on every instance and absent from
  `tools.md` with the drift gate green.
- **A `pregexp` in a console test takes a REAL newline, not `\n`**, and `.` does
  not cross one without `(?s:)`. A region taken by POSITION (`regexp-match-positions`
  plus `substring`) needs neither — third appearance of that escape trap.
- **Not built, by #87's own slicing**: a BACKFILL over a team's notes is a `map`
  workflow and its own slice, exactly as CLS‑1 and CLS‑24 were two. Tags do not
  reach `search-all` either.

## A note's body may be org markup (ORG‑1…6, issue #246 slice 1)

Built 5 Nov 2026. Migration `0073-note-format`; `NOTE-FORMATS` and
`format-problem` in `domain/notes/notes.rkt`; `escBody`, `orgRender` and
`bodyRender` in `static/console/15-editor.js`. **No new route, no new permission,
no feature switch and no new table.** Design:
`docs/design/org-notes-and-note-graph.md`, which also specifies slices 2–4 —
read **ORG‑14** before anybody draws an authored edge beside a derived mention.

```sh
raco test test/note-format-tests.rkt                              # 11 cases
DATABASE_URL="postgres://…" raco test test/note-format-tests.rkt  # the ALTER TABLE half
raco test test/console-tests.rkt                                  # the one-escape and both-directions rules
bash test/server-smoke.sh                                         # the "#246 slice 1" block, 18 assertions
bash test/e2e/validate.sh                                         # §3c2 — the org renderer, in a browser
```

- **WHAT "ORGMODE COMPLIANT" MEANS WAS DECIDED WITH THE OWNER, AND WHAT WAS
  DECLINED IS THE LOAD-BEARING HALF.** A note's body may be org markup and a note
  imports and exports as `.org`; **a note stays ONE FLAT BODY**. The org
  **outliner data model** — a headline tree per note, `:PROPERTIES:` drawers,
  TODO keywords, `SCHEDULED`/`DEADLINE` as typed dates — is declined, because
  that is not a format change: a note would stop being a flat body and
  `search-all`, `15-editor.js`, `note_tags`, `note-tools.rkt` and #247's own node
  set would all change shape with it. It is a second resource and a different
  issue.
- **THE FORMAT IS DECLARED AND NEVER AUTO-DETECTED** (ORG‑1), which is the
  tempting version and is wrong on its first line: a body beginning
  `* something` is a valid Markdown bullet **AND** a valid org headline, and the
  two render completely differently — so a detector would silently change what
  somebody's note looks like, and change it again the next time they edited that
  line. `test/note-format-tests.rkt` has that exact body in its pre‑0073 row.
- **THE DEFAULT IS `'markdown'` AND THAT IS THE WHOLE OF THE UPGRADE PROMISE**
  (ENVN‑1, DEL‑9, PULL‑15a, MAIL‑26 again). Every note that exists is Markdown
  and `mdRender` is the only renderer the e2e gate's §3c sanitiser case covered.
  The column carries a DEFAULT rather than a backfill, and `format` is on every
  read — RED‑20's shape, which is what makes a default of Markdown honest rather
  than quiet.
- **CONVERTING IS A DECLARATION, NEVER A REWRITE** (ORG‑2). `PUT /api/notes/:id
  {"format":"org"}` changes how the body is RENDERED and does not touch the body.
  Running the org renderer over Markdown source produces a readable mess rather
  than an error, which is honest and **reversible** — where a conversion is
  neither, and one that got a single construct wrong would have eaten the only
  copy. Asserted byte for byte, both ways, in the unit suite and over HTTP.
- 🔑 **`escBody` IS THE ONE ESCAPE NOW, BECAUSE THE ORDER IS A RULE WITH TWO
  ASKERS** (ORG‑3). ED‑4's rule is escape FIRST, so the block and inline rules
  run over already-escaped text and emit a closed tag set; with a second renderer
  that reasoning would have been spelled twice. It is also where **NUL is
  removed**, and that is not cosmetic: both renderers lift blocks out of the text
  and put them back through a `\u0000X<n>\u0000` sentinel, so a body containing
  one of those sequences could make the restore swap in a different block. In
  `mdRender` that is a rendering oddity (what goes back is already-escaped text
  from the same body); `orgRender` restores an `<a href>` built from a validated
  URL, so there the sentinel is load-bearing.
- 🔑 **THERE IS NO `ORG_SCHEMES`, and `console-tests.rkt` counts.** A second copy
  of the URL scheme allowlist is the one divergence in this renderer that is a
  **stored XSS** rather than an ugly paragraph, so `mdSafeUrl` is spelled exactly
  once and both link rules consult it — `executor-can-run?`'s drift in the worst
  available place. The test asserts ONE `function mdSafeUrl` and ONE
  `const …SCHEMES` in the whole console.
- **THE SUBSET IS STATED AND EVERYTHING OUTSIDE IT RENDERS AS ITS OWN TEXT**
  (ORG‑4), which is the honest failure for a preview. In: headlines `*`…`******`;
  `-`/`+`/`1.` lists; `#+BEGIN_SRC`/`#+BEGIN_EXAMPLE`; `*bold*` `/italic/`
  `_underline_` `=verbatim=` `~code~`; `[[target][description]]` and
  `[[target]]`; tables with a `|---|` separator; `#+TITLE:` and `#+FILETAGS:`;
  `:tag:tag:` trailing a headline. Out: babel of any kind, `#+INCLUDE:`,
  property drawers and TODO keywords, footnotes, LaTeX fragments, and timestamps
  as a data type. A property drawer renders as `:PROPERTIES:` — asserted, so the
  failure cannot quietly become "it disappeared".
- **ORG'S EMPHASIS BORDER RULES ARE IMPLEMENTED, AND A URL IS WHY.** `/italic/`
  written as a naive `/(.+?)/` turns every `https://example.test/a/b/c` in a
  paragraph into italics, and that is a real body rather than a corner case. So
  `ORG_PRE`/`ORG_POST` are org's own pre/post character classes plus the
  no-whitespace-at-the-inner-edge rule. **THE CLASSES NAME WHAT IS IN THE
  ESCAPED TEXT, NOT WHAT THE AUTHOR TYPED**: by the time they run a source `"`
  is `&quot;`, so the character actually preceding a marker after a quoted
  phrase is `;`, and `;` is in the pre-class for that reason and no other.
- **`#+INCLUDE:` IS REFUSED BY NAME AND VISIBLY** (ORG‑5). In real org it reads a
  file from the filesystem — an LFI with the author's own note as the weapon —
  and rendering it as plain text would be safe and would leave an operator
  wondering why the content never appears. Same call as an unknown theme token
  and an unknown classifier backend. **The refusal does not echo the path it was
  asked to read**, which is asserted: it is about the directive, not about a file.
- **AN INTERNAL LINK IS A MARKED SPAN AND NOT AN ANCHOR, deliberately** (ORG‑6,
  as far as slice 1 goes). Nothing resolves a note id or a title yet (`note_links`
  is slice 2) and the console's router has no note route, so an `<a>` would be a
  link that goes nowhere — worse than a marker that says what it is. An
  `http(s)`/`mailto:` target IS an anchor, through the shared allowlist, so
  `[[javascript:alert(1)][click]]` **and its entity-encoded form** are refused by
  exactly the rule that refuses them in Markdown.
- **THE RENDERER IS TESTED AT RUNTIME, NOT BY A SOURCE SCAN.** A Markdown
  renderer is effectively a sanitiser, so "does it escape" is a question about
  what the code COMPUTES; §3c2 of `demo-validate.mjs` calls the real function on
  the real page with 21 inputs. `note-format-tests.rkt` says so at the top rather
  than leaving a reader to wonder where the renderer's coverage is.
- 🔑 **`edSetFormat` DOES NOT CALL `renderTab()`, AND THE E2E GATE IS WHAT
  ESTABLISHED THAT IT MUST NOT.** The first version did, and a tab render
  rebuilds the form's plain inputs from the template — so switching the format
  **silently discarded the title somebody had just typed** and the note was
  created under the template's own placeholder. The editor's TEXT survives a
  render because it lives in `S` (#180); a plain `<input>` does not. So the two
  things the format decides are repainted in place: the preview through
  `edInput`, which is already the one place that knows which renderer a pane
  wants, and the export label by id. CARD‑2's rule one level down — a partial
  update is not a render pass — and it is cheaper than the render it replaces.
  **Recorded rather than fixed: `edToggle` and `edZen` still call `renderTab()`,
  so the toolbar's view buttons lose a typed title the same way.** That is
  pre-existing and it is the whole Notes form's question (title, tags and
  visibility are all plain inputs), not the format control's.
- **THE FORMAT SEEDS THE EDITOR AND IS NOT RE-ASSERTED ON EVERY PASS**, and
  getting that wrong makes the control unusable rather than merely odd:
  `edSetFormat` re-renders, so an `editorHTML` that re-read the note's stored
  format on each pass would put it straight back and the dropdown would appear to
  do nothing. Opening a note is what sets it (`edReset`), exactly as the body
  text already worked. Pinned, because it is invisible in review.
- **THE CONSOLE'S `NOTE_FORMATS` AND THE DOMAIN'S `NOTE-FORMATS` ARE GATED IN
  BOTH DIRECTIONS.** A console offering a third option produces a refusal naming
  a format whose origin nobody can see; a console missing one makes a format
  unreachable from the only surface that writes notes. #113's shape, with the
  `UNREACHABLE-BY-DESIGN` remedy — and the ORDER is pinned too, because Markdown
  is the column's default and so is the option a new note opens with.
- **A format BADGE is drawn only for an org note.** "markdown" on every note that
  has ever existed is noise about the default; this console's own rule (PULL‑11e,
  RED‑20) is that a field is worth drawing when it tells a reader something they
  could not assume. The **export label follows the format** for the same reason —
  `edExport` writes `.org` for an org note, and a button reading "Export .md"
  that produces a `.org` file is the quietly wrong detail these notes keep
  catching.
- **A NEW CSS CLASS WAS GREPPED FOR FIRST** (#178's lesson): `.org-link`,
  `.org-refused`, `.org-title`, `.org-filetags` and `.ed-fmt` all have rules in
  the shell. A class that matches nothing fails nothing and ships a bare
  user-agent element. **The shell is cached at startup, so a live box needs a
  RESTART** for those rules; `static/console/*.js` is read per request.
- **THE FORMAT IS NOT A CAPABILITY**, so there is no permission and no feature
  switch: both renderers ship on every instance. A plain member writes an org
  note with the `notes:write` they already hold, and a viewer still cannot write
  one — asserted with a VIEWER, because a member holds both permissions and the
  same assertion against one passes against a server that checks nothing
  (HELP‑7's lesson, now in its fourth place).
- **An org note's markup is in its body, so a keyword search for `[[` matches
  it.** Stated rather than fixed: stripping markup before indexing would mean a
  second parser on the write path, and the alternative nobody wants is a search
  that cannot find text that is on the screen.
- **`escBody` IS BEHAVIOUR-PRESERVING FOR `mdRender`, AND THAT WAS CHECKED BY
  RUNNING IT** rather than argued — all ten of §3c's Markdown cases produce
  byte-identical output before and after. **And the existing test caught the
  change**: `console-tests.rkt` asserted `esc(String(src` inside `mdRender`, so
  the refactor failed it, correctly. The test was strengthened to the new
  one-escape rule rather than weakened to suit the refactor.
- **Not built at this slice, by the design's own slicing**: `note_links` and the
  extraction (slice 2, and it is #247's prerequisite), the `.org` interchange
  (slice 3, ORG‑11), the graph (slice 4, ORG‑13/‑16), ORG‑12's `#+FILETAGS:`
  authority and its `note_autotag` refusal, and ORG‑15's backlinks. ORG‑12 is
  why this slice asserts that **tags and the format do not interact** — saying so
  is what makes the next slice's change visible as a change.

## What a note links to (ORG‑7…ORG‑10, ORG‑15, issue #246 slice 2)

Built 5 Nov 2026, which gives **#247 its edge set**. Migration `0074-note-links`;
`domain/notes/org-links.rkt` (the syntax and the fold, no dependencies); the
extraction and the two reads in `notes.rkt`; `GET /api/notes/:id/links`. **No new
permission and no feature switch.**

```sh
raco test test/note-links-tests.rkt                              # 19 cases, ten controls
DATABASE_URL="postgres://…" raco test test/note-links-tests.rkt  # the fold half, both dialects
bash test/server-smoke.sh                                        # the "#246 slice 2" block, 24 assertions
bash test/e2e/validate.sh                                        # §3c3 — the panel and the broken marker
```

- 🔑 **THERE IS NO `dst_note_id` COLUMN, AND ORG‑8 NAMED ONE.** The decision is
  kept exactly — a broken link is stored as broken, with its raw target, and
  reported — and the column is not what keeps it, because a stored resolution is
  a copy of a decision the NOTES change underneath it. Two things decided it:
  deleting the target leaves every stored id a lie until something nulls it, and
  **somebody writes `[[Levee 7 survey]]` BEFORE creating that note**, which is
  exactly how org-roam is used — a stored NULL never heals, so the link would
  stay broken for ever while the note it names sat in the same team. Healing it
  means re-resolving on create, on rename AND on delete; that is RG‑23's,
  TAG‑1's, PATH‑1's and `missing`/`stale`'s shape. **The forward-link case has
  its own test and it is the one that decided the migration.**
- **ORG‑7 IS SATISFIED IN FULL BY THE SPLIT, and what PERF‑5 measured is the
  thing to re-read.** The expensive half — parsing a body — happens on WRITE;
  PERF‑5's measurement was a **leading-wildcard `LIKE` over bodies**, not a
  lookup, so resolving a stored target by an indexed equality at read time is not
  what it ruled out. `target_fold` is deliberately not the drift shape it
  resembles: it is a pure function of `raw_target`, written beside it in the same
  INSERT, and neither is ever rewritten — so they cannot come apart. A resolution
  can, which is why it is the one thing not stored.
- 🔑 **ORG‑8 IS REPORTED AND ORG‑9 IS SILENT, AND THEY LOOK DIFFERENT ON
  PURPOSE.** A broken link comes back with its target as written and a reason
  (`missing`, or `ambiguous`); an edge whose far end the caller may not read is
  **dropped with no count, no placeholder and no field**. "There is a note here
  you may not read, and this one links to it" is an existence oracle on a
  colleague's private note. So there is deliberately **no `withheld` figure**,
  where CLS‑27 and VEC‑29 both report one — that is the difference between a
  bound somebody should know about and a fact about somebody else's note. Both
  directions are controlled, and the test asserts the private note's title
  appears NOWHERE in the answer, which is stronger than a count.
- **ASSERTED AS A PLAIN MEMBER, not as the operator**, who passes everything
  team-tier — so the same assertion against `$OP` would pass against a server
  that checks nothing. HELP‑7's lesson, now in its fifth place. And the OWNER's
  own read is asserted to carry the edge, or the member's silence would pass for
  an edge that was never extracted.
- **ORG‑10 IS TRUE BY CONSTRUCTION RATHER THAN BY A CHECK.** `notes.id` is
  instance-global, so a resolution written in SQL without the team clause would
  resolve another team's note. `team-note-index` holds this team's notes and
  nothing else, so a cross-team id simply does not match and comes back
  `missing` — the reader learns their own link does not work and learns nothing
  about whether an id elsewhere in the instance exists (`repo-get`'s collapse).
  Controlled by widening the index's `WHERE`.
- **AN AMBIGUOUS TITLE IS A BROKEN LINK THAT SAYS SO** (ORG‑6), never one of the
  candidates: titles are not unique, so picking one would make a link mean a
  different note depending on which was created first. It is also why org-roam
  links by id. **And the BACKLINK by title goes with it** — such a link resolves
  to neither note, so reporting it would put a backlink on a note the link does
  not reach. An ID backlink still counts, which is what separates the two
  spellings.
- **ONLY AN ORG NOTE HAS EDGES**, so converting org → markdown is what clears the
  rows and markdown → org is what fills them, with **no second mechanism for
  either**. `[[target][description]]` is org syntax and Markdown wiki-links were
  declined as a product question (RG‑5's parked note, which #246 answered for org
  and not for Markdown). Extraction therefore runs whenever the BODY **or** the
  FORMAT moves; the TITLE is deliberately outside it, because a title changes
  what OTHER notes resolve to and that is read-time.
- **ONE ROW PER DISTINCT TARGET, deduped by fold, keeping the FIRST label.** An
  edge is a relation between two notes and two mentions of it are one relation —
  which is also what bounds a note's row count by its distinct targets rather
  than by how often somebody repeated themselves. What is given up is stated:
  "how many times does this note mention that one" is not a question this table
  can answer, and nobody has asked it.
- **`MAX-NOTE-LINKS` IS 500 AND IS REFUSED BY NAME**, `tags-clean`'s call at a
  second asker — a silent drop is an edge that never appears in a graph with
  nothing saying why. The refusal is inside the body's transaction, so a note
  with too many links leaves nothing behind (controlled by removing the
  transaction). **Slice 3's import of somebody's real org files is the thing most
  likely to meet it.**
- **`fold-key` IS ONE RULE WITH TWO ASKERS and it lives in the module that may
  not require the other.** A #245 tag and a link target are the same question — a
  human-typed string matched case- and whitespace-insensitively, which is TAG‑3's
  own argument — so `tag-normalize` delegates to `org-links.rkt`, which has no
  dependencies. The behaviour is byte-identical, and `note-tags-tests.rkt`'s
  pinned outputs are what say so from the other side.
- **TWO PARSERS FOR ONE SYNTAX, AND THERE HAVE TO BE.** `orgRender` draws the
  link in JavaScript and this reads the edge out of the body in Racket, so they
  cannot share an implementation — `repo-readable?`'s situation. What must agree
  is the **external-scheme set**: `EXTERNAL-TARGET` carries the pointer to
  `MD_SCHEMES` and the unit test pins the same inputs the e2e gate's §3c2 block
  hands the renderer. A `javascript:` target is deliberately NOT in that set — it
  becomes an ordinary internal target that resolves to nothing, which is honest,
  since the renderer already refuses to make it an anchor and a third category
  would be a rule with one member.
- **ITS OWN ROUTE, NOT A FIELD ON `GET /api/notes/:id`**, which is the shape
  `/api/repo-obj/:id/annotations`, `/processing`, `/derivations` and `/spans` all
  take. The note GET is the LISTING's own shape, and ORG‑9 asks `can?` per edge —
  folding this in would make an N-note read O(N × edges) on a path that already
  does per-row `can?`. It rides the Notes tab's existing `Promise.all` round, so
  it costs no extra latency there. **Above `/api/notes/:id` in `routes.rkt`**, or
  that pattern swallows it (`/api/reviews/stats`' lesson).
- 🔑 **THE TWO COLUMNS OF THE PANEL ARE GATED DIFFERENTLY, AND THE E2E GATE IS
  WHAT ESTABLISHED THAT.** Outgoing links exist only for an org body; **backlinks
  exist for ANY note**, because a Markdown note is linked to by an org one just
  as readily. Gating the whole panel on the note's own format hid every backlink
  on every Markdown target — which is most of a team's notes. With neither there
  is no panel at all, rather than an empty heading about a feature that does not
  apply.
- **THE RESOLUTION MAP'S KEYS ARE THE ESCAPED TARGETS, in one place.** By the
  time `orgRender`'s rules run a source `&` is `&amp;`, so a map keyed on what
  the server stored would miss every target containing one. `linkResolution` in
  `03-tabs.js` escapes each key once; the renderer's second argument is OPTIONAL
  and its absence is slice 1's behaviour exactly, which is what the §3c2 probes
  depend on. Both halves have a browser case, including the ampersand.
- **THE TEAM'S NOTE INDEX IS THE BOUND, and it is stated rather than hidden.**
  One links read is one indexed scan of five small columns over the team's notes,
  plus one or two indexed `note_links` queries. The alternative — a
  `lower(title)` join in SQL — is deliberately not taken, because the two
  dialects do not fold non-ASCII the same way and this console ships `ja`.
  ORG‑16 caps the graph at a few dozen nodes anyway.
- **A TEXT SCAN MUST LOOK AT THE CONSTRUCT IT IS ABOUT — fifth appearance.** A
  console assertion that nothing reports a withheld edge grepped the whole file
  and matched the agent's unrelated `tools_withheld` event. It asks the panel's
  own function body now.
- **Not built at this slice**: ORG‑11/‑12's `.org` interchange (slice 3, and
  ORG‑12's `#+FILETAGS:` authority is what makes `note_autotag` refuse an org
  note), and ORG‑13/‑14/‑16's drawing (slice 4). The console's inline markers are
  not navigable either — the router has no note route, so that lands with the
  graph.

## ORG‑9 did not hold: an unreadable link target was an oracle (ORG‑9a)

Found 7 Nov 2026 by reading `resolve-target` before building #247's graph on it.
`domain/notes/notes.rkt`. **No migration, no route change, no new permission.**

```sh
raco test test/note-links-tests.rkt   # 20 cases; the control bites in THREE
bash test/server-smoke.sh             # the ORG-9 block, 7 assertions
```

- 🔑 **THE RULE WAS ENFORCED BY DROPPING THE EDGE, AND THAT IS THE ORACLE,
  BECAUSE ORG‑8's REPORT IS THE BASELINE.** Silence is itself a signal. Measured,
  on a team where the owner has a private note titled "Secret plan" and a plain
  member has neither: `[[Secret plan]]` answered **`()`** and
  `[[No such thing]]` answered **`broken`/`missing`** — so the member learns from
  the ABSENCE of a marker that a note with that title exists in their team and is
  not theirs.
- 🔑 **AND THE SECOND ORDER NEEDED NO COMPARISON AT ALL.** Once the member
  created their OWN note of that title, two notes shared the fold and the link
  answered **`ambiguous`** — which states outright that there is another note of
  that title they cannot see.
- **THE FIX IS PLACEMENT, NOT A NEW RULE: `team-note-index` IS THE CALLER'S
  VIEW.** An unreadable target is then not in the index and resolves exactly as a
  nonexistent one does, and the caller's own note is the unique holder of its
  fold in the only view that matters. **ORG‑10 had already applied this rule
  inside `resolve-target` for a CROSS-TEAM target** ("treated exactly as a
  nonexistent one"), so what was missing was that rule reaching the case written
  beside it. `repo-get`'s collapse.
- 🔑 **THE SLICE-2 TEST ASSERTED THE DEFECT, and it looked like a security
  test.** "The private one is simply gone" passed, and it even checked that the
  private note's title appeared nowhere in the answer — which it now does, as the
  RAW TARGET the author typed themselves. **The honest property is not "it is
  absent" but "the two answers are INDISTINGUISHABLE"**, which is strictly
  stronger. The unit case links by **ID** so the raw target is a uuid the member
  typed, making anything about the private note in the answer necessarily a
  product of resolution; the HTTP case normalizes the target out and compares the
  two bodies, because a grep cannot say "these are the same".
- **THE GUARD MOVED AND DID NOT MULTIPLY.** With the index filtered, the
  readability branch in `note-links-of` is #110 r1's redundant guard and worse
  than redundant — a reader would take it for the place the rule lives when the
  two outcomes must be ONE answer. There is deliberately no branch for "exists
  and is not yours", and the same collapse removed the second test in
  `note-backlinks-of`.
- **AMBIGUITY STILL WORKS WHERE IT IS REAL** and has its own case: two notes the
  caller CAN read sharing a fold is a link that reaches neither (ORG‑6), and that
  had to survive the oracle being closed.
- **The cost is one `can?` per note in the team on a links read**, stated rather
  than hidden: both readers already scanned the whole team's notes and
  `notes-list` applies per-row `can?` over the same set on every listing. A SQL
  predicate would be faster and would be `can?`'s rule written a second time.
- **WHY IT WAS FOUND NOW**: #247's graph draws a node for an unresolved target
  (ORG‑8), so the same asymmetry would have become a hole in a picture — a second
  surface for one oracle. Reading the resolution before building on it is what
  turned it up, not a failing test.

## The notes tab does what it says (reported from use, 7 Nov 2026)

Three runtime defects on the Notes tab, none of which a source assertion could
see, plus the strings and the empty state around them.

- **A TOOLBAR PRESS DISCARDED THE TITLE.** `edToggle` and `edZen` call
  `renderTab()`, and the tab rebuilt the form's plain inputs from the template,
  so a typed title and tags vanished while the body survived (it lives in `S`) and
  the note was then created under the placeholder. The answer is the one the body
  already had: the fields are a DRAFT in `S`, `noteDraftRead()` is called in
  `renderTab` BEFORE the DOM is replaced (afterwards would read an empty form),
  and the template paints what is there.
- **OPENING A NOTE UNDER A TAG FILTER SHOWED THE NEW-NOTE FORM.** `viewing` was
  resolved against the FILTERED list, so a note the current `?tag=` excluded was
  not found and the card fell through to the create form — the note you asked for
  replaced by a blank one. It falls back to `GET /api/notes/:id`, which the
  server had already authorized.
- **THE VIEW CARD WAS PAINTED OFF SCREEN** when the note was opened from a row
  low in a long tab, which reads as "nothing happened". `revealEl('notecard')`
  after the paint is the same rule `repoRevealDetail` and the run form use.
- **ORG-12 IN THE FORM**, which the server enforces: an org note has no tags
  box, and the hint names `#+FILETAGS:`. Upstream's `tagsField`/`edFormatChanged`
  is the shared answer — `edSetFormat` must not re-render the tab (its own
  comment records what that cost), so the field is swapped in place, and this
  branch uses that seam rather than a second one.
- **Delete asked for nothing**: one press removed somebody's note with no undo.
  It confirms now, as `doRemoveMember` and the workers card do.
- **Six English literals were being shown to a Japanese reader** because they sat
  outside the `t('…')` surface: `(untitled)`, the `mine` badge, the raw
  `team`/`private`/`shared` enum in the select AND the badge, and the
  `created`/`deleted`/`shared` toasts. All of them already had catalog keys
  (`ui.untitled`, `ui.vis_*`, `ui.created`…); the badge takes the short half of
  `vis_*` at its em dash, and the select shows the whole sentence. Three are new
  (`ui.mine`, `ui.nonotes`, `ui.notedelconfirm`) and every one is in
  `static/ui-strings.json` and `locales/ja.json` in the same commit; the org-note
  hint and the disabled auto-tag title are upstream's `ui.orgtagshint` and
  `ui.autotagorg`.
- **The empty state was an em dash.** It says "No notes yet" and offers the
  create field, which was already on screen above it.
- §3b2 and §3b3 now RUN on this box, and that is where the rest of this section
  came from — see "The browser gate runs now" below.

## The browser gate runs now, and the three defects it found (9 Nov 2026)

`test/e2e/validate.sh` had been unrunnable on the development box since #246: the
notes said Playwright's Chromium needed `libatk-1.0.so.0` and seventeen other
system libraries the Nix shell does not carry. **That was no longer true, and the
cost of not re-checking was three defects nobody had seen**, one of which blanked
the whole Notes tab. The gate now runs here — 279 assertions, 0 failed — and it
found more in one run than two slices of static assertions had.

```sh
nix develop --command bash -c 'cd refimpl/racketmaximus && PORT=8854 bash test/e2e/validate.sh'
```

- 🔑 **A BLOCK-SCOPED `H` SHADOWS THE HANDLER REGISTRY, AND THIS BRANCH PAID FOR
  IT ONCE.** Our first drawing opened `noteGraphSVG` with `const W = 760, H = 460`
  — `W` and `H` for width and height, two letters that read as obviously local in
  a drawing function and are not, because `H()` is `01-base.js`'s
  delegated-handler registry and a `const` in the same function shadows it for the
  WHOLE body. Every `H(() => noteShow(…))` in that builder threw **"H is not a
  function"**, the SVG never rendered, and opening the graph blanked the Notes
  tab. Upstream's `21-notegraph.js` spells them `GRAPH_W`/`GRAPH_H` and never had
  the bug, but `console-tests.rkt` keeps the rule as a line scan — a
  `const`/`let`/`var` line in any console file that also assigns an `H` fails by
  name — so the next drawing cannot reintroduce it. Positive-controlled both ways.
- 🔑 **A SUCCESSFUL WRITE CLEARED THE DRAFT AND LEFT THE DOM HOLDING IT.** #246's
  fix made `renderTab()` read the form into `S.noteDraft` before replacing it —
  the seam that keeps a typed title across a toolbar press. So `doCreateNote`'s
  `noteDraftSeed('', …); renderTab()` was **undone by the render it triggered**:
  the read pulled the just-saved title back out of the input and repainted it.
  The field looked like nothing had been cleared, and the TAGS came back with it,
  so a note then created as org failed its write with a **400** because a
  Markdown note's tags are refused on one. `noteFormReset()` clears the DOM and
  the draft together, and every reset path goes through it; a console test pins
  that the empty seed appears exactly once, inside that helper.
- **A RENDER CAN OUTLIVE THE SHELL.** Signing out replaces `#app` with the auth
  view, and a pass already in flight (the jobs tick, a click) then found no
  `#main` and threw "Cannot set properties of null (setting 'innerHTML')" — a
  page error the gate counts. `renderTab` now returns when there is nothing to
  paint into; the `finally` still closes its bracket, which is the reason that
  early return is safe at all (#185).

**Two of the four failures were the TEST, and both for the same reason**: after
`edToggle` or `doCreateNote` the assertion read the DOM while `renderTab` had the
`…` placeholder up, so the field was absent rather than stale. They wait now. A
wait cannot manufacture a restored title — `until` times out — so the assertion
still measures the product.

**The flake needed no change, and that is worth stating** rather than inventing
one: the bundled Chromium 131 launches inside `nix develop` on this host. The
durable half is `test/e2e/browser.mjs`, the one place a browser is launched, so a
box that cannot run that build (NixOS has no `/usr/lib`) can point
`TMACH_CHROMIUM` at any Chromium — `nix shell nixpkgs#chromium -c env
TMACH_CHROMIUM=$(command -v chromium) bash test/e2e/validate.sh`. Verified both
ways: bundled 131 and host 156 each pass a page render through the seam. A gate
nobody can run is not a gate, and **checking whether the blocker is still true is
the first step, not the last**.

## A worker that stops is not a job that failed (issue #61, and the settles around it)

Fixed 7 Nov 2026, in `cli/telemachus-worker.rkt` and `domain/exec/pull.rkt`. No
migration, no route, no wire field: every change is one the protocol already
described and the code did not do.

- **SIGTERM ARRIVES AS A BREAK**, so the break arm IS the ordinary
  `systemctl stop` path — and it posted `/fail`, which is TERMINAL. A maintenance
  stop therefore spent one of the job's three attempts, and the release the
  shutdown flush posted afterwards was refused 409 because the row was already
  `error`. It releases with reason `shutdown` now, and then EXITS: handling the
  break and looping on meant a stopped worker kept claiming work until systemd
  escalated to SIGKILL.
- **A HEARTBEAT THAT RAISES KILLS ONLY ITS OWN THREAD**, and the worker goes on
  generating against a lease nobody is renewing — so the reaper re-queues the job,
  another host runs the same model call, and this host's result is refused 409.
  Two model calls and two bills on exactly the long jobs, with nothing in the log.
  `beat!` retries twice inside the beat interval and never raises.
- **THE COMPLETE POST SAT OUTSIDE EVERY HANDLER**, so one network error at the end
  of a long generation unwound the claim loop and exited the process with the
  result in hand. The posts inside the exit handlers had the same shape, where a
  second exception escapes the handler entirely (`post-quietly`).
- **SETTLING IS FENCED, NOT ONLY CHECKED.** `holder-check` reads the row and the
  write follows as a second statement; an operator's cancel landing between them
  was OVERWRITTEN by done/error. The guard is `status = 'running'` plus the claim
  token — the same one `finish!` and `settle-canceling!` use.
- **`query-exec` ANSWERS NOTHING ON THIS WRAPPER** (Racket's db library returns
  void), so a fence cannot be counted. It is READ BACK instead: the row we meant
  to settle is the row that now carries our status with no claim token, and
  anything else — `canceling` with the token still there, `running` with
  somebody else's — means the race was lost and the answer is `not-running`.
- The comments that described all this correctly and the code that did not:
  `pull.rkt`'s "never expires" (the lifetime is `worker-token-seconds`) and
  `deploy/gpu-fleet/telemachus-worker@.service`'s shutdown note are corrected,
  and `docs/design/pull-executors.md` now says ten routes rather than four, the
  real wait bound, and the Workers card instead of the Compute table it replaced.
- **The shutdown path had no test at all**, and now it has one that stops a real
  worker mid-job: `test/pull-smoke.sh` §8g starts the reference worker against a
  mock with `MOCK_DELAY`, waits for the claim, SIGTERMs it, and asserts the job is
  `queued` again with the same attempt count and an audit row saying `released`.

## A note as a `.org` file, and whose tags win (ORG‑11/ORG‑12, issue #246 slice 3)

Built 6 Nov 2026, **which completes #246** — what is left of the design is #247's
drawing. `domain/notes/org-file.rkt` (the compose and the parse, no
dependencies); `GET /api/notes/:id?as=org` and `POST /api/notes/import`;
ORG‑12's authority and its refusals in `notes.rkt`. **No migration, no new
permission, no feature switch.**

```sh
raco test test/org-interchange-tests.rkt                              # 19 cases, nine controls
DATABASE_URL="postgres://…" raco test test/org-interchange-tests.rkt  # both dialects
bash test/server-smoke.sh                                             # the "#246 slice 3" block, 21 assertions
bash test/e2e/validate.sh                                             # §3c4 — import, the field, the download
```

- 🔑 **AN ABSENT `#+FILETAGS:` LINE IS NOT A LINE SAYING "NO TAGS", AND THAT
  SPLIT IS WHAT STOPS A CONVERSION DESTROYING DATA.** A line that is there is
  authoritative, including when it is EMPTY — that is how a body clears them. A
  line that is not there says nothing and leaves the stored set alone. It is
  `#:tags #f` vs `'()` exactly (TAG‑4). Without it, ORG‑2's own rule bites: a
  conversion never rewrites the body, so a converted note has no keyword line,
  and "absent means none" would silently drop the whole tag set the first time
  somebody saved. It has its own test, in the unit suite and over HTTP.
- 🔑 **THE IMPORT NEEDED `#:filetags`, AND THE E2E GATE IS WHAT FOUND IT.** The
  import STRIPS the leading keyword block to keep ORG‑11's byte-identical body —
  so by the time `notes-create` runs, the line that carried the tags is gone and
  `body-tags` finds nothing. **It is not a second home**: it is ORG‑12's home
  reached from a file rather than from the stored body, and it still goes through
  `clean-filetags` → `tags-clean`. **And the unit test had passed for the wrong
  reason**: its fixture's body carried a `#+FILETAGS:` line of its own, so the
  composed one being dropped went unnoticed. The fixture now sets its tags the
  way a PERSON would and converts, so only the export can carry them across.
- **ORG‑12's REFUSAL HAS ONE SPELLING AND THREE ASKERS.** `notes-update` (on the
  EFFECTIVE format, so a request that converts to org and sends tags in one
  breath is refused rather than half-honoured), `notes-create` (a NON-EMPTY list
  only — `#:tags` defaults to `'()` and the endpoint maps an absent key to it, so
  a caller who said nothing is indistinguishable from one who sent `[]`), and
  `notes-set-tags!`, which is the one place both the endpoint and #245's tool
  reach. **An explicit `{"tags":[]}` is refused too**: it is still `tags` in the
  request, and honouring it would put a second home behind the body.
- **`notes-tags-writable!` IS THE SAME REFUSAL REACHABLE ONE STEP EARLIER**, and
  that is `notes-require-write!`'s own argument: #245's auto-tagger puts a MODEL
  CALL between the read and the write, so finding out at the write would charge
  the team for an answer nothing can store. The test's control is the chat seam
  itself — if it is reached, the case fails — plus the ledger being empty.
- **THE IMPORT'S BODY IS THE FILE, not a JSON field**, and it is the one route in
  this plane shaped that way: an importer runs `curl --data-binary @note.org`,
  and making them escape a whole file to reach a route whose entire input is that
  file would be a surface nobody uses. `api()` grew a `raw` option so the console
  still goes through it and keeps the idle clock (#38) and the bearer. **One file
  per call** — a bulk form would have to decide what a partial failure means.
- **THE IMPORT IS CAPPED AT 512 KiB AND THE REASON IS THE CONTROL PLANE'S OWN
  TRAP.** `serve/servlet`'s default maximum body is 1 MiB and it enforces it by
  **dropping the connection with no response at all**, so the refusal sits well
  under it and names the remedy (the repository, which runs on `web-kit/http1`).
  **`POST /api/notes` is deliberately NOT capped by it**: it never has been, and
  adding one would start refusing bodies that work today.
- **ONLY A LEADING RUN OF THE TWO KEYWORDS THIS UNDERSTANDS IS CONSUMED.** A file
  whose first line is `#+OPTIONS:` keeps every line it has, and its title stays
  in the body — where `orgRender` draws it as the heading anyway, so nothing is
  lost on screen. Eating a foreign file's keywords silently would be worse.
- **TAGS SPLIT ON ORG'S OWN `:`**, which round-trips a tag org's own grammar
  would not have allowed: org tags are `[A-Za-z0-9_@#%]+` with no spaces and a
  #245 tag may be `levee 7`. A colon-free value is split on WHITESPACE instead,
  because that is the form files written elsewhere use — and this platform's
  export always writes the colons, so the ambiguity cannot arise from a round
  trip.
- **ANY FORMAT IS EXPORTABLE.** A Markdown note in an org envelope is still a
  readable file, and refusing would make "give me this note as a file" depend on
  a declaration that says nothing about whether somebody wants one.
- **A FILENAME IS BUILT FROM AN ALLOWLIST, NOT ESCAPED.** A title is somebody's
  own words and may carry a quote, a newline or a semicolon, each of which would
  break out of `Content-Disposition: attachment; filename="…"`. `safe-key-part`'s
  rule (FEED‑16, RG‑21) at another asker, with the id appended so two notes with
  one title do not download over each other.
- **`text/org` IS NOT A REGISTERED MEDIA TYPE**, so the bytes go out as
  `text/plain` and the EXTENSION carries the format — which is what every org
  editor keys on anyway. `attachment` plus `nosniff`, the download path's posture.
- 🔑 **A BYTE-IDENTICAL ASSERTION CANNOT BE ROUTED THROUGH `$( )`.** Command
  substitution STRIPS TRAILING NEWLINES, so downloading into a shell variable and
  posting it back loses the body's last `\n` — which the smoke's equality check
  reported as a product defect on its first run, and which `assert`, being a
  grep, would never have noticed at all. The download goes to a FILE and curl
  posts `--data-binary @file`, which is also how an importer would do it.
- **`assert` IS A GREP, SO EQUALITY NEEDS A HELPER.** `differ()` answers the
  opposite question and a prefix would satisfy it, so `test/org-roundtrip.py`
  compares the two stored bodies and nothing else. **And `$B` in that suite
  carries no scheme** (`127.0.0.1:8835`) — curl tolerates it, `urllib` raises
  "unknown url type", so the helper adds it rather than the caller.
- **THE CONSOLE DOES NOT OFFER AN ORG NOTE A TAGS FIELD.** The server refuses one
  by name, which is right for an API caller and a poor way for a person to find
  out, so the field is replaced by the line that IS authoritative — the author
  can see it, which is the whole argument for the body winning. The autotag
  button is disabled with ORG‑12's cost in its title, and `noteWriteBody` OMITS
  the key rather than sending `[]` (the server refuses its presence, and `[]`
  would also be a request to clear what the body may be asserting).
- 🔑 **AND THE FIELD HAD TO LEARN TO FOLLOW THE SWITCH, WHICH IS SLICE 1's OWN
  FIX BITING BACK.** `edSetFormat` is a PARTIAL update precisely so a render pass
  cannot discard a typed title — which also meant the tags field never
  repainted. The editor ANNOUNCES the change (`edFormatChanged`, looked up by
  name, which is `01-base.js`'s own `paletteKey` seam) and the tab repaints its
  own field. Found by the e2e gate, pinned in `console-tests.rkt`.
- **DOWNLOADING IS A FETCH AND A BLOB, NOT A NAVIGATION**, because a navigation
  carries no bearer and this JSON API deliberately has no session cookie (#27;
  #43's ticket exists for exactly that gap). The filename comes from the server's
  own `Content-Disposition`, so the two cannot disagree about what the file is
  called. It is NAMED differently from `edExport`, which writes what is in the
  BOX, draft and all, and composes no keywords.
- **A CONTROL THAT DID NOT BITE FOUND A MISSING CASE.** The separator test is
  `string=?` on `""` rather than on a trimmed line, and against this platform's
  own export the two are indistinguishable — the separator it writes is always
  exactly `""` and always first. They differ only on a FOREIGN file, where a line
  of spaces is content and a trimmed test eats it. That file is now a case.
- **STALE BYTECODE, THE DOCUMENTED TRAP, AGAIN.** Adding `#:filetags` changed
  `notes-create`'s signature, and `samples.rkt`'s `.zo` still linked the old one —
  so the e2e gate died with `reference to a variable that is not exported` from a
  module nothing in the slice had touched. `raco make server/main.rkt
  test/*-tests.rkt` after changing an export, not just the module.
- **Not built, deliberately**: a tool that REWRITES an org body's `#+FILETAGS:`
  line, which is what would give #245's auto-tagger an org path and is its own
  decision; a bulk import; and ORG‑11 does not promise that the ORG‑4 subset
  covers an org user's real files — it is a subset, it is stated, and the first
  import of somebody's actual notes is what will say which construct is missing.

## The notes listing is a page (NPG‑1…12, reported from outside)

Reported with #245's filter already shipped: *"Notes should paginate and
filter."* The filter existed — `?tag=`, repeatable, ANDed — and the listing
returned EVERY note the caller could read. `GET /api/documents` has answered a
page of 20 since the fold and `GET /api/repo` a page of 100 since slice 49, so
the unbounded one was the anomaly. `notes-window`/`notes-count` in
`domain/notes/notes.rkt`, `pagerHTML` in `01-base.js`. **No migration, no new
route, no new permission and no new catalog string.**

```sh
raco test test/note-page-tests.rkt                              # 5 cases, 4 controls
DATABASE_URL="postgres://…" raco test test/note-page-tests.rkt  # whole file, both dialects
raco test test/console-tests.rkt                                # the ONE-pager rule, 3 controls
bash test/server-smoke.sh                                       # the page block, 14 assertions
bash test/e2e/validate.sh                                       # §3c5 — the pager in a browser
```

- **THE WINDOW HAS ONE HOME, ASKED BY THE LISTING AND BY THE COUNT** (NPG‑1).
  Two spellings of "which notes are in scope" is LIVE‑IN's drift in the one
  place where the symptom is a control that does nothing: a pager offering a
  page the listing can never fill.
- **THE TAG FILTER MOVED INTO THE WINDOW, AND TAG‑5's RULE IS UNCHANGED BY
  THAT** (NPG‑2). That rule is that a filter may only NARROW what the caller was
  already allowed to see, and `can?` still runs on every row the window returns
  — so the result set does not depend on which of two narrowing tests runs
  first. What moving it buys is the only thing pagination needs: a page of a tag
  search comes back FULL rather than being whatever survived of twenty-five
  unfiltered rows. **It is an indexed equality, which is NOT what PERF‑5
  declined** — that finding was a `LIKE` with a LEADING wildcard over bodies.
- 🔑 **THE ORDER CARRIES A TIEBREAK NOW, AND IT IS NOT FALSIFIABLE BY THE SUITE
  ON EITHER ENGINE** (NPG‑3). `created_at` is TEXT `CURRENT_TIMESTAMP` at SECOND
  resolution and `id` is a random UUID, so same-second notes came back in an
  order unrelated to anything — harmless while every caller read the whole list,
  fatal for an offset walk. With `id DESC` removed all five cases pass on SQLite
  AND PostgreSQL 18: both planners sort these ties stably. **Nor does a write
  between two pages shake it loose** — the guess was that an UPDATE moving a
  tuple to the end of PostgreSQL's heap would reshuffle a bare
  `created_at DESC`, and it was MEASURED and it does not. VEC‑13's unpinnable
  pin: a reason to write the key down, never evidence it is redundant.
- **ONE QUERY ACROSS THE TEAMS, AND THE CONTROL BITES ON THE PAGE SIZE RATHER
  THAN THE ORDERING** (NPG‑4). The old shape ran an ordered query per team and
  `append*`ed, so `?scope=org` came back team-by-team — untidy while nothing
  paged. It also applied `LIMIT`/`OFFSET` to EACH team's query, so a page of 3
  across two teams came back with 6 rows: every page over-fetching while the
  union stayed complete, which the union assertion cannot see. The pager's whole
  arithmetic assumes `total / size` pages of `size`.
- **`#:limit #f` IS UNBOUNDED AND IS THE DEFAULT, WHICH IS MORE THAN
  COMPATIBILITY** (NPG‑5). `notes-tag-list` DERIVES the team's tag vocabulary by
  walking this listing (TAG‑1), so a default page would shrink that vocabulary
  to whatever the first page held — a filter offering fewer words the more notes
  a team has. `list_notes` and the out-of-process `notes.list` read it whole for
  the same reason. The ENDPOINT asks for a page.
- **THE COUNT IS THE SAME WINDOW WITHOUT THE `can?` FILTER** (NPG‑6),
  `repo-count`'s precedent and its stated cost: CLS‑27 means the LENGTH of a
  page cannot answer "how many pages are there", because a page emptied by a
  colleague's private notes reads as the end of the list. So the total may
  exceed what the caller can ever see — honest, and what lets a numbered pager
  offer the right range at all.
- **`total` SUBSUMES `next_offset`, which is why there is none** (NPG‑7). The
  documents listing reports one because it has no count to offer.
- **THE ENDPOINT'S DEFAULT IS A BEHAVIOUR CHANGE AND IT IS VISIBLE IN THE ANSWER
  RATHER THAN SILENT** (NPG‑8): a page of 50 capped at 200, with `total`,
  `limit` and `offset` beside the notes. A nonsense `?limit=` falls back to the
  default, and **`0` is nonsense here** — a page of nothing is a listing that can
  never finish, every interval knob's rule.
- **ONE PAGER IN THE CONSOLE, TWO ASKERS** (NPG‑9). `pagerHTML` in `01-base.js`
  takes its `go` the way `pathNav` beside it does; `qPager` is a four-line call,
  so the e2e case that exercises the arithmetic by name now exercises the shared
  one. The page SIZE stays each surface's own (`QPAGE`, `NPAGE`), spelled once
  per file and used both to ASK the server and to compute the page count. The
  strings are the `q*` catalog keys — named for where they first appeared, not
  for the queue — so the slice added NO new ones.
- **A PAGE CHANGE SWAPS THE LIST, NOT THE TAB** (NPG‑10). `renderTab()` paints a
  `…` placeholder and re-fires all four of this tab's requests, and the create
  form's title is a plain input — so paging would throw away a half-written
  note. `edSetFormat` (ORG‑1) stopped calling it for that reason one slice
  earlier. A filter change RESETS the offset (NPG‑11), or narrowing to two notes
  leaves the reader on page 7 of 1 and the clamp makes it read as a filter that
  matched nothing.
- 🔑 **THE NOTE IN FOCUS IS FETCHED BY ID, AND THE FIRST E2E CASE FOR IT PASSED
  AGAINST THE OLD CODE** (NPG‑12). The view and edit cards used to find their
  note in the loaded listing — fine for the whole list, wrong for a page. But
  `nGo` swaps only the list and so never re-evaluates the card, so "the card
  stays open after paging" passes whatever the card does; the assertion has to
  force a FULL RENDER from page 2, which is what a save, a tag toggle or coming
  back to the tab does. Then the control fails by name.
- **A TEXT SCAN READ ITS OWN COMMENT, SIXTH APPEARANCE.** The "the ellipsis is
  not clickable" assertion moved to `01-base.js` and matched that file's own
  header, which explains #27's inline-handler migration with a literal
  `data-h-click="${H((el,ev)=>…)}"` in it. `console-code` strips comment lines
  and is the remedy already in the tree — use it for every scan over the
  console, not `file->string`.
- **A FIXTURE THAT CHANGES GLOBAL STATE BREAKS A DISTANT BLOCK**, in both new
  blocks: the smoke's page block goes near the END because it CREATES notes and
  the tag block 350 lines above counts them, and the e2e block deletes its
  thirty notes and puts the tab back on page one with no card open.
- **Not built, deliberately**: a filter on anything but tags (a title search is
  `GET /api/search`, which already covers notes under the same per-row `can?`);
  a cursor in place of an offset, which is the answer at a scale this listing is
  nowhere near and would change the wire.

## The note graph, drawn (ORG-13/14/16, issue #247)

Built 7 Nov 2026, which **closes #247** and with it the whole of
`docs/design/org-notes-and-note-graph.md`. `note-graph` in
`domain/notes/notes.rkt`, `GET /api/notes/graph`, and
`static/console/21-notegraph.js`. **No migration, no new permission, no new
environment variable, no feature switch.**

```sh
raco test test/note-graph-tests.rkt                              # 11 cases, eight controls
DATABASE_URL="postgres://…" raco test test/note-graph-tests.rkt  # whole file, both dialects
raco test test/console-tests.rkt                                 # six cases, eight controls
bash test/server-smoke.sh                                        # the "#247" block, 24 assertions
bash test/e2e/validate.sh                                        # §3c6 — a node PINNED by name
```

- **A THIRD READER OF ONE EDGE SET, and it is in `notes.rkt` for the reason the
  other two are.** `team-note-index` IS the caller's own view of the team's
  notes (ORG-9a) and `resolve-target` is the one place a stored target becomes a
  note; a graph assembled anywhere else would re-ask both questions, which is
  `executor-can-run?`'s drift in the place it has already cost the most. The
  picture is a PROJECTION of what the links panel answers, never a parallel
  computation.
- 🔑 **ORG-9a IS WHAT MADE THE DRAWING POSSIBLE HONESTLY, and that is why #268
  had to land first.** An unresolved target is drawn as a hollow node carrying
  the text its author typed — org-roam's and Obsidian's own behaviour, and the
  useful half of the picture, because "four notes point at a note nobody has
  written" is a thing to go and do. Under slice 2's resolution an UNREADABLE
  target answered differently from a nonexistent one, so that node would have
  named a colleague's private note back to a reader who had merely guessed its
  title: the same oracle, in its strongest form. Found by reading
  `resolve-target` before building on it.
- **THE WHOLE DRAWING IS DETERMINISTIC, NOT ONLY THE LAYOUT.** RG-9 declined a
  force simulation for the DERIVED graph on three grounds; two do not survive
  the move to an authored graph of tens of nodes (the dependency — answered by
  taking none — and ~200 lines of physics, which is ~40 here). **The objection
  that survives is non-determinism**, because this project's gates are its
  evidence. A fixed seed and a fixed tick count answer it, and so does the NODE
  SET: `created_at DESC, id DESC` (NPG-3) for the whole team, a breadth-first
  walk over a SORTED frontier for a neighbourhood. A seeded layout over an
  arbitrary subset is still an arbitrary picture.
- 🔑 **SO THERE IS NO ANIMATION LOOP, AND THAT IS A SECURITY PROPERTY RATHER
  THAN A PERFORMANCE ONE.** #38's idle clock counts from the last REQUEST, so a
  canvas that kept ticking would hold a session open for as long as the tab was
  left up — QVIZ-6's objection, an idle timeout switched off by something that
  looks like polish. `console-tests.rkt` refuses `requestAnimationFrame`,
  `setInterval`, `setTimeout` and `Math.random` in that file, through
  `console-code` — the file's own header explains there is no animation loop,
  which is the SIXTH appearance of a text scan reading its own comment.
  Dragging a node is a loop too, and it is LAY-12's plugin canvas.
- 🔑 **WHICH SPELLING LABELS AN UNRESOLVED NODE IS DECIDED BY THE DATA (ORG-13a),
  and its own test found that it was not.** Two authors who typed
  `[[Levee 7 survey]]` and `[[levee 7 SURVEY]]` point at ONE unwritten note (the
  fold is the identity), and taking whichever link row arrived first is
  `ORDER BY src_note_id` — i.e. whichever SOURCE NOTE owns the smaller random
  uuid. The same input therefore drew a different label on every instance. The
  smallest spelling wins. **And the control for it bit on a coin flip**: against
  the row-order version the right label comes back half the time, so the case was
  rewritten over TWELVE pairs (2^-12) and says so, rather than leaving a flaky
  control to be rediscovered.
- **AN AMBIGUOUS TARGET IS COUNTED AND DRAWN AS NOTHING (ORG-16a)** — the one
  place this read differs from ORG-9's silence. A phantom would sit beside the
  two real notes that already carry that title, naming the same words three
  times; and a count reveals nothing, because every note involved is one the
  caller can read and the remedy is theirs. CLS-27's line read correctly: a bound
  somebody can act on is reported, a fact about somebody else's note is not.
  **THE HTTP SMOKE IS WHAT ESTABLISHED THE SCOPING** — counted over the whole
  team, a reader looking at one note's neighbourhood was told about an ambiguity
  in a note that is not in the picture and may never have been seen, which is
  #178's decoration. It counts the links FROM a node that is drawn.
- **`truncated` REPORTS BOTH WAYS OF STOPPING, as a CLOSED `reason`** —
  `NOTE-GRAPH-STOPS` is `("cap" "neighbourhood" "scan")`, VEC-39's rule, because
  the three have different remedies: a smaller question, fewer hops, or nothing
  the reader can do. The actionable ones are reported FIRST for that reason.
  `scan` is reachable only with over 2,000 link rows among at most 150 notes, so
  it is STATED in the vocabulary case rather than pinned with a fixture several
  times the size of the file.
- **A PHANTOM ONLY REACHES THE PICTURE WHEN SOMETHING THAT IS IN IT POINTS AT
  IT (ORG-16b)**, so the cap is spent on the team's own notes first: the notes
  exist and the phantoms are inferred. In a neighbourhood one arrives through the
  walk like any other node; a whole-team view has no walk, so they are appended.
  **The first version commented that and never implemented it** — the probe is
  what showed the whole-team map silently had no unresolved nodes at all.
- **THE CAP'S OWN DEMONSTRATION IS THE HUB BEING DROPPED.** The test fixture's
  hub is the oldest note, so an over-cap whole-team view loses the one node every
  edge ran through and comes back with NO EDGES — which is ORG-16 and RG-9's
  argument made concrete, and why the remedy is a neighbourhood rather than a
  bigger cap. **And the fixture has to AGE the hub with raw SQL**: 161 notes land
  inside one second, `created_at` is TEXT at second resolution, so they TIE and
  the tiebreak is a random uuid — "the oldest is the hub" was reasoning from a
  key that does not resolve. CLS-27's fixture lesson, paid again.
- **A FOCUS THAT IS NOT THERE AND ONE THE CALLER MAY NOT READ ARE ONE ANSWER**
  (`#f`, rendered 404), because the index is the caller's view — `repo-get`'s
  collapse, so a graph read is not an existence oracle on a note id.
- **A DEPTH CHANGE SWAPS THE CARD, NOT THE TAB** (NPG-10, and `edSetFormat` a
  third time): `renderTab()` paints a `…` placeholder and re-fires every request
  the Notes tab makes, and the create form's title is a plain `<input>`, so
  redrawing the graph through a tab render would throw away a half-written note.
  Opening and closing DO re-render, deliberately — the card is on screen in
  neither state, so there is nothing to swap, and the read then rides the tab's
  own `Promise.all` round rather than becoming a fourth sequential await.
- **A NONSENSE `?depth=` IS CLAMPED IN THE DOMAIN, NOT REFUSED**, beside the cap
  it shares a purpose with: a bad query parameter whose effect the reader can see
  is not worth a 400.
- **THE ROUTE SITS ABOVE `/api/notes/:id`** — first match wins in list order, so
  written below it `/api/notes/graph` is a note whose id is the word "graph". The
  smoke asserts it, `/api/notes/import`'s own lesson.
- **ORG-14: the notes graph is NOT joined to the knowledge graph**, and the
  smoke refutes an `entity` or a `mentions` key in a team whose knowledge blocks
  ran 500 lines above. An authored edge and a derived mention are different kinds
  of statement with different warrants; one would have to be drawn as weaker,
  which is a visual encoding of a distinction the data already carries better.
- **Four traps paid again:** `\\n` in a Racket string reaches `pregexp` as
  backslash-then-n — "illegal alphabetic escape", at READ time, and `\s` already
  crosses a newline (third appearance, and `console-tests.rkt`'s own comment had
  recorded it forty lines above the new case); a control whose patch does not
  apply is not a control that did not bite, and the harness must say which;
  `notes-create` answers the NOTE, not an id; and the phantom's node id embeds
  the FOLD, so a smoke normalizer comparing two answers has to take the folded
  spelling as well as the written one.
- **Not built, deliberately**: dragging or pinning a node (a loop, and LAY-12's
  plugin canvas); a whole-instance or cross-team view (`can?` is per team and the
  org gate is step 0); edge labels on the canvas (the label is in the links panel,
  and a few dozen of them is an unreadable picture); and clustering or any
  centrality figure, which is a claim about somebody's notes that nothing here
  has measured.

## A note links to its sources, and Markdown has links (SRC‑1…8, issue #191)

Built 18 Nov 2026. `typed-target`, `md-link-targets` and `link-targets` in
`domain/notes/org-links.rkt`; `domain/notes/note-sources.rkt`; the three link
readers in `notes.rkt`; `wikiLinkHTML` in `15-editor.js`. **No migration, no
route, no permission.** Decisions: the SRC block in `docs/design/decisions.md`.

```sh
raco test test/note-source-links-tests.rkt test/note-links-tests.rkt   # 28 cases
bash test/server-smoke.sh        # the "#191" block, 15 assertions
bash test/e2e/validate.sh        # the markdown-link probes in §3c3
```

- **Markdown notes have `[[target]]` and `[[target|label]]`**; org keeps
  `[[target][label]]`. `link-targets body fmt` is the one place a format picks
  its syntax. Code spans and fenced blocks are removed before matching, as the
  renderer does.
- **A target with a `doc:` or `bookmark:` prefix names a source**, by key or id
  for a document and by URL or id for a bookmark. The prefix decides the kind;
  nothing is guessed from what the rest matches.
- **Resolution is on read and for the reader.** `note-sources.rkt` asks
  `repo-get` and `research:use`, and turns both a refusal and a miss into `#f`,
  so the readers report a private document exactly as a nonexistent one. The
  tests compare the two answers with each other rather than checking that a
  field is absent.
- **One team only.** A document shared from another team does not resolve.
- **A source target's fold keeps its case** (`target-fold`), because keys and
  URL paths are case-sensitive.
- **Converting a note re-reads the body in the new syntax.** A bare link
  survives; the other format's labelled form is reported broken. Three older
  assertions said conversion to Markdown clears the links and were rewritten.
- **`wikiLinkHTML` draws a link for both renderers**, so they cannot disagree
  about which targets become anchors. `mdWikiLinks` skips code spans by
  splitting on them, which leaves every other Markdown rule's output unchanged
  (the browser gate pins one such line byte for byte).
- **Do not regenerate `locales/en.json` with the four surfaces CI's `check`
  names.** The email strings come from a surface not in that list, so the
  extract drops about 45 entries and the gate still passes. Edit `en.json`
  textually, as `ja.json` is edited.
- Existing Markdown notes get link rows the next time they are saved. There is
  no backfill.
- **The reverse read** (SRC‑9): `notes-citing-document`, `notes-citing-bookmark`
  and `bookmark-citation-counts` in `notes.rkt`, behind
  `GET /api/repo-obj/:id/notes`, `GET /api/research/:id/notes` and `cited_by` on
  the bookmark list. They take a source the endpoint has ALREADY been allowed to
  read, and filter the citing notes through `team-note-index`.
- **`notes-tests.rkt` allows one `(can? conn p "notes:read"` in `notes.rkt`.** A
  role-level check added for the reverse read failed it, and was redundant: the
  index is empty for a reader who may not read notes.

## A workflow tool is not a conversational tool (`#:agent?`, reported from outside)

The agent is offered the tools the team has ENABLED that fit the window, and for
a year that was every registered tool in module instantiation order. Reported
from outside: *"Agent currently fails: 27 tool(s) were not offered … "* — and the
27 included `create_note`, `update_note`, `list_notes` and `get_usage`, **every
tool the agent's own system prompt instructs it to use**.

```sh
raco test test/agent-tests.rkt   # 8 cases; three positive controls, all biting
```

- **`fit-tools` WAS WORKING EXACTLY AS WRITTEN; WHAT WAS WRONG IS WHAT IT WAS
  FED.** Its own comment said "THE ORDER IS THE REGISTRY'S, which puts the
  built-ins first" — and the registry's order is **module instantiation order**,
  i.e. whatever `server/main.rkt` happens to require first. **A comment stating
  an invariant that nothing enforced**, the shape this file keeps meeting. On the
  reported instance the arithmetic is exact: doc_text 473 + doc_classify 3,140 +
  doc_list_unclassified 750 + doc_classify_eval 2,369 + repo_list_unindexed 331 +
  repo_extract_text 270 + repo_embed_chunks 329 = **7,662 of a 7,680-character
  budget**, so the next tool of any size was refused and the agent's own four
  came 14th to 17th. Nothing failed; the agent simply had none of its own tools
  and invented calls from the NAMES, which is #231-in-the-agent all over again.
- **THE LINE IS THE REQUIRED ARGUMENTS, NOT TASTE**, and reading the schemas is
  what drew it. A tool whose REQUIRED arguments are spec-authored structures is a
  workflow tool: `doc_classify` requires `labels` (the team's own label set, which
  a spec binds as a literal and CLS‑5 then holds the answer to), `doc_extract_fields`
  requires `schema` (a JSON Schema nobody utters — an invented one is DWF‑5's
  refusal with the caller blamed), `doc_render` requires `template` + `data`,
  `doc_fill_form` requires `values` whose keys are the form's own field names,
  discovered through a route **no tool can reach** (FORM‑4 refuses a guess by
  name), and `doc_set_type` carries a verdict and a review id. `doc_redact`
  (required: `object`) and `doc_translate` (`object`, `locale`) are whole
  sentences and STAY. A drain lister and its `map` child are the easy half:
  `repo_list_unindexed` exists to hand a step a page of ids.
- **`#:agent?` IS NOT A PERMISSION AND NOT THE PER-TEAM SWITCH.** A tool with
  `#:agent? #f` is registered, documented, dispatchable and callable by a workflow
  step exactly as before — it is simply never put in front of a model that is
  talking to a person. **It DEFAULTS to `#t`**, so a plugin's tool is untouched,
  and `tool_settings` still reaches every tool.
- **MEASURED at ollama's documented 4,096-token default**: before, 10 of 24
  offered and 14 withheld; after, **9 of 9 offered and 0 withheld** — 5,475 of
  7,680 characters with 2,205 to spare for plugin tools. `CORE-TOOLS` (the four
  the system prompt names) is hoisted by NAME, so the order no longer depends on
  a require list, and the hoisting list lives beside the prompt that names them.
- **THE GATE IS THE POINT**: `test/agent-tests.rkt` asserts the whole
  agent-facing surface fits `(max-input-chars)` with NOTHING withheld, so a new
  agent-facing tool whose schema does not fit fails there rather than silently
  pushing somebody else's tool out of the window on a default box. When it fails
  the remedy is `#:agent? #f` if the required arguments are spec-authored, and a
  smaller schema if not.
- **A test cannot control module instantiation order from inside one module**, so
  the hostile order is PASSED IN as a schema list rather than arranged — which is
  also the stronger assertion, because the fix must not depend on the order at
  all.
- **`docs/reference/tools.md` said "Every tool the agent may call"**, which was
  false for fifteen of twenty-four. It has an **Agent** column now. The headers
  there are plain English in both locales, so the column needed no `doc.*` string
  and the localization gate was unaffected — only `render` + `render --locale ja`.

## Outbound HTTPS is verified, in one place (TLS‑1…8)

`domain/net/tls.rkt`. Every outbound HTTPS connection except SMTP goes through
`tls-connect` or `(http-conn-open … #:ssl? (and ssl? (tls-client-context)))`.

```sh
raco test test/tls-tests.rkt   # 9 cases; five controls, all biting
```

- **`'auto` and `#:ssl? #t` DO NOT VERIFY ANYTHING in Racket's binding.** They
  build a client context with verification off, so a self-signed certificate
  for another name completes the handshake. That was every outbound HTTPS path
  until 6 Dec 2026. The test's first case connects that way on purpose and must
  be ACCEPTED, or its refusal cases prove nothing.
- **There is no off switch** (TLS‑2). A private endpoint's CA goes in
  `TMACH_TLS_CA_BUNDLE`. SMTP keeps its own switch and bundle (MAIL‑26…31).
- **A new outbound connection must use the builder.** `tls-tests.rkt` scans the
  source, comment lines stripped, and fails on `ssl-connect … 'auto`,
  `#:ssl? ssl?`, `#:ssl? #t` or `ssl-make-client-context` outside `tls.rkt`
  and the mail transport.
- **A certificate refusal is not retried** in the model client: it fails the
  same way every time.
- **S3 blob reads are checked against their digest** as they stream
  (`sha256-verifying-port`, TLS‑7). Not in `blobs.rkt`: the S3 listener seeks
  inside a local blob's port to serve a Range, and a hashing port cannot seek.
- Racket's default trust source on macOS is the keychain; in the container it
  is `SSL_CERT_FILE`, which the image sets.

## Post-quantum signatures: receipts and releases (ANCHOR‑11…16, REL‑SIGN‑1…4)

`domain/authz/pq-signing.rkt` (ML-DSA-87 over libcrypto), `telemachus.anchor.v3`
receipts, migration `0083-anchor-pq`, and `scripts/release/{sign,verify,smoke}.sh`.

```sh
raco test test/pq-signing-tests.rkt test/anchor-tests.rkt   # 8 + existing; three controls, all biting
nix shell nixpkgs#openssl nixpkgs#git --command bash scripts/release/smoke.sh
```

- **ML-DSA HAS NO `EVP_PKEY_*` INTEGER ID**, so the key is built by name with
  `EVP_PKEY_fromdata` and a `seed` parameter. Two things crashed the prototype:
  the OSSL_PARAM array, its name and its data must be in NON-MOVING memory
  (`malloc 'raw`), and the out-pointer must start NULL (`_ptr io`, not
  `_ptr o`): OpenSSL reads it first. The struct is filled by hand rather than
  returned by value from `OSSL_PARAM_construct_*`.
- **The oracle is the `openssl` CLI**: same public key from the same seed, and
  `pkeyutl -verify -rawin` accepts our signature. Never a recalled vector.
- **ANCHOR‑16 (16 Dec 2026): receipts are v3, ML-DSA-87 ONLY, and
  `domain/authz/signing.rkt` is DELETED** — the owner's rule that a Cyberscope
  S1/S2 is fixed, never accepted, and EdDSA is not CNSA 2.0. `TMACH_ANCHOR_PQ_KEY`
  is the only anchor key; `TMACH_ANCHOR_KEY` is read only to warn that it signs
  nothing. v2 receipts are verified on their ML-DSA half; v1 receipts are walked
  (sequence, links, payload hash) and listed in `legacy_unchecked`, never
  `verified`; the openssl procedure for them is in `configuration.md`. Versions
  only move forward (v3 → v2 or v1 fails). **Nothing in the tree can make a
  classical signature now**, so `pq-signing-tests.rkt` builds v1/v2 receipts BY
  HAND, field for field.
- **Do not write "ed25519" on a code line again**: Cyberscope's CS-SRC-008
  flagged string literals and trailing comments as well as calls. Prose in
  `docs/` was not flagged.
- **`TMACH_TLS=1`'s self-signed certificate is ECDSA P-384** (TLS‑9), not
  RSA-2048; an existing `cert.pem`/`key.pem` is reused, so delete both to
  regenerate.
- **Inside `nix develop` on macOS, `git` is Apple's stub and fails**, so the
  release scripts run under `nix shell nixpkgs#openssl nixpkgs#git`.
- **The owner generates the release key**; tooling here never does. Until
  `keys/release-mldsa87.pub.pem` is committed, `sign.sh` cannot check the key.

## The dependency SBOM and pinned example images (SBOM‑1…3)

```sh
nix shell nixpkgs#sbomnix nixpkgs#git --command bash scripts/sbom-nix.sh
```

- **The repository SBOM cannot see the Nix closure**, which is where Racket,
  OpenSSL and every document parser come from. `scripts/sbom-nix.sh` writes a
  CycloneDX SBOM of it. **Give sbomnix the FLAKE reference, not the store
  path**: with a store path it skips nixpkgs metadata and no component gets a
  CPE, so a scanner matches nothing.
- **The first scan of it found a CISA KEV entry** (brotli 1.2.0,
  CVE‑2026‑111497), fixed by bumping `flake.lock`. Scan the closure before
  every release.
- **compose.yaml pins its images by digest**; refresh with `crane digest` and
  re-scan. `postgres:16-alpine` cannot open a volume the Debian image created.

## Crypto hygiene from the Dec 2026 audit (SEC‑14…16)

```sh
raco test test/crypto-hygiene-tests.rkt test/secretbox-tests.rkt test/antispam-tests.rkt
```

- **A `TMACH_SECRET_KEY` passphrase is PBKDF2-HMAC-SHA512 now, and the SHA-1
  derivation stays as a READ key** (`parse-legacy-secret-key`, `reading-keys`
  in `secretbox.rkt`). The two give different keys from one passphrase, so
  dropping the old one would lock every passphrase instance out of its sealed
  data. Writes use only the new key; `telemachus-secrets rewrap` moves old
  rows. A hex key has no legacy derivation. The test seals a value the OLD way,
  by hand, and requires it to open.
- **The oracle for the new derivation is `openssl kdf … PBKDF2`.**
- **The beta challenge MAC is HMAC-SHA256 with `constant-time=?`**, which takes
  STRINGS, not bytes.
- **Inbound TLS 1.3 and group choice belong in a reverse proxy**: `serve/servlet`
  does not expose the protocol version.

## Pull-model executors (slice 66)

Inference hosts that claim work instead of being called. Design:
`docs/design/pull-executors.md` (PULL‑1…8, built). `domain/exec/pull.rkt`;
migration `0028-executors`; `/api/executors`, `/api/org/executors`,
`/api/workers/{claim,jobs/:id/heartbeat|complete|fail}`;
`cli/telemachus-worker.rkt`.

- **A remote kind has no in-process handler**: `register-job-kind! kind #f
  #:remote? #t #:validate f`. The pool's `claim-next!` skips remote kinds; only
  `worker-claim!` takes them. `infer.chat` is the shipped one — the wire
  `run-chat` speaks — validated to `{reply: string, tokens_used: number}`.
- **The worker token is an API token scoped `jobs:execute`, `ttl 'never`**,
  shown once on create. `with-worker` resolves the executor through the token's
  id (`executors.token_id`) — never through a request field. The operator's
  token passes `jobs:execute` (operators pass everything team-tier) and is still
  refused as "not bound to an executor"; the smoke pins that.
- **`run-chat #:executor <pull>` blocks on a sub-job** (`pull-dispatch!`, via
  the `pull-router` box executor.rkt exposes). The sub-job carries
  `parent_job_id` and is EXEMPT from the team cap at claim — two parents at cap
  2 would otherwise each wait for a sub-job nothing could claim. The team/user
  come from `current-job` (inside a scheduler job) or
  `current-request-principal` (on the request path, set by `with-auth`).
- **Leases**: `LEASE-SECONDS` 120, heartbeat at a third; `reap-leases!` runs on
  the pool's idle tick and re-queues with `attempt+1`, failing past
  `MAX-ATTEMPTS` 3. Complete/fail are accepted only from the current holder
  (`'not-holder` → 409). Tests expire leases by UPDATE, never by sleeping.
- **Issue #17: the pool leases too, and a claim is believed only if it took the
  row.** `claim-job!` in scheduler.rkt is the ONE claim — `UPDATE … WHERE id = ?
  AND status='queued' RETURNING id`, believed only when a row comes back, used by
  the pool and by `worker-claim!`. Never go back to `query-exec` here: it
  discards the row count, and the count is Postgres-only anyway (`RETURNING`
  works on both, SQLite ≥ 3.35). An in-process claim now carries the same 120s
  lease, refreshed by a thread around the handler (`with-lease`) and cleared on
  finish, so `reap-leases!` recovers a pool job whose process died — it used to
  require `lease_until IS NOT NULL` and a dead pool job held its team's
  concurrency slot forever. A terminal write is guarded on still being `running`
  (`finish!`), so a reaped run cannot land its result — or its bill — on the new
  attempt. `reap-orphans!` sweeps NULL-lease `running` rows at startup: that is
  the upgrade path from a build that claimed without a lease.
- **Issue #24: every claim is FENCED by a `claim_token`** (migration `0031`).
  `status='running'` plus `executor_id` could not tell one attempt from another —
  the same holder may be the one that re-claimed a reaped job — so `claim-job!`
  mints a token per attempt and returns it (`#f` when the claim lost). Every later
  write carries it: `finish!`, the lease refresher, and the worker's
  heartbeat/complete/fail. Requeue, retire and every terminal write CLEAR it, so a
  stale token can never match again. **The pool's `claim-next!` now returns
  `(cons id token)`**, and `run-claimed!` takes the token as its second argument.
  **Wire change**: `POST /api/workers/claim` returns `claim_token` and
  `/api/workers/jobs/:id/{heartbeat,complete,fail}` require it — a worker that
  drops it gets a 409, so a third-party worker must be updated in lockstep with
  the server. **SCHED‑8 added a second obligation to that same wire**: a worker
  must READ its heartbeat's status and stop when it is no longer 200. One that
  ignores it runs to completion after a cancel and then cannot land its result,
  which from the operator's side looks like a silent failure rather than a
  cancellation. The reference worker (`cli/telemachus-worker.rkt`) discarded the
  heartbeat response entirely until then.
- Executor health is derived: never-seen / active / stale (3× lease) / retired.
  Retire revokes the token and requeues a held job.
- **`notes-list` now requires `notes:read` up front** (found by this slice's
  smoke): a token scoped without it got `{"notes":[]}` instead of a 403.

```sh
raco test test/pull-tests.rkt        # claims, the org gate, atomicity, leases, dispatch
bash test/pull-smoke.sh              # a chat routed through the reference worker against the mock model
```

## Model roles (slice 67, KG‑7 / LOC‑5)

`domain/ai/roles.rkt`: a role resolves to an executor NAME — the team's setting
(`instance_settings` key `model-roles:<team>`, `PUT /api/model-roles`,
settings:manage) → `TMACH_MODEL_<ROLE>` from the environment → `#f`, the
local model. One role ships, **`utility`**: knowledge-graph extraction, the
pipeline's field extraction and translation, and the Localization Manager's
drafts go there when it is set; a person's chat never does. The tools set
`current-utility-executor` around their model call and `default-chat` in
doc-tools.rkt reads it (`run-chat #:executor`), so a pull executor on a GPU box
takes the bulk work without any tool knowing. `PUT` refuses an executor that
does not exist — a typo would silently send every extraction to the local
model. With a role set and no local model, the seam no longer refuses.

```sh
raco test test/roles-tests.rkt
```

## AI model access: one path, one registry (Oct 2026)

Three code paths used to build a model request. The agent built its own, so slice
66's pull executors and slice 67's model roles never reached it, and it metered an
ESTIMATE because it discarded the provider's `usage`. **`model-exchange` in
`domain/ai/executor.rkt` is now the only place a model request leaves the
process** — routing, the deadline, the bounded retry and the status check all live
there, so a feature that adds one of them cannot reach some callers and miss
others.

- **Response PARSING is deliberately not shared.** The agent's parser
  (`parse-agent-response`) takes any registered tool name; `chat-response->assistant-msg`
  goes through `function-call->tool-block`, which drops anything outside
  `tool-tags`. Folding them together would silently disable every plugin tool.
  `openai-llm` is GONE — it had no production caller, and `agent/run.rkt`
  duplicated it.
- **The agent is routable and meters real tokens.** `run-agent-flow` takes
  `#:executor` and returns `(values result tokens)`; `/api/agent` accepts
  `{"executor": …}` (operator-only, as `/api/ai/chat` already was). A live
  tool-using run measured **3,810 tokens where the old code billed 50** — so
  `/api/agent` now also admits on `ai.tokens.total`, which it never did: the
  under-count meant the budget was never reached and the missing check never
  showed. **Operator-visible change**: agent runs now exhaust a team's AI budget
  realistically, and the default is 2,000/day.
- **A pull executor cannot run the agent** — `infer.chat` carries a reply and a
  token count, not tool calls — so it is refused BY NAME rather than silently
  dropping every tool.
- **A named executor that is not a push backend is REFUSED.** It used to fall
  through to the local model while the response still reported the executor's
  name, and with no local model it fell through to the *simulated* upper-cased
  echo. A misroute that lies about where it ran is the worst shape this can take.

### Timeouts and retries

`http-sendrecv` takes no timeout and nothing wrapped these calls, so an endpoint
that accepted the connection and never answered hung the calling thread for
ever. In a scheduler job the lease reaper requeued the WORK after 120s, but the
thread kept its team's `ai.concurrency` slot — a flapping endpoint drained the
pool while `/health` still said ok.

- `TMACH_MODEL_TIMEOUT` (120s) bounds a non-streaming request end to end.
  `TMACH_MODEL_IDLE_TIMEOUT` (60s) bounds the **gap between SSE events**, not
  the stream: a model still emitting may legitimately take minutes.
  `TMACH_MODEL_RETRIES` (1) — a retry costs tokens, so the default is one.
  An unparseable or zero value falls back to the default, never to 0.
- **The request runs under its own custodian**, and a timeout shuts that custodian
  down: killing the thread alone would leave the socket open.
- **Retry on a timeout, an unreachable endpoint, a 429 or a 5xx — never on a 4xx**,
  which is our own malformed request and would only spend the budget again.
  **A streaming call is never retried**: the caller has already been handed tokens
  and replaying would duplicate them in front of the reader.
- A **200 whose body is not JSON** (a proxy answering for the model) is a named,
  retryable error instead of an opaque read failure deep in the parser.

### One registry of named backends

The in-memory registry in `domain/exec/federation.rkt` is the single lookup a push
call resolves through, and it is filled from two places: `executors.json` at boot
(`source` `'config`) and the `executors` table's push rows (`source` `'db`).

- **DB push rows are loaded at boot** (`load-push-executors!`). They used to be
  registered only at CREATE time, so a restart silently turned a working backend
  into a name that resolved nowhere while `executor-known?` still said it existed.
- **`executors.json` owns its names**: a create that would shadow one is refused,
  and a clash found at boot is SKIPPED, counted and logged. Overriding the file
  from the database was the old behaviour and made a name resolve differently
  before and after a restart.
- **Retiring a push executor unregisters it immediately.** The row alone left it
  taking traffic until the next restart.
- A row whose sealed key will not open is skipped with a named warning rather than
  raising — one unopenable executor must not stop the instance booting, and the
  operator who rotated `TMACH_SECRET_KEY` needs to be told which.
- `GET /api/executors` lists each executor **once** (the DB row is the richer
  answer; the registry only contributes what `executors.json` owns) and every row
  carries `source`.

```sh
raco test test/model-transport-tests.rkt   # real sockets: a stall, a 503, a 4xx, a stalled stream
raco test test/model-routing-tests.rkt     # the refusals, the agent's real token counts, restart survival
```

Still deferred, deliberately: a second wire protocol (OpenAI chat completions is
what llama.cpp, ollama, vLLM and most gateways speak), per-backend capability
records, per-org provider credentials, and embeddings. **A team admin can point a
model role at any executor name**, including another org's, because
`executor-known?` does not filter by org — routing on `/api/ai/chat` and
`/api/agent` is operator-only, so this is the one gap left in that area.

## Tokens, `/health`, security headers, meta tags (issues #11–#13)

- **Tokens expire** (#13). `api_tokens.expires_at` carried nothing for months;
  `issue-token!` now sets it (epoch seconds as text in the pre-existing TEXT
  column) and `resolve-token` refuses an expired row — the ONE place a bearer
  becomes a principal. Defaults: a session (login, bootstrap, member-add) 30
  days, a console-issued API token 90 days; `POST /api/tokens {"ttl": seconds |
  "never"}` overrides. A NULL expiry is "never", so tokens issued before the fix
  keep working — nobody is locked out by the upgrade. The listing reports
  `expires_at` and shows `status: "expired"` for a lapsed row that still says
  `active` in the table.
- **The token hash is peppered HMAC-SHA-256, stored `v1:<hex>`** (the prototype
  was bare SHA-1 with a compiled-in salt). The pepper is `TMACH_TOKEN_PEPPER`
  → `TMACH_SECRET` → a dev default the server WARNS about at boot. A legacy
  40-hex row still resolves and is rehashed on first use (`token-row`), so an
  upgrade signs nobody out; rotating the pepper signs everyone out at once, on
  purpose. `resolve-token` rechecks the stored hash in constant time after the
  indexed lookup — `constant-time=?` lives in `crypto.rkt` and SigV4 shares it.
- **`/health` is `{ok, multitenant}` and nothing else** (#11). Version, KDF, TLS and the
  codename moved to `GET /api/admin/status` (instance:manage). Do not put them
  back: the beta instance is a public front door.
- **The console has NO inline script** (#11 part 2, then #27, then #110 r6;
  `console-csp`): same-origin everything, `object-src 'none'`, `base-uri 'self'`,
  `frame-ancestors 'self'`, `form-action 'self'`, `img-src` also `data: blob:`,
  and **`script-src 'self'` — no `'unsafe-inline'` and no nonce**. The per-request
  nonce #27 introduced existed only to authorize our own inline block; r6 moved
  that block to `static/console/*.js` and the nonce is gone with it (see "The
  console's script is files now"). `style-src` keeps `'unsafe-inline'` on
  purpose: ~250 style attributes remain and injected CSS is a far smaller prize.
  Every other response still gets the baseline CSP with `'unsafe-inline'` — a
  plugin bundle page may carry inline script of its own.
- **All 141 inline handlers are delegated** (issue #27), because no CSP source
  can authorize an `onclick` attribute. A render writes
  `data-h-click="${H((el,ev)=>doThing(row.id))}"`; `H` parks the closure and
  returns its index; one document listener per event type dispatches. `this` is
  `el`, `event` is `ev`, and a handler returning `false` still gets
  `preventDefault()` — an `<a href="#">` would otherwise start jumping to the top.
  Arguments are real values instead of escaped strings, which also killed a
  quoting-bug class. **`data-h-…` must live in a TEMPLATE literal**: one handler
  sat inside `${live?'data-h-click="…"':'disabled'}`, a single-quoted string, so
  `${H(…)}` never interpolated and the funnel's submit button shipped dead. The
  browser test caught it; `test/console-tests.rkt` now pins both that and "no
  inline handlers", so the policy cannot silently regress. **The e2e gate proves the
  console runs under the policy**: a CSP violation is a console error and the
  gate fails on those. A Tier-B bundle that loads a CDN font or script is blocked
  by this policy — bundle assets must be served from the bundle.
  **Playwright under the policy:** `page.evaluate` works (it goes through CDP),
  but `page.waitForFunction` evaluates its predicate as a STRING and dies with
  "Refused to evaluate a string as JavaScript" — use a locator wait
  (`locator(sel, {hasText}).waitFor()`, `filter({hasNotText})`) instead. The
  funnel e2e (`test/e2e/funnel-l10n.sh`, now in CI) was the one that had it.
- **The funnel's chrome follows the funnel's locale.** The shell loads the
  `ui.*` catalog for the instance default before it knows about `?lang=`;
  `betaLandingView` re-fetches it (`loadCatalog`, `S.catLocale`) when the server
  answers in another locale. Without that the copy was Japanese and the sign-in
  link and "verifying…" stayed English — invisible to every server-side test,
  which is why the funnel e2e is in CI now.
- **Baseline security headers on every response** (#11), added in `handle` via
  `with-security-headers`: nosniff, `Referrer-Policy: strict-origin-when-cross-origin`,
  `X-Frame-Options: SAMEORIGIN` (the Tier-C funnel iframe is same-origin), and
  HSTS ONLY when `TMACH_TLS` is on — behind a TLS-terminating proxy, set it.
  A route that sets one of these itself wins. A console CSP is a separate audit
  (inline scripts); the download path already sends its own denying one.
- **The shell carries a meta description and Open Graph tags** (#12), rewritten
  per request from branding like the `<title>`: description = the tagline when
  set (whitespace-normalized), else a product default; `og:image` = the logo
  asset id when set. Same procedural `regexp-replace*` rule as the title — a
  string replacement would expand `&`.

## Sending a prompt: one send, and the keyboard (#174, #181)

`doChat` and `doAgent` in `static/console/03-tabs.js` each stream an SSE body.
Until this slice neither had a guard, and **one Send could bill two model
calls** — reported from outside, with the ledger as the evidence: two bubbles,
60 and 48 tokens, and `remaining` differing by exactly the first reply's cost.
The platform's own model-request log agreed, two rows with the same
`prompt_digest`.

- **The flag IS the guard and the pending state**, which is the shape
  `S.signingIn` has had on the sign-in button since #116. `S.chatAbort` /
  `S.agentAbort` hold the in-flight `AbortController`; `doChat` returns early
  while one is set, and clears it in a `finally` — **without the `finally` one
  network error leaves the button dead with no way back but a reload.**
- **Nothing may `await` between the check and the set.** Two activations in one
  tick both get past a guard that yields first, which is the whole race. It is
  pinned by a test rather than by a comment, because it is invisible in review.
- **A focused button activates on Enter and Space**, so this never needed a
  deliberate double-click — and the prompt was not cleared and the button had no
  pending state, so a slow first token looked like nothing had happened.
- **The prompt clears only once the request is ACCEPTED.** A refusal (a quota, a
  400) leaves the text where the person can resend it.
- **`sendKey` lives in `01-base.js` and both tabs share it**: Enter sends,
  Shift+Enter inserts a newline. **It must test `ev.isComposing` (and the 229
  some engines report instead), or the Enter that CONFIRMS a Japanese IME
  conversion sends a half-typed prompt** — the console ships in `ja`, so that is
  not a hypothetical.
- **Stop aborts the fetch**, which makes the reader throw; the partial answer
  stays on screen and is marked. An `AbortError` is the one exception the
  handler swallows — anything else is re-raised.
- Search already sent on Enter and Chat did not, which is how the inconsistency
  was found. If a fourth prompt surface appears, it uses `sendKey`.

```sh
raco test test/console-tests.rkt    # 7 cases; the four new ones are controlled
```

**The console has no JS test runner, so these are SOURCE assertions and the
claim is narrow**: they prove the guard is wired, not that it holds under a
race. What makes the race uninteresting is the no-`await` rule above, which has
its own case. All four were positive-controlled — remove the guard, drop the
`finally`, let Shift+Enter send, or unwire the textarea, and a named case fails.

## "Any host that can run this" (#173, and #175's answer)

The queue has distributed work across GPU hosts since slice 66. Nothing a
PERSON did could reach it: `run-chat #:executor <name>` and a model role both
name ONE executor, `pull-dispatch!` wrote that name into the job's
requirements, and `executor-can-run?` then admitted that host and no other. So
a routed chat waited for its box while idle siblings polled an empty queue.
Measured on a three-host fleet: 24 unpinned jobs spread over all three with
four running at once; the same 24 routed through `/api/ai/chat` would have
queued behind one card.

```sh
raco test test/pull-tests.rkt            # 29 cases; the three new ones are controlled
raco test test/model-routing-tests.rkt   # the two refusals
bash test/pull-smoke.sh                  # section 3e, 6 assertions over HTTP
```

- **THE SENTINEL IS COLLISION-PROOF BY A GRAMMAR THAT ALREADY EXISTS.**
  `executor-create!` holds a name to `^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`, which
  cannot contain `@`, so **`@fleet`** can never be a real executor. A reserved
  ordinary word would have RED‑24's defect, where a member of a list of real
  names collides invisibly with a real one. It is `fleet-request?` in
  `pull.rkt`, not a literal at each site, so the spelling has one home.
- **WHAT GOES IN `requirements` IS THE WHOLE OF THE CHANGE.** A fleet call
  writes no `executor` key at all, which is the same shape as a job enqueued by
  hand — the only thing that has ever fanned out here. The claim decides.
- **The MODEL is carried when one was named and omitted when none was**, and
  both halves matter on a mixed fleet. Carried, capability matching still bites
  and a 4 GB card is never offered a 7B job. Omitted, a worker answers with the
  FIRST model it declared, which is what "any host, any model it has" honestly
  means — and is why a worker's declared list is load-bearing twice over.
  Naming a model is also how an undeclared host is kept out, since **an empty
  `models` list cannot run a job that names a model** (#197's correction).
- **NOTHING TO WAIT FOR IS A REFUSAL, NOT A 300-SECOND WAIT.** A pinned call
  waits for its host because the caller named it; "any host" with nothing
  matching has no host to wait for, and `WAIT-SECONDS` is 300. `fleet-can-run?`
  asks `executor-can-run?` — the predicate the claim itself decides with — so a
  refusal here can never disagree with what a worker would have taken.
- **It does NOT refuse when every matching host is busy or PAUSED.** A paused
  host may be ready in fifteen seconds; that is what the readiness gate does
  when a card is hot. Nothing-can-run is a refusal, nothing-free-yet is a
  queue — #172's line between `unclaimable` and `held_by_paused`, drawn again.
- **THE STREAM REFUSES THE FLEET BY NAME, and that one is a near-miss worth
  understanding.** `backend` answers the LOCAL model for any name it does not
  own, so without an explicit guard `run-chat-stream #:executor "@fleet"` would
  have been served by this box while the response said `@fleet` — the "misroute
  that lies about where it ran" this module refuses everywhere else. The agent
  refuses it too, through the check that already existed: its wire carries a
  reply, not tool calls (#175's one hard blocker, unchanged).
- **The default did NOT flip.** A chat with no executor still runs on the
  server's own model. Flipping it would change where every existing single-box
  instance runs its chat, and the deployments that want fan-out can set the
  `utility` role once — which is the half with real value, since the knowledge
  graph, the pipeline's extraction and the Localization Manager's drafts all go
  through that role and all pinned. A per-TEAM default is the shape if it is
  ever wanted; an instance-wide one is not.
- **A sensitivity policy that lists executors REFUSES `@fleet`**, because the
  sentinel is not in its allowlist. That is fail-closed and right — a labelled
  document must not go to "whichever host is free" unless the policy says the
  fleet is acceptable — and an operator using #91 req 4 has to name it
  deliberately.
- **`fleet-can-run?` reads rows directly rather than through `executor-list`**,
  which takes a PRINCIPAL and filters by the caller's org. It is asked from
  `pull-dispatch!`, which has a team and no principal, and the org gate is
  already inside `executor-can-run?` where it belongs.
- **`pull-dispatch!` returns TWO values**, so `(void (pull-dispatch! …))` is an
  arity error, not a discard. Second time that shape has cost a run here.
- **Backticks inside a double-quoted `echo` in a smoke are COMMAND
  SUBSTITUTION.** `echo "== `@fleet` routes =="` ran `@fleet` as a command and
  printed an empty heading. Single-quote a heading that contains code.
- **Not built, deliberately**: which host actually answered is not reported back
  to the caller. `pull-dispatch!` knows it at completion, but the `pull-router`
  box's contract is `(name msgs temp rf) -> (cons reply tokens)` and widening it
  would break every test double. `GET /api/admin/queue` already names the
  executor per job, which is where an operator looks.

## …and it is the DEFAULT now (FLEETD‑1…10, issue #175)

The owner's answer to #175 was "yes, it should be default". What makes that
safe is that it is a **fall-back, not a redirection**: with no live worker
`fleet-default-executor` answers `#f`, which is the local model and is exactly
where the call ran before, so there is no instance for which this is a
regression. Decisions: the **FLEETD** block in `docs/design/decisions.md`.

```sh
raco test test/pull-tests.rkt   # 31 cases; the two new ones are controlled
bash test/pull-smoke.sh         # section 3f, 10 assertions over HTTP
```

- **THE PLATFORM'S OWN CHOICE FALLS BACK; THE CALLER'S REQUEST IS HONOURED OR
  REFUSED.** One line, and it settles both awkward cases. A caller who NAMES
  `@fleet` against a fleet that is entirely **paused** gets a queue, because a
  paused host may be ready in fifteen seconds — `fleet-can-run?`'s own argument
  and #172's line between `unclaimable` and `held_by_paused`. The DEFAULT
  declines there, because queueing would make an interactive chat wait out
  `WAIT-SECONDS` where the local model answers in two. Same asymmetry for the
  sensitivity policy: an explicit request it refuses is a named 403 (RED‑24), a
  default it would refuse is simply not taken.
- **THE STRICTER QUESTION IS A KEYWORD ON THE SAME WALK**, not a second
  predicate. `fleet-can-run? #:ready-only? #t` — a second copy of the matching
  loop is `executor-can-run?`'s drift, which is the whole reason that predicate
  was extracted. Positive-controlled: neutralize the keyword and the
  "not something the platform picks on somebody's behalf" assertion fails while
  the named-request one still passes.
- **THE TEST IS `paused`, NOT "is it ready", and the suite corrected me.**
  `worker_state` is optional on the wire (PULL‑11): a claim carrying no
  `#:state` leaves it **NULL**, which is where every third-party worker written
  against the old wire sits. My first assertion said the claim reports `ready`;
  it does not, and a default withheld from a host that has reported nothing
  would be withheld from most of a mixed fleet.
- **THE DEFAULT IS RESOLVED IN THE ENDPOINT, AND THAT IS NOT LAZINESS.**
  `run-chat` has ten production callers. Putting it there would flip the
  document tools, the knowledge graph, the beta judge and the localization
  drafter at once — all of which already have model ROLES (KG‑7/LOC‑5) for
  exactly this — and it would reach the paths where a pull executor is refused
  BY NAME for carrying no tool calls, turning a working agent run into a
  refusal. So `ep-ai-chat` carries **two names**: `ex-asked` is what the body
  said, and is what `instance:manage` and `executor-known?` are about; `ex` is
  what the call uses. Collapsing them makes the default operator-only or
  pinning free.
- **THE REPLY HAD TO LEARN TO SAY WHERE IT WENT.** It reported
  `executor: "local"` whenever the body named nothing, which after the flip is a
  call the fleet answered described as local. It now says `"@fleet"`,
  `fleet_default: true` (only when the PLATFORM chose, never `false` —
  QUOTA‑3's rule, and what lets an operator watch the flip take effect) and
  **`model: null`**, because the platform sent no model name and a worker
  answers with the first it declared. Reporting this box's own model there would
  be the misroute-that-lies, and `null` is the rule `endpoint` already follows
  on a `pull` row in the request log (RED‑16).
- **`TMACH_FLEET_DEFAULT` IS INSTANCE-WIDE AND #173'S NOTE SAID PER-TEAM.**
  Contradicted on purpose: what a team chooses between executors is a model
  role and that exists; this answers whether the DEPLOYMENT's fleet serves
  interactive chat, which is topology, like `TMACH_MULTITENANT`. A per-team
  setting with no route to write it would be #113's shape. Unparseable falls
  back to **on**, as every default-bearing knob here does.
- **THE CONSOLE DOES NOT CHANGE YET, AND THAT IS THE LIMITATION TO READ FIRST.**
  `run-chat-stream` refuses `@fleet` because the pull wire cannot stream, so the
  default is deliberately not applied there — flipping it would either start
  refusing every streamed chat or buffer a worker's whole answer and call it a
  stream, which is RED‑14's objection inverted. **The console's chat streams**,
  so the flip reaches API callers and not the product. Making it visible needs a
  worker wire that can carry partial tokens — a new remote kind, which is the
  same thing distributing the AGENT needs, and it is what remains of #175.
- **`"executor": "local"` HAS TO MEAN SOMETHING NOW, AND THE SMOKE IS WHAT
  FOUND IT.** `pick-executor` folded `"local"` into `#f`, so before the flip
  "say nothing" and "say local" were one request and both ran on this box; after
  it there was NO WAY to ask for this node. What that looked like was not a
  failing assertion but a VACUOUS one: §3c's "the simulated echo is not logged"
  passed because the echo it was about had silently become a fleet job nothing
  was going to claim — which then wedged the team's `ai.concurrency` cap at 2 and
  failed **thirty assertions across five later sections** with `the job is not
  running`, three sections away from the cause. An explicit `"local"` declines
  the default and needs no permission (declining to route is not routing to
  specific compute); `""` deliberately does NOT pin, because that is an absent
  field spelled badly. **A flip that changes what the ABSENCE of a field means
  needs a spelling for the old behaviour, in the same commit.**
- **AND THE WAY TO KNOW IT WAS MINE WAS TO RUN THE SMOKE ON `main`.** 41 failing
  lines across six sections, none of them in the new block, read exactly like an
  environmental flake. A worktree at `main` answered in one run: 176 ok, zero
  failures, PASS. [[a flake is a report]] pointing the other way — do not dismiss
  a cascade whose first failure is three sections from your diff, and do not
  assume it either.
- **THE REFERENCE WORKER REPORTS `paused` ON ITS WAY OUT**, from the plumber
  flush (PULL‑11), so a smoke that runs `telemachus-worker --once` leaves a
  standing-down fleet behind and the default correctly declines on the next
  request. §3f says `ready` on `POST /api/workers/state` first, which is what a
  running worker's claim loop does anyway — and then stands the fleet down again
  to assert the fall-back over HTTP, which is the half that makes the flip safe
  for every single-box instance.

## Four cards, four workers (the GPU fleet runbook)

`docs/ops/gpu-fleet-runbook.md` plus four copyable files under
`deploy/gpu-fleet/`. No platform change but one line in `nix/telemachus.nix`,
and that line is the point: **the procedure's step 1 was "clone the repository
and run the worker inside `nix develop`"**, which puts the build toolchain and
the unit suite on a box whose whole job is to claim a job and POST to a local
model. `telemachus-worker` is a packaged wrapper now, so a worker-only host is
`nix profile install github:IoTone/Telemachus` and nothing else.

- **A TMACH WORKER OWNS NO GPU, and the platform has no concept of one.** That
  is the sentence the whole runbook follows from: "split the fleet across four
  cards" is four inference servers, each pinned with `CUDA_VISIBLE_DEVICES`,
  each with an ordinary pull worker pointed at its port. The platform sees four
  executors and cannot tell them from four separate machines. It is also why
  #93's gate asks a **URL** rather than reading a GPU — `readyd.py` is the seam
  where an operator's own definition of ready goes, and ours (VRAM, a
  temperature ceiling, "somebody is using the desktop this card drives") is not
  a knob the worker could have carried.
- **ONE WORKER RUNS ONE JOB AT A TIME, so four workers is what buys four
  concurrent jobs.** One worker in front of four cards gives one job at a time
  however much silicon is behind it; that shape is the fallback for a model too
  big for one card, where the inference server splits layers and a single worker
  fronts the group. On consumer cards with no NVLink that split crosses PCIe and
  is markedly slower, so it is not a starting point.
- **THE PORT SCHEME IS `1143<i>`, NOT `11434+<i>`**, and the arithmetic is only
  half the reason — a unit file cannot do any. The other half is that it leaves
  ollama's default `11434` free, so a stray unpinned `ollama serve` (which will
  have taken GPU 0) cannot be mistaken for a member of the fleet. The GPU index
  is then a digit in every port, endpoint and log line.
- **`TMACH_WORKER_MODELS` IS THE ONE THING HERE THAT FAILS QUIETLY.** It is what
  `executor-can-run?` matches `requirements.model` against AND the model the
  worker sends when a job names none, taking the FIRST in the list. So a 4 GB
  card declaring a 7B is offered exactly the jobs it cannot serve, and a
  mis-declared card answers with the wrong model rather than refusing. What is
  passed as `capabilities` at create time is aspirational: the worker re-declares
  on every claim and `observe-capabilities!` records that.
- **THE QUOTAS ARE THE STEP THAT SILENTLY WASTES THE RIG, and it looks like a
  hang.** `ai.concurrency` defaults to **2** per team, so four workers still run
  two jobs; `ai.tokens.total` is 2,000/day and `ai.requests` 200/day. Jobs sit
  `queued` with nothing `running` and no error anywhere — the shape this file
  already records for the knowledge-graph fan-out and for a bulk l10n draft, now
  with a third way to meet it.
- **VERIFY THE PINNING SEPARATELY FROM THE FLEET.** Four servers that all landed
  on GPU 0 behave like one slow card and read as four healthy workers, so the
  runbook checks `nvidia-smi --query-compute-apps` before minting anything. And
  the acceptance test is a tally — twelve unpinned jobs, then
  `GET /api/admin/queue?status=done | jq -r '.jobs[].executor' | sort | uniq -c`.
  **One name is a fleet with one usable worker**, not a fleet.
- **NEVER A SHARED WORKER TOKEN.** Two processes presenting one token resolve to
  the SAME executor, so the fleet view is wrong about what is running and a drain
  takes both out. One `POST /api/executors` per card, and the token is in that
  201 and nowhere else ever — written to a mode-600 file, which is also what
  lets the worker rotate its own credential (#60) instead of refusing to.
- **`DELETE /api/executors/:id` is the retire**, not a `POST …/retire` — I wrote
  the latter into the runbook from memory and the route table is what corrected
  it. The day-to-day table offers `drain` everywhere `retire` is the reflex,
  because a drain is reversible and leaves a running job alone.
- **A unit file needs `%h`, never `~`**, and a wrong `ExecStart` restart-loops on
  **203/EXEC**, which reads as a crashing worker rather than a wrong path — the
  lesson [[red5buntu-test-lab]] already paid for once. `TimeoutStopSec=30`
  because the worker hands its claim back on the way out (PULL‑12, no attempt
  spent) and a SIGKILL halfway through that leaves the job to wait out its
  120-second lease.
- **The four `deploy/gpu-fleet/` files are not scanned by the config gate**
  (`.service` and `.py` are not in its `--include` list), so every `TMACH_*` in
  them is one a reader can meet and no gate is checking. They are written in the
  `TMACH_*` spelling deliberately — new operator documentation should teach the
  current name (#128 job 2) — and each one was grepped out of
  `docs/ops/configuration.md` by hand.

## The version has ONE home, and it was two releases stale (#227 slice 1)

`refimpl/racketmaximus/VERSION` is the only spelling. Design: `docs/ops/release-runbook.md`.

```sh
cat refimpl/racketmaximus/VERSION                       # the one home
nix eval --raw .#telemachus.version                     # the derivation
nix eval .#packages.x86_64-linux.container.imageTag     # the image tag
raco test test/build-identity-tests.rkt                 # 8 cases, the no-literal one controlled
```

- **IT WAS SPELLED SIX TIMES AND `git tag` DISAGREED WITH ALL OF THEM. I SAID
  THREE, FROM A TARGETED GREP, AND CI FOUND THE FOURTH.** The tags read
  `v0.1.0`/`v0.2.0`/`v0.3.0`, **all cut on 14 Aug 2026 within forty minutes**,
  and 442 commits landed after them while every copy said `0.1.0`. They agreed
  because nobody had touched any of them — LIVE‑IN's shape, and the
  `nix/container.nix` one publishes the number **three ways** by itself (the image
  TAG, the `org.opencontainers.image.version` label and the SBOM component's
  version). `config.rkt`'s own comment had already recorded the defect — *"it is
  `0.1.0` on both, and will be `0.1.0` on every instance for as long as nobody
  bumps it"* — which is why the build-identity work leaned on the COMMIT instead.
  **The full list, which only a sweep produced:**
  `app-version`; `nix/telemachus.nix`; flake.nix's container argument;
  **`scripts/container-smoke.sh`'s default `IMAGE=telemachus:<the old version>`**
  — written as a placeholder because **the gate found its own author**, exactly as
  the ENVN gate failed on `TELEMACHUS_BIND` in its own example: what it refuses is
  a tag an operator could paste, and a placeholder cannot be pasted — (CI's
  container leg failed with "image not found" the moment the tag moved);
  **`compose.yaml` and `deploy/k8s/telemachus.yaml`'s `image:`** (the same
  failure, in the two files an operator copies); plus the `docker run` examples in
  `docs/ops/container.md` and `docs/integrators-guide.md`.
  **THE LESSON IS THE ONE THE REFUSAL SWEEP HAD JUST TAUGHT AND I DID NOT
  APPLY**: enumerate, do not recall. A targeted grep for the places I expected
  found three of six, and the two that break a deployment were not among them.
- **WHAT CANNOT READ THE FILE IS GATED INSTEAD.** `config.rkt`, both Nix files and
  `container-smoke.sh` all READ `VERSION`; a compose file, a Kubernetes manifest
  and a prose example cannot, so `scripts/check-config-reference.sh` fails on any
  `telemachus:<semver>` in the tree that is not the current version — **and in the
  other direction, on a runbook that stops enumerating them**, or the rule rots
  into a gate nobody knows how to satisfy. It is in that script rather than a new
  one so `ci.yml` needed no change (the `telemachus-docs check --locale` rule).
  Three positive controls, all biting: a stale tag, a runbook that drops the list,
  and a VERSION with a second line.
- **A RELEASE DOES RE-RENDER `docs/reference/`, AND THE RUNBOOK FIRST SAID IT DID
  NOT.** `docs/reference/README.md` line 3 reads "Version `<n>`" from the
  generator's `app-version`, so the bump failed CI's drift gate — and that claim
  had been written into the runbook **without being tested**, which is the same
  shape as the `telemachus-docs check --locale` assertion this file records being
  made three times in one session and disproved by its own control. `render` AND
  `render --locale ja`.
- **THE FILE IS INSIDE `refimpl/racketmaximus/`, NOT AT THE REPO ROOT, AND THAT IS
  FORCED.** `nix/telemachus.nix` sets `src = ../refimpl/racketmaximus`, so a
  root-level VERSION reaches neither the store nor the image: `app-version` would
  read it in every developer's checkout and fail on every packaged install —
  **HELP‑2's trap exactly**, which is the same reason `docs/` has to be ingested
  rather than read off disk. Nix also only sees GIT-TRACKED files, so a new
  VERSION must be `git add`ed before `nix build`.
- **IT IS READ AT RUN TIME RATHER THAN BAKED IN AT COMPILE TIME, deliberately.** A
  macro reading the file during expansion is cheaper and puts the number in the
  `.zo` — where `raco make` tracks `config.rkt`'s mtime and **not** VERSION's, so
  editing the version alone would leave a stale compiled constant reporting the
  old one. Fourth appearance of the stale-bytecode trap, and a version is exactly
  the value nobody would think to doubt.
- **A MISSING FILE RAISES; THERE IS NO FALLBACK.** A fallback is how a packaged
  install reports a version nobody shipped (#119's shape). The failure is loud and
  lands in the right place: `nix build` runs the unit suite in the sandbox, so an
  untracked VERSION fails there rather than in production.
- **THE TEST'S SECOND CASE IS THE ONE THAT MATTERS**: `app-version` could agree
  with the file while either Nix copy sat at `0.1.0` — which is precisely the
  state #227 was filed in — so neither build file may contain a semver literal at
  all, and both must name `refimpl/racketmaximus/VERSION`. Controlled: put
  `version = "0.1.0"` back in `nix/telemachus.nix` and it fails by name.
  The first case also pins that VERSION is **one semver line with no trailing
  content**, because Nix reads it at eval time and a stray second line would land
  in an image tag.
- **THE BUILD-FILE CASE READS FILES ABOVE `src`, SO IT ERRORED IN THE NIX
  SANDBOX — REL‑2's OWN FACT, MET FROM INSIDE THE TEST WRITTEN TO DOCUMENT IT.**
  `nix build` put `1/1999 test failures` on exactly that case: the store holds
  `refimpl/racketmaximus` and nothing above it, so `nix/telemachus.nix` and
  `flake.nix` are not there. It SKIPS when they are unreachable **and says which
  check it skipped** — a silent skip is how a path goes unexercised for a year
  (the S3 smoke's lesson, third appearance) — and still bites in a checkout,
  which is where CI runs it.
- **AND `nix build … | tail -5` REPORTED `exit=0` OVER THAT FAILURE.** `tail`
  eats the exit code, which is the trap at the top of this file about
  `bash validate.sh 2>&1 | tail -25` — **second appearance, and the first inside
  `nix build`**, where the verdict line sits well above any window a tail would
  show. Redirect to a file and echo `$?`; never pipe a gate into `tail`.
- **The packaged read is verified by RUNNING it, not asserted**: the derivation
  is `telemachus-0.4.0`, `share/telemachus/VERSION` is in the store, and
  `app-version` out of that store path answers `0.4.0`. That is the whole of
  REL‑2's claim, and an assertion about it from inside the tree would have been
  a statement about the packaging made elsewhere (#119's shape).
- **The paths are anchored at the test file with `define-runtime-path`, never at
  `current-directory`** — the first version used `path->complete-path` and
  resolved against `test/`, two levels off.
- **The number is 0.4.0 and `1.0.0` is the owner's call**, stated on the issue
  rather than assumed: semver's minor bump is the conventional reading for
  additive pre-1.0 work, while 1.0 is a compatibility promise about the HTTP API,
  the SDK contract and the plugin seams — the durable product, per this file's own
  layout note — so it does not follow from how much landed. **No tag was pushed**:
  a tag on a public repository is something people pull.
- **The README's `docs/ops/` parenthetical was already stale** (it omitted the
  GPU-fleet, container and configuration pages), so it is non-enumerative now in
  both languages rather than gaining a fourth name to a rotting list. The site
  builder globs `docs/ops/*.md` and builds the index, so **the new runbook is
  published and linked with no change to the builder** — verified by running
  `build-site.sh` and its own link check (0 broken local links).

## Which build is this? (the version footer)

Reported from outside, and the report was a person looking at a deployment and
concluding it had not taken. It had: **two instances of this platform were
running on one box** — the demo on `:8835` at the merge of #194, and a
validation lab on `:8845` still serving the previous day's code — and the only
way to tell them apart was to read `/proc/<pid>/environ` over SSH. The screens
are identical.

```sh
raco test test/build-identity-tests.rkt   # 6 cases, no server and no subprocess
raco test test/console-tests.rkt          # 10 cases; the footer is the last one
bash test/server-smoke.sh                 # the build block, 9 assertions
```

- **`app-version` ALONE COULD NOT HAVE ANSWERED IT.** It is `"0.1.0"`,
  hardcoded, and was `0.1.0` on both instances; it will stay `0.1.0` until
  somebody bumps it. The COMMIT is the field that answers "is this the code I
  just merged", which is why this is a build identity and not a version string.
- **Resolved once, at instantiation, in three steps, and the last one is
  `"dev"`.** `TMACH_BUILD_COMMIT` (what the packaging stamps) → `.git` in the
  repo this file lives in → `"dev"`. **Never a guess**: a wrong commit is worse
  than an absent one, because somebody will act on it.
- **It does NOT shell out to `git`.** This runs at boot in a container that has
  no git and no shell, and a subprocess on the startup path to answer a cosmetic
  question is the wrong trade. HEAD is read, then the ref it names, then
  **packed-refs** — a freshly cloned branch has no loose ref file, which is
  exactly the state a deployment box is in, and a reader that stopped at the
  loose ref would answer `dev` on every clean clone.
- **A worktree's `.git` is a FILE** (`gitdir: …`), not a directory. Both shapes
  are handled and both have a case.
- **Dirty-or-clean is NOT reported**, because it cannot be known without reading
  the whole working tree, and a commit that silently means "that commit plus
  whatever was edited" is the half-truth this field exists to remove. The flake
  passes `self.rev or "dev"` for the same reason: a dirty tree has `dirtyRev`,
  and a build from it is not a revision anybody can check out.
- **`app-commit` is computed at MODULE INSTANTIATION, so it must come after
  `impl-root`** — a module body runs in order, and the first version of this sat
  above it and died with "cannot reference an identifier before its definition".
  The resolution is exported (`commit-from-git`) FOR the test, which is the only
  way to reach logic that is fixed at instantiation (#110 r4's rule).
- **THE VERSION IS FOR SOMEBODY WHO HAS SIGNED IN** (#11). Version, KDF and TLS
  state were deliberately moved off the public `/health` because an exact
  version is a shopping list; the footer therefore reads `GET /api/whoami`,
  which is authenticated and already fetched on every render pass, and the
  sign-in screen carries none. Both halves are asserted — the smoke `refute`s
  `version` and `commit` on `/health`, and a console case checks `authView`
  does not call the footer.
- **An older server that does not send the field renders nothing**, rather than
  a blank line or a guess.
- The record rides on `admin/status` too, where a monitoring credential already
  read the version (#124's `instance:read`).
- **Not done, deliberately**: the beta funnel carries no footer. It is a public
  marketing page, so it would get the product name and the source link and
  never the version — which is a different decision about a different surface.

## Two answers the fleet could not give (#172, #187)

Both were found by the #169 validation across two machines, and both are the
same shape: something true, written where the only reader that exists cannot
see it.

```sh
raco test test/fleet-tests.rkt   # 12 cases; the #172 one is controlled
bash test/pull-smoke.sh          # section 3d, 8 assertions over a REAL stream
```

- **THERE ARE THREE ANSWERS TO "WHY IS THIS NOT RUNNING", NOT TWO** (#172).
  `unclaimable` is "nothing CAN run it" and QUOTA‑3's `waiting` is "the
  platform will not let it yet". A host that has reported `paused` (PULL‑11) is
  neither — alive, matching, and not taking work, which is what the readiness
  gate (#93) produces every time a GPU host loses its card. It counted as a live
  candidate, so a queue nothing was going to drain reported `unclaimable: 0`
  and an operator concluded work was about to run. `held_by_paused` is the
  third figure, computed in the SAME scan so the two are samples of one instant
  and partition the same rows.
- **`executor-can-run?` DELIBERATELY DID NOT CHANGE.** It is also the claim's
  authoritative check, and `worker_state` is self-reported and WITHDRAWN when
  the row goes stale (PULL‑11e) — folding it in would make the claim path
  depend on a field that flaps between polls, and would say a paused host
  *cannot* run work when the truth is that it will not right now. The state is
  reported BESIDE the capability answer, which is the separation `waiting` and
  `runnable` already keep on a queue row.
- **A DRAINED host still counts as `unclaimable`, and that is pinned** — "a
  drained host must not read as a reason the queue can drain". What changed is
  the console's hint, because "check a worker's models, or start one" is the
  wrong advice when the remedy is to resume a box you drained yourself.
- **MY OWN ISSUE HAD A MEASUREMENT WRONG, AND REPRODUCING IT IS WHAT SHOWED
  ME.** #172 claimed the drained case shared the defect. It does not: the lab
  reading that said so carried `scanned: 0`, i.e. a queue the report saw as
  EMPTY, because a claim had already taken the job. The first attempt at the
  regression case made the identical mistake — **`worker-claim!` TAKES WORK**,
  so declaring a worker's capabilities after enqueueing leaves nothing queued
  to count. Declare first, enqueue second. A number quoted from a live box is
  evidence of what that box was doing, not of what the code does.
- **AN SSE BODY RUNS AFTER ITS HANDLER HAS RETURNED** (#187), so it is outside
  `with-auth`'s parameterize extent and everything inside it that reads the
  request principal from the DYNAMIC CONTEXT sees `#f`. Three things do, and
  all three are in the model path a streaming endpoint exists for: the
  model-request logger — so every streamed chat was written with a NULL team
  while `GET /api/model-requests` filters `WHERE team_id = ?`, leaving the row
  correct in every respect except the one that makes it readable — the egress
  policy's request context, and the pull router's team/user.
- **The fix is in `sse-response`, not at the two call sites.** The principal is
  captured while the handler's extent still holds and rebound around the body,
  as a VALUE rather than a second read, so it cannot go stale and does not care
  which thread writes the body. Both of today's SSE endpoints are model calls
  and both were wrong; a third would have rediscovered it.
- **The quota was right on the same path all along, and that was the clue.**
  `tenant-quota-record!` takes the principal as an ARGUMENT, closed over
  lexically; the parameter was the only thing that did not cross the boundary.
  Where a value can be passed, pass it.
- **NOTHING EXERCISED THE STREAMING PATH END TO END, ANYWHERE**, which is how a
  defect that exists only there survived: `requestlog-tests.rkt` reads rows
  directly, so it saw a perfectly good row. `test/mock-llm.rkt` answers SSE
  when a request asks for `stream: true` now (the chunk shape the real adapter
  reads, then `[DONE]`), and `pull-smoke.sh` §3d drives a real stream through a
  push executor pointed at it. **The simulated echo is not logged at all** —
  RED‑16, nothing left the process — so a streaming assertion needs a real
  backend or it asserts nothing.

## A search field, and figures that explain themselves (#176, #178)

Two layout reports from outside, one console slice. Neither is cosmetic in the
way a layout report usually is.

- **A FIELD AND ITS BUTTON ARE ONE CONTROL** (#176). `searchView` was a `.row`,
  whose children are flex COLUMNS — the left one a label plus the input, the
  right one a bare button — so `align-items:end` aligned the button to the
  taller column's bottom edge and it hung low beside the field. Nudging the CSS
  would have left two heights to reconcile for ever; `.searchbar` is one
  bordered box with a borderless input inside it, so there are none. **The focus
  ring moves to the WRAPPER** (`:focus-within`), or an input with no border of
  its own shows nothing at all when it has the caret.
- **The label went with it, and so did the button's word.** The heading already
  says Search, so the old shape said it three times on one screen. A button
  whose whole label is a glyph needs an accessible name, so the magnifier
  carries `title` AND `aria-label` — never a bare 🔍.
- **The search field goes through `sendKey` now (#174), and should always have.**
  It had its own `ev.key==='Enter'` test and therefore no `isComposing` check,
  so the Enter that CONFIRMS a Japanese IME conversion searched for a half-typed
  word — the same defect #174 fixed in the chat prompt, in the one field that
  already sent on Enter. One rule, three surfaces.
- **A NUMBER NOBODY CAN READ IS DECORATION** (#178). The Workers card drew
  `12 ✓ 0 ✗ 3 ⧖` per host, muted, over a window named only in a column header's
  `title` — and the third figure is the fleet's central failure event (the host
  went quiet mid-job and the platform gave the work back to the queue). Each
  figure carries its OWN tooltip now, a non-zero failure or expiry is coloured
  while zero stays muted, and there is a visible legend. **The window is a
  control** (`?hours=`, which the server clamps to 720, so the list stops at
  30d): the figures silently changed meaning when anybody passed it.
- **`class="small"` AND `class="small danger"` MATCHED NO RULE IN THE SHELL**,
  for as long as this card has existed. Six buttons — Drain, Resume, Retire, the
  token dismiss and both pagers — were bare user-agent buttons, and the one
  IRREVERSIBLE control on the card (a retire revokes the worker token) looked
  exactly like the reversible one beside it, flush against an unexplained
  number. They use the shell's own vocabulary now (`.btn.sm.ghost` /
  `.btn.sm.bad`), the actions cell has a border, and Retire stands clear of
  Drain. **Grep the stylesheet for a class before inventing one** — nothing
  fails when a class does nothing.
- **Changing an English string makes its Japanese STALE**, which the CI gate
  fails on: `ui.wkwindow` ("24h" → "last {window}") and `ui.wkwindowhint` cost
  two ja edits beside the five new keys. A window in a string is a lie as soon
  as the window moves.
- **Two of `doSearch`'s three messages were English LITERALS** in a console that
  is otherwise entirely in the catalogs, so a Japanese operator searched and was
  told "no results" in English. Found by reading the function this slice was
  already reshaping; they are `ui.searchmin` and `ui.noresults` now.
- **The results area reserves nothing until it holds something** (`#sres:not(:empty)`),
  which is the other half of "the card is mostly empty space" — an inline
  `style="margin-top"` on an empty div beats any stylesheet rule, so the margin
  had to move to the sheet rather than be overridden there.
- **The shell is cached at startup**, so the `.searchbar` rule needs a restart
  on a live box; the console's own JS is read per request and does not.

```sh
raco test test/console-tests.rkt    # 9 cases; the eight new assertions are controlled
```

## The sign-in screen: a repaint must not be empty

- **`authView()`'s inputs are always EMPTY, and the sign-in screen DOES get
  repainted while signed out.** `setLang()` and `applyBrand()` both call
  `render()`, so switching language after typing a username wiped it — an empty
  login field, mid-sign-in. Paint it through **`paintAuth()`**, which carries
  `lu`/`lp`/`lc`/`bu`/`bp` and the caret across the swap. Never go back to
  `app.innerHTML = authView()` at a call site.
- **`render()` fetches in TWO ROUNDS, and the shape is the dependency graph.**
  It used to be five sequential calls — `loadBranding`, `loadI18n`,
  `loadCatalog`, `refreshMe`, `/api/features` — which is invisible on localhost
  and was the whole of what made signing in feel slow. Round one is
  `Promise.all([loadBranding(), loadI18n(), refreshMe()])`: all three are
  independent, branding and the config are public, and whoami reads neither.
  Round two is what genuinely depends on round one — `loadCatalog` needs the
  locale `loadI18n` resolves, `/api/features` needs the principal `refreshMe`
  resolves — so those two go together. Measured at 300ms/call: sign-in 2283ms →
  1316ms, reload-with-token 1566ms → 633ms.
  - **Do not move a locale-SENSITIVE call into round one.** `api()` sends
    `X-Telemachus-Locale: S.lang`, so branding and whoami now go out with the
    PREVIOUS pass's locale. Neither reads it (branding is operator-authored;
    whoami is ids, permissions and policy numbers, and its `locale` field comes
    from the database, not the header) — but the next call added there might.
  - The theme still lands before the first paint: the whole round is awaited
    before anything reaches `#app`.
  - `stale()` is checked once per ROUND now rather than once per call. That is
    still every await boundary, which is what the generation counter needs.
- **The button enters a pending state (`ui.signingin`) the instant it is
  clicked**, because two rounds is still a visible beat on a real box. That is
  ALSO the double-submit guard: two `doLogin()` calls would mint two sessions and
  race two renders. `S.signingIn` is cleared in a `finally`, or a throw leaves
  the button disabled for ever with no way back but a reload.
- The auth→shell swap and the first paint after the blank window are faded
  (`.tmx-enter`, 150ms), with `@media (prefers-reduced-motion: reduce)` turning
  it off. `fadeIn` forces a reflow before re-adding the class, or a node that
  already carries it keeps the finished animation and nothing fades.
- **A browser test that switches language on the sign-in screen must put
  `localStorage.tmx_lang` back.** A stored choice legitimately wins over the
  instance default, so leaving one set silently broke the gate's later "console
  repaints in Japanese" assertion — the failure appears in an unrelated step.

## A schedule at an hour somebody recognises (#140)

`cadence` on `job_schedules` (migration 0053): `interval` (what #135 shipped,
still the default), `daily` and `weekly`. Decisions SCHED‑15…18.

```sh
raco test test/schedule-tests.rkt   # 12 cases; the three new rules are controlled
bash test/server-smoke.sh           # 12 more "schedule:" assertions
```

- **NOT CRON, and the reason is a sublanguage.** Five fields with ranges, steps
  and lists is a parser; the workflow bindings and the funnel's validation
  vocabulary were both frozen for the same reason. `at_minute` (minutes after
  LOCAL midnight) plus `days_of_week` (0‑6, Sunday = 0) covers both waiting
  callers with no grammar. A real crontab line gets a translation layer above
  this, never a second scheduler.
- **THE ZONE LIVES ON THE SCHEDULE**, defaulted from the creator's effective zone
  and then fixed. A schedule is a standing instruction: if its author travels and
  changes their profile, "07:00 before the morning meeting" must not silently
  move for everybody else. The default is resolved in the HANDLER, so
  `schedules.rkt` stays free of the settings layer.
- **A local time the clocks jumped over passes the DAY over and records
  `dst-gap`.** TZ‑5 says the caller decides; this is the caller deciding. Firing
  at some other time that morning is a schedule that silently moved; inventing
  the instant is a lie. The REPEATED hour needs no rule — TZ‑5 already yields the
  first occurrence, which is the one to fire.
- **`next-firing` is the ONE place "next" is computed** — create, tick, resume and
  patch all call it. SCHED‑11's skip-don't-catch-up then falls out of the
  arithmetic: the answer is always STRICTLY after the instant asked about.
  Positive-controlled — `>=` instead of `>` fires twice and fails the test.
- **A patch RECOMPUTES the due time**, and is validated AS THE SCHEDULE WOULD BE:
  switching to `daily` in the same request that supplies `at_minute` is accepted,
  switching without one is refused, so a patch cannot reach a state a create
  could not. Without the recompute it fires once at the old hour and only then
  obeys the edit, which reads as the edit not having taken.
- **`interval_seconds` is reported only for the cadence it drives.** The column is
  NOT NULL from 0051, so a daily row carries a nominal 86400; a number nothing
  computes with is how a reader comes to believe the wrong thing (LIVE‑IN's
  lesson, pointed the other way).

## Whose clock it is (#137)

`users.timezone` (migration 0052) plus org and instance defaults;
`domain/time/zones.rkt` reads the IANA database, `domain/time/tz-policy.rkt`
decides whose zone applies. `POST /api/profile` takes `timezone`,
`GET /api/timezones` lists what is on disk, `GET/PUT /api/timezone` is the
instance default and `GET/PUT/DELETE /api/org/timezone` the company's.
Decisions TZ‑1…6.

```sh
raco test test/timezone-tests.rkt   # 7 cases, pinned to the IANA database
bash test/server-smoke.sh           # the "timezone:" block, 14 assertions
```

- **An IANA NAME, never a stored offset.** An offset is wrong half the year in
  most of the world, and a schedule asks about the FUTURE, where only the rule
  can answer.
- **THE LAYERS DO NOT TIGHTEN**: user → org → instance → UTC, a person's choice
  winning. Branding's rule (TEN‑2d), deliberately not SESS‑4's — a session
  timeout governs what is PERMITTED, a timezone governs how a number is
  rendered, and nobody is protected by being forced into the wrong clock.
  `timezone-report` names the layer that answered.
- **tzdata is built "slim", and the FOOTER is the normal path here.** The
  transition table stops where a zone's rule became regular (Europe/London's
  last entry is in the 1990s); everything after it is a POSIX TZ string in the
  file's footer. A reader that walks only the table answers today's question with
  a rule from thirty years ago — and a scheduler only ever asks about the future.
- **The POSIX offset sign is INVERTED** (`PST8` is UTC‑8). Negated once, at the
  parse; getting it backwards is a sixteen-hour error that still looks like a
  plausible time of day.
- **`local->epoch` answers `ok` / `nonexistent` / `ambiguous`** because twice a
  year an hour is skipped and an hour repeats, so "07:00 local" is not always one
  instant. It uses TWO PROBES either side of the day: the offset depends on the
  instant while the instant is what is being solved for, and a single round-trip
  check cannot see the repeated hour at all — the first version silently reported
  `ok` for London's SECOND 01:30, i.e. it would have fired an hour late.
- **The oracle is Python's `zoneinfo` over the same tzdata**, carried in
  `test/timezone-tests.rkt` as literals — sigv4.rkt's rule. The cases are what a
  60-minute northern-hemisphere reader gets wrong: Lord Howe's **30-minute** DST
  step, Chatham's **45-minute** offset, and a 2030 instant.
- **`TZDIR` is declared in the Nix closure, and the CONTAINER is why.** The image
  has no `/usr/share/zoneinfo` and no shell to debug with, so falling back to the
  system path works on every developer's box and resolves everything to UTC in
  production. `TMACH_ZONEINFO` overrides it. With no database found, every
  zone is UTC — which is what the platform did before, so nothing breaks and
  nothing is local either.
- **An unknown zone is REFUSED, never substituted** — validated against what is
  on disk, like `available` locales. Someone quietly given UTC for a typo finds
  out from a report that arrives at the wrong hour.
- **A zone name is whitelisted, not escaped**: it arrives from a database row and
  becomes a PATH, so `..` is the whole point (blobs.rkt's digest rule).
- **Stored timestamps stay UTC**, all of them — ONB‑8's line applied to time.
  `${principal.timezone}` joins `${principal.locale}` in the bindings.
- **An instance-tier audit entry still needs `#:team-id`** (the acting
  operator's). The smoke caught `instance.timezone` being written and invisible —
  the FOURTH appearance of that shape; `session.policy` still has it.

## The platform's clock (#135)

Nothing ran work on a timer. A schedule is **a row that enqueues an ordinary
job** — `domain/sched/schedules.rkt`, migration `0051-job-schedules`,
`/api/schedules*`, `jobs:schedule`. Decisions SCHED‑10…14.

```sh
raco test test/schedule-tests.rkt   # 6 cases; the three load-bearing rules are controlled
bash test/server-smoke.sh           # the "schedule:" block, 14 assertions
```

- **It is NOT a second execution path, and that is the whole design.** The job it
  fires inherits the team, the user, quota admission, the org gate, cancel, the
  lease, the fence, SCHED‑9's ceiling and the whole FLEET surface from `jobs`, so
  the table holds a principal, a kind and a cadence and nothing about running.
- **`user_id` is NOT NULL.** A schedule with no user is a system principal and
  this platform has none — a job runs as `(user-principal conn user team)`. It is
  also the complete answer to "who may see what this pulled".
- **A MISSED TICK IS SKIPPED, NOT CAUGHT UP**: the next due time is computed from
  NOW, so a box down for a day fires once rather than 1,440 times against a
  budget sized for one. Resuming a paused schedule obeys the same rule.
  Positive-controlled — advancing by `due + interval` fails the test.
- **The claim is one guarded `UPDATE … RETURNING`, believed only if a row comes
  back** (#17). Advancing the due time BEFORE deciding whether to fire makes a
  crash between the claim and the enqueue cost a SKIPPED tick, never a duplicate
  run. `claim-schedule-tick!` is exported FOR the test: an assertion over a
  hand-copied UPDATE agrees with any change to the real one, and two SERIAL tick
  calls cannot see the guard at all, because the first advances the due time —
  that control passed against the unguarded version until the claim was
  extracted.
- **One at a time per schedule, and `queued` counts as outstanding.** That is
  what BOUNDS the queue: admission defers at CLAIM and never at enqueue, so
  without it an over-budget team's schedule enqueues a job every tick for ever.
- **A firing is audited, a skip is not.** An overrunning schedule would write an
  entry every tick (PULL‑11e); the row carries `skipped`, `last_skip_reason` and
  `last_skip_epoch` instead. The firing entry names the SCHEDULE's team, or
  `audit-list` cannot see it (QUOTA‑3, third appearance).
- **The interval floor (60s) is a constant, not an env knob** — the tick rides
  `set-reaper!` at 30 seconds, the SIXTH thing on that seam, so anything shorter
  could not be honoured. Cron was declined: a parser plus a timezone question,
  and the dialects already disagree about "day".
- **`jobs:schedule` is an ADMIN permission**, and reading is held to the same one
  as writing: the payload is the input of every job the schedule fires. It is
  sealed like `jobs.payload` and **listed in `CONTENT-SECRETS`, where that one is
  not** — a job row settles in minutes and #59 purges it, a schedule outlives key
  rotations, and a sealed column `rewrap` does not walk is silently unrotatable.
- **The principal is not patchable.** Changing whose authority a timer spends is a
  new schedule, not an edit — an edit would leave every audit entry already
  written naming the wrong person.
- **`nz` renders SQL NULL as the jsexpr null, which is TRUTHY in Racket.** The
  "has this ever fired" test therefore has to be `string?`: the first version
  asked `jobs WHERE id = 'null` and the driver refused the parameter. The unit
  test is what found it.

## A plugin that owns data (#121)

A plugin had no connection at load time, so one that keeps data worked around it:
`CREATE TABLE IF NOT EXISTS` on first use, which on PostgreSQL **lost a
duplicate-key race in 1 of 6 rounds at 48 concurrent first requests** and then
needed a hand-rolled lock.

```sh
raco test test/plugin-migration-tests.rkt   # 8 cases; the prefix check is controlled
```

- **`(provide migrations)`, a list of `(list name sql ...)`.** The platform
  applies them through its OWN runner after every plugin has loaded and before it
  serves, so they are ordered, recorded in `schema_migrations` as
  `x.<plugin-id>.<name>`, transactional and run once.
- **PASSING A CONNECTION TO `init!` WOULD MOVE THE RACE, NOT REMOVE IT**, which
  is why the issue's second option was declined. `load-plugins!` runs once per
  PROCESS, so two replicas run the plugin's DDL concurrently anyway — the same
  collision, in the platform's boot instead of the plugin's first request.
- **DATA, NOT A THUNK, and the validation is the reason.** A plugin already runs
  arbitrary code in `init!`, so a procedure would add no authority — but a list
  of SQL strings can be CHECKED, and every table and index must be named
  `x_<id>_…` (dashes to underscores). A thunk could `CREATE TABLE users` and
  nothing could tell. Schema-qualified names are refused too, or `public.users`
  would walk straight past a check written on the bare name. Positive-controlled:
  with the prefix check stubbed true, `CREATE TABLE users` and
  `ALTER TABLE api_tokens` are accepted.
- **A bad migration fails THAT PLUGIN's load**, the rule `check-route!` and the
  workflow validator already follow — not a request later.
- **THE "MIGRATED BY A NEWER BUILD" CHECK HAD TO LEARN ABOUT THIS, and only
  running it showed me.** `schema-problem` reported `x.example-tools.notes-seen`
  as a migration from the future and a healthy instance refused to start. A
  plugin's id is not the platform's schema and says nothing about the platform's
  build, which is what that check is for; `x.` ids are excluded, in both
  directions — an applied one this build does not know about means a plugin was
  removed or is not loaded, and refusing to boot over an uninstalled plugin would
  be a new way to take an instance down. The check still catches a real core id
  from a newer build, and there is a test for both.
- **Two replicas starting together can still collide** — one wins the
  `schema_migrations` insert, the other's transaction rolls back and takes its DDL
  with it. That is the property the PLATFORM's own migrations have always had, so
  it is stated rather than papered over: a plugin's are not a new race class.
- **A `format` string gained an argument and not a placeholder**, so every plugin
  failed to load with "format string requires 7 arguments, given 8". #48's
  plugin-failure reporting is what made that loud instead of one line in sixty.
- **Recurring work is NOT solved by this and must not be bolted on.** A thread
  started in `init!` has no team, no principal and no request context — that is
  what makes it dangerous, not merely awkward: `can?` has nobody to answer about
  and the org gate has no tenant to scope to. A job kind is the answer for
  anything that acts; a RECURRING job has no primitive yet, and `set-reaper!` is
  the platform's private seam, not a plugin-facing one. That wants its own issue
  (what a missed tick does, whether two replicas both fire, what an overrunning
  run does) and #114's feed poller needs the same thing.

## Bytes with nothing pointing at them (#122)

A refused upload left its blob in the store for ever, and uncounted — so the
quota that refused it was measuring the wrong number from then on.
`release-blob-if-unreferenced!` runs from the DELETE path only, so nothing ever
looked at those bytes again.

```sh
raco test test/blob-sweep-tests.rkt   # 5 cases, both safety properties controlled
```

- **The write cannot move, and the existing comment was half right.**
  `repo-put!` stages the blob before admission because the size is not known
  until it has, and a quota enforced on a client-supplied `Content-Length` is not
  enforcement. The comment there accounted for the ROW it leaves behind and said
  nothing of the BYTES; that is the whole bug.
- **NOT delete-on-refusal, which is the obvious fix and is wrong.** Content is
  stored once per ORG (DOC‑5/DOC‑6), so two teams in one company uploading the
  same file share a blob, and team A over quota deleting "its" blob destroys what
  team B's version row depends on. That is the NORMAL dedup path, not a corner
  case — and #86 slice 1 already had to fix this exact class once, where
  `repo-delete!` never consulted `repo_upload_parts` and destroyed the bytes a
  live multipart upload needed.
- **A TABLE, not a scan of the store** (`repo_blob_staging`, migration 0050).
  The blob-store seam is put/get/delete/stat with **no list**, so the issue's
  "sweep every blob no version points at" cannot be written against a bucket at
  all. A row per in-flight stage makes the sweep read rows instead — bounded by
  what is actually in flight — and it covers the crash between the write and the
  version row, which no refusal handling can.
- **The age floor is a CORRECTNESS requirement.** The gap between `blob-stage!`
  and the version INSERT is exactly when a legitimate blob has no row yet, so a
  sweep with no floor deletes bytes an upload is about to reference.
  `TMACH_BLOB_STAGE_REAP_MINUTES`, default 60, `never` off, and 0 falls back
  to the default rather than being honoured. **Positive-controlled: with the
  floor set to 0 the "nothing is collected inside the floor" case fails.**
- **`blob-referenced?` is asked for every row — the ONE rule, not a second one.**
  It counts version rows AND `repo_upload_parts` in that org, which is what #86
  slice 1 consolidated, and asking it is what makes the sweep safe where
  delete-on-refusal was not. **Also positive-controlled: stub it to `#f` and the
  shared-blob case fails, bytes destroyed.**
- **NO QUOTA REFUND, and that is not an oversight.** `quota-record!` runs AFTER
  admission, so a refused upload was never charged and a crash before that point
  never charged either — there is nothing to give back. The staged PARTS of a
  multipart upload are the opposite case (charged on arrival, refunded in
  `drop-upload!`, S3‑8), so copying that pattern here would double-count.
- **Fifth thing on the `set-reaper!` seam**, ten minutes, beside the upload
  reaper it is a sibling of. Not in the S3 listener, for the listener's own
  reason: it is off by default, and these bytes come from the ordinary front door.
- A stray insertion put this block INSIDE the idempotency reaper's `when` form
  and it still compiled as far as the paren balance went. `raco make` caught it
  only because the inner `define` then referenced a name out of scope; read the
  surrounding form after a scripted insert into a nested `cond`/`when`.

## A monitoring credential that cannot reset a password (#124)

Every operational READ — `/api/admin/status`, `/api/metrics`,
`/api/admin/workers`, `/api/admin/queue`, `/api/admin/audit/verify` — required
`instance:manage`, and a token holding that can reset any user's password and
rewrite instance settings. So a monitoring credential was a full operator
credential, which is the one credential a monitoring system should never hold:
it is the account most likely to sit in a config file on a box nobody hardened.

- **The fix is a NARROWER PERMISSION, not a new tier.** `instance:read` is
  instance-tier like its sibling, so it still answers only to an operator; the
  monitoring credential is an operator-issued **token scoped to
  `instance:read`**, and the scope is what caps it (RBAC‑4). Before this there
  was no scope that could read the fleet without also permitting the reset.
- **`instance:manage` implies `instance:read`, by name.** `perm-matches?`'s
  wildcard rule cannot see it — `manage` and `read` are different actions — and
  without the implication an operator whose token is scoped `instance:manage`
  would be refused the very routes this opened up. **The implication goes one
  way only**, and that asymmetry is the feature; TEN‑2h had to special-case the
  OPPOSITE direction for `org:read-data`, so an error either way is a silent
  privilege change. Both halves are tested.
- **`GET /api/admin/audit/export` deliberately does NOT move.** Verify answers
  "is the chain intact", which is a monitoring signal; export hands over the log
  itself, which is the opposite of "no tenant names, no document content". It
  stays `instance:manage`, and it already audits itself.
- **A handler's own `require-perm` had to move too.** r2 left two layers on the
  authorization path, so a route re-gated in `routes.rkt` while its handler still
  demanded `instance:manage` would refuse exactly the token the permission exists
  for — the dispatcher admits it and the handler throws it out.
- **The 403's wording changes, and three existing smoke assertions pinned the old
  one.** `Forbidden: instance:read` is now what a member sees on those routes,
  because the message names the permission actually required. That is the point,
  but it is a visible change for anyone matching on the string.
- **Do not reach for `POST /api/orgs` as the "mutating route" control.** The
  multi-tenancy flag gate answers **404 before any permission is consulted**
  (r2's load-bearing order), so single-tenant that assertion passes for the wrong
  reason. `PUT /api/session-policy` is a mutating route that is always on.
- An OpenMetrics rendering of the same numbers is a reasonable follow-up and is
  deliberately not here: the permission was the ask, a text format is a
  convenience for one scraper, and the JSON already answers anything that can
  read JSON.

## A 500 says nothing, and four refusals were riding on the leak (#123)

`handle` answered `(err (exn-message e) 500)`, so **every** unhandled exception's
message became the response body. The duplicate-username `INSERT` is how it was
reported from outside, and SQL is the least of it: #83 r4 sealed four stored
`error` columns precisely because this platform's own code quotes what it choked
on — the strict renderer names the missing placeholder, DWF‑5's extraction names
the JSON path **and the offending value**, the KG extractor quotes a snippet it
refused. That reasoning applies unchanged to a response body, and the wire had
never been looked at.

```sh
raco test test/error-response-tests.rkt   # 6 cases, positive-controlled
```

- **`server-error-response` lives in `server/errors.rkt`**, a module with NO
  DATABASE in it — peer.rkt's and startup.rkt's move, and here it is
  load-bearing: once the duplicate username answers 409 there may be **no
  request left that raises**, so a smoke assertion for the 500 path would pass
  by never reaching it.
- **IT WAS IN `kit.rkt` FIRST, with a comment claiming it was "unit-testable
  without a live server", AND THAT WAS FALSE.** Requiring kit instantiates the
  connection POOL, which reads `DATABASE_URL` at module instantiation — and
  **CI's SQLite leg sets `DATABASE_URL` to the EMPTY STRING**, which
  `db-connector` refuses. So the test passed on every machine where that variable
  is unset or valid and failed only in CI, with
  `db-connector: unsupported DATABASE_URL` and no test name attached. **A unit
  test must not require `server/kit.rkt`**; put the rule in a module that really
  has no server in it, and reproduce CI's condition with
  `DATABASE_URL="" raco test test/*-tests.rkt` before trusting a green run.
  `req-header` and the request id moved with it.
- **The body is `{error: "internal error", request_id}`** and the message goes to
  **stderr** with the same id. That keeps the diagnostic — which is what putting
  it in the body was buying — without putting it on the wire. The test asserts
  the message IS in the log, because a version that merely dropped it would pass
  every other check.
- **One request id per request.** `request-id-of` in kit states the precedence
  (a bound id, then inbound `X-Request-Id`, then fresh) once; `handle` binds it
  and `with-auth` reads it instead of minting a second, so the 500 and the audit
  entries agree about which request they belong to.
- **FOUR DELIBERATE REFUSALS WERE REACHING CALLERS ONLY BECAUSE OF THE LEAK**,
  and all four were really 400s — the leak was masking a misclassification:
  `run-chat`'s "no model configured" (×3 sites), the engine's "input 'x' is
  required", and "the reply does not honour response_format: $.total …". They
  are `raise-user-error` now. **This is the half of the slice that mattered**: a
  caller could not tell their own mistake from a server fault, which is #123's
  actual complaint, and three suites failed in sequence until each was found.
- **`exn:fail:user?` is caught in `handle`, and its clause must PRECEDE
  `exn:fail?`** — `exn:fail:user` is a subtype and the first matching clause wins
  (PULL‑14's ordering lesson). Catching it centrally is what makes the rule true
  everywhere rather than wherever a handler remembered to wrap; seven handlers
  already wrapped it one at a time and still do, as r2's two-layer habit.
- **A 400 may carry a value a 500 may not, and the line is who supplied the
  input.** The schema refusal names the value that failed, and that value came
  from the model's reply to the CALLER's own prompt and schema — theirs to read.
  The copy #83 sealed is different: a workflow step's stored `error` quotes
  content out of a document somebody else may own.
- **A duplicate username is a 409 on both planes now**, the same string and code
  `POST /api/org/members` always used. Usernames are instance-global (TEN‑2b), so
  the check is not team-scoped.

## Sign-in: the record, the throttle, and your own sessions (#116, #117, #118)

Three reports, one code path. `ep-login` was nine lines that authenticated and
minted a token: no attempt limit, no record of anything, and nothing anywhere to
end a session with. #38 bounded how long a session CAN live and gave nobody a
way to end one.

```sh
raco test test/signin-tests.rkt    # 14 cases; the timing pair is positive-controlled
bash test/server-smoke.sh          # the "sign-in, sessions and the attempt throttle" block
```

- **#117's gap was 168 MILLISECONDS, measured, not estimated.** An unknown
  username returned in **0.13 ms** and a wrong password in **168 ms**, because
  `authenticate` answered `#f` before touching the KDF. That is not a subtle
  oracle; it is a thousandfold difference, readable over any network. There were
  **TWO** cheap paths, not the one reported: `(sql-null? ph)` short-circuits the
  same way, and `POST /api/orgs` without `owner_password` creates exactly those
  rows. Both now answer `(verify-absent-password password)`, which runs the live
  KDF against a dummy hash and **always returns #f** — so it is the branch's
  RESULT, not a side effect somebody can drop while "simplifying".
- **The dummy hash is minted at first use from the live KDF**, not baked in as a
  literal: the iteration count is read at runtime, so a literal would silently
  stop matching the real cost the first time an operator raised
  `TMACH_PBKDF2_ITERS`.
- **A timing test is written as a RATIO, never an absolute.** `test/signin-tests.rkt`
  asserts the cheap path costs at least 40% of a known-wrong-password call in the
  same process. An absolute millisecond bound would flap under load; the ratio of
  two identical operations does not. Positive-controlled: against the old code it
  fails printing both figures.
- **The attempt counter is a ROW (migration 0049), and the address throttle is
  in memory.** Deliberately different: an address is a throttle, so a restart
  clearing it costs nothing and an attacker changes address anyway; an ACCOUNT
  lock is a control, so it must survive the restart an attacker can cause and
  must not grant each replica its own allowance. This is also where QUOTA-3's
  "ask the audit log instead of keeping a table" move does NOT apply — that
  question is asked on a scheduler tick, this one on an unauthenticated public
  endpoint, where a `meta LIKE` scan per request is a denial-of-service
  amplifier the caller controls.
- **A 429 with `Retry-After`, never a sleep.** A sleep holds a request thread,
  which is a resource an unauthenticated caller could exhaust on purpose. Three
  failures are free, then the delay doubles to a 60-second cap. **The throttle
  refuses a CORRECT password too while the delay runs** — it has to, or it would
  be an oracle of a different kind — which is exactly why it is capped.
- **The hard lock is OFF unless `TMACH_LOGIN_LOCK_FAILURES` is set**, because
  a lock only an operator can clear is a denial-of-service primitive against a
  known username. The way back in is `POST /api/admin/users/:id/password`, which
  #54 built for this, and which now clears the counter — **without that a locked
  account has no recovery path at all**, since the lock refuses the sign-in that
  would otherwise clear it.
- **`user.login` is audited on success AND failure**, and the success half is the
  more serious omission: the audit log is the record (DEL‑7 keeps it through an
  erasure, #84 r3 chains it) and "who signed in, from where" was absent from it
  entirely. The entry carries the attempted username and the address and nothing
  else — never the password, never the body. The failure entry does NOT say which
  of bad-password / unknown-account / bad-2FA it was: telling the log would hand
  anyone who can read it the oracle #117 just closed.
- **A person's own sessions are their own rows — no permission.** `GET /api/sessions`,
  `POST /api/logout`, `DELETE /api/sessions` (everywhere else) and
  `DELETE /api/sessions/:id`, all scoped by `user_id` AND `kind` **in the
  statement**, so a member cannot reach a colleague's session or the team's
  worker token by guessing an id. Deliberately NOT a widening of `GET /api/tokens`,
  which is the TEAM's API tokens behind `settings:manage` — widening it would
  have handed a member the team's machine credentials to read. `kind` (migration
  0032) is what makes the two separable.
- **Somebody else's session id is a 404, not a 403.** Whether another person
  holds a given token id is not a question this route should answer.
- **The cap EVICTS THE OLDEST and never refuses a sign-in** (`TMACH_MAX_SESSIONS`,
  default 10, `never`/`0` off). "Refuse the N+1th" turns a full session table
  into a lockout, and before this slice nothing ended a session early, so an
  ordinary person on a laptop, a phone and a second browser would have reached it
  within a week. Each eviction is audited (`user.session.evicted`): a session that
  ends by itself with no record is indistinguishable, to its owner, from one that
  was stolen.
- **The cap is NOT inside `issue-token!`.** That function has 25 call sites and
  the cap is a property of interactive SIGN-IN; `ep-login` calls
  `enforce-session-cap!` itself, which also lets it audit what was evicted.
  Returning a third value from `issue-token!` was tried first and reverted.
- **The console's "log out" now logs you out.** It cleared `localStorage` and
  called nothing, so the bearer it discarded stayed valid server-side for up to
  the absolute cap — on a shared machine, 8 hours. The revoke is awaited and its
  failure IGNORED on purpose: a network error must still sign you out of this
  browser, and a token nobody holds is the lesser problem.
- **A conditional SQL clause with a fixed argument list, for the fourth time.**
  `revoke-other-sessions!` built `" AND id <> ?"` conditionally and passed two
  parameters — written two lines under a comment quoting #86 slice 1's identical
  bug. It is two statements now. `test/signin-tests.rkt` is what caught it, which
  is the argument for the test file rather than for the comment.
- **`created_epoch` is SECONDS, so two sessions minted in one second tie** and
  come back in the engine's order. Cosmetic for a list a person reads, and the
  reason a test must age its rows rather than assert on insertion order.
- **A console card for sessions is NOT built** — the API is the contract and the
  logout fix is the part a person can see. A card needs `ui.*` strings in two
  catalogs and a tour update, which is its own slice.
- **`grep -c` counts LINES.** `grep -c '"prefix"'` on a one-line JSON reply
  answers 1 for any number of sessions; count occurrences with `grep -o | wc -l`.
  And **`meta` rides in the audit EXPORT as a string**, so its quotes are
  escaped — a smoke needle must be `username\":\"sven`, not the shape the
  handler wrote. Both cost a red run.

## Session timeouts (issue #38, slice 70)

`domain/authz/session-policy.rkt` — an **idle** timeout and an **absolute** cap,
which is what the OWASP Session Management Cheat Sheet asks for. Migration
`0032-session-policy`; decisions SESS‑1…8 in `docs/design/decisions.md`.

- **Two clocks, because they answer different attacks.** Idle limits an
  unattended desk; absolute limits a stolen token that is being *used*, which
  never idles out. Shipped defaults are 30 minutes and 8 hours — the least
  disruptive ends of OWASP's own bands (15‑30 low risk, 4‑8 for a full-day
  worker). `null` on a field means no limit on that axis, spelled explicitly so
  "I did not set this" and "I turned this off" cannot look the same.
- **Only `kind = 'session'` is governed.** Migration 0032 added `kind`,
  `created_epoch` and `last_used_epoch` to `api_tokens`. A machine token is idle
  by design and idling one out is a silent outage, so `api` and `worker` are
  exempt. **`#:kind` on `issue-token!` defaults to the EXEMPT value**, so a caller
  who forgets it mints a token that behaves as tokens did before. `name` cannot
  stand in for the kind: a login is named "login" but a member added to a team
  gets a session with no name at all.
- **The epoch columns exist because `created_at` and `last_used_at` are TEXT
  `CURRENT_TIMESTAMP`, whose format differs by dialect** (SQLite
  `2026-08-21 04:16:09`, Postgres `…225696-07`). A rule comparing those would be
  invisible on one and wrong on the other — the same trap `LastModified` set in
  the S3 listing. Epoch seconds, like `expires_at` and the quota windows.
- **Two layers: an instance document and `session-policy:<org-id>`**, both in the
  `instance_settings` table branding and localization already share, so the org
  layer needed no migration. **An org may TIGHTEN and may never loosen** (SESS‑4):
  the effective value is the stricter per axis, and an org asking for a week of
  idle time gets the instance's thirty minutes rather than an error. This is
  deliberately asymmetric with branding, where the org's document wins whole —
  branding is cosmetic, this is a control and the instance owns the floor.
- **Enforced in `resolve-token` and nowhere else**, the one place a bearer becomes
  a principal. A lapsed row is revoked with a REASON (`expired-idle` /
  `expired-absolute`) so `GET /api/tokens` can show an operator why a session
  ended, and so a lapsed session cannot be revived by using it.
- **A corrupt stored document reads as the shipped posture, not as "no limits".**
  `normalize` fills every field from the defaults: a control must fail CLOSED.
- **The upgrade signs nobody out.** Existing rows default to `kind = 'api'` with
  NULL clocks, so nothing is enforced on them; they still expire on
  `expires_at`. Existing rows include customers' machine credentials, and
  breaking those is worse than letting old browser sessions run out.
- **The console's countdown is driven by the last REQUEST, never by pointer
  activity** (`S.lastReq`, stamped in `api()`). The server measures requests, so a
  mouse-driven timer would show a live session the server had already expired.
  "Stay signed in" issues a real request, which is exactly what refreshes the
  server's clock. The banner is wired with `addEventListener`, not `data-h-click`,
  because it lives in the static shell rather than in a render pass.
- **A live workflow run keeps a session alive** while its view is open: that poll
  is the console's only recurring request. Nothing else polls, so an idle console
  really does go idle.
- **The Admin card talks minutes and hours; the wire talks seconds.** An empty box
  means null, not zero.
- `GET`/`PUT /api/session-policy` (`instance:manage`);
  `GET`/`PUT`/`DELETE /api/org/session-policy` (`org:read` / `org:manage`).
  `GET /api/whoami` carries the caller's own effective policy, which is what the
  console counts down against.
- **The deliberate 400 for a bad policy is pinned in `server-smoke.sh`, NOT in the
  e2e gate** — that gate fails on any console error and a 400 logs one. Same call
  the branding theme's refusal made.

```sh
raco test test/session-policy-tests.rkt   # 19 cases: validation, tightening, both clocks, resolve-token
bash test/server-smoke.sh                 # the "session policy:" block, 13 assertions
TMACH_MULTITENANT=1 bash test/multitenant-demo.sh   # section 8c, the org layer
```

## Who may call: the peer gate (issues #40, #41)

- **Identity headers are a LOOPBACK convenience, not a login.** `current-principal`
  falls back to `X-Telemachus-User` / `-Team` when there is no bearer — and until
  this gate, an instance bound to a network address handed a full principal to
  anyone who could reach it, ahead of RBAC, scopes, the org gate and session
  policy, none of which run before a principal exists. `domain/authz/peer.rkt`
  owns the rule (`peer-trusted?`), so it is unit-testable without a live server;
  `TMACH_TRUSTED_HEADER_PEERS` names a reverse proxy that may assert
  identity, and nothing is trusted for looking private (10.x is somebody else's
  network).
- **`POST /api/bootstrap` is loopback-only too**, or gated by
  `TMACH_BOOTSTRAP_SECRET` (`X-Telemachus-Bootstrap`, compared in constant
  time). Before this, a fresh instance on a LAN belonged to whoever called first.
  The refusal names both paths — a bare 403 on a fresh instance reads as a broken
  build.
- **A loopback peer is only the box itself when nothing FORWARDED the request.**
  A reverse proxy on the same host (`tailscale serve`, nginx, caddy) connects
  from 127.0.0.1 for whoever called it, so behind one every request had a
  loopback peer and anyone who could reach the proxy could name a user in a
  header, or bootstrap a fresh instance. Found while rewriting
  `docs/deploy-tailnet.md`, which recommended exactly that arrangement. Two
  rules in `peer.rkt`: a request carrying any of `FORWARDING-HEADERS` is never
  local (the caller cannot remove what the proxy appends), and
  `TMACH_LOOPBACK_TRUST=off` withdraws loopback's standing altogether for a
  proxy that adds none. A peer NAMED in `TMACH_TRUSTED_HEADER_PEERS` is exempt
  from the first rule on purpose — it is a proxy trusted to assert identity.
  The per-address throttles were the other half: behind a proxy they saw one
  address for everybody. `TMACH_TRUSTED_PROXIES` names the proxies whose
  `X-Forwarded-For` is believed, and `forwarded-client-ip` in `peer.rkt` reads
  it FROM THE RIGHT — the last entry is the one our proxy appended, everything
  to its left is the caller's to forge — skipping entries that are themselves
  trusted proxies. An unreadable hop answers the peer, so a caller can never
  choose their own limiter key. `kit.rkt` keeps two addresses apart:
  `peer-ip-of` (the connection; the ONLY thing the peer gate asks) and
  `client-ip-of` (throttle keys and audit entries). Off unless configured. The
  S3 listener has its own address field and does not use it.
- The smokes run on localhost, so they exercise the ALLOWED side; the refusal is
  pinned in `test/peer-tests.rkt` instead. A smoke on the same host can never be
  a stranger, which is exactly why the gap survived so long.

## Plugins: directories, pages and failures (issues #44, #45, #48)

- **`TMACH_PLUGINS` is a `:`-separated LIST, searched after the built-in
  directory.** It used to name the ONE directory to load, so pointing it at a
  plugin of your own silently removed doc-pipeline and every other shipped one. A
  literal `-` entry drops the built-ins for a deployment that means to.
- **A plugin's pages come from where the loader loaded it** (`plugin-dir`), not
  from `impl-root/plugins`: a plugin outside the checkout used to serve its tools
  and routes while 404-ing every page it had. The directory is kept beside the
  listing, never inside it — the listing is JSON on an API and the server's
  filesystem layout is nobody's business. The listing does carry `bundle: true/false`.
- **A plugin that fails to load is REPORTED**: `plugin-failures`, `failed` on
  `GET /api/plugins`, a `WARNING: N plugin(s) FAILED` block at boot, and
  `TMACH_PLUGINS_STRICT=1` to refuse to start. It used to be one log line
  among sixty, which is how a stale `plugins/*/compiled/*.zo` after the 9.3 bump
  left `example-tools` missing and the instance "healthy".
- **Two plugins with one id: the first wins and the second is a failure**, rather
  than a silent shadow.
- `raco make server/main.rkt` does NOT reach a plugin's entry module (it is
  `dynamic-require`d), so a Racket upgrade leaves stale `plugins/*/compiled/`
  bytecode that fails to load. `rm -rf plugins/*/compiled` after a version bump
  — **and after anything else that invalidates a module a plugin requires**,
  which is the half that bit in #91 req 3: a positive-control harness cleared
  `domain/*/compiled` to defeat the stale-`.zo` trap, `plugins/*/compiled` was
  left holding bytecode built against the old `executor.rkt` exports, and
  `translate-chat` silently stopped loading. **Nothing fails loudly** — the unit
  suite does not load plugins — and what it costs is GENERATED ARTIFACTS:
  `telemachus-docs render` wrote a `docs/reference/` with that plugin's workflow
  and tools missing, and `telemachus-localize extract` wrote an `en.json` two
  strings short. The localize gate caught the second (the direction
  `--required en` exists for) and the drift gate caught the first; neither would
  have, had both run in the same broken state and been committed together.
- **A SYMLINKED plugin directory is OPT-IN: `TMACH_PLUGINS_LINKS=1`.**
  Symlinking a downstream plugin into `plugins/` is the normal way to develop one,
  and the only way for a plugin that requires TMach modules by relative path
  (`../../domain/authz/authz.rkt`) to resolve them — `TMACH_PLUGINS` cannot,
  because the relative path only lands on `domain/` from two levels under
  `refimpl/racketmaximus/`. But `plugins/` is inside the checkout, so an
  always-on link would join every test run and every generated document. Three
  things now keep a local link from leaking:
    1. `load-plugins!` takes `#:skip-links?`, and `server/main.rkt` skips links
       unless `TMACH_PLUGINS_LINKS` is set.
    2. `cli/telemachus-docs.rkt` ALWAYS skips them — `docs/reference/` is
       committed and CI fails on drift, so one developer's link would otherwise
       write a customer's routes into the repository and break the gate for
       everyone without it. This was observed: fixing the link's `PLTCOLLECTS` made
       it load, and the drift gate immediately reported `api.md plugins.md
       strings.json`.
    3. All nine server-booting harnesses `unset TMACH_PLUGINS
       TMACH_PLUGINS_LINKS` beside the `export PLTCOLLECTS` line they already
       had. They are unset rather than merely unused because a developer exports
       them in their own shell, and `server-smoke.sh` asserts `"failed":[]` — with
       `PLTCOLLECTS` reset the downstream plugin's own collections are gone, so it
       fails and the suite fails with it.
- **A downstream plugin also needs its OWN collections on `PLTCOLLECTS`**, or it
  fails with `collection not found` while the instance otherwise looks healthy.
  The devShell sources an optional, gitignored `.env.local` AFTER setting
  `PLTCOLLECTS`, so it can append; see `.env.local.example`. The plugin's link
  itself is gitignored — it belongs to its own repository.

## Secrets at rest (issue #19)

`domain/authz/secretbox.rkt` — AES-256-GCM over libcrypto EVP, the same FFI seam
`sha2.rkt` uses, pinned to NIST's GCM vectors. Operator runbook:
`docs/ops/secrets-at-rest-runbook.md`.

- **Three values cannot be hashed** and so are sealed instead:
  `users.totp_secret`, `repo_credentials.secret_key`, `executors.secret_key`.
  Everything else (passwords, API tokens) stays a hash.
- **The claim is narrow and deliberate: it defends a DUMP, not a HOST.** The key
  is in the environment, so anyone running as the server can read it; a backup,
  a replica or a volume snapshot travels without it. The old note in `creds.rkt`
  argued encryption "moves the secret from one file an attacker already has to
  another" — true of a host, false of the dump, which is the case that happens.
- **`TMACH_SECRET_KEY` is NOT `TMACH_SECRET`.** Rotating the pepper
  signs everyone out (a fine emergency action); if it also sealed secrets, that
  same action would destroy them. 64 hex = the key; anything else is a
  passphrase, stretched with PBKDF2, never truncated.
- **No key configured = plaintext, and that is supported** — it is the "trusted
  database" position, now visible (`secrets:` in the boot line and in
  `GET /api/admin/status`) rather than inherited.
- **Storage is `enc:v1:<key-id>:<nonce>:<ct+tag>`; anything else is plaintext
  and reads as-is**, so adopting a key needs no migration. `cli/telemachus-secrets.rkt`
  (`status` / `keygen` / `rewrap`) seals existing rows and rotates
  (`TMACH_SECRET_KEY_OLD` reads, the current key writes). Never do this at
  boot: a mistyped key would seal every row with a key nobody has.
- **The AAD is `<table>.<column>:<row-id>`**, so a ciphertext moved between rows
  does not open. Adding a new stored secret means adding a row to `SECRETS` in
  the CLI as well as wrapping at the seam.
- **A sealed value that will not open RAISES.** Never make it fall back to "" —
  an empty TOTP seed silently disables someone's second factor.
- **A TOTP seed is the one credential its owner cannot rotate by using it**, so
  it is revocable now: `DELETE /api/2fa` (self) and `DELETE
  /api/admin/users/:id/2fa` (`instance:manage`), both audited `user.2fa.reset`.
- **Recovery codes are the way back in** (issue #26, migration `0030`). Ten
  single-use codes, issued BY `enable-2fa!` itself — handing out a second factor
  without one is how people lock themselves out. They are **hashed** (`hash-token`
  over `recovery:<normalized>`), because unlike the seed a code is compared, not
  computed from; rotating the token pepper therefore retires outstanding codes
  along with outstanding tokens. Matching forgives case and dashes (they are typed
  off paper). Spending is the same statement as matching (`UPDATE … WHERE used_at
  IS NULL RETURNING id`), so two sign-ins cannot both spend one; a spent row is
  KEPT so "already used" stays distinguishable. `reset-2fa!` deletes them with the
  seed. `POST /api/2fa/recovery-codes` re-issues (replaces, never tops up — a set
  on paper should be the whole truth); `GET` returns only `remaining`.
- The key is memoized by its **raw value**, not by the variable name — a cache
  keyed on the name pins whatever was set first, which breaks any test that sets
  a key and any process handed a rotated environment.

```sh
raco test test/secretbox-tests.rkt        # NIST vectors + the stored-form rules + the three seams
```

## The audit log's ordering key (issue #47)

`at` is `CURRENT_TIMESTAMP` — one-second resolution on SQLite — and `id` is a
random UUID, so entries written in the same second came back in an order unrelated
to what happened. `audit_log.at_us` (migration `0033-audit-seq`) is epoch
MICROSECONDS, and `audit-stamp!` bumps it so it strictly increases within the
process: milliseconds were tried first and a loop of five writes landed in the
same one. `audit-list` orders `at DESC, at_us DESC, id DESC` — `at` first because
it is right for rows written before the column existed.

**`test/fold-tests.rkt` builds a half-migrated database** (the world before the
0022 fold) and runs TODAY'S code against it, so any later migration the code
depends on has to be in its `also-required` list. A real instance never sees a
partial schema; that test does.

## Branding (Admin > Branding)

Instance title, tagline and logo, editable by an operator. `domain/branding/branding.rkt`
over a generic `instance_settings` key/value table (migration `0023`), so the next
instance-wide setting needs code, not a migration.

- **`GET /api/branding` is PUBLIC** and must stay so — the sign-in screen renders the
  title/tagline/logo for someone who has no token yet. Writes are `instance:manage`.
- The logo reuses `onboarding_assets` and the existing public `/api/beta/asset/<id>`
  route. One asset mechanism, not two.
- An uploaded logo REPLACES the mark and the wordmark both; the console falls back to
  the Mentor mark plus `S.brand.title` when there is none. This is separate from the
  beta funnel's own theme — that is a public marketing page, this is the product name.

### The console's theme (integrator theming)

The branding document carries a `theme`, and it is **the funnel's token vocabulary**
(`brand brandInk bg surface ink muted radius mode fontBody`) on purpose: a customer's
palette is written once and worn by both. Per-org for free — it is the same
`branding:<org-id>` document, so TEN‑2d's Host routing themes a company's console
before anyone signs in.

- **Tokens are values, never declarations**, so each is validated against a narrow
  pattern (hex colour, `<n>px`, an enumerated font/mode) rather than escaped.
  **An unknown token is a 400**, not a silent drop — a token that does nothing is
  how a customer concludes the theming is broken.
- **Contrast is ENFORCED server-side** (`theme-problem`), not warned about like the
  funnel editor does: this is the screen people sign in on, and an instance that
  themed its own sign-in link into invisibility has no way back through the UI.
  WCAG AA — 4.5:1 for text/muted/panel/button label, 3:1 for brand on ground.
- **The button label is checked against the MIXED ground, not `brand`.** The console
  paints `--accent2` as `color-mix(brand, <the dark side>, 50%)`; `BUTTON-MIX` in
  branding.rkt must stay equal to that percentage, or the gate judges a colour
  nothing draws.
- **Which side is "dark" is MEASURED, not read from `mode`** (`darker` by luminance):
  an operator who sets light colours while `mode` still says dark should get a
  legible button, not a refusal about a token they did not think they set.
- **The read side is forgiving where the write side refuses**: an invalid stored
  token falls back to the shipped one, because `GET /api/branding` is the PUBLIC
  sign-in screen and must never 500.
- `applyTheme` in the console maps tokens → CSS custom properties on every render
  pass (branding is public, so the sign-in screen is themed too); `--panel2`,
  `--line`, `--accent2/3` are DERIVED with `color-mix`, so a theme stays the few
  decisions an integrator actually wants to make. A browser without `color-mix`
  drops those and keeps the stylesheet's values.
- The e2e gate proves the mapping end to end (live preview, then a reload reading
  the stored theme). **The server's 400 for an illegible theme is pinned in
  server-smoke, NOT in the e2e gate** — that gate fails on any console error, and a
  deliberate 400 logs one.

## Paths: anchor at definition, never at use

**`serve/servlet` repoints `current-directory` at the web server's own default web
root while it handles a request** — inside the read-only Nix store on a packaged
install. Any relative path resolved lazily, at write time, therefore aims at the
store. This shipped once: the blob root defaulted to `"data/blobs"` and the first
document save returned
`make-directory: ... /nix/store/.../web-server/default-web-root/htdocs/data/ Permission denied`.
Startup was healthy and every unit test passed.

Use `anchor-path` / `data-dir` from `config.rkt` for anything on disk. Three things
now guard it: roots are absolute by construction, `test/repo-tests.rkt` asserts
"blob roots are absolute and cwd-independent", and **`server/main.rkt` refuses to
boot with a relative blob root** (after plugins load, so it checks the store that
will actually be used).

## Validating the demo end to end

```sh
bash test/e2e/validate.sh                                        # fresh throwaway server
BASE_URL=http://<host>:8835 bash test/e2e/validate.sh --no-server   # a live box
DATABASE_URL="postgres://…" bash test/e2e/validate.sh            # honours a pre-set URL
```

No screenshots: sign-in + branding → bootstrap → notes → documents create **and
edit** → repository upload with byte-identical download → search → **the document
pipeline** (upload → "Run workflow…" → derived documents → "Processed by" → an
Automation firing on an upload; against the scripted mock model, see slice 59)
→ workflows/jobs/usage → Admin > Branding round-trip → sign out/in. It also fails on
**any uncaught page/console error** and **any 5xx**, which is how a broken write path
gets caught even when no assertion names it. The screenshot *tours* do not assert and
will photograph a broken page — use this to gate a deploy.

## Working with `gh`

- **`gh run list --json databaseId --template` prints the id in SCIENTIFIC
  NOTATION** (`3.9375597644e+10`), because the template renderer treats it as a
  float. Passing that to `gh run watch` fails with `HTTP 404` and `gh` still
  exits 0, so a watch that never watched looks exactly like a watch that passed.
  Use `--jq '.[0].databaseId'` instead, which prints the integer.
- `gh issue view <n>` without `--json` fails on this repo with a Projects-classic
  deprecation error from the GraphQL API. `--json number,title,body,comments`
  with a `--template` works.

## A message to somebody outside the company (EXT‑1…EXT‑12)

`domain/mail/contacts.rkt`, `domain/mail/templates.rkt`, `domain/mail/external.rkt`,
`domain/mail/inbound.rkt`, `domain/mail/dkim.rkt`, `server/api/contacts.rkt`;
migrations 0077–0081; seven company-plane routes and three instance routes.

```sh
raco test test/email-contacts-tests.rkt test/email-external-tests.rkt \
          test/email-inbound-tests.rkt test/dkim-tests.rkt
bash test/server-smoke.sh
```

- **THE GUARDS ARE IN THE DOMAIN FUNCTION, NOT THE ROUTE.** A plugin may require a
  core module, so a route-level check is a check a plugin never meets. The order in
  `mail-external!` is the design: permission, contact, suppression, transport,
  template, quota, limiters, dedupe — each before the thing it protects.
- **A REFUSAL IS A VALUE FOR THE THREE ORDINARY STATES.** A suppressed contact, no
  transport and a duplicate answer `{queued: 0, reason}`. A caller that has to catch
  an exception to learn "this address is blocked" reports it as a bug.
- **THE PERMISSION-COVERAGE GATE FORCED THE ROUTES TO EXIST.** Adding `org:mail`
  without a route that enforces it fails `test/route-perm-gate-tests.rkt` with
  "granted and enforced NOWHERE". That is the gate working, and it is why the slice
  grew six routes rather than one.
- **`locales-root` MOVED INTO `config.rkt`.** The composer runs in the delivery path
  with no request, so the domain needs the catalog directory; `server/kit.rkt` now
  delegates to it. `with-locale` parameterizes `current-localizer`, so `t` stays the
  one lookup.
- **THE LINTER TREATS A DOMAIN MODULE AS A SURFACE.** `domain/mail/templates.rkt`
  and `domain/events/describe.rkt` are in the check's path list, so every
  non-user-facing literal in them is `no-i18n` — error messages, event names, URL
  fragments, punctuation. `mail.rkt` is NOT in the list: it is mostly SQL, and
  holding every literal there to `t` or `no-i18n` would be a sweep that says nothing
  about the message.
- **A REPLY TOKEN NOTHING REDEEMS IS A DEAD END.** The first version minted one
  unconditionally, so a supplier's answer went to an address nobody read. The token
  row and the address are now decided together: with the `messages` consumer on the
  address is `reply+<token>@<domain>`, and without it the reply goes to the person
  who sent the message and no token row is written.
- **THE DKIM PROOF IS A REAL VERIFICATION, ON THE WIRE TOO.** `test/dkim-tests.rkt`
  signs a message and hands the signature, the public key and the signing input to
  `openssl dgst -verify`, requiring "Verified OK". The body hash is checked
  separately, because a signature over the wrong body hash verifies perfectly and
  still fails at the receiver. `test/email-external-tests.rkt` then drives
  `smtp-deliver!` into the mock relay and verifies the signature against the
  message AS RECEIVED, which is the only assertion that catches a signature
  computed over a header block that differs from the one sent.
- **THE DNS RECORD IS A COMMAND, NOT A WORKSHEET.** `telemachus-secrets dkim`
  prints `selector._domainkey.domain IN TXT "v=DKIM1; k=rsa; p=…"` from the stored
  sealed key, the stored selector and `dkim_domain` when it is set. The private key
  is readable by nothing but the signer, so without the command the public half is
  unobtainable and the signature cannot be verified by anybody.
- **A HEADER NAME IN `h=` IS SIGNED FROM THE LAST INSTANCE** (RFC 6376 5.4): a
  duplicated `Subject` must not be free to change after the fact, so
  `dkim-parse-headers` is searched bottom-up.
- **THE INBOUND SWITCHES GATE THE DISPATCH.** The poll asks the `bounces` switch
  before it suppresses and the `messages` switch before it spends a reply token. A
  switch that still changes state when it is off is worse than no switch.
- **THE POLLER READS BY UID POSITION, NOT BY UNSEEN.** `UID SEARCH UNSEEN` skips
  any message a person opened in webmail, so the shipped path is
  `UID SEARCH UID <last+1>:*` with `(uidvalidity, last_uid)` stored. Two traps: a
  range whose start is past the largest UID answers the largest (RFC 3501), so the
  comparison is made after the fact; and `STATUS INBOX` on a configured folder
  reports the wrong mailbox's generation, so the folder is interpolated.
- **THE ERASURE TAKES THE REPLIES TOO.** `inbound_messages.from_address` is the
  address again and its body is that person's words, so `contact-delete!` removes
  them with the tokens and the deliveries, in one transaction.
- **THE THREE MESSAGES A NEW PERSON MEETS FIRST ARE LOCALIZED NOW** (EXT‑13).
  Confirming an address, resetting a password and accepting an invitation were the
  last English literals in the subsystem, and nothing saw them because they sat in
  `mail.rkt`, which is not a scan surface. They are `verification-*`, `reset-*` and
  `invitation-*` in `templates.rkt`, and the language is the READER's:
  `users.locale` for the first two, the INVITER's for an invitation, because
  somebody being invited has no account and no locale. An expiry is a key per form
  (`mail.reset.ttl_one` / `ttl_many`) rather than a plural in a sentence, because a
  catalog holds text and not a rule. The test asserts a `ja` reader gets Japanese
  and that no `{placeholder}` survives, which is the failure a translation produces
  and an English-only string cannot.
- **A CURL CONFIG VALUE MUST BE QUOTED AND ESCAPED.** `curl -K -` reads one
  directive per line, so a password containing a `"` ends the string early and a
  newline starts a directive; `imap.rkt` escapes both and every command carries
  `connect-timeout`, `max-time` and `max-filesize`.
- **`#px`/`#rx` LITERALS REJECT `(?i)`** and need the scoped `(?i:...)` form, and
  adjacent string literals are NOT concatenated in Racket — both cost a run here.
- **`query-row` WITH TWO STRING ARGUMENTS TREATS THE SECOND AS A PARAMETER**, which
  produced a "no such column" that looked like a migration failure and was not.
- **`pregexp` REJECTS `\t` AND `\r`** as "illegal alphabetic escape" while PCRE
  accepts them, so a pattern built at run time uses `regexp`, not `pregexp`.
- **`hasheq` IS IMMUTABLE**, so a counter that is incremented in a loop is
  `make-hasheq`.
- **`jsexpr->string` REFUSES A STRING KEY**, so a stored JSON document is built with
  symbol keys and the API's own vocabulary stays strings; the conversion is in
  `normalize-consumers` and nowhere else.
- **CURL'S OUTPUT FOR A UID FETCH IS NOT THE MESSAGE.** `-X "UID FETCH n
  (BODY.PEEK[])"` prints `* 1 FETCH (BODY[] {101}` before the literal; the trailing
  `)` and the tagged OK are consumed by curl and do not appear (`test/mock-imap.rkt`
  is what settled it, against a server that answers RFC 3501 semantics).
  `strip-fetch-framing` removes the prefix, and it matters beyond tidiness: the
  prefix carries the SEQUENCE NUMBER, so `raw_sha256` would change whenever another
  message was expunged and the `raw_sha256` dedupe would never fire.
- **`test/imap-tests.rkt` is the only test that crosses the wire** for the inbound
  mailbox: every other case injects `#:fetch` and `#:uids` into `inbound-poll!`,
  which is right for the dispatch and leaves the client untested. Keep it that way —
  the framing bug above was invisible to a scripted fetch by construction.
- **`\r?\n` DID NOT MATCH IN A `#rx` LITERAL** while `(\r\n|\n)` does, measured
  on the fetch line in `strip-fetch-framing`. `#rx` is Racket's own engine (`\r` and
  `\n` are real CR and LF there, unlike `#px`, which REJECTS them as "illegal
  alphabetic escape"), and the `?` after the CR is what failed.
- **AN ABSENT `active` ON `/api/email-inbound` LEAVES THE STORED SWITCH ALONE**, the
  rule the password follows. The route is a whole-document write, so defaulting an
  absent field to `false` means a client that omits it silently stops the poller, and
  mail arriving while nothing reads it is the failure nobody sees. `active: false`
  stops it.

## Git

- Commit/push only when asked. Branch before committing on the default branch.
- End commit messages with: `Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>`
