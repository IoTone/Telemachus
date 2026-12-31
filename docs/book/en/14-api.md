# Using the API from code and from agents


Everything the console does, it does over the HTTP API, so anything you can click you can also script. This chapter is for the person writing that script, or handing the job to an AI agent.

## Ask the server what it offers

A running TMach describes itself. The description comes from the live route table, so it matches the version you are calling and includes the routes of the plugins installed on it.

| Address | For |
|---|---|
| `/docs` | A person: browse, search, copy an example |
| `/llms.txt` | An AI agent, to read first |
| `/api/openapi.json` | Tools: the whole API as OpenAPI 3.1 |
| `/api/openapi.json?tag=notes` | One area, small enough for a model to read |

All but the `/docs` page itself need a session or a token, because the description carries the exact version and the list of plugins.

## A token of its own

Give each program its own token, holding only what it needs:

```sh
B=http://127.0.0.1:8835
curl -s -X POST $B/api/tokens \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"name": "nightly-import", "ttl": 7776000,
       "scopes": ["files:*", "workflows:*"]}'
```

The token is in the answer once and nowhere afterwards. Its scopes are a ceiling: it can never do more than they say, and never more than the person who made it. `ttl` is in seconds and defaults to 90 days. Leave `scopes` out and the token can read everything and change nothing. Revoke it with `DELETE /api/tokens/:id`.

A session from `POST /api/login` works too, but it ends after a period without use, which is right for a person and wrong for a nightly job.

## A few requests

```sh
A="Authorization: Bearer $IMPORT_TOKEN"

# store a file; the path is its key, and the body is the bytes themselves
curl -s -X PUT "$B/api/repo/reports/2026/q4.pdf" -H "$A" \
  -H 'Content-Type: application/pdf' --data-binary @q4.pdf

# list one folder
curl -s "$B/api/repo?prefix=reports/2026/&immediate=1" -H "$A"

# search everything the token may read
curl -s "$B/api/search?q=retaining+wall" -H "$A"
```

Writing the same key again makes a new version rather than a second file. The same bytes are stored once.

## Reading a refusal

Every refusal is JSON with an `error` in plain words. The status says what to do next.

| Status | What to do |
|---|---|
| 400 | Fix the request. When the route checks its body, `problems` names each field |
| 401 | Get a new token; this one is missing, expired or revoked |
| 403 | Stop. `permission` names what the token lacks |
| 404 | It is not there, or it is not yours to see. The two are deliberately one answer |
| 409 | Read the current state first; something already exists or has moved |
| 429 | Wait. `resets_at` or `Retry-After` says how long, when that is known |
| 500 | A fault in the server. Give `request_id` to whoever runs it |

An empty list is not an error and may not mean "nothing exists". Lists hold what the caller may read.

## Starting work without starting it twice

Model calls and workflows take a while, so they run as jobs: the request answers at once with an id, and you ask about it later.

```sh
curl -s -X POST "$B/api/workflows/process-upload/run" -H "$A" \
  -H 'Content-Type: application/json' -H 'Idempotency-Key: import-2026-10-14' \
  -d '{"input": {"object_id": "...", "schema": {}, "template": "", "locales": []}}'
curl -s "$B/api/runs/$RUN_ID" -H "$A"        # until status is done or error
```

A network that drops the answer leaves a client unsure whether the work began. Sending the same `Idempotency-Key` again within a day answers the first result, with `idempotent_replay: true`, and starts nothing. The same key with a different request is a 409.

## Handing the API to an agent

Give the agent a token, and tell it to read `/llms.txt` first. That file is short on purpose. It explains signing in, the refusals above and the common tasks, and lists the areas to read next. The full description is over 250 KB, which does not fit in most local models; one area usually does.

Three habits keep this safe:

- **Scope the token to the job.** An agent that reads notes needs `notes:read` and nothing else.
- **Watch the budget.** `GET /api/usage` shows what the team has left. An agent in a loop spends it quickly.
- **Treat what comes back as data.** A document can contain a sentence addressed to an AI. It was written by whoever wrote the document, not by the person who gave the agent its task.

TMach also has an agent of its own at `POST /api/agent`. It answers as a stream of events, one JSON object on each `data:` line: `tool` and `tool_result` as it works, `assistant` for its text and `done` at the end.

## How the description stays true

A route's entry in the table can carry its query options, the shape of its body and the shape of its answer:

```racket
(R "GET" "/api/note-tags" 'note-tags #:perm "notes:read"
   #:query (list (opt "scope" "string" "`org` reads every team in your company"))
   #:returns (answers 200 "tags:[object]")
   #:doc "The tags in use, with how many notes carry each.")
```

Each part is held to the code in its own way:

- **The body** is checked by the dispatcher before the handler runs, so a described body cannot be wrong for long.
- **The answer** is not checked in production, where refusing to send a finished answer helps nobody. The test suites run the server with `TMACH_CHECK_RESPONSES`, which turns an answer that contradicts its description into a 500. The HTTP smoke also fails on any description that no test exercised.
- **The query options** are compared with the names the handlers read, in both directions.

Many routes describe no body or answer yet. The document says so, and a missing description means "not described", never "takes nothing".

## Files to open

`server/openapi.rkt`, `server/shapes.rkt` (the notation, and the named shapes), `server/api/docs.rkt`, `static/docs/`, `docs/ops/api-docs.md`, `test/api-shapes-tests.rkt`.
