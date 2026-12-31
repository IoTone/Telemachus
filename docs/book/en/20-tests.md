# Testing TMach


Every command here runs inside the development shell. Start it from the repository root, then change directory:

```sh
nix develop
cd refimpl/racketmaximus
raco make server/main.rkt test/*-tests.rkt
```

Compile first. After a change to a module's exports, a stale compiled test file fails with "reference to a variable that is not exported", which looks like a real failure and is not.

## The unit suite

```sh
raco test test/*-tests.rkt                  # everything, about 160 files
raco test test/repo-tests.rkt               # one file
raco test test/repo-tests.rkt test/kg-tests.rkt
```

Always use `test/*-tests.rkt`, never `test/*.rkt`: the glob would pick up `test/mock-*.rkt`, which are servers and never exit.

Unit tests call `domain/` directly, with no HTTP. Each test file gets its own database from `test/db-fixture.rkt`:

```racket
(define conn (fresh-db))      ; migrated, empty, private to this test
...
(close-db! conn)
```

On SQLite that is an in-memory database; on PostgreSQL it is a private schema, because test files run at the same time and would otherwise share tables. A test that stores documents must point the blob root at a temporary directory (`current-blob-root`), or it writes into the checkout's `data/`.

Whole workflows are tested the same way: the test enqueues work and drains the scheduler's queue in its own process, so a pipeline of several steps runs end to end with no server.

A model is never called from a unit test. Tools take the model as a parameter (`current-doc-chat`, `current-doc-embed`), and tests supply a function that answers what the test needs.

## Run it on PostgreSQL too

SQLite and PostgreSQL disagree about enough (placeholders, timestamps, `LIKE` escapes, how NULLs sort) that a change is not done until both pass. Everything reads `DATABASE_URL`:

```sh
initdb -D /tmp/tmxpg/data -U telemachus --auth=trust
pg_ctl -D /tmp/tmxpg/data -o "-k /tmp/tmxpg -h 127.0.0.1 -p 55432" -l /tmp/tmxpg/pg.log start
createdb -h 127.0.0.1 -p 55432 -U telemachus tmx
DATABASE_URL="postgres://telemachus@127.0.0.1:55432/tmx" raco test test/*-tests.rkt
```

Keep the socket directory short: a Unix socket path over 107 bytes is refused. Code and tests that run SQL require `db-kit/portable`, not `db`; the plain library passes `?` through, which works on SQLite and is a syntax error on PostgreSQL.

Run one suite at a time. Four test files listen on fixed ports, so two suites running together fail with "Address already in use" in files unrelated to your change.

## The smoke tests

A smoke script boots a real server on a spare port, drives it with `curl`, and prints `PASS` or `FAIL` at the end:

```sh
bash test/server-smoke.sh            # the core API, several hundred assertions
bash test/doc-pipeline-smoke.sh      # the document pipeline against a scripted model
bash test/pull-smoke.sh              # pull executors and the reference worker
bash test/multitenant-demo.sh        # needs TMACH_MULTITENANT=1
bash test/s3-smoke.sh                # the S3 endpoint with the real aws CLI
bash test/ocr-smoke.sh               # a photograph and a scanned PDF
```

Each honours `DATABASE_URL`; on PostgreSQL give each its own database, because the first-run bootstrap happens once per database. Run them one at a time.

These catch what the unit suite cannot: the route table, permission checks in the dispatcher, request parsing and response shapes. The Localization Manager's filters once ignored every query parameter because a string was compared with a symbol; the domain was right and every unit test passed.

Read the last line. Do not pipe a smoke into `tail`: the pipe reports `tail`'s exit status, so a failure reads as success. Redirect to a file and check `$?`.

## The browser gate

```sh
export PATH=~/.nvm/versions/node/v24.18.0/bin:$PATH
(cd test/e2e && npm install && npx playwright install chromium)
bash test/e2e/validate.sh
```

This drives the console in headless Chromium: sign in, notes, documents, the repository, search, the document pipeline, workflows, admin, sign out. It fails on any uncaught page error, any console error and any 5xx response, so a broken page fails even where no assertion names it. It is the check to run before deploying. Point it at a running server with `BASE_URL=http://host:8835 bash test/e2e/validate.sh --no-server`.

Some faults only a browser shows. When the console's inline handlers were moved to delegated listeners, one was left inside a quoted string, so the funnel's submit button did nothing. Every static check passed; the browser test pressed the button and timed out.

The screenshot tours (`test/e2e/run.sh`) assert nothing and will photograph a broken page. They make pictures; `validate.sh` tests.

## What CI runs

On every pull request, against SQLite and PostgreSQL:

- compile, then the documentation drift gate, the localization gate and the configuration reference gate;
- the unit suite;
- the server, multi-tenancy, pull, OCR, S3 and S3 blob store smokes;
- a container build and a smoke of the image (Linux only);
- the browser gate, the funnel's localization test and the screenshot tours.

Run the gates locally before pushing:

```sh
racket cli/telemachus-docs.rkt check
bash ../../scripts/check-config-reference.sh
```

## Writing a test that can fail

A test is worth having only if it fails when the code is wrong. After writing one, break the code it covers on purpose and run it again: remove the permission check, reverse the sort, delete the guard. If it still passes, it is not testing what you think. The project calls this a positive control, and the notes in `CLAUDE.md` record dozens of tests that passed for the wrong reason until one was run.

Common causes:

- **A test that can skip.** The S3 smoke used to exit cleanly when the `aws` CLI was missing, so the code that decrypts a stored credential on every signed request was never run. The CLI is now in the development shell and installed in CI.
- **Asserting on the wrong user.** The bootstrap operator passes every team permission, so a permission test run as the operator passes against a server that checks nothing. Use a member or a viewer.
- **Checking for absence with `grep`.** `refute` passes when the field is missing for any reason, including a request that failed. Check that the request succeeded first.
- **Exactly once hides later mistakes.** Many listers offer only what has not been processed yet, so a regression test needs a document created after the first run.

Habits:

- Never assert "newest first" on two rows written in the same second; most timestamps here have one-second resolution.
- Stop a background server by its PID, never with `pkill -f`, which also matches the command doing the killing.
- Do not edit source files while a suite is running. A test that loads a half-written module fails in a way that looks like a real defect.

## Files to open

`test/db-fixture.rkt`; `test/server-smoke.sh` for the assertion helpers (`assert`, `refute`, `differ`); `test/mock-llm.rkt`, the scripted model; `test/e2e/validate.sh` and `test/e2e/demo-validate.mjs`; `.github/workflows/ci.yml`.
