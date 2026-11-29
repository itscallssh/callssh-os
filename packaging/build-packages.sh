#!/usr/bin/env bash
# Build the simurvan packages into OUT_DIR with makepkg. Runs on Arch Linux
# (or an Arch container) as root: makepkg itself runs as the unprivileged
# user `builder`, created if missing.
#
#   packaging/build-packages.sh OUT_DIR [--bin PREBUILT_SIMURVAN] [--channel C]
#
# --channel picks whose snapshot date simurvan-snapshot carries
# (packaging/snapshot.conf; default: repo.conf's REPO_CHANNEL).

set -Eeuo pipefail
shopt -s inherit_errexit

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly ROOT
OUT=${1:?OUT_DIR}
shift
BIN=''
CHANNEL=''
while (($#)); do
    case $1 in
        --bin) BIN=$(realpath -- "$2"); shift ;;
        --channel) CHANNEL=$2; shift ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done
die() { printf 'build-packages: %s\n' "$*" >&2; exit 1; }

((EUID == 0)) || die "run as root (makepkg runs as the user builder)"
command -v makepkg >/dev/null || die "makepkg not found (pacman/base-devel)"
id builder >/dev/null 2>&1 || useradd -m builder
mkdir -p -- "$OUT"
OUT=$(realpath -- "$OUT")

# makepkg writes next to the PKGBUILD and reads the checkout through git:
# work on a copy owned by builder.
work=$(mktemp -d)
cp -a -- "$ROOT/." "$work/src"
chown -R builder: "$work"
git config --system --add safe.directory '*' 2>/dev/null || true
env_bin=()
[[ -z $CHANNEL ]] || env_bin+=(SIMURVAN_CHANNEL="$CHANNEL")
if [[ -n $BIN ]]; then
    install -m755 -o builder -- "$BIN" "$work/simurvan"
    env_bin+=(SIMURVAN_BIN="$work/simurvan")
fi
# shellcheck disable=SC2016  # $1 is expanded by the inner bash
for pkg in simurvan simurvan-keyring simurvan-snapshot; do
    runuser -u builder -- env "${env_bin[@]}" PKGDEST="$work/out" \
        bash -c 'cd "$1/src/packaging/$2" && makepkg --noconfirm --nodeps --cleanbuild' _ "$work" "$pkg"
done
cp -- "$work"/out/*.pkg.tar.* "$OUT/"
rm -rf -- "$work"
ls -1 "$OUT"
