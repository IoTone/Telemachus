# Connecting MCP servers

An MCP server offers tools that TMach's agent can use. TMach is the client: it
makes the calls itself, so the model server needs tool calling and does not need
MCP support.

Servers are listed in a JSON file, `mcp.json` in the implementation directory or
the file `TMACH_MCP` names. It is read once, when TMach starts.

```json
{ "servers": [
  { "name": "files", "command": "npx",
    "args": ["-y", "@modelcontextprotocol/server-filesystem", "/srv/shared"],
    "env": { "MODE": "ro" }, "env_from": ["FILES_API_KEY"] },
  { "name": "docs", "url": "https://docs.example.com/mcp",
    "token_env": "DOCS_TOKEN", "timeout": 120, "tools": ["search"] }
] }
```

| Field | For | What it does |
|---|---|---|
| `name` | both | Part of each tool's name: `mcp__<name>__<tool>` |
| `command`, `args` | a local program | Starts it, and talks over its input and output |
| `env` | a local program | Extra variables, written here. Not for secrets |
| `env_from` | a local program | Names of variables to copy from TMach's own environment |
| `url` | an HTTP server | Its Streamable HTTP address, query included |
| `token_env` | an HTTP server | Name of the variable holding its login token, sent as `Authorization: Bearer` |
| `tools` | both | Which of its tools are on: a list of names, or `"all"`. See below |
| `timeout` | both | Seconds a tool call may take, 1 to 600 (default 60) |

**Secrets are named here, never written here.** `env_from` and `token_env` hold
variable names. If the variable is not set, that server is reported as failed.

## Choosing which tools are on

A server can offer dozens of tools and the model has room for a few, so **a new
server starts with none of its tools on**. The boot log says so. Turn on the ones
you need, either in the config with `tools`, or while TMach is running:

```sh
# what each server offers, what is on, and what it costs
curl -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8835/api/mcp

# turn on two tools of the server called "files"; this needs instance:manage
curl -X PUT -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"tools": ["read_text_file", "list_directory"]}' \
  http://127.0.0.1:8835/api/mcp/files/tools
```

A choice made this way applies at once, is remembered, and wins over the config
file. `"tools": "all"` turns everything on and `[]` turns everything off.
`DELETE` on the same address forgets the choice, and the config file decides
again.

**Servers set up before 0.18.2 keep all their tools on.** `chosen_by` in
`GET /api/mcp` says who decided: `operator`, `config`, `existing` or `new`.

This is for the whole instance: a tool that is off is not available to any team,
agent or workflow. A team can still turn off a tool that is on, on the Usage tab.
With several TMach processes, a change reaches the others when they restart.

In the same answer, `chars` is what each tool costs, and `room.limit` is what the
model can be offered in all, built-in tools included.

## What a local program can see

A local server is somebody else's program, running as TMach's user. It gets a
short list of ordinary variables (`PATH`, `HOME`, the locale, the temporary
folder and certificate settings) plus what `env` and `env_from` add. It does
**not** get TMach's own settings, such as `TMACH_SECRET_KEY` or `DATABASE_URL`.

Before 0.18.1 it got all of them. A server that relied on that needs the variable
listed in `env_from`.

This limits what the program is handed, not what it can do: it can still read
any file TMach's user can read. Only add a program you trust.

## When something goes wrong

The boot log and `GET /api/mcp` give each server's status:

| `status` | Meaning |
|---|---|
| `connected` | Working |
| `down` | It was working and stopped. The next call to one of its tools connects again; after a failed attempt, TMach waits 10 seconds before another |
| `failed` | It never connected, so its tools are unknown until TMach restarts |

`error` gives the reason, for a caller with `instance:read`. For a local program
that is what it printed when it stopped.

A call that may already have run is never sent twice, so a tool can report an
error after a connection drops even though the server is back.

## The model's context is the limit

Tool descriptions go to the model with every question, and TMach offers only what
fits. **At the default 4,096-token context, the built-in tools use all of it.**
Tools you pick by name go ahead of most built-in ones, so a few small ones fit and
some built-in tools are left out instead. Tools turned on with `"all"` go last and
may not be offered at all. The agent's run lists the tools that were left out.

To make room, raise the context on the model server, set `TMACH_MODEL_CONTEXT` to
match, choose fewer tools per server, and turn off the built-in tools a team does
not use on the Usage tab.

A long tool result is cut to what the model has room for, and both the model and
the person are told.
