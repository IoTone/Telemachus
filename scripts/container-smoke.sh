#!/usr/bin/env bash
# scripts/container-smoke.sh — the image actually serves (issue #89).
#
# The acceptance criterion is "`docker run` with the documented env vars against
# an external Postgres serves the API and passes a smoke script". Building an
# image proves nothing about that: the ways a working build fails to RUN are the
# interesting ones, and every assertion below is one of them.
#
#   bash scripts/container-smoke.sh                     # builds the image if needed
#   IMAGE=telemachus:0.17.1 bash scripts/container-smoke.sh   # or any explicit tag
#
# Needs docker and a Postgres. With no DATABASE_URL in the environment it starts
# its own Postgres container; in CI the workflow's service container supplies one.
set -uo pipefail
cd "$(dirname "$0")/.."

# THE TAG COMES FROM THE ONE HOME (#227). This default was a FOURTH spelling of
# the version — after `app-version` and the two Nix literals — and it is the one
# CI caught: `nix build .#container` tags the image with the version, so a bump
# left this pointing at a tag that no longer exists and every assertion failed
# with "image not found". A default that has to be edited in step with a release
# is REL-1's defect in a shell script, so it reads the file instead.
VERSION="$(tr -d '[:space:]' < refimpl/racketmaximus/VERSION)"
IMAGE="${IMAGE:-telemachus:$VERSION}"
PORT="${CONTAINER_SMOKE_PORT:-18835}"
NAME="telemachus-smoke-$$"
PGNAME="telemachus-smoke-pg-$$"
NET="telemachus-smoke-net-$$"
fail=0
# Substring tests in pure bash, with NO pipe. The `printf … | grep -qF` idiom the
# other smokes use is unsafe here because this script sets `pipefail`: grep -q
# exits on the first match, printf then gets EPIPE, and pipefail promotes that to
# the pipeline's status — so a SUCCESSFUL match reports FAIL, with a "write
# error: Broken pipe" beside it. It bit the SBOM assertions, whose haystack is
# large enough for the race to land.
assert(){ case "$2" in *"$3"*) echo "  ok   $1";;
                        *) echo "  FAIL $1 — expected: $3 — got: ${2:0:400}"; fail=1;; esac; }
refute(){ case "$2" in *"$3"*) echo "  FAIL $1 — did NOT expect: $3"; fail=1;;
                        *) echo "  ok   $1";; esac; }

OWN_PG=0
cleanup(){
  docker rm -f "$NAME" >/dev/null 2>&1
  # The data volume goes here rather than only on the success path: an early
  # exit (a container that would not start, a failed assertion) otherwise left
  # one behind per run, which is a slow leak nobody would think to look for.
  docker volume rm "$NAME-data" >/dev/null 2>&1
  [ "$OWN_PG" = 1 ] && docker rm -f "$PGNAME" >/dev/null 2>&1
  [ "$OWN_PG" = 1 ] && docker network rm "$NET" >/dev/null 2>&1
  return 0
}
trap cleanup EXIT

command -v docker >/dev/null || { echo "docker is required"; exit 1; }
command -v curl >/dev/null || { echo "curl is required"; exit 1; }

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "== building $IMAGE from the flake =="
  command -v nix >/dev/null || { echo "nix is required to build the image"; exit 1; }
  nix build .#container || exit 1
  docker load < result || exit 1
fi
# The flake builds telemachus:<VERSION>. An IMAGE naming anything else is not
# made by that build, and would otherwise surface as a `docker run` failure later.
docker image inspect "$IMAGE" >/dev/null 2>&1 \
  || { echo "$IMAGE is not present, and the flake build does not produce it"; exit 1; }

echo "== 0. what the image promises about itself =="
CFG=$(docker image inspect "$IMAGE" --format '{{json .Config}}')
assert "runs as a non-root uid"        "$CFG" '"User":"65532:65532"'
assert "declares /data as a volume"    "$CFG" '"/data"'
assert "declares a healthcheck"        "$CFG" 'Healthcheck'
assert "binds every interface"         "$CFG" 'TMACH_BIND=0.0.0.0'
assert "points the data dir at /data"  "$CFG" 'TMACH_DATA_DIR=/data'
# A shell is the first thing an attacker looks for, and nothing in the image
# needs one — the healthcheck is the exec form for exactly this reason.
refute "ships no /bin/sh"              "$(docker run --rm --entrypoint /bin/sh "$IMAGE" -c 'echo reachable' 2>&1)" 'reachable'

echo
echo "== 1. the SBOM shipped with it =="
# Read it with the image's OWN curl, over file://.
#
# Two things rule out the obvious approaches: there is no `cat` in the image (the
# point of it), and `/share/telemachus/sbom.json` is a SYMLINK into the Nix store
# — which is how dockerTools assembles `contents` — so `docker cp`'s tar stream
# copies the link rather than the bytes and yields nothing. Inside the container
# the link resolves, because the store is in the image.
SBOM=$(docker run --rm --entrypoint curl "$IMAGE" -s file:///share/telemachus/sbom.json 2>/dev/null)
assert "the SBOM names the component"  "$SBOM" '"name": "telemachus"'
assert "…and lists its closure"        "$SBOM" '"storePath"'
assert "…with a package count"         "$SBOM" '"packageCount"'

echo
echo "== 2. it serves, as a non-root user, on a read-only root filesystem =="
# ALWAYS a bridge network with a published port — never --network host.
#
# Host networking looked simpler for the CI case (the service container's
# Postgres is on the runner's loopback) and is a trap twice over:
#
#   • the container binds the host's 8835, so on any box that already runs
#     Telemachus the smoke silently tests THAT server instead. It did: on the
#     demo box /health answered, the log assertions came back empty, and the
#     run "failed" for reasons that had nothing to do with the image.
#   • the caller then shares the container's loopback, so the peer gate admits
#     an unauthenticated bootstrap and the refusal cannot be asserted at all.
#
# A bridge network fixes both: the port is mapped to one nobody else uses, the
# container keeps PORT=8835 inside (so the image's own HEALTHCHECK stays valid),
# and the caller is the gateway — a genuine stranger, which is what makes the
# bootstrap-gate assertion mean something.
#
# An external database is then reached through host-gateway rather than
# loopback, which is the same hop a real deployment makes to a managed Postgres.
EXTRA_HOSTS=""
if [ -n "${DATABASE_URL:-}" ]; then
  # `postgres` is the hostname inside a CI job's service network; from a bridge
  # container it is the host, reached as host.docker.internal.
  DB_URL=$(printf '%s' "$DATABASE_URL" \
           | sed -e 's/@postgres:/@host.docker.internal:/' \
                 -e 's/@127\.0\.0\.1:/@host.docker.internal:/' \
                 -e 's/@localhost:/@host.docker.internal:/')
  EXTRA_HOSTS="--add-host=host.docker.internal:host-gateway"
  DOCKER_NET_ARGS=""
  echo "  (external DATABASE_URL, reached through host-gateway)"
else
  OWN_PG=1
  docker network create "$NET" >/dev/null
  docker run -d --name "$PGNAME" --network "$NET" \
    -e POSTGRES_USER=telemachus -e POSTGRES_PASSWORD=telemachus -e POSTGRES_DB=telemachus \
    "${PG_IMAGE:-postgres:16-alpine@sha256:f2f98726820d0342055351c6e9d36e705f5bfffb3dd53ff556325114b08afb6d}" >/dev/null
  echo "  (started $PGNAME)"
  for _ in $(seq 1 60); do
    docker exec "$PGNAME" pg_isready -U telemachus -d telemachus >/dev/null 2>&1 && break
    sleep 1
  done
  DB_URL="postgres://telemachus:telemachus@$PGNAME:5432/telemachus"
  DOCKER_NET_ARGS="--network $NET"
fi
PUBLISH="-p $PORT:8835"
APP_PORT="$PORT"

# The posture the image is built for, asserted by RUNNING it that way: no writable
# root filesystem, no capabilities, no new privileges, a tmpfs for /tmp and one
# named volume. If any of these were wrong the container would not come up.
# A fresh sealing key per run. The all-zeros key this used to pass is published
# (compose.yaml shipped it), and the server now REFUSES it on any non-loopback
# bind, which a container always is (Cyberscope S1, Dec 2026).
SMOKE_KEY=$(od -An -tx1 -N32 /dev/urandom | tr -d ' \n')
[ ${#SMOKE_KEY} -eq 64 ] || { echo "  FAIL could not read 32 bytes from /dev/urandom"; exit 1; }
docker run -d --name "$NAME" $DOCKER_NET_ARGS $EXTRA_HOSTS \
  --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges \
  -v "$NAME-data:/data" \
  -e DATABASE_URL="$DB_URL" \
  -e TMACH_SECRET_KEY="$SMOKE_KEY" \
  -e TMACH_SECRET="container-smoke-secret" \
  -e TMACH_BOOTSTRAP_SECRET="container-smoke-bootstrap" \
  -e PORT=8835 \
  $PUBLISH \
  "$IMAGE" >/dev/null || { echo "  FAIL the container did not start"; exit 1; }

B="http://127.0.0.1:$APP_PORT"
up=0
for _ in $(seq 1 90); do
  if curl -fsS "$B/health" >/dev/null 2>&1; then up=1; break; fi
  # a container that EXITED is not going to come up; say so now
  st=$(docker inspect -f '{{.State.Status}}' "$NAME" 2>/dev/null)
  if [ "$st" = "exited" ]; then
    echo "  FAIL the container exited during startup:"
    docker logs "$NAME" 2>&1 | tail -30 | sed 's/^/    /'
    exit 1
  fi
  sleep 1
done
[ "$up" = 1 ] || { echo "  FAIL /health never answered"; docker logs "$NAME" 2>&1 | tail -30 | sed 's/^/    /'; exit 1; }

assert "/health answers"                "$(curl -s $B/health)" '"ok":true'
# It must be the EXTERNAL database, not a SQLite file it quietly fell back to.
LOGS=$(docker logs "$NAME" 2>&1)
assert "…against the external Postgres" "$LOGS" 'db: postgres://'
assert "…with secrets sealed"            "$LOGS" 'secrets: sealed'
refute "…and no startup check failed"    "$LOGS" 'STARTUP ERROR'
assert "the process is the non-root uid"  "$(docker exec "$NAME" id -u 2>/dev/null || docker inspect -f '{{.Config.User}}' "$NAME")" '65532'

echo
echo "== 3. the API works end to end, through the published port =="
# POST /api/bootstrap is LOOPBACK-ONLY unless TMACH_BOOTSTRAP_SECRET is set
# (issue #40) — a fresh instance on a network otherwise belongs to whoever calls
# first.
#
# This run always reaches the container over a bridge network, so the caller is
# the gateway — a genuine stranger — and the gate is live. It is asserted BEFORE
# the real bootstrap because a successful bootstrap is first-run-only: one
# admitted call consumes it and every later assertion 401s.
#
# THE PASSWORD IS 12 CHARACTERS because the operator is: the one password floor
# (`password-problem`) holds the account that can reset everybody else's
# credential to 12, and bootstrap's own password goes through `create-user!`
# like any other. At 9 the bootstrap is refused with a 400 and no token, so the
# assertion below failed with an empty TOK and nothing on screen saying why.
assert "bootstrap refuses an unauthenticated stranger" \
  "$(curl -s -X POST $B/api/bootstrap -d '{"username":"nope","password":"pw-pw-pw1-12"}')" \
  'this host only'
BOOT_BODY=$(curl -s -X POST $B/api/bootstrap -H 'X-Telemachus-Bootstrap: container-smoke-bootstrap' \
              -d '{"username":"ops","password":"pw-pw-pw1-12"}')
TOK=$(printf '%s' "$BOOT_BODY" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("token",""))' 2>/dev/null)
assert "bootstrap mints a token"  "$TOK" 'tk_'
# A failed bootstrap is a 400 or a 403 whose body names the reason. Printing it
# turns "got: (nothing)" into the actual refusal.
[ -n "$TOK" ] || echo "       the server said: ${BOOT_BODY:0:400}"
G(){ curl -s "$B$1" -H "Authorization: Bearer $TOK"; }
# whoami answers with ids, permissions and the session policy — NOT a username.
# Assert on the thing that proves the token is the operator's.
assert "whoami answers for the operator"  "$(G /api/whoami)" '"permissions":["*:*"]'
# A document round trip is what proves /data is actually writable under
# --read-only: the blob store is the thing that writes, and a wrong volume or a
# root-owned directory surfaces exactly here and nowhere earlier.
KEY="container-smoke/hello.txt"
PUT=$(curl -s -X PUT "$B/api/repo/$KEY" -H "Authorization: Bearer $TOK" \
       -H 'Content-Type: text/plain' --data-binary 'hello from the container')
assert "a document uploads"              "$PUT" '"key":"'
OID=$(printf '%s' "$PUT" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("id",""))')
assert "…and downloads byte-identically" "$(curl -s "$B/api/repo-obj/$OID/content" -H "Authorization: Bearer $TOK")" 'hello from the container'

echo
echo "== 4. it drains on SIGTERM rather than being killed =="
# `docker stop` sends SIGTERM and waits. Racket delivers that as exn:break, which
# is what the drain hangs off; a container that ignored it would be SIGKILLed
# after the timeout and say nothing.
docker stop -t 30 "$NAME" >/dev/null
# grep the WHOLE log, not its tail: the boot block is long (plugins, MCP, the
# startup warnings) and `tail -20` was still inside it, so these assertions
# reported the wrong thing about a drain that had genuinely not run.
STOPLOGS=$(docker logs "$NAME" 2>&1)
assert "the drain ran"                   "$STOPLOGS" 'draining'
assert "…and reported what it did"       "$STOPLOGS" 'drained:'
assert "…exiting 0, not on a signal"     "$(docker inspect -f '{{.State.ExitCode}}' "$NAME")" '0'

echo
if [ $fail = 0 ]; then echo "container-smoke: PASS"; else echo "container-smoke: FAIL"; exit 1; fi
