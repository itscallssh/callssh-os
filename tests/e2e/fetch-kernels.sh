#!/usr/bin/env bash
# Arch's linux package for the ISO end-to-end test's real kernel update
# (iso-guest.sh, boots 8 to 12): the release in the pinned snapshot
# (packaging/snapshot.conf), checked against the snapshot's core database,
# and the release before it, with their signatures. The guest checks those
# with Arch's keyring; nothing here is trusted on its own.
#
#   tests/e2e/fetch-kernels.sh OUT_DIR [CACHE_DIR]
#
# Writes OUT_DIR/kernels.env: OLD_PKG OLD_VER OLD_REL NEW_PKG NEW_VER NEW_REL.
#
# CACHE_DIR (the ISO E2E install job's actions/cache, keyed by
# packaging/snapshot.conf and this script) keeps the packages and their
# signatures between runs, with a SHA256SUMS of what was downloaded. A
# cache saves only the big downloads, never a check: the snapshot's core.db
# and the archive's list are always downloaded, the release is checked
# against core.db whether it came from the cache or the network, and every
# cached file is checked against SHA256SUMS before it is used. A cached
# file that fails either check is dropped and downloaded again.
set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
OUT=${1:?out dir}
CACHE=${2:-}
mkdir -p -- "$OUT"
[[ -z $CACHE ]] || mkdir -p -- "$CACHE"
# shellcheck source=../packaging/snapshot.conf
source "$HERE/../../packaging/snapshot.conf"
read -ra mirrors <<<"$ARCHIVE_MIRRORS"
hosts=("$ARCHIVE_URL" "${mirrors[@]}")

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
get() { # get PATH FILE: from the archive, then its mirrors
    local h
    for h in "${hosts[@]}"; do
        curl -fsSL --retry 4 --retry-delay 5 --connect-timeout 20 --speed-time 60 --speed-limit 10000 \
            -o "$2.part" "${h%/repos}/$1" && mv -- "$2.part" "$2" && return 0
        say "  $h did not give $1"
    done
    rm -f -- "$2.part"
    return 1
}
# The cache (CACHE_DIR). cached NAME: NAME into OUT from the cache, only
# when its sha256 is the one SHA256SUMS recorded; a damaged one is dropped.
cached() {
    local want
    [[ -n $CACHE && -f $CACHE/$1 && -f $CACHE/SHA256SUMS ]] || return 1
    want=$(awk -v n="$1" '$2 == n { print $1; exit }' "$CACHE/SHA256SUMS")
    if [[ -z $want || $(sha256sum "$CACHE/$1" | cut -d' ' -f1) != "$want" ]]; then
        say "  the cached $1 does not match its SHA256SUMS: dropped"
        uncache "$1"
        return 1
    fi
    cp -- "$CACHE/$1" "$OUT/$1"
}
# remember NAME: OUT's NAME into the cache, with its sha256.
remember() {
    [[ -n $CACHE ]] || return 0
    cp -- "$OUT/$1" "$CACHE/$1.part" && mv -- "$CACHE/$1.part" "$CACHE/$1"
    uncache_sum "$1"
    printf '%s  %s\n' "$(sha256sum "$CACHE/$1" | cut -d' ' -f1)" "$1" >>"$CACHE/SHA256SUMS"
}
uncache_sum() {
    [[ -f $CACHE/SHA256SUMS ]] || return 0
    awk -v n="$1" '$2 != n' "$CACHE/SHA256SUMS" >"$CACHE/SHA256SUMS.part"
    mv -- "$CACHE/SHA256SUMS.part" "$CACHE/SHA256SUMS"
}
uncache() { [[ -n $CACHE ]] || return 0; rm -f -- "$CACHE/$1"; uncache_sum "$1"; }
# fetch DIR NAME: NAME into OUT, from the cache or from DIR on the hosts.
# FROM says which. Nothing goes into the cache here: the caller does,
# once NAME has passed its check.
FROM=''
fetch() {
    if cached "$2"; then
        FROM=cache
        say "  $2 from the cache"
        return 0
    fi
    FROM=network
    get "$1/$2" "$OUT/$2"
}
# pkgver-pkgrel to the kernel's release: 7.3.6.arch1-1 -> 7.3.6-arch1-1
release() { sed -E 's/^([0-9.]+)\.(arch[0-9]+)-([0-9]+)$/\1-\2-\3/' <<<"$1"; }

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
get "repos/$SNAPSHOT/core/os/x86_64/core.db" "$tmp/core.db" || die "no core.db for $SNAPSHOT"
if command -v bsdtar >/dev/null; then
    desc=$(bsdtar -xOf "$tmp/core.db" --include='linux-[0-9]*/desc' 2>/dev/null) || true
else
    desc=$(tar -xzOf "$tmp/core.db" --wildcards 'linux-[0-9]*/desc' 2>/dev/null) || true
fi
[[ -n ${desc:-} ]] || die "core.db has no linux"
field() { awk -v f="%$1%" '$0 == f { getline; print; exit }' <<<"$desc"; }
NEW_VER=$(field VERSION) NEW_PKG=$(field FILENAME) sum=$(field SHA256SUM)
[[ -n $NEW_VER && -n $NEW_PKG && -n $sum ]] || die "cannot read linux from core.db"
say "snapshot $SNAPSHOT: linux $NEW_VER"
matches_db() { [[ $(sha256sum "$OUT/$NEW_PKG" | cut -d' ' -f1) == "$sum" ]]; }
repo=repos/$SNAPSHOT/core/os/x86_64
fetch "$repo" "$NEW_PKG" || die "cannot download $NEW_PKG"
# Checked against the snapshot's database on both paths. A cached copy
# that fails is dropped and downloaded again, and checked again.
if ! matches_db && [[ $FROM == cache ]]; then
    say "  the cached $NEW_PKG does not match the snapshot's database: downloading it"
    uncache "$NEW_PKG"
    fetch "$repo" "$NEW_PKG" || die "cannot download $NEW_PKG"
fi
matches_db || die "$NEW_PKG does not match the snapshot's database"
say "  $NEW_PKG matches the snapshot's database ($FROM)"
[[ $FROM == cache ]] || remember "$NEW_PKG"
fetch "$repo" "$NEW_PKG.sig" || die "cannot download $NEW_PKG.sig"
[[ $FROM == cache ]] || remember "$NEW_PKG.sig"

# The release before it: the newest linux in the archive with a lower
# pkgver (another kernel release, not only another pkgrel).
get "packages/l/linux/" "$tmp/index.html" || die "cannot list the archive's linux packages"
new_pkgver=${NEW_VER%-*}
OLD_VER=$(grep -oE 'linux-[0-9][0-9.]*\.arch[0-9]+-[0-9]+-x86_64\.pkg\.tar\.zst"' "$tmp/index.html" |
    sed -E 's/^linux-//; s/-x86_64\.pkg\.tar\.zst"$//' | sort -uV |
    awk -v n="$new_pkgver" -F- '{ v = $1 } v != n { print }' |
    { cat; echo "$NEW_VER"; } | sort -V | awk -v n="$NEW_VER" '$0 == n { print prev; exit } { prev = $0 }')
[[ -n $OLD_VER ]] || die "no linux release before $NEW_VER in the archive"
[[ ${OLD_VER%-*} != "$new_pkgver" ]] || die "the release before $NEW_VER is the same kernel ($OLD_VER)"
OLD_PKG=linux-$OLD_VER-x86_64.pkg.tar.zst
say "the release before it: linux $OLD_VER"
for f in "$OLD_PKG" "$OLD_PKG.sig"; do
    fetch packages/l/linux "$f" || die "cannot download $f"
    [[ $FROM == cache ]] || remember "$f"
done

cat >"$OUT/kernels.env" <<ENV
OLD_PKG=$OLD_PKG
OLD_VER=$OLD_VER
OLD_REL=$(release "$OLD_VER")
NEW_PKG=$NEW_PKG
NEW_VER=$NEW_VER
NEW_REL=$(release "$NEW_VER")
ENV
cat "$OUT/kernels.env"
