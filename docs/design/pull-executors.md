# Pull-model executors: inference hosts that come to the work

*Decided 15 Sep 2026 (PULL‑1…8 confirmed). **Built** as slice 66:
`domain/exec/pull.rkt`, migration `0028-executors`, the worker protocol under
`/api/workers/*`, `cli/telemachus-worker.rkt`, `test/pull-tests.rkt` and
`test/pull-smoke.sh` (a chat routed through a real worker against the scripted
model). Requested by a downstream project (issue #15) and the shape TEN‑2e has
been waiting for. See **As built** at the end.*

## What exists, and where it stops

| Layer | Today |
|---|---|
| Executors | `domain/exec/federation.rkt`: a registry of **push** endpoints — a name, an OpenAI-compatible URL, a model, a key. The server calls them. Instance-scoped, loaded from `TELEMACHUS_EXECUTORS` at boot (SCHED‑3: transport deferred). |
| The scheduler | `domain/sched/scheduler.rkt`: a durable `jobs` table, an atomic in-process claim under a lock, a bounded worker pool, per-team concurrency caps, quota admission at claim, cancel-not-preempt (SCHED‑7). Every workflow step is a job. |
| Model calls | `run-chat` picks a backend by name and POSTs to it. A tool that needs a model calls `run-chat` (or the `current-doc-chat` seam) synchronously inside its job. |
| Credentials | API tokens with scopes, now expiring; S3 keys with scopes. Nothing identifies a *machine that runs inference*. |

So a GPU box behind a NAT, a laptop on a tailnet, a spot instance that comes and
goes, or a company's own inference host (TEN‑2e) cannot participate: the server
has to be able to reach it. The ask is the inversion — **a host that reaches the
server, claims work it is capable of, runs it, and posts the result** — without
a second queue, a second credential model, or a second place jobs live.

## The shape: a worker is a client of the jobs table

Nothing new is invented above the scheduler. A pull host is a **worker** that
claims jobs over HTTP exactly as an in-process worker thread claims them from
the database: same atomic claim, same per-team cap, same quota admission, same
cancel semantics. What changes is *where the handler runs* and that a job now
carries a **lease**.

```
in-process today:   claim-next! ──▶ run-claimed! (handler in this process) ──▶ done/error
pull host:          POST /api/workers/claim ──▶ (the host runs it) ──▶ POST /api/workers/jobs/<id>/complete|fail
                                          └─ heartbeat, or the lease expires and the job is re-queued
```

- **A job kind declares where it may run.** Today a kind is `(conn principal
  payload) -> jsexpr`, in-process. A kind may now also be registered as
  **`#:remote`** with a *dispatch contract*: what the host receives (the payload
  the server prepared) and what it must post back (a jsexpr the server
  validates). The first remote kind is `infer.chat`: `{messages, model,
  temperature}` in, `{reply, tokens_used, finish_reason?}` out — the exact wire `run-chat`
  already speaks, so every existing model-using tool works unchanged when its
  chat call is routed to a pull executor.
- **A worker is an executor row plus a credential.** The executor registry gains
  `mode: push | pull` and an `org_id`; a pull executor is created through the API
  (not a config file) and the call returns a **worker token** once — an API
  token with the single scope `jobs:execute`, bound to that executor. Scopes cap
  it, expiry applies, revoking the token retires the worker. No new credential
  model (RBAC‑4 as-is).
- **Capabilities, not names.** A worker claims with what it offers (`models:
  ["qwen2.5:7b"]`, `kinds: ["infer.chat"]`); the claim matches jobs whose
  requirements it satisfies (SCHED‑2's `{model, est_tokens}` finally has a
  consumer). A job with no requirement runs anywhere; a job that names a model
  waits for a host that has it.
- **Leases.** A claimed job carries `lease_until` and the worker heartbeats. An
  expired lease returns the job to `queued` with `attempt+1`; after a bounded
  number of attempts it fails with "no executor completed it". This is the one
  genuinely new mechanism, and it is what makes a host that vanishes mid-job
  safe: the job is not lost and not run twice by design — the *result* is
  accepted only from the lease holder whose lease is current.
- **A worker may hand a job BACK** (PULL‑12, issue #61):
  `POST /api/workers/jobs/<id>/release` re-queues it with `attempt` untouched —
  "I claimed this and then found I lack the model" is the worker's problem, not
  the job's. A release loop is bounded by a 30-second cool-off that names the
  releasing executor only (every other worker may take the job at once) and by a
  release count, past which the job fails naming the hosts that let it go.
- **The queue is readable job by job** (FLEET‑4, issue #70):
  `GET /api/admin/queue` pages across every team with filters on kind, status,
  executor and team. A queued row carries `waiting` (the platform is holding it,
  the same reason `GET /api/jobs` gives) and `runnable` (no live worker can run
  it at all) — two answers with different remedies, never merged. No payload and
  no result travel with a row.
- **An operator can take a host out of rotation** (FLEET‑3, issue #70):
  `POST /api/executors/<id>/drain` and `/resume` write `executors.admin_state`,
  a third column beside the derived `status` and the reported `worker_state` —
  alive, taking work, and *should it be* are three questions. A drained worker
  keeps its token and keeps polling, so it stays visibly alive; it is answered
  204, which the wire already means. A job it holds is left running.
- **The operator can see the fleet** (FLEET‑2, issue #70):
  `GET /api/admin/workers` reports each executor's health, what it holds, its
  outcomes and lease expiries over a window, and the queue — depth by kind, the
  oldest queued job's age, and how many queued remote jobs no live executor can
  run. A claim also RECORDS what the worker declared into `capabilities`, which
  is what makes that last figure true rather than aspirational.
- **Every expiry is audited** (FLEET‑1, issue #70): `job.lease.expired` per
  attempt, naming the executor that held it, and `job.attempts.exhausted` with
  the whole list when the job finally fails. The entry is written **before** the
  UPDATE, because the requeue sets `executor_id = NULL` and afterwards nothing
  says which machine dropped the work. The stored error names the holders, so
  one flaky box three times is distinguishable from three boxes once each.
- **Routing a model call to a pull executor.** `run-chat #:executor` today
  resolves a name to a push URL. For a pull executor it instead **enqueues an
  `infer.chat` job and waits for it** — bounded by `WAIT-SECONDS` (300), not by
  the caller's lease, and refusing at once when `@fleet` names no live worker
  that can run it — so a tool inside a workflow step that says "use executor X"
  blocks on a sub-job the host will claim. The team's concurrency cap and quota apply to the
  sub-job too — a pull host does not bypass admission.
- **TEN‑2e falls out.** An executor with an `org_id` is offered only to that
  org's teams; a company's own inference host serves only that company. An
  instance-wide executor has `org_id NULL`. The gate is the same step-0 rule
  everything else uses.

## What a worker looks like

A worker is a loop any language can write; the reference one is
`cli/telemachus-worker.rkt`, and it is short on purpose:

```
loop:
  job = POST /api/workers/claim {kinds, models, max_wait: 20}     # long-poll; 204 when nothing
  if job:
     thread heartbeat every lease/3:  POST /api/workers/jobs/<id>/heartbeat
     try:    result = run(job.kind, job.payload)                # e.g. call the local ollama
             POST /api/workers/jobs/<id>/complete {result}
     except: POST /api/workers/jobs/<id>/release {reason}       # this host's problem: the attempt is not spent
             POST /api/workers/jobs/<id>/fail {error}           # the job's problem: terminal
```

The Bearer is the worker token. **Ten** routes answer to it — claim, state,
token GET, token POST, heartbeat, complete, fail, release, document and derive
(`server/routes.rkt`, the `jobs:execute` block) — and each one is a declared
route with `auth: bearer`, `perm: jobs:execute`, appearing in `api.md`. The four
in the loop above are the four a MINIMAL worker needs; the rest exist so a
worker can report its own state (`state`), rotate its credential (`token`),
read the documents its job names (`document`) and write derived objects
(`derive`) without any other credential.

**The four calls a worker must post are fenced, and a stop is not a failure.**
SIGTERM arrives as a break, so the ordinary `systemctl stop` posts `release` with
reason `shutdown` — no attempt spent, the job claimable elsewhere at once — and
only a genuine failure posts `fail`. Every settle is guarded on
`status = 'running'` plus the claim token, so a cancel that lands in the same
microsecond is not overwritten by the worker's result.

**The reference worker is PACKAGED**, so an inference host needs no checkout:
`nix profile install github:IoTone/Telemachus` puts `telemachus-worker` on the
box beside `telemachus-server`. It is the same module either way — a worker-only
host just has no reason to carry the build toolchain and the test suite. For a
host with several GPUs, where the shape is one inference server and one worker
per card, see [the GPU fleet runbook](../ops/gpu-fleet-runbook.md).

## Authorization

- `jobs:execute` is a new permission, held by nothing but a worker token. It
  lets a principal claim, heartbeat, complete and fail jobs **offered to its
  executor** — never read a team's data, never start a run. The payload the
  host receives is what the server prepared for the kind (for `infer.chat`,
  the messages); the host sees exactly what the model endpoint would have seen.
- A job is offered to a worker only if the worker's executor is instance-wide
  or belongs to the job's team's org. The org gate, again.
- A result is accepted only from the current lease holder. A late result from
  a worker whose lease expired is refused (409) and logged; the job may already
  be running elsewhere.

## Data shapes (backend-neutral)

```
executors  + mode        text not null default 'push'     -- push | pull
           + org_id      text null                        -- TEN-2e: null = instance-wide
           + token_id    text null                        -- the worker token (pull only)
           + capabilities text not null default '{}'      -- {kinds:[…], models:[…]}
           + last_seen_at, status                         -- health from heartbeats
           + worker_state text null                       -- PULL-11: ready|busy|paused, as REPORTED
           + state_epoch  bigint null                     -- when it said so (epoch seconds)
jobs       + executor_id  text null                       -- who holds it
           + lease_until  bigint null                     -- epoch seconds; null for in-process
           + attempt      integer not null default 1
           + requirements text not null default '{}'      -- {model?, kind}
```

The executor registry moves from a boot-time config file into a table (the
push entries from `TELEMACHUS_EXECUTORS` are imported on boot, as plugin
workflows are materialized). Nothing else changes shape.

## Contract (any backend implements)

```
Executors:
  create(principal, {name, mode, org_id?, model?, url?, capabilities}) -> {executor, worker_token?}
  list(principal) -> [executor…]              # keys never shown
  retire(principal, id)                       # revokes the worker token

Workers (bearer = worker token, perm jobs:execute):
  claim({kinds, models, max_wait}) -> job | none          # atomic; leases; per-team cap + quota apply
  heartbeat(job_id) -> lease_until
  complete(job_id, result) -> ok | 409 not-lease-holder
  fail(job_id, error) -> ok | 409

Scheduler:
  register-job-kind! kind handler #:remote? #:validate    # a remote kind has no in-process handler
  reap-leases!                                             # expired -> queued (attempt+1) or error

Model routing:
  run-chat #:executor <pull executor> -> enqueue infer.chat, wait (bounded), return (values reply tokens)
```

## Bootstrapping plan

1. Migration: the four `jobs` columns and the `executors` table; import
   `TELEMACHUS_EXECUTORS` on boot. `jobs:execute` in the catalog, described.
2. Worker endpoints + leases + the reaper (a scheduler tick). Unit tests: claim
   is atomic across two workers, an expired lease re-queues, a stale complete
   is 409, a job with a model requirement waits for a capable worker, an
   org-bound executor never sees another org's job.
3. `infer.chat` as the first remote kind; `run-chat #:executor` routing to a
   pull executor by enqueue-and-wait. Smoke: `cli/telemachus-worker.rkt` against
   the scripted mock model, a chat routed through it end to end.
4. TEN‑2e: `POST /api/org/executors` for an org admin; the org gate on offers.
5. The Workers card (Admin › Fleet, reused by Health) lists pull executors with
   health; a worker that stops heartbeating goes `stale`, and one that reported
   `paused` is shown as deliberately drained rather than guessed at. The Compute
   table this once named was replaced by the Workers and Queue cards.

## As built

- **Remote kinds** are registered with `#:remote? #t #:validate` and have no
  in-process handler; the pool's `claim-next!` skips them, and a worker's
  `worker-claim!` takes only them. `infer.chat` is the one shipped kind; its
  validator requires a string `reply` and a numeric `tokens_used`, and a bad
  shape FAILS the job as the worker's mistake. `finish_reason`, when present, is
  the provider's own word for why it stopped: a reply the output ceiling cut is
  otherwise indistinguishable from a complete one. The validator neither requires
  nor refuses it, so a worker that omits it and one that sends it are both valid.
- **The worker token** is an ordinary API token, scope `jobs:execute`, returned
  once by `POST /api/executors`. A worker endpoint finds its executor through the
  token's own id (`executors.token_id`), so a token can never speak for another
  host; the operator's token, which passes every team-tier permission, is still
  refused with "not bound to an executor". It was `ttl 'never` unconditionally
  until **PULL‑15** (issue #60): it still is unless the instance sets
  `TELEMACHUS_WORKER_TOKEN_DAYS`, and when it does, a rotation OVERLAPS — two
  live tokens per executor (`executors.prev_token_id`) for an hour, so a host
  renews itself with no window in which it is dead. `GET /api/workers/token`
  says when; `POST /api/workers/token` does it; `POST
  /api/executors/:id/rotate-token` is the operator's lever for a worker that
  cannot rotate itself.
- **Sub-jobs are exempt from the team cap.** `run-chat #:executor <pull>`
  enqueues `infer.chat` with `parent_job_id` set (or a top-level job on the
  request path) and waits, polling every 250 ms up to 300 s. Without the
  exemption two parents at a cap of 2 would each wait for a sub-job nothing
  could claim — a deadlock until the leases expired.
- **The reaper runs on EVERY pool tick** (`set-reaper!`), not only an idle one,
  so an expired lease is noticed within one tick of the pool doing anything at
  all; tests call it directly. (This document and the code comment both said
  "the idle tick" until issue #54 — a reader planned against a delay that is
  not there.)
- **Health is derived**, not stored: `never-seen`, `active`, `stale` (no claim or
  heartbeat for 3 × the lease), `retired`.
- **What the worker SAYS is a second question** (PULL-11, issue #58).
  `worker_state` is `ready` / `busy` / `paused`, a closed vocabulary, reported by
  the worker and kept beside the derived `status` rather than folded into it: a
  paused host is **alive and refusing**, and `status` keeps answering only "is it
  alive". `POST /api/workers/state` is the authoritative channel — a drained
  worker has stopped claiming and holds no job to heartbeat, so without it the
  only thing left to read is a silence that looks like a crash — and `state` is
  accepted on claim and heartbeat so the normal loop needs no extra request. A
  call that names no state leaves the stored one alone, so a worker written
  against the old wire still reads as "never reported"; once the row goes
  **stale** the reported state is withdrawn rather than repeated.
- The `executors` table holds API-created executors (push or pull); the
  `TELEMACHUS_EXECUTORS` push entries stay in memory as before, and the two are
  merged in `GET /api/executors`. Retiring a pull executor revokes its token and
  returns any job it holds to the queue. The row also carries `prev_token_id`
  (issue #60's rotation overlap), `admin_state` (FLEET‑3's drain/resume) and
  `secret_key` — the three columns a reader of the data shapes below will look
  for.
- The reference worker's only job kind is `infer.chat`; a worker written in
  another language needs the claim, heartbeat and one settle call and nothing
  else, and reports its own state through the `state` route when it wants the
  console to say `paused` rather than `stale`. It reports `ready` on
  each claim, `busy` on each heartbeat and `paused` on the way out, the last
  best-effort — a host being torn down may have no network left.
- **A worker whose model is down stops taking work** (PULL-14, issue #93). Two
  halves, both worker-side — no route, no migration, no wire field, so a
  third-party worker needs no change. A model call that cannot connect, times
  out, or answers 502/503/504 posts `release` with reason **`busy`** instead of
  `fail`: that is the reason PULL-12 defined for this and that nothing sent
  until now, and `worker-fail!` is TERMINAL, so one outage used to kill the job
  on its first try rather than merely charge it an attempt. A 4xx, a 500 or an
  unreadable reply still fails it — those are the job's problem, and recycling a
  genuinely bad job round the fleet only reaches the same answer ten workers
  later. And because a release only handles ONE job, optional
  **`TELEMACHUS_WORKER_READY_URL`** is GETted before each claim (2xx = ready):
  while it refuses, the worker reports `paused` once, claims nothing, and asks
  again every `TELEMACHUS_WORKER_READY_INTERVAL` seconds (default 15). What
  readiness MEANS stays the operator's — VRAM, memory, load or a schedule — so
  the platform needs no knowledge of GPUs.

## Decisions (confirmed 15 Sep 2026)

| # | Decision | Recommendation · alternatives | Why it matters |
|---|---|---|---|
| **PULL‑1** | Where pull work lives | **The existing `jobs` table, claimed over HTTP** · vs a separate work queue | One queue means one cap, one quota, one cancel, one audit. |
| **PULL‑2** | Worker identity | **An API token with the single scope `jobs:execute`, bound to an executor row** · vs a new credential type · vs mTLS | Scopes, expiry and revocation already exist; a token is the natural key. |
| **PULL‑3** | Lost workers | **Leases with heartbeats; expiry re-queues with a bounded attempt count** · vs run-once-and-fail · vs no lease | A host that vanishes must not lose the job and must not double-run it. |
| **PULL‑4** | Placement | **Capability match (`kinds`, `models`) at claim; no requirement = anywhere** · vs named routing only | SCHED‑2 finally gets a consumer; a job that needs a model waits for one. |
| **PULL‑5** | Routing a synchronous model call | **Enqueue `infer.chat` and wait, bounded by the caller's lease** · vs make every model-using tool asynchronous | Every existing tool keeps working; the wait is inside a job that is already admitted. |
| **PULL‑6** | Per-org executors (TEN‑2e) | **`executors.org_id`, offered only to that org's teams; null = instance-wide** · vs instance-wide only | A company's own inference host serves only that company — the org gate, again. |
| **PULL‑7** | Transport | **Plain HTTPS, long-poll claim, JSON** · vs WebSocket · vs a message bus | Works through NAT and a tailnet; nothing to deploy beside the server (SCHED‑3 stays deferred for anything richer). |
| **PULL‑8** | Token formats for federation | **Opaque worker tokens now; revisit PASETO only if a host must be verifiable without the database** · vs signed tokens now | The server checks the database on every call anyway; signed tokens buy nothing until there is a second verifier. |
