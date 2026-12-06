#!/usr/bin/env bash
# scripts/sbom-nix.sh — a CycloneDX SBOM of TMach's Nix runtime closure.
#
#   nix shell nixpkgs#sbomnix nixpkgs#git --command bash scripts/sbom-nix.sh [out.cdx.json] [flake-attr]
#
# Defaults: out = dist/telemachus-<version>-<system>.cdx.json,
#           attr = .#telemachus
#
# WHY. The repository's own SBOM (what a source scanner sees) lists a handful of
# components and no package URLs, because TMach's dependencies are not in a
# lockfile a scanner reads: they are Racket, OpenSSL, pandoc, tectonic, poppler,
# qpdf, pdfcpu and the rest of the Nix closure, which are what parse untrusted
# documents. `sbomnix` reads that closure and writes CycloneDX with the CPEs
# nixpkgs records, which grype, Cyberscope and other scanners can match.
#
# The image's own /share/telemachus/sbom.json is a flat inventory made inside
# the sandboxed build; it cannot carry CPEs, because sbomnix needs to evaluate
# nixpkgs metadata, which a sandbox does not allow. This script is the
# release-time complement, not a replacement.
#
# The closure differs by system: run it on Linux (red5buntu) for what the
# container image and a Linux install run, on macOS for a Mac install.
#
# Needs: nix, sbomnix, git. Builds the package if it is not built yet, which
# runs the unit suite inside the build.
set -euo pipefail

die() { echo "sbom-nix: $*" >&2; exit 1; }

command -v nix >/dev/null || die "nix is not on PATH"
command -v sbomnix >/dev/null || die "sbomnix is not on PATH (nix shell nixpkgs#sbomnix)"
command -v git >/dev/null || die "git is not on PATH"

ROOT=$(git -C "$(dirname "$0")" rev-parse --show-toplevel) || die "not inside the repository"
cd "$ROOT"

VERSION=$(cat refimpl/racketmaximus/VERSION)
SYSTEM=$(nix eval --impure --raw --expr builtins.currentSystem)
OUT=${1:-"dist/telemachus-$VERSION-$SYSTEM.cdx.json"}
ATTR=${2:-".#telemachus"}

mkdir -p "$(dirname "$OUT")"
echo "sbom-nix: building $ATTR (runs the unit suite if it is not built yet)" >&2
STORE_PATH=$(nix build "$ATTR" --no-link --print-out-paths) || die "nix build $ATTR failed"

# sbomnix writes its CSV beside the CycloneDX file unless told otherwise; both
# go to a temporary directory and only the CycloneDX file is moved into place,
# so a failure never leaves a half-written SBOM under the final name.
TMP=$(mktemp -d "${TMPDIR:-/tmp}/sbom-nix.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
# Given a FLAKE reference, not the store path: with a store path sbomnix skips
# the nixpkgs metadata, which is where the CPEs come from, and the SBOM is then
# names and versions only, which few scanners can match. `.#x` becomes a
# reference to this checkout.
case "$ATTR" in
  .#*) FLAKEREF="$ROOT#${ATTR#.#}" ;;
  *)   FLAKEREF="$ATTR" ;;
esac
( cd "$TMP" && sbomnix "$FLAKEREF" --cdx "$TMP/out.cdx.json" --csv "$TMP/out.csv" \
    --spdx "$TMP/out.spdx.json" >&2 ) \
  || die "sbomnix failed on $FLAKEREF"
[ -s "$TMP/out.cdx.json" ] || die "sbomnix wrote no CycloneDX file"
mv "$TMP/out.cdx.json" "$OUT"

COUNT=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1])).get("components",[])))' "$OUT" 2>/dev/null || echo "?")
echo "sbom-nix: wrote $OUT ($COUNT components) for $STORE_PATH"
