#!/usr/bin/env bash
# Lay out everything the simurvan package installs under DESTDIR. The one
# definition of where simurvan's files live: used by the package
# (packaging/simurvan/PKGBUILD) and by the VM tests that build a system by
# hand.
#
#   packaging/stage.sh DESTDIR SIMURVAN_BINARY
#
# The binary must run on this machine: it renders the theme files. The
# system part under /usr/share/simurvan is sealed with MANIFEST.sha256, so
# `simurvan doctor` notices any change to it.

set -Eeuo pipefail
shopt -s inherit_errexit

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly ROOT
DEST=${1:?DESTDIR}
BIN=${2:?simurvan binary}

die() { printf 'stage: %s\n' "$*" >&2; exit 1; }
[[ -x $BIN ]] || die "$BIN is not executable"

install -Dm755 -- "$BIN" "$DEST/usr/bin/simurvan"
# System files: modes are set here, never taken from the checkout.
(cd "$ROOT/system" && find . -type f -print0) | while IFS= read -r -d '' f; do
    f=${f#./}
    case $f in
        usr/lib/simurvan/*) mode=755 ;;
        *) mode=644 ;;
    esac
    install -Dm"$mode" -- "$ROOT/system/$f" "$DEST/$f"
done

# The repository section of pacman.conf, kept current by the package's
# install script (a promoted channel or a new mirror reaches installed
# systems with the next update).
install -Dm755 -- "$ROOT/packaging/pacman-repo.sh" "$DEST/usr/lib/simurvan/pacman-repo.sh"
# Downloads a transaction's packages before it runs (ADR 0019); `simurvan
# update` calls it before its snapshot.
install -Dm755 -- "$ROOT/packaging/pacman-fetch.sh" "$DEST/usr/lib/simurvan/pacman-fetch"
install -Dm644 -- "$ROOT/packaging/repo.conf" "$DEST/usr/lib/simurvan/repo.conf"

share=$DEST/usr/share/simurvan
cp -r -- "$ROOT/shell" "$share/shell"
install -d -- "$share/themes"
for t in chini lajvard; do
    "$BIN" theme render quickshell --theme "$t" --output "$share/themes/$t.json"
done
install -Dm644 -- "$ROOT/docs/KEYBINDINGS.md" "$DEST/usr/share/doc/simurvan/KEYBINDINGS.md"
install -Dm644 -- "$ROOT/LICENSE" "$DEST/usr/share/licenses/simurvan/LICENSE"

find "$share" -type d -exec chmod 755 {} +
find "$share" -type f -exec chmod 644 {} +
# The manifest is built outside $share: inside, find would list it.
tmp=$(mktemp)
(cd "$share" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) >"$tmp"
grep -q 'MANIFEST' -- "$tmp" && die "the manifest lists itself"
install -m644 -- "$tmp" "$share/MANIFEST.sha256"
rm -f -- "$tmp"
