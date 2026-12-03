#!/usr/bin/env bash
# Move the Arch snapshot to a new day (ADR 0012, docs/RELEASING.md): the
# x86_64 part, which needs no root. The aarch64 lock for the same day is
# written after it by `packaging/aarch64-snapshot.sh lock` (pacman, root):
# .github/workflows/move-snapshot.yml runs both.
#
#   packaging/move-snapshot.sh [YYYY/MM/DD]     (default: yesterday, UTC)
#
# - the day only moves forward (ADR 0013) and must be in the archive (its
#   core and extra databases answer);
# - SNAPSHOT in packaging/snapshot.conf, and pkgver (the day with dots)
#   with pkgrel=1 in packaging/simurvan-snapshot/PKGBUILD;
# - LIMINE in snapshot.conf: the new day's limine package version (the
#   pull request's Limine probe then proves its behaviour, ADR 0021);
# - when the new day's qt6-base differs from the old day's, quickshell's
#   pkgrel goes up by 0.1 (ADR 0015: it is built against one exact Qt).
# - Simurvan's Hyprland (ADR 0038) follows the new day's Arch hyprland: the
#   same pkgver and a new Arch pkgrel (a rebuild, often for a library's new
#   soname) gives pkgrel=<Arch's>.1; another pkgver stops the move, since the
#   patch must be checked against the new source by hand
#   (packaging/hyprland, tests/hyprland_patch_test.sh).
#
# Prints what it changed. ARCHIVE_URL from snapshot.conf, or MOVE_ARCHIVE_URL
# (and MOVE_TODAY, YYYYMMDD) for tests (tests/move_snapshot_test.sh).

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
CONF=$HERE/snapshot.conf
SNAP_PKGBUILD=$HERE/simurvan-snapshot/PKGBUILD
QS_PKGBUILD=$HERE/quickshell/PKGBUILD
HY_PKGBUILD=$HERE/hyprland/PKGBUILD
die() { printf 'move-snapshot: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

# shellcheck source=snapshot.conf
source "$CONF"
ARCHIVE=${MOVE_ARCHIVE_URL:-$ARCHIVE_URL}
old=$SNAPSHOT
new=${1:-$(date -u -d yesterday +%Y/%m/%d)}
if ! [[ $new =~ ^[0-9]{4}/[0-9]{2}/[0-9]{2}$ ]] || ! date -u -d "${new//\//-}" >/dev/null 2>&1; then
    die "not a day: $new (YYYY/MM/DD)"
fi
[[ ${new//\//} > ${old//\//} ]] || die "the day only moves forward: $old is current, $new is not after it"
[[ ${new//\//} -le ${MOVE_TODAY:-$(date -u +%Y%m%d)} ]] || die "$new is in the future"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
for r in core extra; do
    curl -fsSL --retry 3 -o "$work/$r.db" "$ARCHIVE/$new/$r/os/x86_64/$r.db" || die "$new is not in the archive ($r.db)"
done
curl -fsSL --retry 3 -o "$work/old-extra.db" "$ARCHIVE/$old/extra/os/x86_64/extra.db" || die "cannot read the current day's extra.db ($old)"
qt() { tar -tzf "$1" | sed -n 's|^\(\./\)\{0,1\}qt6-base-\([^/]*-[^/-]*\)/$|\2|p' | head -n1; }
lim=$(tar -tzf "$work/extra.db" | sed -n 's|^\(\./\)\{0,1\}limine-\([0-9][^/]*-[^/-]*\)/$|\2|p' | head -n1)
[[ -n $lim ]] || die "limine not found in $new's extra.db"
qt_old=$(qt "$work/old-extra.db")
qt_new=$(qt "$work/extra.db")
[[ -n $qt_old && -n $qt_new ]] || die "qt6-base not found in extra.db"
# Hyprland: decided before anything is written, so a stop leaves no half move.
hy_arch=$(tar -tzf "$work/extra.db" | sed -n 's|^\(\./\)\{0,1\}hyprland-\([0-9][^/]*-[^/-]*\)/$|\2|p' | head -n1)
[[ -n $hy_arch ]] || die "hyprland not found in $new's extra.db"
hy_ver=$(sed -n 's/^pkgver=//p' "$HY_PKGBUILD")
hy_rel=$(sed -n 's/^pkgrel=//p' "$HY_PKGBUILD")
[[ $hy_rel =~ ^([0-9]+)\.([0-9]+)$ ]] || die "hyprland pkgrel is not <Arch's>.<Simurvan's>: $hy_rel"
hy_base=${BASH_REMATCH[1]}
[[ ${hy_arch%-*} == "$hy_ver" ]] ||
    die "$new has Hyprland $hy_arch and Simurvan builds $hy_ver: move packaging/hyprland to it first (source, checksum, the patch checked by tests/hyprland_patch_test.sh; ADR 0038)"
hy_arch_rel=${hy_arch##*-}
[[ $hy_arch_rel =~ ^[0-9]+$ ]] || die "Arch's hyprland pkgrel is not a number: $hy_arch"

sed -i -e "s|^SNAPSHOT=.*|SNAPSHOT=$new|" -e "s|^LIMINE=.*|LIMINE=$lim|" "$CONF"
sed -i -e "s|^pkgver=.*|pkgver=${new//\//.}|" -e "s|^pkgrel=.*|pkgrel=1|" "$SNAP_PKGBUILD"
for want in "$CONF:SNAPSHOT=$new" "$CONF:LIMINE=$lim" "$SNAP_PKGBUILD:pkgver=${new//\//.}" "$SNAP_PKGBUILD:pkgrel=1"; do
    grep -qx -- "${want#*:}" "${want%%:*}" || die "could not write the new day (${want#*:})"
done
say "snapshot: $old -> $new (simurvan-snapshot ${new//\//.}-1)"
if [[ $lim != "${LIMINE:-}" ]]; then
    say "limine: ${LIMINE:-none} -> $lim (the Limine probe must pass on it)"
else
    say "limine: $lim on both days"
fi

if [[ $qt_old != "$qt_new" ]]; then
    rel=$(sed -n 's/^pkgrel=//p' "$QS_PKGBUILD")
    [[ $rel =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "quickshell pkgrel is not a number: $rel"
    next=$(awk -v r="$rel" 'BEGIN { printf "%.1f", r + 0.1 }')
    sed -i "s|^pkgrel=.*|pkgrel=$next|" "$QS_PKGBUILD"
    grep -qx "pkgrel=$next" "$QS_PKGBUILD" || die "could not raise quickshell's pkgrel"
    say "qt6-base: $qt_old -> $qt_new; quickshell pkgrel $rel -> $next"
else
    say "qt6-base: $qt_new on both days; quickshell unchanged"
fi

if [[ $hy_arch_rel != "$hy_base" ]]; then
    sed -i "s|^pkgrel=.*|pkgrel=$hy_arch_rel.1|" "$HY_PKGBUILD"
    grep -qx "pkgrel=$hy_arch_rel.1" "$HY_PKGBUILD" || die "could not follow Arch's hyprland pkgrel"
    say "hyprland: Arch rebuilt it ($hy_ver-$hy_base -> $hy_arch); Simurvan's pkgrel $hy_rel -> $hy_arch_rel.1"
else
    say "hyprland: $hy_arch, as Simurvan's $hy_ver-$hy_rel is built on; unchanged"
fi
