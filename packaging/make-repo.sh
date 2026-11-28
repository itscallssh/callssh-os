#!/usr/bin/env bash
# Sign packages and add them to a signed pacman repository database.
#
#   KEY_FPR=<fingerprint> packaging/make-repo.sh REPO_DIR PACKAGE...
#
# REPO_DIR may already hold the database (it is updated, older versions of
# the same packages are dropped from it). Every package gets a detached
# signature (.sig) and the database and files lists are signed too, so a
# client with `SigLevel = Required` rejects anything changed on the way.
# The secret key must be in the gpg keyring already.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
die() { printf 'make-repo: %s\n' "$*" >&2; exit 1; }

REPO=${1:?REPO_DIR}
shift
(($#)) || die "no packages given"
[[ -n ${KEY_FPR:-} ]] || die "KEY_FPR is not set"
gpg --batch --list-secret-keys "$KEY_FPR" >/dev/null 2>&1 || die "no secret key $KEY_FPR in the keyring"
mkdir -p -- "$REPO"

added=()
for p in "$@"; do
    [[ -f $p && $p == *.pkg.tar.* && $p != *.sig ]] || die "not a package: $p"
    cp -- "$p" "$REPO/"
    f="$REPO/$(basename -- "$p")"
    rm -f -- "$f.sig"
    gpg --batch --yes --local-user "$KEY_FPR" --detach-sign --no-armor --output "$f.sig" "$f"
    gpg --batch --verify "$f.sig" "$f" 2>/dev/null || die "signature check failed for $f"
    added+=("$f")
done
db="$REPO/$REPO_NAME.db.tar.gz"
GPGKEY=$KEY_FPR repo-add --sign --key "$KEY_FPR" --verify --remove "$db" "${added[@]}"
for n in db files; do
    [[ -f $REPO/$REPO_NAME.$n.tar.gz.sig ]] || die "$REPO_NAME.$n is not signed"
done
ls -1 "$REPO"
