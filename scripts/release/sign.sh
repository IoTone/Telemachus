#!/usr/bin/env bash
# scripts/release/sign.sh — sign a TMach release with ML-DSA-87 (REL-SIGN-1…6).
#
#   bash scripts/release/sign.sh <tag> <private-key.pem> <out-dir> [extra-file ...]
#
# Writes to <out-dir>:
#   telemachus-<version>.tar.gz      `git archive` of the tag
#   <each extra file>                copied as given (an image tarball, say)
#   SHA512SUMS                       one line per file
#   SHA512SUMS.mldsa87.sig           ML-DSA-87 over SHA512SUMS, pure, empty context
#
# NSA PP-26-4956 action 4 asks for software to be signed with CNSA 2.0
# algorithms; that is ML-DSA-87 (FIPS 204) over SHA-512 sums. A tag signed
# with GPG or SSH would be classical, so the signature is a separate file a
# downstream checks with nothing but the openssl command line.
#
# Needs: git, openssl 3.5 or later. Refuses rather than guessing:
#   - a tag that does not exist, or a lightweight (unannotated) one;
#   - a key that is not ML-DSA-87;
#   - a key whose public half differs from the committed
#     keys/release-mldsa87.pub.pem, when that file exists — signing with the
#     wrong key produces a release nobody can verify.
# The private key is read by openssl and never copied, echoed or logged.
set -euo pipefail

die() { echo "release-sign: $*" >&2; exit 1; }

[ $# -ge 3 ] || die "usage: sign.sh <tag> <private-key.pem> <out-dir> [extra-file ...]"
TAG=$1; KEY=$2; OUT=$3; shift 3

command -v git >/dev/null || die "git is not on PATH"
command -v openssl >/dev/null || die "openssl is not on PATH"
openssl list -signature-algorithms 2>/dev/null | grep -q "ML-DSA-87" \
  || die "this openssl ($(openssl version 2>/dev/null)) has no ML-DSA-87; OpenSSL 3.5 or later is needed"
ROOT=$(git -C "$(dirname "$0")" rev-parse --show-toplevel) || die "not inside the repository"

[ -f "$KEY" ] || die "no such key file: $KEY"
[ "$(git -C "$ROOT" cat-file -t "refs/tags/$TAG" 2>/dev/null)" = "tag" ] \
  || die "$TAG is not an annotated tag in $ROOT"
openssl pkey -in "$KEY" -noout -text 2>/dev/null | head -1 | grep -q "ML-DSA-87" \
  || die "$KEY is not an ML-DSA-87 private key (openssl genpkey -algorithm ML-DSA-87)"

# RELEASE_PUBKEY overrides the committed key (the smoke test signs with a throwaway one).
PUB_COMMITTED=${RELEASE_PUBKEY:-"$ROOT/keys/release-mldsa87.pub.pem"}
if [ -f "$PUB_COMMITTED" ]; then
  # Derived first and checked on its own, so a key openssl cannot read is
  # reported as that, not as "does not match".
  KEY_PUB=$(openssl pkey -in "$KEY" -pubout) || die "openssl could not read the public half of $KEY"
  if [ "$KEY_PUB" != "$(cat "$PUB_COMMITTED")" ]; then
    die "$KEY does not match $PUB_COMMITTED; refusing to sign with another key"
  fi
fi

for f in "$@"; do [ -f "$f" ] || die "no such file: $f"; done

mkdir -p "$OUT"
[ -z "$(ls -A "$OUT")" ] || die "$OUT is not empty; give a fresh directory"

VER=${TAG#v}
ARCHIVE="telemachus-$VER.tar.gz"
git -C "$ROOT" archive --format=tar.gz --prefix="telemachus-$VER/" -o "$OUT/$ARCHIVE" "$TAG"
for f in "$@"; do cp "$f" "$OUT/"; done

# Write to temporary names and rename at the end, so a failure part-way never
# leaves a SHA512SUMS without its signature, or a signature over other sums.
(
  cd "$OUT"
  : > SHA512SUMS.tmp
  for f in *; do
    case "$f" in SHA512SUMS*) continue ;; esac
    printf '%s  %s\n' "$(openssl dgst -sha512 -r "$f" | cut -d' ' -f1)" "$f" >> SHA512SUMS.tmp
  done
  openssl pkeyutl -sign -rawin -inkey "$KEY" -in SHA512SUMS.tmp -out SHA512SUMS.mldsa87.sig.tmp \
    || { rm -f SHA512SUMS.tmp SHA512SUMS.mldsa87.sig.tmp; exit 1; }
  mv SHA512SUMS.tmp SHA512SUMS
  mv SHA512SUMS.mldsa87.sig.tmp SHA512SUMS.mldsa87.sig
) || die "signing failed; nothing usable was left in $OUT"

echo "signed $TAG into $OUT:"
sed 's/^/  /' "$OUT/SHA512SUMS"
echo "  SHA512SUMS.mldsa87.sig"
echo "verify with: bash scripts/release/verify.sh $OUT"
