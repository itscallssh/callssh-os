#!/usr/bin/env bash
# Lay out everything the callssh package installs under DESTDIR. The one
# definition of where callssh's files live: used by the package
# (packaging/callssh/PKGBUILD) and by the VM tests that build a system by
# hand.
#
#   packaging/stage.sh DESTDIR CALLSSH_BINARY
#
# The binary must run on this machine: it renders the theme files. The
# system part under /usr/share/callssh is sealed with MANIFEST.sha256, so
# `callssh doctor` notices any change to it.

set -Eeuo pipefail
shopt -s inherit_errexit

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly ROOT
DEST=${1:?DESTDIR}
BIN=${2:?callssh binary}

die() { printf 'stage: %s\n' "$*" >&2; exit 1; }
[[ -x $BIN ]] || die "$BIN is not executable"

install -Dm755 -- "$BIN" "$DEST/usr/bin/callssh"
# System files: modes are set here, never taken from the checkout.
(cd "$ROOT/system" && find . -type f -print0) | while IFS= read -r -d '' f; do
    f=${f#./}
    case $f in
        usr/lib/callssh/*) mode=755 ;;
        *) mode=644 ;;
    esac
    install -Dm"$mode" -- "$ROOT/system/$f" "$DEST/$f"
done

# The repository section of pacman.conf, kept current by the package's
# install script (a promoted channel or a new mirror reaches installed
# systems with the next update).
install -Dm755 -- "$ROOT/packaging/pacman-repo.sh" "$DEST/usr/lib/callssh/pacman-repo.sh"
install -Dm644 -- "$ROOT/packaging/repo.conf" "$DEST/usr/lib/callssh/repo.conf"

share=$DEST/usr/share/callssh
cp -r -- "$ROOT/shell" "$share/shell"
install -d -- "$share/themes"
for t in chini lajvard; do
    "$BIN" theme render quickshell --theme "$t" --output "$share/themes/$t.json"
done
install -Dm644 -- "$ROOT/docs/KEYBINDINGS.md" "$DEST/usr/share/doc/callssh/KEYBINDINGS.md"
install -Dm644 -- "$ROOT/LICENSE" "$DEST/usr/share/licenses/callssh/LICENSE"

find "$share" -type d -exec chmod 755 {} +
find "$share" -type f -exec chmod 644 {} +
# The manifest is built outside $share: inside, find would list it.
tmp=$(mktemp)
(cd "$share" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) >"$tmp"
grep -q 'MANIFEST' -- "$tmp" && die "the manifest lists itself"
install -m644 -- "$tmp" "$share/MANIFEST.sha256"
rm -f -- "$tmp"
