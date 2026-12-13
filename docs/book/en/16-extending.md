# Extending TMach


You extend TMach by writing a plugin: a directory with a manifest and one Racket module, loaded when the server starts. This chapter builds one up piece by piece. The code is taken from two plugins in the repository, `plugins/example-tools/` and `plugins/integrator-demo/`; read them beside this chapter.

## The smallest plugin

A plugin is a directory under `refimpl/racketmaximus/plugins/` (or any directory named in `TMACH_PLUGINS`, below) holding a `plugin.json` and the module it names:

```
plugins/acme-lanes/
  plugin.json
  main.rkt
  bundle/          optional: screens for signed-in users
  landing/         optional: public pages
  workflows/       optional: workflow specs as JSON
```

```json
{
  "id": "acme-lanes",
  "name": "Acme shipping lanes",
  "version": "0.1.0",
  "description": "Lane estimates for Acme's dispatchers.",
  "entry": "main.rkt"
}
```

The `id` is the plugin's namespace everywhere: its routes are mounted under `/api/x/acme-lanes/`, its job kinds are named `x.acme-lanes.<name>` and its tables `x_acme_lanes_<name>`. One id may not be a prefix of another's: `x_acme_` would cover `x_acme_lanes_` tables, so the loader refuses the second plugin.

The module provides whichever of these names it uses, and nothing else is read:

| Name | What it adds |
|---|---|
| `tools` | functions the model may call |
| `routes` | HTTP endpoints under `/api/x/<id>/` |
| `workflows` | workflow specs |
| `migrations` | tables the plugin owns |
| `init!` | a procedure run once at load: job kinds and file readers are registered here |

Restart the server and check that it loaded:

```sh
B=http://127.0.0.1:8835
curl -s -H "Authorization: Bearer $TOKEN" $B/api/plugins | jq '.plugins[].id'
curl -s -H "Authorization: Bearer $TOKEN" $B/api/plugins | jq .failed
```

A plugin that raises while loading is skipped and listed in `failed` with the reason, and the boot log prints a warning block counting the failures. The rest of the server comes up without it. Set `TMACH_PLUGINS_STRICT=1` in any deployment where a missing plugin should stop the server instead.

## A tool

A tool is an entry in the `tools` list: a name, an OpenAI-style function schema, the permission a caller needs, and a handler.

```racket
(define eta-schema
  (hasheq 'type "function"
          'function (hasheq
                     'name "shipment_eta"
                     'description "Estimate arrival days for a shipment lane."
                     'parameters (hasheq
                                  'type "object"
                                  'properties (hasheq 'lane (hasheq 'type "string"))
                                  'required '("lane")))))

(define (shipment-eta conn principal args)
  (define lane (let ([v (hash-ref args 'lane "")]) (if (string? v) v "")))
  (format "~a: about ~a days" (string-upcase lane) (lane-days lane)))

(define tools (list (list "shipment_eta" eta-schema "chat:use" shipment-eta)))
```

The handler receives a database connection, the caller's principal and the arguments the model sent, and returns a string or a JSON value. The platform checks the permission before calling it, and each team can switch the tool on and off on the Usage tab, as it can a built-in.

Two things to know. First, do not trust the arguments: a model sends whatever it likes, so check each type, as `shipment-eta` does. Second, a tool whose required arguments are structures a workflow author writes (a JSON schema, a label set, a template) should carry a fifth element, `#f`, so the agent is not offered it: `(list "name" schema "chat:use" handler #f)`. It stays callable from a workflow step. The agent's prompt window is small, and every schema it is shown costs space (*Tools and the agent*).

## Routes

`routes` is a list of `(method path permission handler doc [auth])`:

```racket
(define (eta-route conn principal args)
  (define lane (or (hash-ref (hash-ref args 'query) 'lane #f)
                   (let ([b (hash-ref args 'body)]) (and (hash? b) (hash-ref b 'lane #f)))))
  (unless (string? lane) (raise-user-error 'eta "lane is required"))
  (hasheq 'lane (string-upcase lane) 'days (lane-days lane)))

(define routes
  (list (list "GET"  "/eta" "chat:use" eta-route "Estimated days for ?lane=.")
        (list "POST" "/eta" "chat:use" eta-route "Estimated days for {lane}.")))
```

This is served at `/api/x/acme-lanes/eta`. The prefix is added by the platform, so a plugin route can never replace a core route or another plugin's. `args` carries `params` (from `:name` segments in the path), `query`, `body`, `headers` and `client_ip`.

- **What a handler returns.** A JSON value is answered as JSON with status 200. To choose the status, the media type or the headers, return a `response` from `web-server/http`, exactly as a core handler does; that is how a route answers 404 or 409, or serves `text/calendar`.
- **Refusing.** `raise-user-error` becomes a 400 carrying its message. Any other exception becomes a 500 whose body says only `internal error` and a request id; the message goes to the server log. Raise a user error for anything the caller can fix.
- **Authentication.** The default is a bearer token, and the permission is checked before the handler runs. A sixth element of `'public` serves callers with no token. A public handler takes `(conn args)`, with no principal, and may not name a permission, because there is nobody to check it against. It therefore cannot read team data through `can?`; a public route that must serve one team's data needs its own credential in the request, such as a long random token in the path. `GET /api/x/example-tools/ping` is the example.
- **Checked at load.** A malformed entry fails the plugin's load, not a request later.

Routes appear in `docs/reference/api.md` under "Plugin routes" when the reference is rendered, with the doc string you gave.

## Background work: job kinds

Register a kind from `init!`:

```racket
(require (only-in "../../domain/sched/scheduler.rkt" register-job-kind!))

(define (lane-report conn principal payload)
  (define lanes (let ([v (hash-ref payload 'lanes '())]) (if (list? v) v '())))
  (hasheq 'rows (for/list ([l (in-list lanes)] #:when (string? l))
                  (hasheq 'lane l 'days (lane-days l)))))

(define (init!)
  (register-job-kind! "x.acme-lanes.lane-report" lane-report))
```

Enqueue it with `POST /api/jobs {"kind": "x.acme-lanes.lane-report", "payload": {...}}`. The job runs as the user who enqueued it, so their team's concurrency cap, AI budgets, cancellation and lease apply; nothing comes from the plugin. A kind must be named `x.<plugin-id>.<name>` or the plugin fails to load.

A **remote** kind (`#:remote? #t`) is run by a pull worker on another machine (*The job queue*) and has no handler here. It must supply `#:validate`, a procedure that checks the result a worker posts back, because nothing else will.

## Workflows

Provide `workflows` as a list of `define-workflow` forms, or put JSON specs in `workflows/`. Either way each spec is validated by the same code as one posted to `/api/workflows`, and copied into a team the first time that team lists or runs it, since a plugin has no team when it loads. When you change a shipped spec, raise its `#:version`, or teams that already have it keep the old one. `plugins/doc-pipeline/` and `plugins/research/` are worked examples; *Workflows* explains the engine.

## Tables of your own

Provide `migrations` as a list of `(list name sql ...)`:

```racket
(define migrations
  (list
   (list "lanes"
         (string-append "CREATE TABLE x_acme_lanes_lane ("
                        "  id TEXT PRIMARY KEY,"
                        "  team_id TEXT NOT NULL,"
                        "  days INTEGER NOT NULL,"
                        "  at_epoch BIGINT NOT NULL)")
         "CREATE INDEX x_acme_lanes_lane_team ON x_acme_lanes_lane (team_id)")))
```

The platform runs them in order, each in a transaction, once, recording each as `x.acme-lanes.lanes` in `schema_migrations`. Every table and index must be named `x_<id>_...` with the dashes turned to underscores; the loader refuses anything else, including a schema-qualified name, so a plugin cannot alter a core table. Write SQL that runs on both SQLite and PostgreSQL (*Data and migrations*) and query it through `db-kit/portable`. Never add a migration's SQL to an existing entry once it has shipped: add a new entry.

Do not create tables from a handler with `CREATE TABLE IF NOT EXISTS`. Two requests arriving together on a fresh PostgreSQL database race, and one fails.

## Reading a new file format

A plugin can teach the platform to read a content type. Register an extractor from `init!`:

```racket
(register-extractor! "application/rtf" extract-rtf)
```

An extractor is `(in content-type) -> (values text reason)`, where `text` is a string or `#f` and `reason` is one of `unsupported`, `missing-tool`, `needs-ocr`, `failed` or `#f`. Once registered, search, `doc_text`, the knowledge graph and the document pipeline all read that type with no other change. Registering a type the platform already reads replaces its reader; that is how the OCR plugin takes over `application/pdf`. An extractor that raises is recorded as `failed` for that document and indexing goes on.

## Screens of your own

A plugin serves static files from two directories:

| Directory | URL | Who may read it |
|---|---|---|
| `landing/` | `/beta/bundle/<id>/` | anyone; cached publicly |
| `bundle/` | `/api/x/<id>/bundle/` | a signed-in user; `private, no-store` |

Customer screens go in `bundle/`. Ship every script, stylesheet and font inside the directory: the console's content security policy allows the same origin only, so a CDN is blocked. A page in `bundle/` may load the console's own scripts from `/console/`, such as the vendored d3 the knowledge graph uses.

A browser navigation carries no bearer token, so the console opens a bundle page in two steps. It calls `POST /api/x/<id>/bundle-ticket`, which answers a short-lived URL; the first request to it sets a cookie scoped to that plugin's bundle path, so the page's own assets load. The console's Usage tab lists each plugin with a bundle and opens it this way. Inside the page, call your routes with `fetch` and the token from `localStorage.tmx_token`, as `plugins/integrator-demo/bundle/app.js` does.

## The customer's colours

Admin > Branding stores a theme: background, surface, ink, muted, brand, the ink on the brand colour, a corner radius, light or dark mode, and a body font. `GET /api/branding` is public and answers it, so a bundle page can apply the same palette; `integrator-demo/bundle/app.js` maps the tokens to CSS variables. On a multi-tenant instance each company has its own document, chosen by host name before anyone signs in.

The server refuses a theme with an unknown token, and one whose contrast fails WCAG AA (4.5:1 for text, 3:1 for the brand colour against its background). The sign-in screen is drawn with this theme, and a palette that hid the sign-in button could not be fixed from the console.

## Where plugins are found

- The built-in `plugins/` directory is always searched.
- `TMACH_PLUGINS` adds directories, separated by `:`. A `-` entry drops the built-ins.
- A symlink inside `plugins/` is skipped unless `TMACH_PLUGINS_LINKS=1`. Linking a plugin from its own repository is the usual way to develop one; the switch keeps a local link out of the test suites and the generated reference.
- A plugin from another repository needs its own collections on `PLTCOLLECTS`. Put the line in the gitignored `.env.local`, which the development shell reads (see `.env.local.example`).
- `raco make server/main.rkt` does not compile a plugin's module, because the loader requires it at run time. After a Racket upgrade or a change to a core module's exports, run `rm -rf plugins/*/compiled` or the plugin fails to load with stale bytecode.
- There is no hot reload. Adding or changing a plugin means a restart.

## Testing a plugin

Write unit tests the way the core does (*Testing TMach*): require the plugin's module, call its handlers against `(fresh-db)`, and register its tools and kinds in the test. For routes and pages, boot a server with the plugin loaded and assert over HTTP. `test/server-smoke.sh` checks `integrator-demo` and `example-tools` this way, including that a route without a token is refused with 401.

## What a plugin cannot do

- Add a tab to the console. It serves its own screens instead.
- Add a permission, a feature switch, a quota dimension or a sealed column. These are core lists, and the role listing must never publish a permission the server does not enforce.
- Read another team's data. Every read goes through `can?` with the caller's principal, and a public route has none.

## Files to open

`docs/integrators-guide.md`, the long version of this chapter; `plugins/example-tools/main.rkt` and `plugins/integrator-demo/`; `domain/agent/plugins.rkt`, the loader; `domain/branding/branding.rkt`; `docs/reference/sdk.md` and `docs/reference/plugins.md`.
