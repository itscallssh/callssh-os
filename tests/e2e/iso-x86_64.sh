#!/usr/bin/env bash
# End-to-end test of the real thing on x86_64: the simurvan ISO installs
# itself unattended into a UEFI VM (QEMU + OVMF), the installed system boots
# from its own disk through Limine, and then proves updates, undo,
# rollback and a power cut mid-update on that real install. See
# iso-guest.sh for what is checked after the install.
#
#   tests/e2e/iso-x86_64.sh ISO POOL_DIR WORK_DIR
#
# POOL_DIR holds the canary packages (make_packages.py --no-qs) and Arch's
# linux in two releases (fetch-kernels.sh). Needs:
# qemu-system-x86 qemu-utils ovmf libarchive-tools util-linux mtools fdisk
# python3, and /dev/kvm for a run of tens of minutes instead of hours. Never touches a
# real disk: the VM's disk is a file in WORK_DIR.

set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ISO=$(realpath -- "${1:?ISO}")
POOL=$(realpath -- "${2:?canary pool}")
WORK=${3:?work dir}
TIMEOUT=${ISO_E2E_TIMEOUT:-3600}
mkdir -p -- "$WORK"
WORK=$(realpath -- "$WORK")

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
# shellcheck source=tests/e2e/iso-esp.sh
source "$HERE/iso-esp.sh"
export MTOOLS_SKIP_CHECK=1

code=''
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
    [[ -f $c ]] && { code=$c; break; }
done
[[ -n $code ]] || die "no OVMF firmware found (install ovmf)"
vars=${code/CODE/VARS}
[[ -f $vars ]] || die "no OVMF variable store next to $code"

label=$(blkid -o value -s LABEL -- "$ISO")
[[ -n $label ]] || die "cannot read the ISO label"
say "ISO $ISO (label $label), firmware $code"

rm -rf -- "$WORK/www" "$WORK/iso"
mkdir -p -- "$WORK/www/guest/pool" "$WORK/iso"
bsdtar -xf "$ISO" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
install -m755 "$HERE/iso-live.sh" "$WORK/www/live.sh"
install -m755 "$HERE/iso-guest.sh" "$WORK/www/guest/iso-guest.sh"
install -m644 "$HERE/iso-e2e.service" "$WORK/www/guest/iso-e2e.service"
# The installer, for its dry run on the installed system (iso-guest.sh).
cp -r -- "$HERE/../../installer" "$WORK/www/guest/installer"
# Which repository and key the installed system must use (iso-guest.sh).
cp -- "$HERE/../../packaging/repo.conf" "$WORK/www/guest/repo.conf"
cp -- "$POOL"/e2e-canary-*.pkg.tar.gz "$WORK/www/guest/pool/"
# Arch's linux, two releases, for the real kernel update (fetch-kernels.sh).
[[ -f $POOL/kernels.env ]] || die "no kernels.env in $POOL (run tests/e2e/fetch-kernels.sh $POOL)"
# They are served on their own (www/kernels, listed in kernels.list) and
# go straight onto the installed disk: in guest.tar they would not fit in
# the live ISO's copy-on-write space, where the tar is first written.
cp -- "$POOL"/kernels.env "$WORK/www/guest/pool/"
mkdir -p -- "$WORK/www/kernels"
cp -- "$POOL"/linux-*.pkg.tar.zst "$POOL"/linux-*.pkg.tar.zst.sig "$WORK/www/kernels/"
(cd "$WORK/www/kernels" && ls -1 >../kernels.list)
tar -C "$WORK/www/guest" -cf "$WORK/www/guest.tar" .
# The password the installer sets, and the login screen test types.
E2E_PASSWORD=simurvan-e2e
cat >"$WORK/www/answers" <<ANS
DISK=/dev/vda
ERASE=/dev/vda
USERNAME=saman
PASSWORD=$E2E_PASSWORD
HOSTNAME=simurvan-e2e
TIMEZONE=UTC
ANS

python3 -m http.server 8000 --bind 127.0.0.1 --directory "$WORK/www" >"$WORK/http.log" 2>&1 &
http_pid=$!
trap 'kill "$http_pid" 2>/dev/null || true' EXIT

rm -f -- "$WORK/disk.qcow2" "$WORK/vars.fd"
qemu-img create -q -f qcow2 "$WORK/disk.qcow2" 30G
cp -- "$vars" "$WORK/vars.fd"

accel=(-accel tcg -cpu max)
if [[ -w /dev/kvm ]]; then accel=(-accel kvm -cpu host); else say "no /dev/kvm: this will be slow"; fi

mkdir -p -- "$WORK/shots"
# The runner says here, on the guest's web server, when it has taken a
# screen the guest asked for (qmp_shots.py QMP_SHOT_ACKS): iso-live.sh
# changes the screen only after that.
mkdir -p -- "$WORK/www/shots"
vm() { # vm <name> <extra qemu args...>: serial log $WORK/<name>.log, screens in $WORK/shots
    local name=$1 shooter
    local log=$WORK/$name.log sock=$WORK/qmp-$name.sock
    shift
    rm -f -- "$sock"
    # When the guest says its login screen is up, type the password on it
    # (iso-guest.sh checks the desktop starts). The live system starts on
    # US English; the installed one reads keys with the German keyboard the
    # install chose (iso-live.sh).
    local layout=de
    [[ $name == install ]] && layout=us
    QMP_LAYOUT=$layout QMP_SHOT_ACKS=$WORK/www/shots python3 "$HERE/qmp_shots.py" "$sock" "$WORK/shots" "$name" "${ISO_E2E_SHOT_INTERVAL:-1}" \
        "$log" E2E-GREETER-READY "$E2E_PASSWORD" &
    shooter=$!
    timeout "$TIMEOUT" qemu-system-x86_64 -machine q35 "${accel[@]}" -smp 2 -m 4096 \
        -qmp "unix:$sock,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$WORK/vars.fd" \
        -drive "file=$WORK/disk.qcow2,if=virtio,format=qcow2" \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -display none -serial "file:$log" -no-reboot "$@" || true
    wait "$shooter" 2>/dev/null || true
}

say "installing from the ISO (serial log: $WORK/install.log)"
# The ISO as a USB stick or DVD boots on UEFI: OVMF starts the ISO's own
# EFI loader (Limine, from its El Torito image), never QEMU -kernel.
# Its menu is hidden (ADR 0026): a copy of the ISO gets the test's script
# and a serial console in its default entry's options, in the ESP;
# everything else is the ISO's.
cp -- "$ISO" "$WORK/under-test.iso"
esp_add_options "$WORK/under-test.iso" "script=http://10.0.2.2:8000/live.sh console=ttyS0,115200" ||
    die "cannot prepare the ISO's entry"
# ADR 0027 decision 2: the installer's events come out on a virtio-serial
# port; the test decides on them (tests/e2e/check_events.py).
vm install -cdrom "$WORK/under-test.iso" -boot d \
    -device virtio-serial-pci -chardev "file,id=ev,path=$WORK/install-events.jsonl" \
    -device virtserialport,chardev=ev,name=org.simurvan.install.0
rm -f -- "$WORK/under-test.iso"
# What the firmware, the loader and the live system's start printed (the
# serial console shows lines the screen hides), before the test's first
# word: no Arch Linux. (systemd's own greeting is hidden by quiet; the
# names it takes it from are checked on the live system, iso-live.sh.)
started=$(sed -n '1,/ISO-E2E:/p' "$WORK/install.log" | tr -d '\r' | sed 's/\x1b\[[0-9;]*m//g')
if grep -aiE 'arch linux|welcome to arch' <<<"$started" | head -n 3 | grep .; then
    die "the ISO's start still names Arch (ADR 0026)"
fi
say "PASS nothing named Arch while the ISO started"
grep -a 'ISO-E2E' "$WORK/install.log" || true
grep -aq 'ISO-E2E: INSTALL-DONE' "$WORK/install.log" || die "the install did not finish"
# Enter on the installer's last screen restarts the machine (QEMU
# -no-reboot then exits): the kernel's own last words, after the install.
sed -n '/ISO-E2E: INSTALL-DONE/,$p' "$WORK/install.log" | grep -aq 'reboot: Restarting system' ||
    die "Enter on the installer's last screen did not restart the machine"
say "PASS Enter on the installer's last screen restarted the machine"
grep -aq 'ISO-E2E: PASS the live ISO booted through its own EFI loader' "$WORK/install.log" ||
    die "the live ISO did not boot through its own EFI loader"
grep -aq 'ISO-E2E: PASS the install medium proved itself' "$WORK/install.log" ||
    die "the install medium did not prove itself (ADR 0025)"
if grep -aq 'ISO-E2E: FAIL' "$WORK/install.log"; then
    grep -a 'ISO-E2E: FAIL' "$WORK/install.log" | tr -d '\r'
    die "a check on the live ISO failed"
fi
python3 "$HERE/check_events.py" "$WORK/install-events.jsonl" ||
    die "the installer's events over virtio-serial are not the whole line of steps (ADR 0027)"
say "PASS the installer's events over virtio-serial: every step in order, installed"
# Nothing on the installer's screens past the card's right edge (x 1112 of
# 1280 at 160 columns): text there was drawn by the console, not the
# interface (a tool's tab, 2026-12-02). The last shot is the reboot.
for shot in "$WORK"/shots/installer-*.png; do
    [[ $shot == */installer-10-* ]] && continue
    python3 "$HERE/check_shot_edge.py" "$shot" 1112 || die "text the interface never drew is on $(basename "$shot")"
done
say "PASS the installer's screens hold only what it drew (nothing past the card)"
# ADR 0027: the base system came from the image on the medium.
grep -aq 'ok \[6/12\] Get the base system' "$WORK/install.log" ||
    die "the installer did not get the base system"
grep -aq 'ISO-E2E: PASS installed offline from the image on the medium' "$WORK/install.log" ||
    die "the install was not offline from the image (ADR 0027)"

# Boot 6 is a trial of an initramfs that cannot boot: it must panic and
# reset by itself (panic=10; -no-reboot ends QEMU), well inside a short
# limit, and boot 7 checks that the firmware then took the previous slot.
# Boots 8 to 12: the fix after it, then a real kernel update.
for n in $(seq 1 12); do
    say "booting the installed system from its disk, boot $n (serial log: $WORK/boot$n.log)"
    if ((n > 1)) && grep -aq 'E2E-NEXT-BOOT-FAILS' "$WORK/boot$((n - 1)).log"; then
        t0=$SECONDS
        TIMEOUT=300 vm "boot$n"
        if grep -aq 'E2E: ' "$WORK/boot$n.log" || ((SECONDS - t0 >= 290)); then
            say "boot $n should have failed by itself and did not ($((SECONDS - t0)) s)"
            break
        fi
        say "boot $n failed by itself, as it should, in $((SECONDS - t0)) s"
        continue
    fi
    vm "boot$n"
    grep -aq 'E2E-RESULT' "$WORK/boot$n.log" && break
    grep -aq "E2E-STAGE-DONE $n" "$WORK/boot$n.log" || { say "boot $n did not finish its stage"; break; }
done
# The guest's own log (full command output) from its @log subvolume.
guest_log() {
    command -v qemu-nbd >/dev/null && sudo -n true 2>/dev/null || return 0
    sudo modprobe nbd max_part=8 || return 0
    sudo qemu-nbd -r -c /dev/nbd0 "$WORK/disk.qcow2" || return 0
    sleep 2
    local mnt
    mnt=$(mktemp -d)
    if sudo mount -o ro,subvol=@log /dev/nbd0p2 "$mnt"; then
        # shellcheck disable=SC2024  # the copy belongs to the runner, not root
        sudo cat "$mnt/e2e/log" >"$WORK/guest.log" 2>/dev/null || true
        # The desktop after the login, as saman's Hyprland drew it (grim).
        # shellcheck disable=SC2024
        sudo cat "$mnt/e2e/desktop.png" >"$WORK/shots/desktop-after-login.png" 2>/dev/null || rm -f "$WORK/shots/desktop-after-login.png"
        sudo umount "$mnt"
    fi
    sudo qemu-nbd -d /dev/nbd0 >/dev/null || true
}
guest_log
grep -ah 'E2E: ' "$WORK"/install.log "$WORK"/boot*.log | sed 's/^.*E2E: /E2E: /' || true
if ! grep -aq 'E2E-RESULT PASS' "$WORK"/boot*.log; then
    for f in "$WORK"/install.log "$WORK"/boot*.log; do
        [[ -f $f ]] || continue
        printf '\n----- last lines of %s -----\n' "$f"
        tail -n 120 -- "$f" | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g'
    done
    exit 1
fi
