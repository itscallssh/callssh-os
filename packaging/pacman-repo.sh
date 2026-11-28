#!/usr/bin/env bash
# Keep the callssh repository (packaging/repo.conf) in a pacman.conf, in
# front of Arch's repositories, so pacman takes callssh's packages from it.
#
#   bash packaging/pacman-repo.sh [--channel C] PACMAN_CONF   add or update it
#   bash packaging/pacman-repo.sh [--channel C] --print       print the block only
#
# The section lives between "# BEGIN callssh repository" and "# END callssh
# repository" lines and is rewritten whenever it differs from repo.conf
# (another channel, a new mirror), so a promotion to stable or a new host
# reaches systems already installed. The machine's own choices live in
# /etc/callssh/repo.conf (same keys, e.g. REPO_CHANNEL=stable or a local
# REPO_URL) and win over the packaged ones. An older unmarked [callssh] section is
# replaced by the marked one. Nothing outside the block changes, and an
# up-to-date file is not written at all. Used by the ISO installer and
# install.sh. The repository and its database must be signed by the key the
# callssh-keyring package makes pacman trust: install that package first.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
LOCAL_CONF=${CALLSSH_REPO_LOCAL_CONF:-/etc/callssh/repo.conf}
if [[ -f $LOCAL_CONF ]]; then
    # shellcheck source=/dev/null
    source "$LOCAL_CONF"
fi
die() { printf 'pacman-repo: %s\n' "$*" >&2; exit 1; }

[[ $REPO_NAME =~ ^[a-z0-9_-]+$ ]] || die "bad REPO_NAME in repo.conf: $REPO_NAME"
CHANNEL=$REPO_CHANNEL
if [[ ${1:-} == --channel ]]; then
    CHANNEL=${2:-}
    shift 2 || die "--channel needs a value"
fi
[[ $CHANNEL =~ ^[a-z0-9_-]+$ ]] || die "bad channel: $CHANNEL"
for u in "$REPO_URL" ${REPO_MIRRORS:-}; do
    [[ $u == https://* || $u == file:///* ]] || die "repository URL is not https:// (or file:///): $u"
done

BEGIN_MARK="# BEGIN callssh repository (written by callssh; edits inside are replaced)"
END_MARK="# END callssh repository"
section() {
    printf '%s\n' "$BEGIN_MARK"
    printf '[%s]\n' "$REPO_NAME"
    printf 'SigLevel = Required DatabaseRequired\n'
    local u
    # pacman tries the servers in order: the main host, then each mirror.
    for u in "$REPO_URL" ${REPO_MIRRORS:-}; do
        printf 'Server = %s/%s\n' "$u" "$CHANNEL"
    done
    printf '%s\n\n' "$END_MARK"
}

case ${1:-} in
    --print) section; exit 0 ;;
    '' | -*) die "usage: bash pacman-repo.sh [--channel C] PACMAN_CONF | --print" ;;
esac
CONF=$1
[[ -f $CONF ]] || die "$CONF does not exist"
grep -qE '^[[:space:]]*\[core\][[:space:]]*$' -- "$CONF" || die "$CONF has no [core] section"

# Write next to the file and rename over it: a cut-off run never leaves a
# half-written pacman.conf. Mode and owner are kept.
tmp=$(mktemp -- "$CONF.callssh.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT
block=$(section; printf x)
block=${block%x}
# Drop the old block (marked, or the unmarked section an earlier installer
# wrote, with its two comment lines), then put the current one before the
# first repository section (testing repositories, when enabled, come before
# [core]).
awk -v block="$block" -v name="$REPO_NAME" '
    function is_header(l) { return l ~ /^[[:space:]]*\[[^]]+\][[:space:]]*$/ }
    index($0, "# BEGIN callssh repository") == 1 { inblock = 1; next }
    inblock { if (index($0, "# END callssh repository") == 1) { inblock = 0; skipblank = 1 } ; next }
    $0 ~ ("^[[:space:]]*\\[" name "\\][[:space:]]*$") { inold = 1; next }
    inold && !is_header($0) { next }
    inold { inold = 0 }
    index($0, "# callssh OS packages, signed (key: callssh-keyring). Added by the callssh") == 1 { next }
    index($0, "# installer, in front of the Arch repositories so its packages win.") == 1 { next }
    skipblank && /^[[:space:]]*$/ { skipblank = 0; next }
    { skipblank = 0 }
    !done && is_header($0) && $0 !~ /^[[:space:]]*\[options\]/ { printf "%s", block; done = 1 }
    { print }
' "$CONF" >"$tmp"
if cmp -s -- "$tmp" "$CONF"; then
    rm -f -- "$tmp"
    trap - EXIT
    printf 'pacman-repo: %s already has [%s] (%s); unchanged\n' "$CONF" "$REPO_NAME" "$CHANNEL"
    exit 0
fi
grep -qxF "[$REPO_NAME]" -- "$tmp" || die "could not place [$REPO_NAME] in $CONF"
chmod --reference="$CONF" -- "$tmp"
chown --reference="$CONF" -- "$tmp" 2>/dev/null || true
sync -- "$tmp" 2>/dev/null || true
mv -f -- "$tmp" "$CONF"
trap - EXIT
printf 'pacman-repo: [%s] (%s) set in %s\n' "$REPO_NAME" "$CHANNEL" "$CONF"
