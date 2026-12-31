# Reading the API from the server

A running TMach describes its own API, with the routes of the plugins installed on
it. Nothing has to be downloaded, and it always matches the version you are calling.

| Address | For | Needs |
|---|---|---|
| `/docs` | A person: browse, search, copy an example | A signed-in browser |
| `/llms.txt` | An AI agent, to read first: signing in, errors, common tasks, areas | A token |
| `/api/openapi.json` | Tools: the whole API as OpenAPI 3.1 | A token |
| `/api/openapi.json?tag=notes` | An agent or a tool that needs one area | A token |

The console links to `/docs` at the bottom of every page.

They need a sign-in because the description carries the exact version and the list
of installed plugins. The `/docs` page itself can be opened by anybody and is empty
until its reader is signed in.

## Giving the API to an agent

1. Make a token for it with only the scopes it needs:

   ```sh
   curl -X POST http://127.0.0.1:8835/api/tokens \
     -H "Authorization: Bearer $YOUR_TOKEN" -H 'Content-Type: application/json' \
     -d '{"name": "my-agent", "scopes": ["notes:*", "files:read"]}'
   ```

2. Give the agent the token and this instruction:

   > Read `http://127.0.0.1:8835/llms.txt` first, sending the token as an
   > `Authorization: Bearer` header. Then read `/api/openapi.json?tag=…` for the
   > areas you need.

The whole description is too large for most local models to read at once. One area
usually fits.

## What it does and does not describe

Every route has its address, what it does, the permission it needs, how to sign in,
and every `?option=` it reads.

About 140 of the most used ones also describe what to send and what comes back:
notes, documents, files, search, AI, jobs, workflows, schedules, reviews, people and
MCP servers. The rest do not yet, so a missing description means "not described",
never "send nothing".

- **What you send is checked.** A body that does not match is refused with a 400 that
  names the field.
- **What comes back is described for success**, and TMach's own test suites check
  every answer against its description. New fields can appear in an answer, so ignore
  ones you do not know.
- Field explanations are in English only.

The same document is committed as `docs/reference/openapi.json`, without the
plugins you added yourself.
