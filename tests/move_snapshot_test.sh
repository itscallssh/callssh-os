#!/usr/bin/env bash
# packaging/move-snapshot.sh on a copy of packaging/, against a file://
# archive with made-up databases. No root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    fi
}
fails() { ! "$@"; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
# day DAY QT [LIMINE]: an archive day whose extra.db carries qt6-base QT
# and limine LIMINE (12.11.1-1 by default; "none" for a day without it).
day() {
    local d=$work/archive/$1 t=$work/t lim=${3:-12.11.1-1}
    for r in core extra; do
        rm -rf "$t" && mkdir -p "$t/$r-pkg-1-1" "$d/$r/os/x86_64"
        [[ $r == extra ]] && mkdir -p "$t/qt6-base-$2"
        [[ $r == extra && $lim != none ]] && mkdir -p "$t/limine-$lim"
        tar -czf "$d/$r/os/x86_64/$r.db" -C "$t" .
    done
}
fresh() {
    rm -rf "$work/p" && mkdir -p "$work/p"
    cp -a "$ROOT/packaging/." "$work/p/"
    sed -i 's|^SNAPSHOT=.*|SNAPSHOT=2026/11/28|' "$work/p/snapshot.conf"
    sed -i -e 's|^pkgver=.*|pkgver=2026.11.28|' -e 's|^pkgrel=.*|pkgrel=2|' "$work/p/simurvan-snapshot/PKGBUILD"
    sed -i 's|^pkgrel=.*|pkgrel=1.2|' "$work/p/quickshell/PKGBUILD"
}
move() { MOVE_TODAY=20261130 MOVE_ARCHIVE_URL=file://$work/archive bash "$work/p/move-snapshot.sh" "$@"; }
day 2026/11/28 6.12.1-1
day 2026/11/29 6.12.1-1
day 2026/11/30 6.12.2-1 12.12.0-1
day 2026/11/26 6.12.1-1 none
day 2026/11/20 6.12.1-1

fresh
check "moves to a newer day in the archive" move 2026/11/29
check "snapshot.conf has the day" grep -qx 'SNAPSHOT=2026/11/29' "$work/p/snapshot.conf"
check "snapshot.conf has the day's limine" grep -qx 'LIMINE=12.11.1-1' "$work/p/snapshot.conf"
check "simurvan-snapshot is the day, pkgrel 1" bash -c "grep -qx 'pkgver=2026.11.29' '$work/p/simurvan-snapshot/PKGBUILD' && grep -qx 'pkgrel=1' '$work/p/simurvan-snapshot/PKGBUILD'"
check "same Qt: quickshell unchanged" grep -qx 'pkgrel=1.2' "$work/p/quickshell/PKGBUILD"
check "the rest of snapshot.conf is untouched" bash -c "diff <(grep -Ev '^(SNAPSHOT|LIMINE)=' '$ROOT/packaging/snapshot.conf') <(grep -Ev '^(SNAPSHOT|LIMINE)=' '$work/p/snapshot.conf')"

fresh
check "a day with another Qt" move 2026/11/30
check "raises quickshell's pkgrel" grep -qx 'pkgrel=1.3' "$work/p/quickshell/PKGBUILD"
check "a day with another limine writes it" grep -qx 'LIMINE=12.12.0-1' "$work/p/snapshot.conf"

fresh
check "the same day is refused" fails move 2026/11/28
check "an older day is refused" fails move 2026/11/27
check "a day not in the archive is refused" fails move 2026/11/25
check "a future day is refused" fails move 2999/01/01
check "not a day" fails move 2026-11-29
check "nothing was written by the refusals" grep -qx 'SNAPSHOT=2026/11/28' "$work/p/snapshot.conf"

fresh
sed -i 's|^SNAPSHOT=.*|SNAPSHOT=2026/11/20|' "$work/p/snapshot.conf"
check "a day without limine is refused" fails move 2026/11/26
check "nothing was written for it" grep -qx 'SNAPSHOT=2026/11/20' "$work/p/snapshot.conf"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
