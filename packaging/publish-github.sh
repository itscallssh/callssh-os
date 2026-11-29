#!/usr/bin/env bash
# Publish packages to a channel of the simurvan repository: a GitHub release
# of $REPO_GITHUB (packaging/repo.conf) whose tag is the channel name.
#
#   GH_TOKEN=... KEY_FPR=... packaging/publish-github.sh CHANNEL PACKAGE...
#
# The current database is downloaded and checked against its signature,
# the packages are signed and added (packaging/make-repo.sh), then uploaded:
# packages first, the database last, so the published database never names
# a package that is not there yet. Package files the database no longer
# names are deleted afterwards. GH_TOKEN needs Contents: write on
# $REPO_GITHUB and nothing else.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
die() { printf 'publish: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

CHANNEL=${1:?CHANNEL}
shift
[[ $CHANNEL =~ ^(testing|stable)$ ]] || die "unknown channel: $CHANNEL"
[[ -n ${GH_TOKEN:-} ]] || die "GH_TOKEN is not set"
API=https://api.github.com/repos/$REPO_GITHUB
UPLOADS=https://uploads.github.com/repos/$REPO_GITHUB

gh_api() { # gh_api METHOD URL [curl args...]
    local m=$1 u=$2
    shift 2
    curl -fsS -X "$m" -H "Authorization: Bearer $GH_TOKEN" \
        -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28" "$@" "$u"
}

release=$(gh_api GET "$API/releases/tags/$CHANNEL" 2>/dev/null || true)
if [[ -z $release ]]; then
    say "creating the $CHANNEL release"
    release=$(gh_api POST "$API/releases" -d "$(jq -n --arg t "$CHANNEL" \
        '{tag_name: $t, name: ("simurvan " + $t), body: "pacman repository channel. Do not edit by hand: CI publishes here."}')")
fi
rid=$(jq -r .id <<<"$release")
[[ $rid =~ ^[0-9]+$ ]] || die "no release id for $CHANNEL"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
repo=$work/repo
mkdir -p -- "$repo"
# The current database, if the channel has one.
for n in db files; do
    for s in "" .sig; do
        url=$REPO_URL/$CHANNEL/$REPO_NAME.$n$s
        if curl -fsSL -o "$repo/$REPO_NAME.$n.tar.gz$s" "$url" 2>/dev/null; then :; else rm -f -- "$repo/$REPO_NAME.$n.tar.gz$s"; fi
    done
done
if [[ -f $repo/$REPO_NAME.db.tar.gz ]]; then
    gpg --batch --verify "$repo/$REPO_NAME.db.tar.gz.sig" "$repo/$REPO_NAME.db.tar.gz" 2>/dev/null ||
        die "the published $CHANNEL database does not match its signature; refusing to build on it"
fi

"$HERE/make-repo.sh" "$repo" "$@" >/dev/null

asset_id() { jq -r --arg n "$1" '.[] | select(.name == $n) | .id' <<<"$assets"; }
assets=$(gh_api GET "$API/releases/$rid/assets?per_page=100")
upload() { # upload FILE NAME
    local id
    id=$(asset_id "$2")
    [[ -n $id ]] && gh_api DELETE "$API/releases/assets/$id" >/dev/null
    gh_api POST "$UPLOADS/releases/$rid/assets?name=$2" \
        -H "Content-Type: application/octet-stream" --data-binary "@$1" >/dev/null
    say "uploaded $2"
}

for p in "$@"; do
    b=$(basename -- "$p")
    upload "$repo/$b" "$b"
    upload "$repo/$b.sig" "$b.sig"
done
for n in db files; do
    upload "$repo/$REPO_NAME.$n.tar.gz" "$REPO_NAME.$n"
    upload "$repo/$REPO_NAME.$n.tar.gz.sig" "$REPO_NAME.$n.sig"
done

# Remove package files the database no longer names.
keep=$(tar -xzOf "$repo/$REPO_NAME.db.tar.gz" --wildcards '*/desc' | awk '/^%FILENAME%$/ { getline; print; print $0 ".sig" }')
assets=$(gh_api GET "$API/releases/$rid/assets?per_page=100")
while IFS=$'\t' read -r id name; do
    [[ $name == "$REPO_NAME".db* || $name == "$REPO_NAME".files* ]] && continue
    grep -qxF -- "$name" <<<"$keep" && continue
    gh_api DELETE "$API/releases/assets/$id" >/dev/null
    say "removed $name (no longer in the database)"
done < <(jq -r '.[] | [.id, .name] | @tsv' <<<"$assets")
say "$CHANNEL: $(tr '\n' ' ' <<<"$keep")"
