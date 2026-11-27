#!/usr/bin/env bash
# Real screenshots of the callssh desktop: Hyprland 0.57 + Quickshell 0.3.2
# + the callssh shell, in a disposable Arch Linux ARM VM (QEMU, virtio-gpu,
# Mesa llvmpipe), set up the way the installer and setup-user do it.
#
#   sudo tests/e2e/screenshot-aarch64.sh ROOTFS_DIR CALLSSH_BIN WORK_DIR
#
# ROOTFS_DIR: an extracted ArchLinuxARM-aarch64-latest.tar.gz that
# run-aarch64.sh has already prepared (kernel modules, fstab). Screenshots
# and logs land in WORK_DIR/shots.
set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd -- "$HERE/../.." && pwd)
ROOTFS=${1:?rootfs dir}
BIN=${2:?callssh binary}
WORK=${3:?work dir}
KVER=$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -name '*arm64' -printf '%f\n' | sort | tail -n1)
VAZIRMATN_URL=https://github.com/rastikerdar/vazirmatn/releases/download/v33.003/vazirmatn-v33.003.zip
VAZIRMATN_SHA256=0a9afd41967e6f57096a56a181a23f81a2b999b62f1f2a4e4b26736580854fdb
mkdir -p -- "$WORK"
say() { printf '==> %s\n' "$*"; }

prepare() {
    local s=${ROOTFS:?} r
    [[ -d $s/usr/lib/modules/$KVER ]] || { echo "run run-aarch64.sh once first" >&2; exit 2; }
    say "adding the callssh desktop files"
    rm -f -- "$s/etc/systemd/system/multi-user.target.wants/e2e.service"
    rm -rf -- "${s:?}/root/shot"
    r=$s/root/shot/rootfs
    install -d "$r"
    cp -rT "$ROOT/iso/rootfs" "$r"
    install -d "$r/usr/share/callssh"
    cp -r "$ROOT/shell" "$r/usr/share/callssh/shell"
    local zip=$WORK/vazirmatn.zip
    [[ -f $zip ]] || curl -fsSL --retry 3 -o "$zip" "$VAZIRMATN_URL"
    echo "$VAZIRMATN_SHA256  $zip" | sha256sum -c --quiet -
    install -d "$r/usr/local/share/fonts/vazirmatn" "$WORK/vz"
    (cd "$WORK/vz" && python3 -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); [z.extract(n) for n in z.namelist() if n.startswith('fonts/ttf/') and n.endswith('.ttf')]" "$zip")
    install -m644 "$WORK"/vz/fonts/ttf/*.ttf "$r/usr/local/share/fonts/vazirmatn/"
    install -m755 "$HERE/shot-guest.sh" "$HERE/shots.sh" "$s/root/shot/"
    install -m644 "$ROOT/docs/KEYBINDINGS.md" "$s/root/shot/"
    install -Dm755 "$BIN" "$s/usr/local/bin/callssh"
    install -m644 "$HERE/shot.service" "$s/etc/systemd/system/shot.service"
    ln -sf ../shot.service "$s/etc/systemd/system/multi-user.target.wants/shot.service"
}

images() {
    # Build from a local copy: reading many small files straight from a
    # network filesystem makes mkfs crawl.
    local top=$WORK/top
    say "building the btrfs disk"
    rm -rf -- "$top"
    mkdir -p -- "$top/@"
    tar -C "$ROOTFS" --numeric-owner --xattrs --xattrs-include='*' -cf - . |
        tar -C "$top/@" --numeric-owner --xattrs --xattrs-include='*' -xpf -
    mkdir -p -- "$top/@snapshots" "$top/@home" "$top/@log" "$top/@pkg" "$top/@/.snapshots"
    rm -f -- "$WORK/root.img"
    truncate -s 16G "$WORK/root.img"
    mkfs.btrfs -q -f --compress zstd:3 --rootdir "$top" \
        -u rw:@ -u rw:@snapshots -u rw:@home -u rw:@log -u rw:@pkg "$WORK/root.img"
    rm -rf -- "$top"
    rm -f -- "$WORK/boot.img"
    truncate -s 512M "$WORK/boot.img"
    mkfs.vfat -n BOOT "$WORK/boot.img" >/dev/null
    say "kernel files for /boot"
    mcopy -i "$WORK/boot.img" "/boot/vmlinuz-$KVER" ::vmlinuz-linux
    mcopy -i "$WORK/boot.img" "/boot/initrd.img-$KVER" ::initramfs-linux.img
}

QEMU_ARGS=()
qemu_args() {
    QEMU_ARGS=(-machine virt -cpu max -smp 2 -m "${SHOT_MEM:-2560}"
        -kernel "/boot/vmlinuz-$KVER" -initrd "/boot/initrd.img-$KVER"
        -append "root=/dev/vda rootfstype=btrfs rootflags=subvol=@ rw console=ttyAMA0 loglevel=4"
        -drive "file=$WORK/root.img,if=virtio,format=raw"
        -drive "file=$WORK/boot.img,if=virtio,format=raw"
        -device "virtio-gpu-pci,xres=1600,yres=1000"
        -netdev "user,id=n0" -device "virtio-net-pci,netdev=n0"
        -display none -serial "file:$WORK/shot.log" -no-reboot)
}

collect() {
    rm -rf -- "$WORK/shots"
    mcopy -s -i "$WORK/boot.img" ::shots "$WORK/" || true
    ls -la -- "$WORK/shots" || true
}

# SHOT_STEP: all (default), or build / start (QEMU in the background,
# for runners that cannot wait hours in one command) / collect.
qemu_args
case ${SHOT_STEP:-all} in
    build) prepare; images ;;
    start)
        say "starting the VM in the background (serial log: $WORK/shot.log)"
        qemu-system-aarch64 "${QEMU_ARGS[@]}" -daemonize -pidfile "$WORK/qemu.pid" ;;
    collect) collect ;;
    all)
        prepare
        images
        say "booting the VM (serial log: $WORK/shot.log)"
        timeout "${SHOT_TIMEOUT:-9000}" qemu-system-aarch64 "${QEMU_ARGS[@]}" || true
        collect ;;
    *) echo "unknown SHOT_STEP" >&2; exit 2 ;;
esac
