#!/usr/bin/env bash
# Make this Arch machine (a CI container, a build host) follow Simurvan's
# Arch snapshot (ADR 0012): its mirrorlist becomes the snapshot's server
# list, and every package moves to that day's version, down or up
# (pacman -Syyuu, its downloads through packaging/pacman-fetch.sh). Builds made here then link exactly what installed
# Simurvan systems run, which Simurvan's Quickshell needs (ADR 0015).
#
#   packaging/use-snapshot.sh            as root; changes this machine
set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=snapshot.conf
source "$HERE/snapshot.conf"
die() { printf 'use-snapshot: %s\n' "$*" >&2; exit 1; }
((EUID == 0)) || die "run as root"
[[ $SNAPSHOT =~ ^[0-9]{4}/[0-9]{2}/[0-9]{2}$ ]] || die "no valid SNAPSHOT in snapshot.conf"

{
    printf '# Simurvan snapshot %s (packaging/use-snapshot.sh)\n' "$SNAPSHOT"
    for u in $PACKAGE_CACHES; do
        # shellcheck disable=SC2016  # pacman's variables
        printf 'CacheServer = %s/$repo/os/$arch\n' "$u"
    done
    for u in "$ARCHIVE_URL" $ARCHIVE_MIRRORS; do
        # shellcheck disable=SC2016
        printf 'Server = %s/%s/$repo/os/$arch\n' "$u" "$SNAPSHOT"
    done
} >/etc/pacman.d/mirrorlist
# Download first (ADR 0019): a live mirror that has a package but not its
# signature fails pacman's download outright; pacman-fetch then takes it
# from the archive. The transaction itself then reads the cache.
for _ in 1 2 3; do
    pacman -Syy --noconfirm && bash "$HERE/pacman-fetch.sh" -uu && pacman -Suu --noconfirm && exit 0
    sleep 10
done
die "moving this machine to the snapshot failed"
