#!/usr/bin/env bash
# Build the simurvan packages into OUT_DIR with makepkg. Runs on Arch Linux
# (or an Arch container) as root: makepkg itself runs as the unprivileged
# user `builder`, created if missing.
#
#   packaging/build-packages.sh OUT_DIR [--bin PREBUILT_SIMURVAN] [--quickshell]
#                                       [--only PACKAGE]...
#
# --only builds just the named packages (simurvan, simurvan-keyring,
# simurvan-snapshot, quickshell): installer/install.sh needs only the
# keyring to trust the repository, with no Rust build.
#
# --quickshell also builds Simurvan's Quickshell (ADR 0015) against the Qt
# installed here: run it on a system that follows the Arch snapshot
# (packaging/use-snapshot.sh), or it links whatever Qt this machine has.

set -Eeuo pipefail
shopt -s inherit_errexit

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly ROOT
OUT=${1:?OUT_DIR}
shift
BIN=''
QUICKSHELL=0
ONLY=()
while (($#)); do
    case $1 in
        --bin) BIN=$(realpath -- "$2"); shift ;;
        --quickshell) QUICKSHELL=1 ;;
        --only)
            [[ ${2:-} =~ ^(simurvan|simurvan-keyring|simurvan-snapshot|quickshell)$ ]] ||
                { echo "--only: not a package here: ${2:-}" >&2; exit 2; }
            ONLY+=("$2")
            shift ;;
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
if [[ -n $BIN ]]; then
    install -m755 -o builder -- "$BIN" "$work/simurvan"
    env_bin+=(SIMURVAN_BIN="$work/simurvan")
fi
pkgs=(simurvan simurvan-keyring simurvan-snapshot)
if ((${#ONLY[@]})); then
    pkgs=("${ONLY[@]}")
    for p in "${ONLY[@]}"; do
        if [[ $p == quickshell ]]; then QUICKSHELL=1; fi
    done
    pkgs=("${pkgs[@]/quickshell/}")
    mapfile -t pkgs < <(printf '%s\n' "${pkgs[@]}" | grep -v '^$')
fi
if ((QUICKSHELL)); then
    # makepkg runs with --nodeps as builder: install what it needs first.
    # shellcheck disable=SC2016
    mapfile -t qdeps < <(bash -c 'source "$1"; printf "%s\n" "${depends[@]}" "${makedepends[@]}"' _ "$ROOT/packaging/quickshell/PKGBUILD" | grep -v '\.so$' | sed 's/[<>=].*//')
    pacman -S --needed --noconfirm "${qdeps[@]}" >/dev/null || die "cannot install Quickshell's build dependencies"
    pkgs+=(quickshell)
fi
# shellcheck disable=SC2016  # $1 is expanded by the inner bash
for pkg in "${pkgs[@]}"; do
    runuser -u builder -- env "${env_bin[@]}" PKGDEST="$work/out" \
        bash -c 'cd "$1/src/packaging/$2" && makepkg --noconfirm --nodeps --cleanbuild' _ "$work" "$pkg"
done
cp -- "$work"/out/*.pkg.tar.* "$OUT/"
rm -rf -- "$work"
ls -1 "$OUT"
