#!/usr/bin/env bash
# End-to-end test of how the login screen and the desktop draw (ADR 0036)
# on x86_64 UEFI (QEMU + OVMF). The ISO installs Simurvan unattended once
# (gpu-live.sh); each case then boots its own copy-on-write layer over that
# installed disk (qcow2 backing file, so no case reinstalls and none sees
# another's changes) and gpu-guest.sh checks it. The case reaches the guest
# as an SMBIOS OEM string (a systemd credential), read before greetd starts
# by gpu-e2e-prep.service.
#
#   watchdog  QEMU's standard VGA, with a test-only file that makes the
#             greeter (then the shell) run and show nothing: boot 1 ends at
#             the text login on tty1 with the journal line; boot 2 retries
#             the greeter in software and keeps it for the GPU; after the
#             login the shell is restarted once in software and doctor says so
#   vmware    boot 1 on QEMU's VMware SVGA (-device vmware-svga). QEMU's
#             device has no pitchlock, so Linux's vmwgfx refuses it (probe
#             error -38, "Hardware has no pitchlock"; QEMU bug 1037606,
#             "Won't Fix") and takes the firmware's framebuffer with it:
#             there is no DRM device at all. What that boot proves is what
#             QEMU allows: the device is there, vmwgfx refused it, the
#             machine layer claims no vmwgfx quirk, and the greeter, whose
#             Hyprland cannot start, gives the text login with its journal
#             line. Boot 2, on the standard VGA, has the software set in a
#             client.env of the person's own (the file vmwgfx would get from
#             `simurvan machine detect`, minus its first line): the greeter's
#             qs, the shell and Nautilus (Super+E, then D-Bus activation)
#             draw in software, neither Hyprland does, the greeter's pixels
#             are judged, doctor says so. That vmwgfx yields this file is
#             proven by the Rust tests on a vmwgfx sysfs.
#
#   tests/e2e/gpu-x86_64.sh ISO WORK_DIR [CASE...]   (default: watchdog vmware)
#
# Needs qemu-system-x86 ovmf libarchive-tools util-linux python3, and
# /dev/kvm. The disks are files in WORK_DIR.

set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ISO=$(realpath -- "${1:?ISO}")
WORK=${2:?work dir}
shift 2
CASES=("$@")
((${#CASES[@]})) || CASES=(watchdog vmware)
for c in "${CASES[@]}"; do
    [[ $c == vmware || $c == watchdog ]] || { echo "error: a case is vmware or watchdog, not '$c'" >&2; exit 2; }
done
# A normal install takes about 100 s and a boot 30 to 80 s (run 47066123228).
TIMEOUT=${GPU_E2E_TIMEOUT:-480}
BOOT_TIMEOUT=${GPU_E2E_BOOT_TIMEOUT:-300}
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
rm -rf -- "$WORK/www" "$WORK/iso" "$WORK/shots" "$WORK"/*.log
mkdir -p -- "$WORK/www/shots" "$WORK/iso" "$WORK/shots"
bsdtar -xf "$ISO" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
install -m755 "$HERE/gpu-live.sh" "$WORK/www/live.sh"
install -m755 "$HERE/gpu-guest.sh" "$WORK/www/gpu-guest.sh"
install -m644 "$HERE/gpu-e2e.service" "$WORK/www/gpu-e2e.service"
install -m644 "$HERE/gpu-e2e-prep.service" "$WORK/www/gpu-e2e-prep.service"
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

accel=(-accel tcg -cpu max)
if [[ -w /dev/kvm ]]; then accel=(-accel kvm -cpu host); else say "no /dev/kvm: this will be slow"; fi
vm() { # vm NAME DISK VARS LIMIT [qemu args...]: serial log $WORK/NAME.log, screens in $WORK/shots
    local name=$1 disk=$2 nvram=$3 limit=$4 shooter sock=$WORK/qmp-$1.sock
    shift 4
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
        -drive "if=pflash,format=raw,file=$nvram" \
        -drive "file=$disk,if=virtio,format=qcow2" \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -display none -serial "file:$WORK/$name.log" -no-reboot "$@" || true
    wait "$shooter" 2>/dev/null || true
}

t0=$SECONDS
base=$WORK/base.qcow2
rm -f -- "$base" "$WORK"/case-*.qcow2
qemu-img create -q -f qcow2 "$base" 30G
cp -- "$vars" "$WORK/base-vars.fd"
say "installing once for ${CASES[*]} (serial log: $WORK/install.log)"
vm install "$base" "$WORK/base-vars.fd" "$TIMEOUT" -cdrom "$ISO" \
    -kernel "$WORK/iso/arch/boot/x86_64/vmlinuz-linux" \
    -initrd "$WORK/iso/arch/boot/x86_64/initramfs-linux.img" \
    -append "archisobasedir=arch archisolabel=$label script=http://10.0.2.2:8000/live.sh console=ttyS0,115200"
grep -a 'GPU-E2E' "$WORK/install.log" || true
grep -aq 'GPU-E2E: INSTALL-DONE' "$WORK/install.log" || die "the install did not finish"
! grep -aq 'GPU-E2E: FAIL' "$WORK/install.log" || die "a step on the live ISO failed"
say "installed in $((SECONDS - t0)) s"

# The screens are judged here, by their pixels.
judge() { # judge NAME [--text-login]: 0 when the screen is what it should be
    local f=$WORK/shots/$1.png
    if [[ ! -s $f ]]; then
        echo "E2E: FAIL screen $1: not taken" | tee -a "$WORK/host.log"
        return 1
    elif python3 "$HERE/check_greeter.py" "$f" "${@:2}" | tee -a "$WORK/host.log"; then
        echo "E2E: PASS screen $1 is what it should be (its pixels)" | tee -a "$WORK/host.log"
    else
        echo "E2E: FAIL screen $1 is not what it should be (its pixels)" | tee -a "$WORK/host.log"
        return 1
    fi
}
describe() { # describe NAME: what the screen shows, judged by nothing
    local f=$WORK/shots/$1.png
    [[ -s $f ]] || { echo "E2E: NOTE screen $1: not taken" | tee -a "$WORK/host.log"; return 0; }
    echo "E2E: NOTE screen $1: $(python3 "$HERE/check_greeter.py" "$f" --text-login 2>&1 | head -n1)" | tee -a "$WORK/host.log"
}

failed=()
for case in "${CASES[@]}"; do
    c0=$SECONDS
    disk=$WORK/case-$case.qcow2
    qemu-img create -q -f qcow2 -b "$base" -F qcow2 "$disk"
    cp -- "$WORK/base-vars.fd" "$WORK/vars-$case.fd"
    rm -f -- "$WORK"/www/shots/*
    # Read in the guest as the credential simurvan.e2e.case (gpu-e2e-prep).
    oem=(-smbios "type=11,value=io.systemd.credential:simurvan.e2e.case=$case")
    gpus=("-vga std" "-vga std")
    [[ $case == vmware ]] && gpus=("-vga none -device vmware-svga" "-vga std")
    ok=0
    for n in 1 2; do
        read -r -a gpu <<<"${gpus[n - 1]}"
        log=$case-boot$n
        say "$case: boot $n from the disk, ${gpu[*]} (serial log: $WORK/$log.log)"
        b0=$SECONDS
        vm "$log" "$disk" "$WORK/vars-$case.fd" "$BOOT_TIMEOUT" "${oem[@]}" "${gpu[@]}"
        say "$case: boot $n took $((SECONDS - b0)) s"
        if grep -aq 'E2E-RESULT' "$WORK/$log.log"; then
            grep -aq 'E2E-RESULT PASS' "$WORK/$log.log" && ok=1
            break
        fi
        grep -aq "E2E-STAGE-DONE $n" "$WORK/$log.log" || { say "$case: boot $n did not finish its stage"; break; }
    done
    grep -ah 'E2E: ' "$WORK/$case"-boot*.log 2>/dev/null | sed 's/^.*E2E: /E2E: /' || true
    if [[ $case == vmware ]]; then
        describe vmware-svga
        judge greeter-client-env || ok=0
    else
        judge text-login --text-login || ok=0
        judge greeter-software || ok=0
    fi
    if ((ok)); then
        say "$case: PASS in $((SECONDS - c0)) s"
    else
        say "$case: FAIL after $((SECONDS - c0)) s"
        failed+=("$case")
    fi
done

if ((${#failed[@]})); then
    for f in "$WORK"/install.log "$WORK"/*-boot*.log; do
        [[ -f $f ]] || continue
        printf '\n----- last lines of %s -----\n' "$f"
        tail -n 120 -- "$f" | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g'
    done
    die "failed: ${failed[*]} (in $((SECONDS - t0)) s)"
fi
say "PASS: ${CASES[*]} in $((SECONDS - t0)) s"
