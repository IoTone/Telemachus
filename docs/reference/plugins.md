# Plugins

A plugin is a directory under `plugins/` with a `plugin.json` manifest (`id`, `name`, `version`, `description`, `entry`, and optionally `csp`) and an entry module. Plugins run in-process with platform privileges; placing one in the directory is the consent.

## Loaded plugins

**CSP** is the Content-Security-Policy its bundle pages are served under: `strict` is the default and the console's own posture (no inline script, this origin only), and `relaxed` is the escape hatch a manifest asks for with `"csp": "relaxed"` — the baseline policy every other response carries, which permits an inline `<script>`. An operator reads it here because a relaxed page is a deliberate narrowing of what this instance enforces on code it links to.

| Plugin | Version | CSP | Tools | Workflows | Routes | Public routes | Job kinds | Formats | Description |
|---|---|---|---|---|---|---|---|---|---|
| Founders beta onboarding (`beta-onboarding`) | 0.1.0 | strict | — | — | — | — | — | — | A customized beta funnel (founders program) registered via the SDK's init! hook. |
| Diana voice client (`diana`) | 0.1.0 | strict | — | — | `POST /gemini/generate`, `POST /gemini/speak`, `POST /gemini/transcribe`, `POST /speak`, `POST /transcribe`, `POST /turn`, `POST /warm` | — | — | — | The routes a pocket voice assistant (DianaCardputer) uses in place of a hosted model: a turn from a recording or text, with the device's own tools passed through, and the reply spoken. |
| Document Indexer (`doc-indexer`) | 0.1.0 | strict | — | `embed-documents`, `index-documents`, `transcribe-documents` | — | — | — | — | A workflow that extracts text from repository documents into the search index: find what is unindexed, fan out, extract. Re-run it any time; it only touches what changed. |
| Document Pipeline (`doc-pipeline`) | 0.1.0 | strict | — | `classify-and-extract`, `classify-backfill`, `classify-eval`, `classify-review-extract`, `process-upload`, `redact-document` | — | — | — | — | Process an uploaded document: extract its text, pull structured fields against a JSON schema (refused if they do not conform), fill a form template, and translate the result into the team's languages. Every output is a repository document beside the source, with provenance. |
| Example Tools (`example-tools`) | 0.1.0 | strict | `word_count` | — | `GET /ping`, `GET /word-count`, `POST /word-count` | `GET /ping` | `x.example-tools.word-count` | `application/rtf` | A sample third-party plugin: adds a word_count tool. |
| Feed work queue (`feeds`) | 0.1.0 | strict | `feed_propose`, `feed_queue_put`, `feed_queue_status` | `feed-propose`, `feed-triage` | `GET /queue`, `POST /items/:id/status` | — | — | — | Issue #114 slices 5 and 6: a ranked, typed index over the documents a feed pulled, and an agent that PROPOSES what to do about one — with a review step between the proposal and any act. |
| Inbox — things that need a person's attention (`inbox`) | 0.1.0 | strict | `inbox_raise` | — | `GET /digest`, `GET /items`, `GET /items/:id`, `POST /items`, `POST /items/:id/ack`, `POST /items/:id/reopen`, `POST /items/:id/resolve`, `POST /items/:id/snooze`, `POST /items/:id/suppress`, `POST /items/batch` | — | `x.inbox.wake` | — | A team's inbox of items that something outside raised and a person has to answer: an idempotent ingest keyed by (source, key), a closed lifecycle (open, acknowledged, snoozed, suppressed, resolved), a free-form scope label, and a scope-aware digest. It decides nothing about what an item means and holds no opinion about where items come from. |
| Integrator demo (`integrator-demo`) | 0.1.0 | strict | `shipment_eta` | — | `GET /eta`, `POST /eta` | — | `x.integrator-demo.lane-report` | — | The worked example for docs/integrators-guide.md: a tool, an authenticated route, a background job kind and a themed screen. |
| Knowledge Graph (`knowledge-graph`) | 0.1.0 | strict | — | `index-knowledge` | — | — | — | — | A workflow that extracts entities and relations from the team's indexed documents into the knowledge graph, every fact traceable to the document and version it came from. Re-run it any time; it only touches what changed. |
| Matrix — notify a team in a room (`matrix`) | 0.1.0 | strict | — | — | `DELETE /rooms/:id`, `GET /rooms`, `PATCH /rooms/:id`, `POST /rooms`, `POST /rooms/:id/test` | — | `x.matrix.notify` | — | Sends the platform's own events to a Matrix room on a homeserver the operator runs. Optional: with no homeserver configured it registers nothing. |
| OCR (`ocr`) | 0.1.0 | strict | — | — | — | — | — | — | Reads text out of photographs and scanned PDFs with Tesseract, with per-word page and region provenance. |
| Research Archive (`research`) | 0.1.0 | strict | — | `distil-bookmarks` | — | — | — | — | A workflow that distils bookmarked pages: find the archives that are still behind, extract their text for search, then take facts out of them into the knowledge graph. Re-run it any time; it only touches what is behind. |
| rs3 — local content-addressed blob store (`rs3`) | 0.1.0 | strict | — | — | — | — | — | — | Stores document bytes on the local filesystem, addressed by their SHA-256. The default backing store for the document repository. |
| s3 — object-storage blob store (`s3blobs`) | 0.1.0 | strict | — | — | — | — | — | — | Stores document bytes in any S3-compatible bucket (AWS S3, MinIO, Ceph RGW), addressed by their SHA-256, encrypted server-side by default. |
| Translate Chat (`translate-chat`) | 0.1.0 | strict | `chat_message`, `translate_text` | `translate-chat` | — | — | — | — | A demo workflow plugin: chat once, fan the reply out to Spanish/Dutch/Icelandic, then bring each back to the user's own language. |

## The seams a plugin may fill

| Seam | How | Where it lands |
|---|---|---|
| Tools | `(provide tools)` — a list of `(name schema permission handler [agent?])`; the handler is `(conn principal args) -> result`, and the optional fifth element is `#f` for a tool only a workflow step should call | the same registry as built-ins: per-tool RBAC and per-team activation apply |
| Workflows | `(provide workflows)` — specs from `define-workflow`, or `workflows/*.json` | validated like an API-published spec; materialized into a team on first lookup |
| HTTP routes | `(provide routes)` — a list of `(method path permission handler [doc] [auth])`; the handler is `(conn principal args) -> jsexpr or response` with `args` = `{params, query, body, headers}`, and a route declared `'public` takes `(conn args)` instead | mounted at `/api/x/<plugin>/<path>`; authenticated by default with the permission checked first, or served with no credential at all when the route declares `'public` (G13). Listed in [api.md](api.md) |
| Job kinds | `(provide init!)` calling `register-job-kind!`; the kind must be named `x.<plugin-id>.<name>` | the same queue as core kinds: per-team cap, quota admission, the org gate, cancel and the lease |
| Formats | `(provide init!)` calling `register-extractor!` with a content type | the search index, `doc_text` and every workflow over them. Claiming a type the platform already reads REPLACES its reader — that is how a local OCR engine takes over `application/pdf` |
| Anything else | `(provide init!)` — runs with full SDK access at load | e.g. `register-blob-store!` (the `rs3` local store), `register-onboarding!` (a beta funnel experience) |
| A beta funnel bundle | a `landing/` directory, served PUBLICLY at `/beta/bundle/<id>/` | a Tier-B custom frontend over `window.Telemachus.beta`, for prospects who have no token. Served under the strict policy unless the manifest declares `"csp": "relaxed"` |
| Authenticated screens | a `bundle/` directory, served at `/api/x/<id>/bundle/` | a bearer token is required and the response is `private, no-store`; served under the strict policy (no inline script), so its own code is a file in the bundle — `"csp": "relaxed"` is the escape hatch |

See [sdk.md](sdk.md) for the authoring surfaces.
