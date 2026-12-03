#!/usr/bin/env bash
# End-to-end test of how the login screen and the desktop draw (ADR 0036)
# on x86_64 UEFI (QEMU + OVMF). The ISO installs Simurvan unattended
# (gpu-live.sh); the installed system then boots from its disk and
# gpu-guest.sh checks it. Two cases, one per CI job, side by side with the
# other ISO E2E jobs:
#
#   vmware    one boot on VMware's virtual GPU (-device vmware-svga): the
#             guest binds vmwgfx, the machine layer names the quirk, the
#             greeter draws (its pixels are judged here, check_greeter.py)
#             with its clients in software and Hyprland not, the password
#             logs in, Super+E opens Nautilus and D-Bus activation opens it
#             too, in software
#   watchdog  QEMU's standard VGA, with a test-only file that makes the
#             greeter (then the shell) run and show nothing: boot 1 ends at
#             the text login on tty1 with the journal line; boot 2 retries
#             the greeter in software and keeps it for the GPU; after the
#             login the shell is restarted once in software and doctor says so
#
#   tests/e2e/gpu-x86_64.sh ISO WORK_DIR vmware|watchdog
#
# Needs qemu-system-x86 ovmf libarchive-tools util-linux python3, and
# /dev/kvm. The VM's disk is a file in WORK_DIR.

set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ISO=$(realpath -- "${1:?ISO}")
WORK=${2:?work dir}
MODE=${3:?vmware or watchdog}
[[ $MODE == vmware || $MODE == watchdog ]] || { echo "error: mode is vmware or watchdog" >&2; exit 2; }
TIMEOUT=${GPU_E2E_TIMEOUT:-1200}
BOOT_TIMEOUT=${GPU_E2E_BOOT_TIMEOUT:-600}
mkdir -p -- "$WORK"
WORK=$(realpath -- "$WORK")

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

code=''
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
    [[ -f $c ]] && { code=$c; break; }
done
[[ -n $code ]] || die "no OVMF firmware found (install ovmf)"
vars=${code/CODE/VARS}
label=$(blkid -o value -s LABEL -- "$ISO")
[[ -n $label ]] || die "cannot read the ISO label"

# The password the installer sets, and the login screen test types.
E2E_PASSWORD=simurvan-e2e
rm -rf -- "$WORK/www" "$WORK/iso" "$WORK/shots"
mkdir -p -- "$WORK/www/shots" "$WORK/iso" "$WORK/shots"
bsdtar -xf "$ISO" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
install -m755 "$HERE/gpu-live.sh" "$WORK/www/live.sh"
install -m755 "$HERE/gpu-guest.sh" "$WORK/www/gpu-guest.sh"
install -m644 "$HERE/gpu-e2e.service" "$WORK/www/gpu-e2e.service"
echo "$MODE" >"$WORK/www/mode"
cat >"$WORK/www/answers" <<ANS
DISK=/dev/vda
ERASE=/dev/vda
USERNAME=saman
PASSWORD=$E2E_PASSWORD
HOSTNAME=simurvan-gpu
TIMEZONE=UTC
ANS
python3 -m http.server 8000 --bind 127.0.0.1 --directory "$WORK/www" >"$WORK/http.log" 2>&1 &
http_pid=$!
trap 'kill "$http_pid" 2>/dev/null || true' EXIT

disk=$WORK/disk.qcow2
rm -f -- "$disk"
qemu-img create -q -f qcow2 "$disk" 30G
cp -- "$vars" "$WORK/vars.fd"
accel=(-accel tcg -cpu max)
if [[ -w /dev/kvm ]]; then accel=(-accel kvm -cpu host); else say "no /dev/kvm: this will be slow"; fi
vm() { # vm <name> <limit> [qemu args...]: serial log $WORK/<name>.log, screens in $WORK/shots
    local name=$1 limit=$2 shooter sock=$WORK/qmp-$1.sock
    shift 2
    rm -f -- "$sock"
    # Types the password once the guest says the login screen is up, takes
    # the screens the guest asks for (E2E-SHOT) and types its keys
    # (E2E-KEYS). The answers set no keyboard: US English.
    QMP_LAYOUT=us QMP_SHOT_ACKS=$WORK/www/shots python3 "$HERE/qmp_shots.py" "$sock" "$WORK/shots" "$name" 2 \
        "$WORK/$name.log" E2E-GREETER-READY "$E2E_PASSWORD" &
    shooter=$!
    timeout "$limit" qemu-system-x86_64 -machine q35 "${accel[@]}" -smp 2 -m 4096 \
        -qmp "unix:$sock,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$WORK/vars.fd" \
        -drive "file=$disk,if=virtio,format=qcow2" \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -display none -serial "file:$WORK/$name.log" -no-reboot "$@" || true
    wait "$shooter" 2>/dev/null || true
}

t0=$SECONDS
say "installing ($MODE; serial log: $WORK/install.log)"
vm install "$TIMEOUT" -cdrom "$ISO" \
    -kernel "$WORK/iso/arch/boot/x86_64/vmlinuz-linux" \
    -initrd "$WORK/iso/arch/boot/x86_64/initramfs-linux.img" \
    -append "archisobasedir=arch archisolabel=$label script=http://10.0.2.2:8000/live.sh console=ttyS0,115200"
grep -a 'GPU-E2E' "$WORK/install.log" || true
grep -aq 'GPU-E2E: INSTALL-DONE' "$WORK/install.log" || die "the install did not finish"
! grep -aq 'GPU-E2E: FAIL' "$WORK/install.log" || die "a step on the live ISO failed"
say "installed in $((SECONDS - t0)) s"

boots=1
[[ $MODE == watchdog ]] && boots=2
for n in $(seq 1 "$boots"); do
    gpu=(-vga std)
    [[ $MODE == vmware ]] && gpu=(-vga none -device vmware-svga)
    say "boot $n from the disk, ${gpu[*]} (serial log: $WORK/boot$n.log)"
    b0=$SECONDS
    vm "boot$n" "$BOOT_TIMEOUT" "${gpu[@]}"
    say "boot $n took $((SECONDS - b0)) s"
    grep -aq 'E2E-RESULT' "$WORK/boot$n.log" && break
    grep -aq "E2E-STAGE-DONE $n" "$WORK/boot$n.log" || { say "boot $n did not finish its stage"; break; }
done

# The screens are judged here, by their pixels.
shot_fail=0
judge() { # judge NAME [--text-login]
    local f=$WORK/shots/$1.png
    if [[ ! -s $f ]]; then
        echo "E2E: FAIL screen $1: not taken" | tee -a "$WORK/host.log"
        shot_fail=1
    elif python3 "$HERE/check_greeter.py" "$f" "${@:2}" | tee -a "$WORK/host.log"; then
        echo "E2E: PASS screen $1 is what it should be (its pixels)" | tee -a "$WORK/host.log"
    else
        echo "E2E: FAIL screen $1 is not what it should be (its pixels)" | tee -a "$WORK/host.log"
        shot_fail=1
    fi
}
if [[ $MODE == vmware ]]; then
    judge greeter-vmware
else
    judge text-login --text-login
    judge greeter-software
fi

grep -ah 'E2E: ' "$WORK"/install.log "$WORK"/boot*.log 2>/dev/null | sed 's/^.*E2E: /E2E: /' || true
if ! grep -aq 'E2E-RESULT PASS' "$WORK"/boot*.log || ((shot_fail)); then
    for f in "$WORK"/install.log "$WORK"/boot*.log; do
        [[ -f $f ]] || continue
        printf '\n----- last lines of %s -----\n' "$f"
        tail -n 120 -- "$f" | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g'
    done
    exit 1
fi
say "$MODE: PASS in $((SECONDS - t0)) s"
