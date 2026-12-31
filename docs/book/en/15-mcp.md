# Tools from MCP servers


The Model Context Protocol is a common way for a program to offer tools to an AI. TMach can connect to MCP servers and lend their tools to its agent and its workflows. TMach makes the calls itself, so the model needs to support tool calling and does not need to know about MCP.

It works in one direction. TMach uses other people's MCP servers; it does not act as one. A program that wants to use TMach calls the HTTP API of the previous chapter.

## Two kinds of server

**A server with an address** is added while TMach runs, on the MCP servers screen (Usage tab, in the list of plugins) or over HTTP. It takes `instance:manage`.

```sh
M=$B/api/mcp
curl -s -X POST $M/test -H "$A" -H "$J" -d '{"url": "https://docs.example.com/mcp"}'
curl -s -X POST $M      -H "$A" -H "$J" -d '{"name": "docs", "url": "https://docs.example.com/mcp"}'
```

**A local program** is added only in the config file, `mcp.json`. Adding one means running a command on the server's own machine, and that should take a shell on that machine rather than a sign-in.

```json
{ "servers": [
  { "name": "files", "command": "npx",
    "args": ["-y", "@modelcontextprotocol/server-filesystem", "/srv/shared"],
    "env_from": ["FILES_API_KEY"], "tools": ["read_text_file"] } ] }
```

The config names secrets and never holds them: `env_from` and `token_env` are names of environment variables. A token typed on the screen is stored encrypted when `TMACH_SECRET_KEY` is set.

## A new server starts with its tools off

This surprises people, and the reason is arithmetic. Every tool's description is sent to the model with every question. One ordinary server offers over twenty tools, and a model with the default 4,096-token window has room for a handful, the built-in ones included. Turned on all at once, the new tools would be dropped or would push out the ones the agent needs.

So you choose:

```sh
curl -s $M -H "$A"      # what each server offers, and what each tool costs
curl -s -X PUT $M/files/tools -H "$A" -H "$J" -d '{"tools": ["read_text_file"]}'
```

Tools picked by name go near the front of the queue for space. The choice covers the whole instance, and a team can still switch a tool off for itself. In the listing, `room` says how much space there is and how much is used, and the agent reports any tool it had to leave out.

The tools appear to the model as `mcp__<server>__<tool>`.

## What a local program is given

A local server is somebody else's program running as TMach's user. It gets a short list of ordinary variables, such as `PATH` and `HOME`, plus what the config adds. It does not get `TMACH_SECRET_KEY`, `DATABASE_URL` or anything else TMach was started with.

That limits what the program is *handed*, not what it can *do*. It can still read any file TMach's user can read, so add only programs you trust.

## When a server goes away

Servers crash, restart and time out, and the agent should notice only as far as it must.

- Each call has a time limit, 60 seconds unless the server's `timeout` says otherwise.
- A server that stopped is `down`. The next call to one of its tools connects again.
- A server that never connected is `failed`. Reconnect it from the screen, or with `POST /api/mcp/<name>/reconnect`.
- **A call that may already have run is never sent twice.** If the connection drops after a request went out, the tool reports an error, because "create the ticket" sent again creates two.

A tool that reports a failure is shown to the model as a failure, and a result too long for the model is cut, with both the model and the person told.

## Files to open

`domain/mcp/client.rkt` (the protocol), `connect.rkt`, `choice.rkt` and `stored.rkt` beside it, `server/api/mcp.rkt`, `plugins/mcp-admin/` (the screen, a plugin like any other), `docs/ops/mcp-servers.md`, `test/mcp-robust-tests.rkt`.
