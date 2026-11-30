#!/usr/bin/env bash
# Build the Simurvan installer ISO. Runs on Arch Linux (or an Arch
# container/chroot) as root.
#
#   sudo iso/build.sh                  build out/simurvan-<date>-x86_64.iso
#   sudo iso/build.sh --bin PATH       use a prebuilt x86_64 `simurvan` binary
#   sudo iso/build.sh --out DIR        put the ISO in DIR (default: ./out)
#
# Needs: archiso, base-devel (makepkg), git, and either cargo or --bin.
# Uses ~6 GB in the work dir.

set -Eeuo pipefail
shopt -s inherit_errexit

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly ROOT
BIN='' OUT="$ROOT/out" WORK=${SIMURVAN_ISO_WORK:-/var/tmp/simurvan-iso}
while (($#)); do
    case $1 in
        --bin) BIN=$2; shift ;;
        --out) OUT=$2; shift ;;
        -h | --help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

((EUID == 0)) || die "run as root (mkarchiso needs it)"
command -v mkarchiso >/dev/null || die "install archiso first: pacman -S archiso"
[[ -d /usr/share/archiso/configs/releng ]] || die "archiso releng profile not found"

if [[ -z $BIN ]]; then
    command -v cargo >/dev/null || die "no cargo; install rust or pass --bin"
    say "building simurvan (release)"
    cargo build --release --locked --manifest-path "$ROOT/Cargo.toml" -p simurvan-cli -p simurvan-installer
    BIN="${CARGO_TARGET_DIR:-$ROOT/target}/release/simurvan"
fi
# Simurvan's installer (ADR 0022), built with simurvan.
INSTALLER=${INSTALLER:-$(dirname -- "$BIN")/simurvan-installer}
if [[ ! -x $INSTALLER ]]; then
    command -v cargo >/dev/null || die "no simurvan-installer next to $BIN and no cargo to build it"
    cargo build --release --locked --manifest-path "$ROOT/Cargo.toml" -p simurvan-installer
    INSTALLER="${CARGO_TARGET_DIR:-$ROOT/target}/release/simurvan-installer"
fi
[[ -x $INSTALLER ]] || die "simurvan-installer binary not found at $INSTALLER"
[[ -x $BIN ]] || die "simurvan binary not found at $BIN"
file -b "$BIN" | grep -q 'x86-64' || die "$BIN is not an x86-64 binary"

say "preparing profile in $WORK"
rm -rf -- "$WORK"
mkdir -p -- "$WORK"
P="$WORK/profile"
cp -r /usr/share/archiso/configs/releng "$P"
cp -rT "$ROOT/iso/profile/airootfs" "$P/airootfs"
# systemd 261/262 pulls in systemd-loop@ for a hybrid ISO booted as a CD
# (sector size 2048 against the GPT's 512) and the unit fails, since
# systemd-dissect --attach wants a root partition the ISO does not have:
# a red FAILED on every DVD or VM-CD boot (systemd issue #43605, fixed by
# --relax in v263). archiso mounts the medium itself and never uses that
# loop device, so the live system does without it. Drop this once the
# snapshot has systemd 263. USB sticks (512-byte sectors) never hit it.
mkdir -p "$P/airootfs/etc/systemd/system"
ln -sf /dev/null "$P/airootfs/etc/systemd/system/systemd-loop@.service"
cp "$ROOT/iso/profile/profiledef.sh" "$P/profiledef.sh"
# The live kernel binds its framebuffer console when the DRM driver loads,
# not later (fbcon=nodefer). Arch's kernel defers fbcon's take-over until
# something is drawn; on the live ISO that comes ~9 s later, as the root
# login on tty1 starts, and udev's 90-vconsole.rules reruns
# systemd-vconsole-setup right then: loadkeys meets tty1 mid-hangup and
# fails with EIO, a red FAILED on every boot of a VM or a plain GPU. Bound
# early, the console is set up once, before any getty exists. Every boot
# entry archiso ships (systemd-boot, syslinux, GRUB, PXE) gets it.
mapfile -t boot_cfgs < <(grep -rl --include='*.conf' --include='*.cfg' 'archisobasedir=' \
    "$P/efiboot" "$P/syslinux" "$P/grub" 2>/dev/null)
((${#boot_cfgs[@]})) || die "no archiso boot entries found under $P"
sed -i -E '/archisobasedir=/{/(^|[[:space:]])fbcon=nodefer([[:space:]]|$)/!s/archisobasedir=/fbcon=nodefer archisobasedir=/}' \
    "${boot_cfgs[@]}"
if grep -h 'archisobasedir=' "${boot_cfgs[@]}" | grep -qvE '(^|[[:space:]])fbcon=nodefer[[:space:]]'; then
    die "a boot entry is missing fbcon=nodefer"
fi
install -Dm755 "$INSTALLER" "$P/airootfs/usr/local/bin/simurvan-installer"

S="$P/airootfs/usr/local/share/simurvan"
install -d "$S/packages" "$S/pkgs" "$S/rootfs"
cp "$ROOT/installer/packages/base.txt" "$S/packages/base.txt"
cp -r "$ROOT/installer" "$S/installer"
# The simurvan repository section for the new system's pacman.conf.
install -Dm755 "$ROOT/packaging/pacman-repo.sh" "$S/packaging/pacman-repo.sh"
install -Dm755 "$ROOT/packaging/pacman-fetch.sh" "$S/packaging/pacman-fetch.sh"
install -Dm644 "$ROOT/packaging/repo.conf" "$S/packaging/repo.conf"

# simurvan itself goes into the new system as its package, built here from
# the same binary (packaging/build-packages.sh; files: packaging/stage.sh).
# Simurvan's Quickshell (ADR 0015): the published file when its version is
# in the repository (one set of bytes everywhere, signature checked against
# the repository key), otherwise built here against the snapshot's Qt.
qs_extra=--quickshell
qs_ver=$(bash -c '. "$1"; echo "$pkgver-$pkgrel"' _ "$ROOT/packaging/quickshell/PKGBUILD")
qs_file=quickshell-$qs_ver-x86_64.pkg.tar.zst
# shellcheck source=../packaging/repo.conf disable=SC1091
source "$ROOT/packaging/repo.conf"
mkdir -p "$S/pkgs"
if curl -fsSL -o "$WORK/qs.pkg" "$REPO_URL/$REPO_CHANNEL/$qs_file" &&
    curl -fsSL -o "$WORK/qs.pkg.sig" "$REPO_URL/$REPO_CHANNEL/$qs_file.sig"; then
    gnupg=$(mktemp -d)
    gpg --homedir "$gnupg" --batch --quiet --import "$ROOT/packaging/simurvan-keyring/simurvan.asc" 2>/dev/null
    if gpg --homedir "$gnupg" --batch --verify "$WORK/qs.pkg.sig" "$WORK/qs.pkg" 2>/dev/null; then
        install -m644 "$WORK/qs.pkg" "$S/pkgs/$qs_file"
        qs_extra=
        say "using the published $qs_file"
    else
        die "the published $qs_file does not match its signature"
    fi
    rm -rf -- "$gnupg"
fi

say "building the simurvan packages"
# shellcheck disable=SC2086  # empty or one word
"$ROOT/packaging/build-packages.sh" "$S/pkgs" --bin "$BIN" $qs_extra
compgen -G "$S/pkgs/simurvan-[0-9]*.pkg.tar.*" >/dev/null || die "no simurvan package was built"
compgen -G "$S/pkgs/simurvan-keyring-*.pkg.tar.*" >/dev/null || die "no simurvan-keyring package was built"
compgen -G "$S/pkgs/quickshell-*.pkg.tar.*" >/dev/null || die "no quickshell package was built"

say "fetching Vazirmatn and Libron (OFL-1.1)"
"$ROOT/iso/fetch-fonts.sh" "$S/rootfs/usr/local/share/fonts"

# The installed system's Limine is the snapshot's, and only the version
# snapshot.conf pins (ADR 0021): the one tests/limine/probe.sh proved.
say "checking the snapshot's limine against the pin"
(
    # shellcheck source=../packaging/snapshot.conf disable=SC1091
    source "$ROOT/packaging/snapshot.conf"
    db=$WORK/limine-check-extra.db
    for host in "$ARCHIVE_URL" $ARCHIVE_MIRRORS; do
        curl -fsSL --retry 3 -o "$db" "$host/$SNAPSHOT/extra/os/x86_64/extra.db" && break
        rm -f -- "$db"
    done
    [[ -s $db ]] || die "cannot read extra.db of $SNAPSHOT"
    have=$(tar -tzf "$db" | sed -n 's|^\(\./\)\{0,1\}limine-\([0-9][^/]*-[^/-]*\)/$|\2|p' | head -n1)
    [[ $have == "$LIMINE" ]] || die "$SNAPSHOT has limine ${have:-none}, but snapshot.conf pins $LIMINE"
    say "limine $have, as pinned"
)

# mkarchiso's pacstrap reads this machine's package cache: fill it first
# (ADR 0019), so a live mirror missing one signature falls back to the
# archive instead of failing the build. Same configuration as mkarchiso.
say "downloading the ISO's packages"
mapfile -t iso_pkgs < <(sed -e 's/#.*//' -e 's/[[:space:]]//g' "$P/packages.x86_64" | grep -v '^$')
((${#iso_pkgs[@]})) || die "$P/packages.x86_64 lists no packages"
bash "$ROOT/packaging/pacman-fetch.sh" --config "$P/pacman.conf" "${iso_pkgs[@]}"

say "running mkarchiso (this takes a while)"
mkdir -p -- "$OUT"
mkarchiso -v -w "$WORK/work" -o "$OUT" "$P"

iso=$(find "$OUT" -maxdepth 1 -name 'simurvan-*.iso' -printf '%T@ %p\n' | sort -n | tail -n1 | cut -d' ' -f2-)
[[ -n $iso ]] || die "mkarchiso finished but no ISO was found in $OUT"
(cd "$OUT" && sha256sum "$(basename "$iso")" >"$(basename "$iso").sha256")
say "done: $iso"
cat "$iso.sha256"
