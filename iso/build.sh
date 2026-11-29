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
readonly VAZIRMATN_URL=https://github.com/rastikerdar/vazirmatn/releases/download/v33.003/vazirmatn-v33.003.zip
readonly VAZIRMATN_SHA256=0a9afd41967e6f57096a56a181a23f81a2b999b62f1f2a4e4b26736580854fdb
# Libron (OFL-1.1, Reserved Font Name "Libron", shipped unmodified): the
# Simurvan name on the login screen (ADR 0014). The hinted desktop build.
readonly LIBRON_URL=https://github.com/nicoverbruggen/libron/releases/download/v0.32/Libron_H.zip
readonly LIBRON_SHA256=ce7baee585dafccb64a443c226faec7ff359c5a0adb6a9a7141e120446deeaa6
readonly LIBRON_LICENSE_URL=https://raw.githubusercontent.com/nicoverbruggen/libron/v0.32/LICENSE
readonly LIBRON_LICENSE_SHA256=bc596e272be47691f70c090bca17a8b6e58bd021baada8be18510beceed6cfbd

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
    cargo build --release --locked --manifest-path "$ROOT/Cargo.toml" -p simurvan-cli
    BIN="${CARGO_TARGET_DIR:-$ROOT/target}/release/simurvan"
fi
[[ -x $BIN ]] || die "simurvan binary not found at $BIN"
file -b "$BIN" | grep -q 'x86-64' || die "$BIN is not an x86-64 binary"

say "preparing profile in $WORK"
rm -rf -- "$WORK"
mkdir -p -- "$WORK"
P="$WORK/profile"
cp -r /usr/share/archiso/configs/releng "$P"
cp -rT "$ROOT/iso/profile/airootfs" "$P/airootfs"
cp "$ROOT/iso/profile/profiledef.sh" "$P/profiledef.sh"

S="$P/airootfs/usr/local/share/simurvan"
install -d "$S/packages" "$S/pkgs" "$S/rootfs"
cp "$ROOT/installer/packages/base.txt" "$S/packages/base.txt"
cp -r "$ROOT/installer" "$S/installer"
# The simurvan repository section for the new system's pacman.conf.
install -Dm755 "$ROOT/packaging/pacman-repo.sh" "$S/packaging/pacman-repo.sh"
install -Dm644 "$ROOT/packaging/repo.conf" "$S/packaging/repo.conf"

# simurvan itself goes into the new system as its package, built here from
# the same binary (packaging/build-packages.sh; files: packaging/stage.sh).
say "building the simurvan package"
"$ROOT/packaging/build-packages.sh" "$S/pkgs" --bin "$BIN"
compgen -G "$S/pkgs/simurvan-[0-9]*.pkg.tar.*" >/dev/null || die "no simurvan package was built"
compgen -G "$S/pkgs/simurvan-keyring-*.pkg.tar.*" >/dev/null || die "no simurvan-keyring package was built"

say "fetching Vazirmatn (OFL-1.1)"
zip="$WORK/vazirmatn.zip"
curl -fsSL --retry 3 -o "$zip" "$VAZIRMATN_URL"
echo "$VAZIRMATN_SHA256  $zip" | sha256sum -c --quiet - || die "Vazirmatn checksum mismatch"
fonts="$S/rootfs/usr/local/share/fonts/vazirmatn"
install -d "$fonts"
bsdtar -xf "$zip" -C "$WORK" 'fonts/ttf/*.ttf' OFL.txt
install -m644 "$WORK"/fonts/ttf/*.ttf "$WORK/OFL.txt" "$fonts/"

say "fetching Libron (OFL-1.1)"
zip="$WORK/libron.zip"
curl -fsSL --retry 3 -o "$zip" "$LIBRON_URL"
echo "$LIBRON_SHA256  $zip" | sha256sum -c --quiet - || die "Libron checksum mismatch"
curl -fsSL --retry 3 -o "$WORK/libron-LICENSE" "$LIBRON_LICENSE_URL"
echo "$LIBRON_LICENSE_SHA256  $WORK/libron-LICENSE" | sha256sum -c --quiet - || die "Libron license checksum mismatch"
fonts="$S/rootfs/usr/local/share/fonts/libron"
install -d "$fonts"
bsdtar -xf "$zip" -C "$fonts" 'Libron_H-*.ttf'
chmod 644 "$fonts"/*.ttf
compgen -G "$fonts/Libron_H-Regular.ttf" >/dev/null || die "Libron_H-Regular.ttf is not in $LIBRON_URL"
install -m644 "$WORK/libron-LICENSE" "$fonts/LICENSE"

say "running mkarchiso (this takes a while)"
mkdir -p -- "$OUT"
mkarchiso -v -w "$WORK/work" -o "$OUT" "$P"

iso=$(find "$OUT" -maxdepth 1 -name 'simurvan-*.iso' -printf '%T@ %p\n' | sort -n | tail -n1 | cut -d' ' -f2-)
[[ -n $iso ]] || die "mkarchiso finished but no ISO was found in $OUT"
(cd "$OUT" && sha256sum "$(basename "$iso")" >"$(basename "$iso").sha256")
say "done: $iso"
cat "$iso.sha256"
