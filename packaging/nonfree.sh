#!/usr/bin/env bash
# [simurvan-nonfree] (ADR 0043): what the Packages workflow builds for it,
# and the check that what it built may be published.
#
#   packaging/nonfree.sh plan CHANNEL     build=true|false (GITHUB_OUTPUT form)
#   packaging/nonfree.sh verify PACKAGE...
#
# plan: the recipes of NONFREE_PACKAGES (packaging/repo.conf) are built for
# the snapshot's linux (nvidia-580xx's _linux); a recipe pinned to another
# linux than the snapshot's is refused here, before minutes of building
# (packaging/move-snapshot.sh moves _linux with the snapshot, so this only
# fails on a hand edit). Then build=false when CHANNEL-nonfree already
# serves every one at its recipe's version, build=true otherwise.
#
# verify: the packages are exactly NONFREE_PACKAGES, one each, and a set:
# every one at its recipe's version, the kernel modules depend on exactly
# the snapshot's linux (linux=VERSION) and on their own user space at its
# version. Anything else fails, loudly, and nothing may be published: a set
# built for another kernel would hold every update of the machines that
# have it (pacman refuses to move linux away from linux=VERSION), and a
# half set would not install at all.
#
# The snapshot's linux is `pacman -Si linux` (the workflow's container reads
# the snapshot, packaging/use-snapshot.sh), or NONFREE_LINUX. The published
# database is read from NONFREE_REPO_URL (default REPO_URL); both are for
# tests (tests/nonfree_test.sh).

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
die() { printf 'nonfree: %s\n' "$*" >&2; exit 1; }
say() { printf 'nonfree: %s\n' "$*" >&2; }

read -r -a NONFREE <<<"${NONFREE_PACKAGES:-}"
((${#NONFREE[@]})) || die "NONFREE_PACKAGES is empty in repo.conf"
MODULES=nvidia-580xx

recipe_var() { # recipe_var NAME VAR
    # shellcheck disable=SC2016  # expanded by the inner bash
    bash -c 'source "$1" >/dev/null 2>&1; eval "printf %s \"\${$2}\""' _ "$HERE/$1/PKGBUILD" "$2"
}
recipe_version() { printf '%s-%s' "$(recipe_var "$1" pkgver)" "$(recipe_var "$1" pkgrel)"; }
snapshot_linux() {
    if [[ -n ${NONFREE_LINUX:-} ]]; then
        printf '%s' "$NONFREE_LINUX"
        return 0
    fi
    pacman -Si linux 2>/dev/null | awk -F': *' '/^Version/ { print $2; exit }'
}
# A package file's .PKGINFO, read with bsdtar (Arch) or GNU tar.
pkginfo() {
    if command -v bsdtar >/dev/null; then bsdtar -xOf "$1" .PKGINFO; else tar -xOf "$1" .PKGINFO; fi
}
field() { awk -v k="$1" -F' = ' '$1 == k { print $2 }'; }

cmd=${1:-}
shift || true
case $cmd in
plan)
    channel=${1:?CHANNEL}
    [[ " ${NONFREE_CHANNELS:-} " == *" $channel "* ]] || die "$NONFREE_NAME is not published for $channel (NONFREE_CHANNELS: ${NONFREE_CHANNELS:-none})"
    linux=$(snapshot_linux)
    [[ -n $linux ]] || die "cannot tell the snapshot's linux (pacman -Si linux)"
    pin=$(recipe_var "$MODULES" _linux)
    [[ $pin == "$linux" ]] ||
        die "packaging/$MODULES is pinned to linux $pin, but the snapshot's linux is $linux: nothing is built nor published (move it with packaging/move-snapshot.sh; ADR 0043)"
    work=$(mktemp -d)
    trap 'rm -rf -- "$work"' EXIT
    url=${NONFREE_REPO_URL:-$REPO_URL}/$channel$NONFREE_SUFFIX/$NONFREE_NAME.db
    published=''
    if curl -fsSL --retry 3 -o "$work/db" "$url" 2>/dev/null; then
        published=$(tar -xzOf "$work/db" --wildcards '*/desc' | awk '/^%FILENAME%$/ { getline; print }')
    else
        say "$channel$NONFREE_SUFFIX has no database yet ($url)"
    fi
    build=false
    for p in "${NONFREE[@]}"; do
        f=$p-$(recipe_version "$p")-x86_64.pkg.tar.zst
        if grep -qxF -- "$f" <<<"$published"; then
            say "$f is published; not rebuilt"
        else
            say "$f is not published: building the set"
            build=true
        fi
    done
    printf 'build=%s\n' "$build"
    ;;
verify)
    (($#)) || die "no packages given"
    linux=$(snapshot_linux)
    [[ -n $linux ]] || die "cannot tell the snapshot's linux (pacman -Si linux)"
    declare -A seen=()
    utils_ver=''
    mod_deps=''
    for f in "$@"; do
        [[ -f $f && $f == *.pkg.tar.* && $f != *.sig ]] || die "not a package: $f"
        info=$(pkginfo "$f") || die "$f: no .PKGINFO"
        name=$(field pkgname <<<"$info")
        ver=$(field pkgver <<<"$info")
        [[ " ${NONFREE[*]} " == *" $name "* ]] || die "$name is not one of NONFREE_PACKAGES ($NONFREE_PACKAGES): it does not belong in $NONFREE_NAME"
        [[ -z ${seen[$name]:-} ]] || die "$name is given twice"
        seen[$name]=$ver
        want=$(recipe_version "$name")
        [[ $ver == "$want" ]] || die "$name is $ver, but its recipe builds $want"
        field license <<<"$info" | grep -q '^LicenseRef-' || die "$name: its license is not LicenseRef-*: is it free software, for [simurvan]?"
        if [[ $name == "$MODULES-utils" ]]; then utils_ver=${ver%-*}; fi
        if [[ $name == "$MODULES" ]]; then mod_deps=$(field depend <<<"$info"); fi
    done
    for p in "${NONFREE[@]}"; do
        [[ -n ${seen[$p]:-} ]] || die "$p is missing: a set is published whole or not at all"
    done
    ldeps=$(grep '^linux[<>=]' <<<"$mod_deps" || true)
    [[ $ldeps == "linux=$linux" ]] ||
        die "$MODULES depends on ${ldeps:-no exact linux}, but the snapshot's linux is $linux: refusing to publish a set built for another kernel"
    grep -qx "$MODULES-utils=$utils_ver" <<<"$mod_deps" ||
        die "$MODULES does not depend on $MODULES-utils=$utils_ver, the user space given with it"
    printf 'nonfree: a set for linux %s: %s\n' "$linux" "$(for p in "${NONFREE[@]}"; do printf '%s %s ' "$p" "${seen[$p]}"; done)"
    ;;
*) die "usage: nonfree.sh plan CHANNEL | verify PACKAGE..." ;;
esac
