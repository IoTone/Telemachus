#!/usr/bin/env bash
# scripts/release/verify.sh — check a release signed by sign.sh.
#
#   bash scripts/release/verify.sh <release-dir> [public-key.pem]
#
# The key defaults to keys/release-mldsa87.pub.pem in this repository. Take it
# from a copy you obtained independently of the release you are checking:
# a key shipped beside the files it verifies proves nothing.
#
# Exit 0 only when the signature verifies AND every file listed in SHA512SUMS
# is present with the listed digest. Needs openssl 3.5 or later.
set -euo pipefail

die() { echo "release-verify: $*" >&2; exit 1; }

[ $# -ge 1 ] || die "usage: verify.sh <release-dir> [public-key.pem]"
DIR=$1
PUB=${2:-"$(cd "$(dirname "$0")/../.." && pwd)/keys/release-mldsa87.pub.pem"}

command -v openssl >/dev/null || die "openssl is not on PATH"
openssl list -signature-algorithms 2>/dev/null | grep -q "ML-DSA-87" \
  || die "this openssl ($(openssl version 2>/dev/null)) has no ML-DSA-87; OpenSSL 3.5 or later is needed"
[ -f "$PUB" ] || die "no public key at $PUB"
[ -f "$DIR/SHA512SUMS" ] || die "$DIR has no SHA512SUMS"
[ -f "$DIR/SHA512SUMS.mldsa87.sig" ] || die "$DIR has no SHA512SUMS.mldsa87.sig"

openssl pkeyutl -verify -rawin -pubin -inkey "$PUB" \
  -in "$DIR/SHA512SUMS" -sigfile "$DIR/SHA512SUMS.mldsa87.sig" >/dev/null 2>&1 \
  || die "the signature on SHA512SUMS does NOT verify against $PUB"

bad=0
while IFS= read -r line; do
  want=${line%%  *}; f=${line#*  }
  case "$f" in */*|..*|"") echo "  refused: unsafe file name in SHA512SUMS: $f" >&2; bad=1; continue ;; esac
  if [ ! -f "$DIR/$f" ]; then echo "  missing: $f" >&2; bad=1; continue; fi
  got=$(openssl dgst -sha512 -r "$DIR/$f" | cut -d' ' -f1)
  if [ "$got" = "$want" ]; then echo "  ok       $f"; else echo "  CHANGED  $f" >&2; bad=1; fi
done < "$DIR/SHA512SUMS"

[ $bad -eq 0 ] || die "one or more files do not match the signed SHA512SUMS"
echo "release-verify: signature VERIFIED (ML-DSA-87) and every file matches"
