#!/usr/bin/env bash
# The key of what goes into the ISO built from HEAD (ISO E2E, job "ISO
# inputs"): prints key=<tree>-<main>-<compression>, where <tree> hashes the
# path, mode and blob of every file committed in HEAD but tests/ and
# .github/ (they run the ISO, nothing in them goes into it), and <main> is
# the main commit HEAD is built on (git merge-base with origin/main, or
# main when there is no origin): the ISO's simurvan counts commits and must
# not look older than the one main published.
#
#   tests/ci/iso-inputs.sh fast|release
set -euo pipefail
compression=${1:?fast or release}
[[ $compression == fast || $compression == release ]] || { echo "iso-inputs: fast or release, not '$compression'" >&2; exit 2; }
main=origin/main
git rev-parse -q --verify "$main" >/dev/null || main=main
tree=$(git ls-tree -r --full-tree HEAD | grep -vP '\t(tests|\.github)/' | sha256sum | cut -c1-16)
base=$(git merge-base HEAD "$main" | cut -c1-12)
printf 'key=%s-%s-%s\n' "$tree" "$base" "$compression"
