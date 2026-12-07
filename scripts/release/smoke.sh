#!/usr/bin/env bash
# scripts/release/smoke.sh — sign and verify a real tag with a throwaway key.
#
#   nix shell nixpkgs#openssl nixpkgs#git --command bash scripts/release/smoke.sh [tag]
#
# Needs openssl 3.5 or later and a working git. Inside `nix develop` on macOS,
# `git` resolves to Apple's stub and fails, hence `nix shell`. Leaves nothing
# behind.
set -uo pipefail
cd "$(dirname "$0")/../.."
# Deliberately no `set -e`: every case below runs and is reported, and the
# verdict is the last line. The SETUP steps each stop the script on failure.
command -v openssl >/dev/null || { echo "smoke: openssl is not on PATH"; exit 1; }
command -v git >/dev/null || { echo "smoke: git is not on PATH"; exit 1; }
openssl list -signature-algorithms 2>/dev/null | grep -q "ML-DSA-87" \
  || { echo "smoke: this openssl ($(openssl version)) has no ML-DSA-87; OpenSSL 3.5 or later is needed"; exit 1; }
TAG=${1:-$(git tag -l 'v*' --sort=-v:refname | head -1)}
T=$(mktemp -d "${TMPDIR:-/tmp}/tmach-release-smoke.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

for k in k other; do
  openssl genpkey -algorithm ML-DSA-87 -out "$T/$k.pem" \
    && openssl pkey -in "$T/$k.pem" -pubout -out "$T/$k.pub" \
    || { echo "smoke: could not make the throwaway key $k"; exit 1; }
done
echo "extra artifact" > "$T/extra.txt"

# The refusals below only mean something once signing and verifying WORK:
# against a broken setup every one of them would "pass". So stop here if not.
[ -n "$TAG" ] || { echo "smoke: no v* tag to sign"; exit 1; }
RELEASE_PUBKEY="$T/k.pub" bash scripts/release/sign.sh "$TAG" "$T/k.pem" "$T/rel" "$T/extra.txt" >/dev/null \
  || { echo "smoke: signing $TAG failed, so nothing below would mean anything"; exit 1; }
ok "signs $TAG"
bash scripts/release/verify.sh "$T/rel" "$T/k.pub" >/dev/null 2>&1 \
  || { echo "smoke: the fresh release does not verify, so nothing below would mean anything"; exit 1; }
ok "verifies with the right key"
bash scripts/release/verify.sh "$T/rel" "$T/other.pub" >/dev/null 2>&1 && bad "a different key is refused" || ok "a different key is refused"

cp -R "$T/rel" "$T/t1"; echo "tampered" >> "$T/t1/extra.txt"
bash scripts/release/verify.sh "$T/t1" "$T/k.pub" >/dev/null 2>&1 && bad "a changed file is refused" || ok "a changed file is refused"

# one byte appended: unlike a substitution, it cannot be a no-op
cp -R "$T/rel" "$T/t2"; printf 'x' >> "$T/t2/SHA512SUMS"
bash scripts/release/verify.sh "$T/t2" "$T/k.pub" >/dev/null 2>&1 && bad "an edited SHA512SUMS is refused" || ok "an edited SHA512SUMS is refused"

RELEASE_PUBKEY="$T/k.pub" bash scripts/release/sign.sh "$TAG" "$T/other.pem" "$T/r2" >/dev/null 2>&1 \
  && bad "signing with a key other than the published one is refused" || ok "signing with a key other than the published one is refused"
bash scripts/release/sign.sh "no-such-tag-$$" "$T/k.pem" "$T/r3" >/dev/null 2>&1 \
  && bad "an unknown tag is refused" || ok "an unknown tag is refused"

[ $fail -eq 0 ] && echo "release-smoke: PASS" || { echo "release-smoke: FAIL"; exit 1; }
