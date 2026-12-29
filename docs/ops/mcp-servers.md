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
    "token_env": "DOCS_TOKEN", "timeout": 120 }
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
| `timeout` | both | Seconds a tool call may take, 1 to 600 (default 60) |

**Secrets are named here, never written here.** `env_from` and `token_env` hold
variable names. If the variable is not set, that server is reported as failed.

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
fits. **At the default 4,096-token context, the built-in tools leave no room for
any MCP tool.** The agent's run lists the tools that were left out.

To make room, raise the context on the model server, set `TMACH_MODEL_CONTEXT` to
match, and turn off the tools a team does not use on the Usage tab.

A long tool result is cut to what the model has room for, and both the model and
the person are told.
