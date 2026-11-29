#!/usr/bin/env bash
# Keep the simurvan repository (packaging/repo.conf) in a pacman.conf, in
# front of Arch's repositories, so pacman takes simurvan's packages from it.
#
#   bash packaging/pacman-repo.sh [--channel C] PACMAN_CONF   add or update it
#   bash packaging/pacman-repo.sh [--channel C] --print       print the block only
#
# The section lives between "# BEGIN simurvan repository" and "# END simurvan
# repository" lines and is rewritten whenever it differs from repo.conf
# (another channel, a new mirror), so a promotion to stable or a new host
# reaches systems already installed. The machine's own choices live in
# /etc/simurvan/repo.conf (same keys, e.g. REPO_CHANNEL=stable or a local
# REPO_URL) and win over the packaged ones. A hand-written [simurvan] section is
# replaced by the marked one. Nothing outside the block changes, and an
# up-to-date file is not written at all. Used by the ISO installer and
# install.sh.
#
# Arch's own repositories ([core], [extra], [multilib]) are pointed at the
# dated snapshot (ADR 0012): their Include lines become
# "Include = /etc/pacman.d/simurvan-archive", the file the simurvan-snapshot
# package owns, but only while that file exists and names a server. Without
# it they are pointed back at /etc/pacman.d/mirrorlist, so pacman always has
# somewhere to go. Mixing the archive with live mirrors in one repository is
# never done (the Arch Linux Archive warns against it). The repository and its database must be signed by the key the
# simurvan-keyring package makes pacman trust: install that package first.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
LOCAL_CONF=${SIMURVAN_REPO_LOCAL_CONF:-/etc/simurvan/repo.conf}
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

BEGIN_MARK="# BEGIN simurvan repository (written by simurvan; edits inside are replaced)"
END_MARK="# END simurvan repository"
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

# The archive list as pacman.conf names it, and where it is on this disk
# (the config may belong to a system mounted elsewhere, as in the installer).
ARCHIVE_PATH=/etc/pacman.d/simurvan-archive
root=''
case $CONF in */etc/pacman.conf) root=${CONF%/etc/pacman.conf} ;; esac
ARCHIVE_FILE=${SIMURVAN_ARCHIVE_FILE:-$root$ARCHIVE_PATH}
use_archive=0
if [[ -f $ARCHIVE_FILE ]] && grep -qE '^[[:space:]]*Server[[:space:]]*=' -- "$ARCHIVE_FILE"; then
    use_archive=1
fi

# Write next to the file and rename over it: a cut-off run never leaves a
# half-written pacman.conf. Mode and owner are kept.
tmp=$(mktemp -- "$CONF.simurvan.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT
block=$(section; printf x)
block=${block%x}
# Drop the old block (marked, or a hand-written [simurvan] section), then put the current one before the
# first repository section (testing repositories, when enabled, come before
# [core]).
awk -v block="$block" -v name="$REPO_NAME" -v archive="$ARCHIVE_PATH" -v use_archive="$use_archive" '
    function is_header(l) { return l ~ /^[[:space:]]*\[[^]]+\][[:space:]]*$/ }
    is_header($0) { sec = $0; gsub(/[][[:space:]]/, "", sec) }
    (sec == "core" || sec == "extra" || sec == "multilib") && /^[[:space:]]*Include[[:space:]]*=/ {
        if (use_archive == 1) { $0 = "Include = " archive }
        else if (index($0, archive) > 0) { $0 = "Include = /etc/pacman.d/mirrorlist" }
    }
    index($0, "# BEGIN simurvan repository") == 1 { inblock = 1; next }
    inblock { if (index($0, "# END simurvan repository") == 1) { inblock = 0; skipblank = 1 } ; next }
    $0 ~ ("^[[:space:]]*\\[" name "\\][[:space:]]*$") { inold = 1; next }
    inold && !is_header($0) { next }
    inold { inold = 0 }
    skipblank && /^[[:space:]]*$/ { skipblank = 0; next }
    { skipblank = 0 }
    !done && is_header($0) && $0 !~ /^[[:space:]]*\[options\]/ { printf "%s", block; done = 1 }
    { print }
' "$CONF" >"$tmp"
if cmp -s -- "$tmp" "$CONF"; then
    rm -f -- "$tmp"
    trap - EXIT
    printf 'pacman-repo: %s already up to date ([%s] %s, Arch from %s); unchanged\n' "$CONF" "$REPO_NAME" "$CHANNEL" "$([[ $use_archive == 1 ]] && echo "the dated snapshot" || echo "the mirrorlist")"
    exit 0
fi
grep -qxF "[$REPO_NAME]" -- "$tmp" || die "could not place [$REPO_NAME] in $CONF"
chmod --reference="$CONF" -- "$tmp"
chown --reference="$CONF" -- "$tmp" 2>/dev/null || true
sync -- "$tmp" 2>/dev/null || true
mv -f -- "$tmp" "$CONF"
trap - EXIT
printf 'pacman-repo: [%s] (%s) set in %s; Arch from %s\n' "$REPO_NAME" "$CHANNEL" "$CONF" "$([[ $use_archive == 1 ]] && echo "the dated snapshot" || echo "the mirrorlist")"
