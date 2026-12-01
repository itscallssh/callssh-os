#!/usr/bin/env bash
# When the live ISO cannot find its medium, the rescue shell it drops to
# takes the keyboard (Saman's laptop, 2026-12-01: the logo stayed up, the
# shell printed "[rootfs ~]#" and no key reached it, no tty switched).
#
# Boots the ISO's own kernel and initramfs with the ISO's own boot options
# (quiet splash, so Plymouth runs) but an archisosearchuuid no medium has,
# so archiso gives up and opens its shell on the screen. Keys typed on the
# VM's keyboard (QMP) must reach that shell: it runs
#   echo e2e-shell-ok >/dev/ttyS0
# and the serial port, where nothing else is written, must show it.
#
#   tests/e2e/shell-x86_64.sh ISO WORK_DIR
#
# Needs qemu-system-x86 ovmf libarchive-tools python3, /dev/kvm for speed.
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ISO=$(realpath -- "${1:?ISO}")
WORK=${2:?work dir}
TIMEOUT=${SHELL_E2E_TIMEOUT:-420}
mkdir -p -- "$WORK"
WORK=$(realpath -- "$WORK")
say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

code=''
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
    [[ -f $c ]] && { code=$c; break; }
done
[[ -n $code ]] || die "no OVMF firmware found (install ovmf)"
cp -- "${code/CODE/VARS}" "$WORK/vars.fd"

rm -rf -- "$WORK/iso" && mkdir -p -- "$WORK/iso" "$WORK/shots"
bsdtar -xf "$ISO" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
# The live entry's own options (the first entry of the ISO's limine.conf),
# with the medium's UUID replaced by one no disk has.
opts=$(bsdtar -xOf "$ISO" EFI/BOOT/limine.conf | sed -n 's/^[[:space:]]*cmdline:[[:space:]]*//p' | head -n1)
[[ $opts == *archisosearchuuid=* && $opts == *splash* ]] ||
    die "the ISO's first Limine entry has no archisosearchuuid or no splash: '$opts'"
opts=$(sed -E 's/archisosearchuuid=[^ ]+/archisosearchuuid=1999-01-01-00-00-00-00/' <<<"$opts")
say "boot options: $opts"

accel=(-accel tcg -cpu max)
if [[ -w /dev/kvm ]]; then accel=(-accel kvm -cpu host); else say "no /dev/kvm: this will be slow"; fi
log=$WORK/shell.log sock=$WORK/qmp.sock
: >"$log"
rm -f -- "$sock"
QMP_TYPE_TEXT='echo e2e-shell-ok >/dev/ttyS0' QMP_TYPE_START=40 QMP_TYPE_EVERY=20 QMP_TYPE_STOP=e2e-shell-ok \
    python3 "$HERE/qmp_shots.py" "$sock" "$WORK/shots" shell 2 "$log" &
shooter=$!
timeout "$TIMEOUT" qemu-system-x86_64 "${accel[@]}" -smp 2 -m 2048 \
    -qmp "unix:$sock,server,nowait" \
    -drive "if=pflash,format=raw,readonly=on,file=$code" \
    -drive "if=pflash,format=raw,file=$WORK/vars.fd" \
    -kernel "$WORK/iso/arch/boot/x86_64/vmlinuz-linux" \
    -initrd "$WORK/iso/arch/boot/x86_64/initramfs-linux.img" \
    -append "$opts" \
    -vga std -display none -serial "file:$log" -no-reboot &
qemu=$!
end=$((SECONDS + TIMEOUT))
while ((SECONDS < end)) && kill -0 "$qemu" 2>/dev/null; do
    grep -q 'e2e-shell-ok' "$log" && break
    sleep 2
done
kill "$qemu" 2>/dev/null || true
wait "$qemu" 2>/dev/null || true
wait "$shooter" 2>/dev/null || true
if grep -q 'e2e-shell-ok' "$log"; then
    say "PASS the rescue shell takes the keyboard with Plymouth on"
else
    die "the rescue shell never ran the typed command (screens in $WORK/shots)"
fi
