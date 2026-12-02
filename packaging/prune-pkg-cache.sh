#!/usr/bin/env bash
# Keep only the newest version of each package in a pacman package cache
# (and its signature), so a cache kept between CI runs does not grow with
# every snapshot. Versions are compared with pacman's own vercmp.
#
#   prune-pkg-cache.sh DIR
set -euo pipefail

dir=${1:?usage: prune-pkg-cache.sh DIR}
[[ -d $dir ]] || exit 0

# name-version-release-arch.pkg.tar.(zst|xz): the name is everything before
# the last three dash-separated fields.
declare -A best
declare -A file
shopt -s nullglob
for p in "$dir"/*.pkg.tar.zst "$dir"/*.pkg.tar.xz; do
    base=${p##*/}
    stem=${base%.pkg.tar.*}
    arch=${stem##*-}
    rest=${stem%-*}
    rel=${rest##*-}
    rest=${rest%-*}
    ver=${rest##*-}
    name=${rest%-*}
    key="$name/$arch"
    if [[ -z ${best[$key]:-} ]] || (($(vercmp "$ver-$rel" "${best[$key]}") > 0)); then
        if [[ -n ${file[$key]:-} ]]; then
            rm -f -- "${file[$key]}" "${file[$key]}.sig"
        fi
        best[$key]="$ver-$rel"
        file[$key]=$p
    else
        rm -f -- "$p" "$p.sig"
    fi
done
# Signatures whose package is gone.
for s in "$dir"/*.sig; do
    [[ -e ${s%.sig} ]] || rm -f -- "$s"
done
printf 'package cache: %s packages, %s\n' "${#file[@]}" "$(du -sh "$dir" | cut -f1)"
