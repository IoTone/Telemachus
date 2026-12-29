# Connecting MCP servers

An MCP server offers tools that TMach's agent can use. TMach is the client: it
makes the calls itself, so the model server needs tool calling and does not need
MCP support.

There are two ways to add one:

- **A server reached by URL** can be added while TMach is running: see
  [Adding a server while TMach is running](#adding-a-server-while-tmach-is-running).
- **A local program** can only be added in the config file. Adding one means
  running a command on this machine, which should take a shell here and not only a
  sign-in.

The config file is `mcp.json` in the implementation directory, or the file
`TMACH_MCP` names. It can hold both kinds and is read once, when TMach starts.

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

## Adding a server while TMach is running

**On the screen:** sign in as an operator, open the **Usage** tab, and choose **MCP
servers** in the list of plugins. You can test an address, add it, choose its tools,
switch it off, reconnect it or remove it. Servers from the config file are listed
too, and you can choose their tools and reconnect them. The page also shows how much
of the model's room for tools is used.

**Over HTTP**, the same things. Every change needs `instance:manage`, applies at once
and is audited.

```sh
AUTH="Authorization: Bearer $TOKEN"; JSON='Content-Type: application/json'
M=http://127.0.0.1:8835/api/mcp

# try it first: says whether it connected, and lists its tools
curl -H "$AUTH" -H "$JSON" -d '{"url":"https://docs.example.com/mcp","token":"…"}' $M/test

# add it; its tools start off
curl -H "$AUTH" -H "$JSON" \
  -d '{"name":"docs","url":"https://docs.example.com/mcp","token":"…"}' $M

curl -X PATCH  -H "$AUTH" -H "$JSON" -d '{"enabled":false}' $M/docs   # switch off
curl -X POST   -H "$AUTH" $M/docs/reconnect                           # try again
curl -X DELETE -H "$AUTH" $M/docs                                     # remove
```

- **The token is stored encrypted when `TMACH_SECRET_KEY` is set**, and is never
  returned. Without a key it is stored as typed, like TMach's other stored
  secrets. `telemachus-secrets rewrap` rotates it.
- In a change, a `token` left out is kept and `null` removes it. Moving a server to
  another host needs the token again.
- `token_in_clear` in the listing means the token travels over plain `http` to
  another machine, where it can be read on the way.
- The config file owns its names. Its servers can be reconnected here, and not
  changed or removed.

With several TMach processes, a change reaches the others when they restart.

## Choosing which tools are on

A server can offer dozens of tools and the model has room for a few, so **a new
server starts with none of its tools on**. The boot log says so. Turn on the ones
you need on the MCP servers screen, in the config with `tools`, or over HTTP:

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
| `failed` | It never connected, so its tools are unknown. `POST /api/mcp/<name>/reconnect` tries again |
| `off` | An operator switched it off. Nothing is sent to it |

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
