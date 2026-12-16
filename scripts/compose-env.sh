#!/usr/bin/env bash
# Write the .env that compose.yaml reads its three secrets from.
#
#   scripts/compose-env.sh            # creates <repo>/.env, once
#   scripts/compose-env.sh path/.env  # or somewhere else, for a copied compose file
#
# compose.yaml holds no secret of its own (Cyberscope S1, Dec 2026): a key
# published in a repository seals nothing, and a compose file is what gets
# copied into production. So each evaluation gets fresh values here instead.
#
# It never overwrites an existing file. Replacing TMACH_SECRET_KEY under a
# database that already holds sealed rows makes those rows unreadable; rotate
# with `telemachus-secrets rewrap` instead (docs/ops/secrets-at-rest-runbook.md).
#
# Needs only bash, od and /dev/urandom, so it runs on a box that has Docker and
# nothing else. The values are never printed.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
out=${1:-"$here/../.env"}

for tool in od tr; do
  command -v "$tool" >/dev/null 2>&1 \
    || { echo "compose-env: '$tool' is needed and was not found on PATH" >&2; exit 1; }
done
[ -r /dev/urandom ] || { echo "compose-env: /dev/urandom is not readable" >&2; exit 1; }

if [ -e "$out" ]; then
  echo "compose-env: $out already exists; leaving it alone." >&2
  echo "  Delete it only if no database was started with it: a new" >&2
  echo "  TMACH_SECRET_KEY cannot open rows sealed under the old one." >&2
  exit 1
fi

# n random bytes as lowercase hex, on one line
rand_hex() { od -An -tx1 -N"$1" /dev/urandom | tr -d ' \n'; }

key=$(rand_hex 32)
secret=$(rand_hex 32)
bootstrap=$(rand_hex 24)
if [ ${#key} -ne 64 ] || [ ${#secret} -ne 64 ] || [ ${#bootstrap} -ne 48 ]; then
  echo "compose-env: reading /dev/urandom gave short output; nothing written" >&2
  exit 1
fi

# Created owner-only, and with noclobber, so two runs at once cannot both write
# and a file that appeared since the check above is still not replaced.
umask 077
if ! ( set -o noclobber
       printf '%s\n' \
         "# Written by scripts/compose-env.sh. Secrets: keep out of git (it is ignored)." \
         "TMACH_SECRET_KEY=$key" \
         "TMACH_SECRET=$secret" \
         "TMACH_BOOTSTRAP_SECRET=$bootstrap" > "$out" ); then
  echo "compose-env: could not create $out" >&2
  exit 1
fi

echo "compose-env: wrote $out (mode 600)."
echo "  Next: docker compose up"
echo "  Bootstrap header: . $out, then -H \"X-Telemachus-Bootstrap: \$TMACH_BOOTSTRAP_SECRET\""
