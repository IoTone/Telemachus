# Integrator's guide

For a team putting **their own product** on TMach: their palette, their tools,
their screens, their API. Nothing here is a fork — every seam below is a supported
extension point, and the worked example is
[`refimpl/racketmaximus/plugins/integrator-demo/`](../refimpl/racketmaximus/plugins/integrator-demo/),
which fills all four of them and is exercised by `test/server-smoke.sh`.

Reference material, generated from the source and always current:
[`docs/reference/`](reference/) — [sdk.md](reference/sdk.md) for the authoring
surfaces, [api.md](reference/api.md) for every route, [plugins.md](reference/plugins.md)
for the seams, [permissions.md](reference/permissions.md) for the permission catalog.
[openapi.json](reference/openapi.json) is the same route table as `api.md` in
OpenAPI 3.1, for a viewer or a client generator. **It carries no request or
response schemas** — those are not declared anywhere in the source either page is
generated from, so treat a missing body as unknown and read the route's own
description. What the table does declare rides in `x-tmach-*` on each operation:
how the route authenticates, the permission it enforces, and whether that
permission is pre-checked by the dispatcher (`role`) or weighed against a
particular document by `can?` (`resource`), which also admits the owner and
anyone holding a grant.

---

## 1. What you can change, and what you cannot

| You want | You get | How |
|---|---|---|
| Your name, logo and palette on the console | All of it | §2 — the branding document |
| Your own capabilities the model can call | Tools, RBAC-checked like built-ins | §3 |
| Your own screens | Served by the platform, behind a bearer token | §4 |
| Your own API | Routes under a prefix that cannot collide | §5 |
| Background work | Job kinds on the platform's queue and quotas | §6 |
| Your own tables | Migrations the platform runs like its own | §6b |
| Your marketing funnel | Three render tiers, fully skinnable | §7 |

What is **not** available today, stated plainly so you do not design around it:

- **A plugin cannot add a tab to the core console.** It serves its own screens (§4)
  instead. There is no extension point inside `static/index.html`.
- **Feature flags are per instance, per org and per team** (issue #63; this was a
  stated gap and is now built). `chat`, `agent`, `translate`, `search` and
  `workflows` can each be switched off at any of the three layers:
  `PUT /api/instance-features {"features":{"chat":false}}` (`instance:manage`),
  `PUT /api/org/features` (`org:manage`, the caller's own company), and
  `POST /api/features/<name> {"enabled":false}` (`settings:manage`, one team).
  The console drops the tab as well as refusing the endpoint.

  **A layer may TIGHTEN and may never LOOSEN.** A team cannot turn on what the
  instance or its company turned off — that is refused by name with a 409 rather
  than stored and ignored — because a feature switch is a *control*, and the same
  call session policy makes (SESS‑4). This is deliberately the opposite of
  branding, where a company's document wins whole: branding is cosmetic, this
  governs whether an endpoint answers.

  `GET /api/features` reports the effective answer plus `disabled_by`, naming
  which layer said no — so "why is this tab missing" has an answer that does not
  involve diffing three documents. A team's own `off` is remembered under a layer
  that also says no, so flipping the instance switch back does not silently
  re-enable a team that opted out. Individual tools switch per team only
  (`POST /api/tools/<name>`).
- **No hot reload.** A plugin is loaded at boot; adding one means a restart.

## 2. Theme the console

The branding document carries the palette, and it is the *same token vocabulary* the
beta funnel uses — so you write your palette once and every surface wears it.

```sh
curl -X PUT $BASE/api/branding -H "Authorization: Bearer $OP" -d '{
  "title": "Acme Trade",
  "tagline": "Import compliance, in-house",
  "theme": {
    "bg": "#101014", "surface": "#1b1b22", "ink": "#f5f5f7", "muted": "#a0a0ad",
    "brand": "#c9a227", "brandInk": "#ffffff",
    "radius": "12px", "mode": "dark", "fontBody": "Serif"
  }
}'
```

| Token | What it paints |
|---|---|
| `bg` | the page ground |
| `surface` | cards, panels, the header |
| `ink` | body text |
| `muted` | secondary text — timestamps, counts, "no results" |
| `brand` | links, active tabs, the button ground (deepened) |
| `brandInk` | text **on** a brand-coloured button |
| `radius` | corner radius, `0px`–`16px` |
| `mode` | `dark` or `light` |
| `fontBody` | `System`, `Serif`, `Mono` or `Rounded` |

There is an editor at **Admin → Branding** that previews live. The logo goes up
separately (`POST /api/branding/logo`) and replaces both the mark and the wordmark.

Four things worth knowing before you fight the API:

- **An unknown token is a 400.** We refuse rather than ignore, so a token that does
  nothing cannot look like a token that does not work.
- **Contrast is enforced, not advised.** WCAG AA — 4.5:1 for text, muted text, text
  on a panel and a button label; 3:1 for the brand on its ground. A theme below the
  floor is refused with the pair and the measured ratio named. This is the screen
  people sign in on; there is no way back through a UI nobody can read.
- **Only these nine tokens.** `--panel2`, hairlines and the button's hover state are
  derived from them, so a theme stays the few decisions you actually want to make.
- **`GET /api/branding` is public**, because the sign-in screen renders it before
  anyone has a token. Writes are `instance:manage`.

### Per company, on a multi-tenant instance

With `TMACH_MULTITENANT=1`, each company gets its own branding *and its own
theme* — one more document, the same shape:

```sh
curl -X PUT $BASE/api/org/branding -H "Authorization: Bearer $ORG_ADMIN" -d '{ … }'
```

Resolution: the **Host header** first (the superadmin sets `orgs.domain`, so a
company on `acme.example` is themed before sign-in), then the caller's own org once a
bearer resolves. A company that has set nothing wears the instance's branding
**whole** — there is no per-field merge, because a half-branded console is the
confusing outcome.

## 3. Ship a tool

A tool is a capability the model may call. It registers through the same registry as
the built-ins, so per-tool RBAC and per-team activation apply for free.

```racket
(provide tools)
(define tools (list (list "shipment_eta" shipment-eta-schema "chat:use" shipment-eta)))
;; handler: (conn principal args) -> a string, a jsexpr, or an artifact
```

The schema is plain OpenAI-compatible function JSON; `define-tool` in
[sdk.md](reference/sdk.md) writes it for you. Return an **artifact** when the result
*names* something rather than carrying it (a document, a table, a link) — the model
gets one line, the console renders a card, a workflow step keeps the whole value.

## 4. Serve your own screens

Put them in `plugins/<id>/bundle/`. The platform serves that directory at
**`/api/x/<id>/bundle/*path`** to a caller with a bearer token, answered
`Cache-Control: private, no-store`.

```
plugins/acme/bundle/index.html   →  GET /api/x/acme/bundle/
plugins/acme/bundle/app.js       →  GET /api/x/acme/bundle/app.js
```

- **A bundle page is served under the STRICT policy**, which is the console's own
  posture: `script-src 'self'` with no `'unsafe-inline'`, and script, connections
  and frames reach this origin only. So your page's code is a **file beside it** —
  `<script src="./app.js"></script>`, as `plugins/example-tools/bundle/` does — not
  a `<script>` block, and no inline `onclick=` either; the policy refuses both. Ship
  every other asset in the bundle too: a CDN font or script is blocked, and that is
  deliberate.
- **The escape hatch is `"csp": "relaxed"` in `plugin.json`.** It serves your
  pages under the baseline policy every other response carries, which does permit
  inline script. Reach for it when a page genuinely needs one — a third-party widget
  you cannot bundle, or a page written before this existed — and know what it costs:
  an injected script on that page runs. The declaration is per PLUGIN, not per page,
  it is validated (an unknown value fails the plugin's load by name rather than
  being ignored), and `GET /api/plugins` reports it so the operator who installed
  you can see which policy your pages are under. Both directories are governed by
  it: a `landing/` funnel is served by the public bundle route under the same
  policy, and is the page a stranger meets first.
- **`bundle/` is reserved** by the platform under your prefix, and core routes match
  before plugin ones, so do not declare a route there.
- **Opening a page in a browser needs a ticket.** The route wants a bearer token, and
  a browser navigation carries none — so mint one and open the URL it hands back:

  ```sh
  curl -X POST $BASE/api/x/acme/bundle-ticket -H "Authorization: Bearer $TOKEN"
  # {"ticket":"tk_…","expires_in":1800,"url":"/api/x/acme/bundle/?ticket=tk_…"}
  ```

  The first response sets that ticket as a cookie scoped to your bundle path, so the
  page's own script, stylesheet and images load without it in the query string. The
  console does this for you: a plugin with a `bundle/` directory is a link on the
  Usage tab. The cookie is `HttpOnly`, `SameSite=Strict` and reaches nothing but that
  one plugin's static files.
- The path cannot climb out of the directory, and an unloaded plugin is a 404.
- **Wear the theme.** Read `GET /api/branding` with the bearer and map the same
  tokens onto your own CSS variables — `plugins/integrator-demo/bundle/index.html`
  does exactly this in about fifteen lines, and a company's own theme answers on any
  host when the bearer is sent.
- `plugins/<id>/landing/` is the *other* directory: public, cached, for a marketing
  funnel (§7). Never put customer screens there.

## 5. Back them with your own API

```racket
(provide routes)
(define routes
  (list (list "GET"  "/eta" "chat:use" eta-route "Estimated days for ?lane=.")
        (list "POST" "/eta" "chat:use" eta-route "Estimated days for {lane}.")))
;; handler: (conn principal args) -> jsexpr or response,  args = {params, query, body, headers, client_ip}
```

`client_ip` is the address the platform believes is calling: the connection's
peer, or the client a trusted proxy (`TMACH_TRUSTED_PROXIES`) names. Key a
throttle on it, especially on a `'public` route, which has no principal to key on.
Do not read `X-Forwarded-For` from `headers` for this: it is whatever the caller
wrote. `plugins/public-diana` is the worked example.

Mounted at **`/api/x/<plugin-id>/<path>`** — the prefix is platform-fixed, so you can
never shadow a core route or another plugin's. Every route requires a bearer token
unless it declares `'public`. By default the permission you name is checked by
ROLE before your handler runs; declare the optional seventh element `'resource`
when the handler will weigh the permission itself against one object (the shape a
grant holder needs, and the only way `files:read` admits a viewer with a share).
On a `'resource` route YOUR HANDLER IS THE ONLY GATE: the platform checks nothing
before it runs, so a route that declares the scope and then forgets to call
`require-perm` or `can?` refuses nobody. A `raise-user-error` becomes the caller's 400. A malformed entry fails **your plugin's
load**, not a request an hour later. They appear in
[api.md](reference/api.md#plugin-routes) and in `GET /api/plugins`.

### Your plugin's own reference

The generated reference is the INSTANCE's, so your routes are a section inside three
hundred others. The same generator can render yours alone:

```sh
racket cli/telemachus-docs.rkt render --plugin <your-id> --out docs/mine
racket cli/telemachus-docs.rkt check  --plugin <your-id> --out docs/mine   # gate drift
```

It writes five pages — `tools.md`, `workflows.md`, `permissions.md`, `api.md` and an
index — filtered to the tools, workflows and routes YOUR plugin contributes, plus
the platform permissions those name. `openapi.json`, `plugins.md` and `sdk.md` are
deliberately absent: they are the instance's, and a partial `openapi.json` would
invite a generator to treat your routes as the whole API. `--out` is required with
`--plugin`, because `docs/reference/` is the instance's own and is gated for drift.
An unknown id is refused with the loaded ids listed, rather than answered with an
empty document.

### A sealed column a rotation must walk

If your plugin seals a column with the platform key (`secret-wrap`, or a
`define-sealed-column` of your own), declare it — as DATA, the same shape
`(provide migrations)` uses:

```racket
(provide secrets)
(define secrets
  (list (list "x_acme_notes" "body" "id" "{table}.{id}.{column}")))
;; (list table column id-columns context-template [form])
```

- `id-columns` is one name or a list, in template order.
- `context-template` is the AAD your rows were sealed under. `{table}`,
  `{column}`, `{id1}..{idN}` (and `{id}` for `{id1}`) are substituted; it must
  name at least one id, because one AAD for every row is not a per-row binding.
  The platform's own spelling is `<column>:<id>`, which is
  `"{column}:{id}"`; a different order is why this is a template and not a prefix.
- `form` is `'text` (default) or `'bytes`.
- A bad entry fails YOUR plugin's load, and the table must carry your
  `x_<id>_` prefix.
- The entry is written to the platform ledger at boot and never deleted, so a
  rotation still walks it after your plugin is uninstalled. `rewrap` aborts on a
  row it cannot open rather than skipping it, which is why the template must be
  right.
- What this does NOT cover: a sealed BLOB. A column is one row and one UPDATE; a
  blob needs a new object and a repointed digest, so a product that seals bytes
  owns their rotation.

### A route a stranger may call

Some things a plugin serves are fetched by software that has no token and never
will: a calendar subscription, a status feed, a webhook receiver. Declare one with
an optional sixth element:

```racket
(define (feed-route conn args)                    ; (conn args) — no principal
  (response/output #:code 200 #:mime-type #"text/calendar; charset=utf-8"
                   (lambda (out) (write-string "BEGIN:VCALENDAR\r\n" out))))

(define routes
  (list (list "GET" "/feed/:token.ics" #f feed-route
              "A subscription feed. The token in the path identifies the team."
              'public)))
```

- **It is declared, never inferred.** A route that does not say is authenticated,
  so forgetting the element leaves a route closed rather than open.
- **The handler is `(conn args)`.** Two arguments, and the loader refuses a
  three-argument handler declared public — there is no way to be handed a
  principal, so there is no way to serve one team's data by accident.
- **No permission.** A public route that names one fails your plugin's load:
  there is no principal to check it against, so the declaration could only ever
  be a rule nothing enforces.
- **What you give up:** team context, `can?`, an audit entry naming a person. If
  the route needs to serve one team's data it must carry something that says
  which team — a long random token in the path, as above — and that token is a
  credential you own: generate it with enough entropy that it cannot be guessed,
  make it revocable, and do not log it.
- **What you keep:** every platform request limit. A public route is still inside
  the same server, so the body ceiling, the security headers, the request id and
  the 500 rule apply.
- **A handler may return a response** and keep its own media type, public or not;
  anything else it returns is JSON. An operator sees which routes are public in
  `GET /api/plugins` (`public_routes`) and in [plugins.md](reference/plugins.md).

If you need a permission the catalog does not have, add it with a description —
`PERMISSION-DOCS` in `domain/authz/permissions.rkt`; an undescribed permission is a
load error.

## 6. Background work

```racket
(provide init!)
(define (init!) (register-job-kind! "x.acme.lane-report" lane-report))
;; handler: (conn principal payload) -> jsexpr
```

`init!` runs at load with full SDK access, and this is the documented route. The name
**must** be `x.<plugin-id>.<name>` — enforced while your plugin loads, so nothing can
take a core kind's name or another plugin's. Enqueue with `POST /api/jobs
{"kind":…,"payload":…}`; watch it on `GET /api/jobs`.

Your kind is an ordinary job: the enqueuing team and user, the per-team concurrency
cap, quota admission, the org gate on whatever your handler touches, cancellation and
a lease that re-queues it if the worker dies. None of that is inherited from the
plugin — it comes from the row.

For multi-step work, publish a **workflow** instead (`POST /api/workflows`): a
validated spec whose steps are jobs, with fan-out and choice. See
[workflows.md](reference/workflows.md).

## 6b. Your own tables

Declare them and the platform runs them like its own migrations:

```racket
(provide migrations)
(define migrations
  (list
   (list "init"
         (string-append "CREATE TABLE x_acme_lanes ("
                        "  id TEXT PRIMARY KEY,"
                        "  team_id TEXT NOT NULL,"
                        "  eta_days INTEGER NOT NULL)")
         "CREATE INDEX x_acme_lanes_team ON x_acme_lanes (team_id)")))
```

Each entry is `(list name sql ...)`. The platform applies them through its own
runner after every plugin has loaded and before it accepts a request, so they are
**ordered, recorded, transactional and run once** — the id lands in
`schema_migrations` as `x.<your-plugin-id>.<name>`.

**Every table and index you create must be named `x_<your_id>_…`**, with dashes
turned into underscores (`doc-pipeline` → `x_doc_pipeline_`). A migration that
names anything else fails **your plugin's load**, with a message saying so. That
is deliberate: it is what keeps your tables off the platform's and out of
another plugin's, and it is why `migrations` is data rather than a procedure — a
thunk could `CREATE TABLE users` and nothing could tell.

Three things to know before you design around this:

- **Do not use `CREATE TABLE IF NOT EXISTS` on first use instead.** That is what
  integrators did before this existed, and on PostgreSQL it loses a duplicate-key
  race under concurrency — reported from the field at 48 simultaneous first
  requests. The runner exists so you do not need a lock.
- **Your SQL must be dialect-neutral.** SQLite and PostgreSQL both ship, so quote
  reserved words (`"window"`), use epoch integers rather than
  `CURRENT_TIMESTAMP` for anything you compare, and go through `db-kit/portable`
  rather than `db` in your own queries (it rewrites `?` to `$n` on PostgreSQL —
  forgetting is invisible on SQLite). Nothing checks this for you; the platform
  has `test/migration-tests.rkt` for its own and you want the equivalent.
- **Two replicas starting together can collide**, one winning the
  `schema_migrations` insert while the other's transaction rolls back and takes
  its DDL with it. This is the same property the platform's own migrations have
  always had, not something new for plugins — start one replica first.

`GET /api/plugins` reports the migration ids each plugin owns, so an operator
reading `\dt` can tell who owns what.

**Recurring work is a different question and is not solved by this.** A thread
started in `init!` has no team, no principal and no request context, which is
what makes it dangerous rather than merely awkward: `can?` has nobody to answer
about and the org gate has no tenant to scope to. Use a job kind (§6) for
anything that acts. A *recurring* job — "every N minutes" — has no primitive yet;
`set-reaper!` is the platform's own private seam, not a plugin-facing one.

## 6c. Lend your documents to the knowledge graph

If you keep your own documents in your own tables, the graph cannot see them. It extracts from
repository documents, so `POST /api/kg/extract` would queue a workflow over an empty set and the
graph would stay empty with nothing reporting a problem. Register an extraction source and your
documents are enumerated, extracted, cited, drawn and forgotten as a repository document is, with
two differences that follow from entities being team-scoped and are stated at the end of this
section:

```racket
(require (only-in "../kg/sources.rkt" register-extraction-source!))
(require (only-in "../kg/kg.rkt" kg-source-forget!))

(define (init!)
  (register-extraction-source!
   "acme"                              ; lowercase, no colon, matches [a-z][a-z0-9._-]{0,63}
   (hasheq
    'list    (lambda (conn p team limit) (my-unextracted-doc-ids conn team limit))
    'see     (lambda (conn p team doc-id)
               (and (may-read? conn p team doc-id)
                    (hasheq 'key "the label a citation shows")))
    'version (lambda (conn p team doc-id) (or (current-version doc-id) #f))
    'text    (lambda (conn p team doc-id) (or (extracted-text doc-id) "")))))
```

Four procedures, and an optional fifth for the window, because the costs differ. `see` is asked
for each distinct document on a graph read, and again for each relation on one entity read, so it
must be cheap and must not open a document.
`text` is asked once per document and only when it is about to be sent to a model.

What to get right:

- **`see` is the security boundary, and it is asked with the team the mention was recorded for**,
  not the caller's team, so a fact recorded for one team is unreachable from another whatever you
  answer. A bare id is asked about the caller's own team. Return `#f` for "not readable" rather
  than raising, and treat `team` = `#f` (an operator principal) as not readable.
- **The `key` is what a citation shows**, so return something a person recognises. It is only
  ever asked about a document `see` has just admitted.
- **`version` is required and must move when the text changes.** A version you cannot name is a
  refusal, and extraction will not write it. Nothing derived from a clock is right here if the
  text can change twice in one second; a digest of the text is exact and costs what reading the
  row costs.
- **`list` is filtered for you, twice**: by `see`, and by whether that version is already
  extracted for this team. So it may return documents that are already done. It is asked again with a wider
  window when a page turns out to be entirely extracted, so returning a stable ordered page is
  enough and returning the same page for ever costs three calls and stops.
- **Delete must forget.** A plugin's delete never reaches the repository's delete hook, so call
  `(kg-source-forget! conn "acme" doc-id)` when the document goes. What is left behind is not
  visible, because your `see` refuses a document that no longer exists, so the rows simply become
  unreachable: the cost is dead rows and a document count that is too high, not a leak.
- **Do not write the repository's tables and do not build the id yourself.** `kg-source-id` owns
  the format and the platform is the only other place that takes one apart.
- **A document is read in windows, and the window is a size rather than a limit.** By default the
  size follows the model's context and the text's script, at most 12,000 characters (about 7,200
  of English and 1,800 of Japanese at a 4,096-token window); a longer document is split at line
  breaks, each window extracted and checked against its own text, and the results merged into one
  extraction. An entity or relation whose snippet is not in its window is dropped and counted in
  `dropped`, and the rest are kept. When the replies were readable and nothing passed, the
  document is recorded as read with nothing in it and the answer carries `nothing_kept`. You may declare your
  own with an optional `window` procedure, and a value outside 1,000 to 48,000 characters falls
  back to the default rather than being used, because the size of one model input is the platform's
  ceiling and not a plugin's. At most 24 windows are
  read per document, and the answer reports `windows` and `text_truncated`, so the screen can say
  what was read and what was not.
- **A window costs a model call.** One document is therefore several calls, bounded per document,
  and the team's quota is charged per window because that is what was spent.

You get the four `/api/kg` routes, the shipped `index-knowledge` workflow, the drawing with its
cap and `truncated` flag, and the citation rule, without writing graph code.

Two things work differently from a repository document, and both follow from the fact that your
visibility rule is yours and the graph's entities belong to a team:

- **Each team that may read a document gets its own facts from it.** The graph's entities,
  relations and mentions are scoped to a team, so a document your `see` admits for two teams is
  extracted once for each, and each team sees only its own. Nothing is shared and nothing is
  destroyed: a second team's extraction cannot delete the first team's facts. A team that has not
  extracted the document yet is offered it, so the work is per team rather than per document. An
  extraction that found nothing is recorded for the version rather than for the team, because the
  same text yields nothing for anybody, and that is what stops it being re-extracted for ever. The
  trade is that a source which returns no text for one team but text for another has recorded that
  version as empty for everybody, so say what `text` means per team rather than varying it.
- **The repository comes first in each batch.** A run's list is filled with repository documents
  up to the batch size before any source is asked, so on a team with a large repository backlog
  your documents are reached once that backlog drains. A drain runs until it finds nothing, so
  they are reached; they are not reached first.

Beyond that, the cost is the platform's to bound: each window is a metered model call counted
against the team's quota, and a document is read in at most 24 of them.

One figure to know about: the console's Knowledge tab reports `unextracted` from the repository
arm only, so your documents do not inflate a console read with a page of plugin calls. `documents`
counts what the team holds facts for plus the documents that same team recorded as empty, and it
drops a document whose empty marker another team overwrote, because there is one marker row per
document rather than one per team.

## 7. The signup funnel

Separate from the product and skinnable on its own: **Tier A** the built-in themeable
shell, **Tier B** your own bundle in `plugins/<id>/landing/` over the
`window.Telemachus.beta` SDK, **Tier C** a sandboxed HTML template. All three go
through one anti-abuse gate, and the funnel's fields, copy, theme and translations
live in an experience document an operator edits in Admin → Beta. See
[design/beta-onboarding-experience.md](design/beta-onboarding-experience.md).

## 7b. Ship a tool that is not Racket

A plugin that is not written in Racket runs as a **subprocess** and speaks
newline-delimited JSON over stdio. It has no database handle and no platform
imports. To do anything on the platform it asks the host for a **capability**,
and the host runs it only if the plugin DECLARED the scope in its manifest **and**
the calling user holds the matching RBAC permission. Both halves, every call.

Register it in `oop.json` at the implementation root, or in a file `TMACH_OOP`
names. The repository ships no `oop.json`; `oop.example.json` is the two
example plugins, and is a starting point to copy:

```json
{ "plugins": [ { "name": "ocr", "command": "python3", "args": ["oop-plugins/ocr/main.py"] } ] }
```

The capabilities a plugin may ask for:

| Capability | Needs | Does |
|---|---|---|
| `notes.create` / `notes.list` | `notes:write` / `notes:read` | the team's notes |
| `repo.get` | `files:read` | a document's bytes, base64, with its content type and version |
| `repo.text` | `files:read` | its extracted text — see the scan case below |
| `repo.put` | `files:write` | write a document; with `derived_from` it inherits the source's visibility and grants and records the provenance |

Bytes travel **base64 over the pipe**, not as a filesystem path or a URL. A path
would couple your plugin to the local store and leak its layout — the blob store
is never handed a principal, only a namespace and a digest, so a backend has no
authorization to get wrong. The ceiling on an inline read or write is the same
`TMACH_MAX_UPLOAD` the HTTP front door enforces: a plugin is not a way past
a limit.

**`repo.text` answers "this is a scan" rather than failing.** A PDF with no text
layer comes back as `text: null` with `reason: "needs-ocr"` — an *answer*, because
it is precisely the branch an OCR plugin exists to take, and a plugin should not
have to match on an error string to find it.

```python
r = host("repo.text", {"object": object_id})
if r.get("reason") == "needs-ocr":
    text = my_ocr(host("repo.get", {"object": object_id})["bytes_b64"])
    host("repo.put", {"key": r["key"] + ".ocr.txt", "content_type": "text/plain",
                      "bytes_b64": b64(text), "derived_from": object_id})
```

`derived_from` matters: the output is private from its first byte, inherits the
source's sharing, and `GET /api/repo-obj/<id>/processing` can answer where it came
from. Without it you have written an orphan.

`oop-plugins/doc-reader/` is the worked example — it reads a document, branches on
the scan case, and files the text back derived from the original. `GET /api/plugins`
lists sandboxed plugins under `sandboxed` with the scopes each declared, which is
how an operator audits who holds `files:write`.

## 7c. Teach it a file format

The platform reads text, markup, DOCX and PDF. Everything else is `unsupported` —
invisible to search, and a hard stop for the document pipeline. A plugin can claim
a content type and the whole chain picks it up: the search index, `doc_text`, and
every workflow built on them, with no other change.

```racket
(require (only-in "../../domain/repo/extract.rkt" register-extractor!))

(define (extract-rtf in content-type)
  ...)                                   ; -> (values text-or-#f reason-or-#f)

(define (init!)
  (register-extractor! "application/rtf" extract-rtf))
```

**Registering a type the platform already reads REPLACES its reader.** That is the
point, not a side effect: claiming `application/pdf` is how a local OCR engine
takes over from `pdftotext`.

An extractor is in-process Racket, and reaching a non-Racket engine is its own
business — the built-in PDF reader is a pipe to `pdftotext`, so a plugin wrapping
YomiToku or PaddleOCR is a few lines of Racket around a subprocess. (Shipping
bytes *to* an out-of-process plugin is the other seam, §7b, for a plugin that acts
as a tool rather than as a reader.)

Four rules the platform holds you to:

| | |
|---|---|
| **The contract** | `(in content-type) -> (values text-or-#f reason-or-#f)`, or three values with `spans` third (below) |
| **The reasons** | `unsupported`, `missing-tool`, `needs-ocr`, `failed` — and nothing else. A fifth would reach `doc_text` as a refusal naming something it cannot explain, so anything else becomes `failed`. |
| **Failure is contained** | Raising, or answering with the wrong shape, is the same `failed` an in-tree extractor would give. One plugin must not be able to wedge a team's indexing. |
| **The cap is ours** | Output is truncated to `EXTRACT-CAP`. This feeds a search index, not an archive. |

`needs-ocr` means something specific: the reader ran and found no text, so the
document is a scan. Report that rather than returning `""` — an empty extraction
is recorded as a success and the document is never looked at again.

### Reporting where the text came from

An extractor that knows the page and region of what it read — an OCR engine does —
may answer with a third value: a list of `{start, end, page, bbox}`, where `start`
and `end` are character offsets into the text it just returned and `bbox` is
`[x0 y0 x1 y1]` in whatever page units the engine uses. The platform carries them
and does not interpret them; only the renderer knows whether they are PDF points
or image pixels.

```racket
(values text #f (list (hasheq 'start 0 'end 11 'page 1 'bbox '(72 690 180 702))))
```

**There is now a shipped one to read: `plugins/ocr/`** (issue #92). It claims the
image types plus `application/pdf`, pipes the image to Tesseract on stdin, and is
the first reader in the tree that fills these spans — per-word page and bounding
box, which `GET /api/repo-obj/<id>/spans?at=<offset>` resolves. Three things in it
are worth copying rather than rediscovering:

- it is **opt-in** on `TMACH_OCR`, because claiming `application/pdf`
  replaces the reader for the whole instance and a takeover nobody asked for is
  the wrong kind of surprise;
- it tries the **text layer first** and rasterises only a PDF that has none — a
  born-digital PDF carries exact text where OCR guesses;
- it builds the text **from the same engine output the spans come from**, in one
  run. Two runs can segment a page differently, and since these offsets index
  into the text *that call* returned, mixing them yields provenance that points
  at the wrong characters — wrong in a way "is there any text?" cannot detect.

This is what turns review from "source on the left, output on the right" into
*click the extracted value and jump to the region it was read from* — the single
biggest lever on a reviewer's time. Two values remain entirely valid: provenance
is additive, and every extractor written before it keeps working.

A malformed span is dropped and the text is kept, because provenance is an
enrichment and losing a region must never cost a team the document. Spans pointing
past `EXTRACT-CAP` are dropped too, since they could never resolve.
`GET /api/repo-obj/<id>/spans?at=<offset>` is the lookup.

Two plugins cannot claim one content type; the second is refused. Re-registering
your own is fine, because the loader may run twice in one process.
`GET /api/plugins` lists each plugin's `extractors`, so an operator can see who
reads what. `plugins/example-tools/` ships an RTF reader as the worked example.

## 7d. Notify people by email

A plugin can send a notification without owning a transport, a template, a
recipient list or a credential:

```racket
(require (only-in "../../domain/mail/mail.rkt" mail-notify!))

;; one event in, N rows out — the layers resolved, the message composed,
;; `can?` asked per recipient, and the sweep does the talking
(void (mail-notify! conn "run.completed" team-id
                    (hasheq 'run_id run-id 'status "done" 'workflow "my-pipeline")))
```

**You will usually not even need that.** `EVENTS` already carries
`run.completed`, `run.failed`, `job.completed`, `object.created`,
`object.deleted` and `review.decided`, and every one of them is emitted by the
platform — so a workflow your plugin ships already notifies the people who asked
to hear about it, with nothing added. Call `mail-notify!` only when your plugin
knows something the platform's own emitters do not.

**What it will and will not do, so you can design against it:**

- It sends to **the team's own members who have CONFIRMED an address and have not
  opted out** — nobody else, ever. There is no way to name a recipient, and that
  is deliberate: an email API that takes an arbitrary address and arbitrary text
  is a spam cannon with the instance's own reputation behind it, and
  `from_address` is the instance's identity.
- It composes the message itself: **ids, a status, a workflow slug and a link
  back to the console**. Never content. Your `data` hash is read for the ids it
  carries and nothing else — a key, a title or a body put in it is not sent,
  which is asserted in `test/mail-tests.rkt`.
- It asks **`can?` per recipient** for an event naming a document, so a member who
  cannot read it is not told it exists.
- It answers **how many rows it wrote**, and `0` is the ordinary answer: no
  transport configured, the category not enabled at the instance, or nobody with
  a confirmed address. It never raises into your code.
- **It is not rate-limited yet.** Calling it in a loop meets the preference
  layers and then the instance's mail reputation. A quota dimension is the next
  thing to build; until it exists, call it when something happened, not on a
  timer.

The category your event belongs to is fixed by the platform —
`workflows`, `jobs`, `documents`, `reviews` — because a category is what a PERSON
subscribes to and a plugin inventing one would be a checkbox nobody can see. An
event outside `EVENTS` is answered `0` and nothing is sent.

**A transport of your own** (a vendor HTTP API — SES, Postmark, SendGrid) is a
plugin's to ship and this is the seam for it: read the deliveries, send them your
way, and leave the platform's SMTP transport unconfigured. What the platform will
not do is let a TEAM choose where mail goes, for the reason above.

## 8. The worked example

`plugins/integrator-demo/` is the whole of the above in one directory, and it is the
file to copy:

```
plugins/integrator-demo/
  plugin.json          id, name, version, description, entry
  main.rkt             a tool, two routes, a namespaced job kind via init!
  bundle/index.html    a screen that calls its own route and wears the theme
```

Try it on a running instance:

```sh
curl "$BASE/api/x/integrator-demo/eta?lane=SIN-LAX" -H "Authorization: Bearer $TOKEN"
# {"lane":"SIN-LAX","days":18}

curl -X POST $BASE/api/jobs -H "Authorization: Bearer $TOKEN" \
  -d '{"kind":"x.integrator-demo.lane-report","payload":{"lanes":["SIN-LAX","HKG-LAX"]}}'

open "$BASE/api/x/integrator-demo/bundle/"     # after signing into the console
```

`test/server-smoke.sh` asserts every one of those, so the example cannot rot
silently.

## 8b. Run it as a container

Everything above describes a plugin inside the instance. If you are deploying
TMach rather than extending it, the deployment surface is two pages:

- **[ops/configuration.md](ops/configuration.md)** — every environment variable
  and its default. There is no config file, and nothing is written at runtime:
  an instance is configured entirely by its environment, which is what lets the
  image run with a read-only root filesystem. A CI gate fails the build if the
  code reads a variable that page does not document.
- **[ops/container.md](ops/container.md)** — the OCI image, `compose.yaml` for
  evaluation, and Kubernetes manifests.

```sh
nix build .#container && docker load < result    # on a Linux host
docker run -d --read-only --tmpfs /tmp -v telemachus-data:/data \
  -e DATABASE_URL='postgres://…' -e TMACH_SECRET_KEY="$(openssl rand -hex 32)" \
  -p 8835:8835 --stop-timeout 30 telemachus:0.17.1
```

Four things about the image are worth knowing before you plan around it:

1. **It ships no shell.** `docker exec … sh` does not work; debugging is
   `docker logs` and the API. The only extra binary is `curl`, for the
   healthcheck.
2. **`/tmp` is not in it.** Pass `--tmpfs /tmp`, or the first upload fails.
3. **Set the stop timeout to at least 30s.** On SIGTERM the instance drains —
   in-flight jobs finish, and anything that does not is handed back to the queue
   **un-charged**. `docker stop` allows 10 seconds by default and then SIGKILLs,
   which leaves those jobs `running` until their lease expires.
4. **`POST /api/bootstrap` is loopback-only** unless you set
   `TMACH_BOOTSTRAP_SECRET` — from outside the container the caller is the
   bridge gateway, not loopback.

Set **`TMACH_STRICT_STARTUP=1`** for an unattended deployment: the checks
that are advisory by default (no sealing key; plaintext HTTP on a public bind)
then refuse to start instead of running degraded.

**Blob storage is still local.** With the default `rs3` store, document bytes
live in the `/data` volume, so back it up together with the database and do not
expect to scale past one replica. An S3-compatible backend is
[issue #82](https://github.com/IoTone/Telemachus/issues/82) and is not built;
until it is, that coupling is the real constraint on how you deploy this.

## 9. Checklist for a first integration

1. `nix develop`, then `raco make server/main.rkt` — Nix is the toolchain.
2. Copy `plugins/integrator-demo/` to `plugins/<your-id>/` and rename the id in
   `plugin.json`. **`git add` it**: Nix only sees tracked files.
3. Set your theme and logo (§2). Check the console and your bundle screen together —
   the console links your page once the plugin has a `bundle/` directory.
4. Replace the tool, the routes and the job kind with yours. Keep the namespace.
5. Restart. Confirm the boot log lists your plugin with the counts you expect
   (`… — 1 tool(s), 2 route(s), 1 job kind(s) +init`).
6. `racket cli/telemachus-docs.rkt render` and commit `docs/reference/` — CI fails on
   drift.
7. Decide about secrets at rest before you take a backup:
   [ops/secrets-at-rest-runbook.md](ops/secrets-at-rest-runbook.md).
