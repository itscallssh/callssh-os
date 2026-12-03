#!/usr/bin/env bash
# Run a CI step's command again only when it failed on a known network flake
# (ADR 0037): a mirror's 404 for a file its database lists (out of sync,
# geo.mirror.pkgbuild.com and fastly.mirror.pkgbuild.com), a timeout or a
# refused or reset connection (archive.archlinux.org), a name that did not
# resolve. Anything else fails at once with the command's own status, and
# so does a failure that also names a bad signature or a corrupted package:
# trust is never retried.
#
#   tests/ci/net-retry.sh [--attempts N] [--delay SECONDS] -- COMMAND...
#
# N is 1 to 5 (default 3), SECONDS 0 to 120 (default 20). Every retry is a
# GitHub Actions warning naming the line that made it a flake.
set -uo pipefail

attempts=3 delay=20
while (($#)); do
    case $1 in
        --attempts) attempts=${2:-}; shift 2 ;;
        --delay) delay=${2:-}; shift 2 ;;
        --) shift; break ;;
        *) break ;;
    esac
done
die() { printf 'net-retry: %s\n' "$*" >&2; exit 2; }
[[ $attempts =~ ^[1-5]$ ]] || die "--attempts is 1 to 5, not '$attempts'"
if ! [[ $delay =~ ^[0-9]+$ ]] || ((delay > 120)); then die "--delay is 0 to 120 seconds, not '$delay'"; fi
(($#)) || die "no command"

# A flake: what a download says when the network, not the code, failed.
FLAKE='failed retrieving file .* (The requested URL returned error: (404|408|429|50[0-4])|Operation timed out|Operation too slow|Connection timed out|Connection reset|Could not resolve host|Failed to connect|Resolving timed out|Recv failure|SSL connect error)|curl: \((6|7|28|35|52|56)\)|Temporary failure (in name resolution|resolving)|Could not connect to|Connection timed out'
# Never a flake, whatever else the output says.
TRUST='invalid or corrupted package|signature from .* is (invalid|unknown trust|marginal trust)|PGP signature|key .* could not be (looked up|imported)|checksum|BAD signature'

log=$(mktemp)
trap 'rm -f -- "$log"' EXIT
for ((i = 1; ; i++)); do
    "$@" 2>&1 | tee "$log"
    status=${PIPESTATUS[0]}
    ((status == 0)) && exit 0
    if grep -qiE -- "$TRUST" "$log"; then
        printf 'net-retry: %s failed (exit %s) on a signature or integrity error: not retried\n' "$1" "$status" >&2
        exit "$status"
    fi
    flake=$(grep -iE -- "$FLAKE" "$log" | head -n1)
    if [[ -z $flake ]]; then
        printf 'net-retry: %s failed (exit %s), not on a known network flake: not retried\n' "$1" "$status" >&2
        exit "$status"
    fi
    if ((i >= attempts)); then
        printf '::error::net-retry: %s failed %s times on network errors; last: %s\n' "$1" "$i" "$flake"
        exit "$status"
    fi
    printf '::warning::net-retry: %s, attempt %s of %s, failed on a network error (%s); again in %s s\n' \
        "$1" "$i" "$attempts" "$flake" "$delay"
    sleep "$delay"
done
