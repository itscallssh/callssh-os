#!/usr/bin/env bash
# Arch's linux package for the ISO end-to-end test's real kernel update
# (iso-guest.sh, boots 8 to 12): the release in the pinned snapshot
# (packaging/snapshot.conf), checked against the snapshot's core database,
# and the release before it, with their signatures. The guest checks those
# with Arch's keyring; nothing here is trusted on its own.
#
#   tests/e2e/fetch-kernels.sh OUT_DIR
#
# Writes OUT_DIR/kernels.env: OLD_PKG OLD_VER OLD_REL NEW_PKG NEW_VER NEW_REL.
set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
OUT=${1:?out dir}
mkdir -p -- "$OUT"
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
get "repos/$SNAPSHOT/core/os/x86_64/$NEW_PKG" "$OUT/$NEW_PKG" || die "cannot download $NEW_PKG"
get "repos/$SNAPSHOT/core/os/x86_64/$NEW_PKG.sig" "$OUT/$NEW_PKG.sig" || die "cannot download $NEW_PKG.sig"
[[ $(sha256sum "$OUT/$NEW_PKG" | cut -d' ' -f1) == "$sum" ]] || die "$NEW_PKG does not match the snapshot's database"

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
get "packages/l/linux/$OLD_PKG" "$OUT/$OLD_PKG" || die "cannot download $OLD_PKG"
get "packages/l/linux/$OLD_PKG.sig" "$OUT/$OLD_PKG.sig" || die "cannot download $OLD_PKG.sig"

cat >"$OUT/kernels.env" <<ENV
OLD_PKG=$OLD_PKG
OLD_VER=$OLD_VER
OLD_REL=$(release "$OLD_VER")
NEW_PKG=$NEW_PKG
NEW_VER=$NEW_VER
NEW_REL=$(release "$NEW_VER")
ENV
cat "$OUT/kernels.env"
