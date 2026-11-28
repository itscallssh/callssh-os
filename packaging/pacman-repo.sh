#!/usr/bin/env bash
# Add the callssh repository (packaging/repo.conf) to a pacman.conf, in
# front of Arch's repositories, so pacman takes callssh's packages from it.
#
#   bash packaging/pacman-repo.sh PACMAN_CONF   add it (as root for /etc)
#   bash packaging/pacman-repo.sh --print       print the section only
#
# The repository and its database must be signed by the key that the
# callssh-keyring package makes pacman trust: install that package first.
# A pacman.conf that already has a [callssh] section is left as it is, so
# running this twice changes nothing. Used by the ISO installer and
# install.sh.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
die() { printf 'pacman-repo: %s\n' "$*" >&2; exit 1; }

[[ $REPO_NAME =~ ^[a-z0-9_-]+$ ]] || die "bad REPO_NAME in repo.conf: $REPO_NAME"
[[ $REPO_CHANNEL =~ ^[a-z0-9_-]+$ ]] || die "bad REPO_CHANNEL in repo.conf: $REPO_CHANNEL"
[[ $REPO_URL == https://* ]] || die "REPO_URL in repo.conf is not https: $REPO_URL"

section() {
    printf '# callssh OS packages, signed (key: callssh-keyring). Added by the callssh\n'
    printf '# installer, in front of the Arch repositories so its packages win.\n'
    printf '[%s]\n' "$REPO_NAME"
    printf 'SigLevel = Required DatabaseRequired\n'
    printf 'Server = %s/%s\n\n' "$REPO_URL" "$REPO_CHANNEL"
}

case ${1:-} in
    --print) section; exit 0 ;;
    '' | -*) die "usage: bash pacman-repo.sh PACMAN_CONF | --print" ;;
esac
CONF=$1
[[ -f $CONF ]] || die "$CONF does not exist"

if grep -qE "^[[:space:]]*\[$REPO_NAME\][[:space:]]*$" -- "$CONF"; then
    printf 'pacman-repo: %s already has [%s]; left unchanged\n' "$CONF" "$REPO_NAME"
    exit 0
fi
grep -qE '^[[:space:]]*\[core\][[:space:]]*$' -- "$CONF" || die "$CONF has no [core] section"

# Write next to the file and rename over it: a cut-off run never leaves a
# half-written pacman.conf. Mode and owner are kept.
tmp=$(mktemp -- "$CONF.callssh.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT
block=$(section; printf x)
block=${block%x}
# Before the first repository section (testing repositories, when enabled,
# come before [core]).
awk -v block="$block" '
    !done && /^[[:space:]]*\[[^]]+\][[:space:]]*$/ && !/^[[:space:]]*\[options\]/ { printf "%s", block; done = 1 }
    { print }
' "$CONF" >"$tmp"
chmod --reference="$CONF" -- "$tmp"
chown --reference="$CONF" -- "$tmp" 2>/dev/null || true
sync -- "$tmp" 2>/dev/null || true
mv -f -- "$tmp" "$CONF"
trap - EXIT
printf 'pacman-repo: added [%s] (%s) to %s\n' "$REPO_NAME" "$REPO_CHANNEL" "$CONF"
