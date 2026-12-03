#!/usr/bin/env bash
# Runs inside the simurvan live ISO (archiso's script= boot parameter) for
# the low-memory test, lowmem-x86_64.sh (ADR 0035). Records how long the
# live system took to come up and to unpack its initramfs, shows the
# installer's first screen, then asks for an unattended install, which must
# be refused for too little memory on the installer's event stream.
set -uo pipefail
# e2e_serial, e2e_fetch and e2e_finish: live-lib.sh, served in front of
# this file.
e2e_serial

say() { printf 'LOWMEM-E2E: %s\n' "$*"; }
uptime_s() { cut -d' ' -f1 /proc/uptime; }

say "TIME live system up, this script started at $(uptime_s) s after the kernel"
say "MEM $(awk '/^(MemTotal|MemAvailable):/ { printf "%s %d MiB ", $1, $2 / 1024 }' /proc/meminfo)"
img=/run/archiso/bootmnt/arch/boot/x86_64/initramfs-linux.img
say "INITRAMFS $(stat -c %s -- "$img" 2>/dev/null || echo '?') bytes"
# The kernel's own times (printk): from the start of the unpack to the
# initramfs memory being freed, and when init ran.
dmesg | grep -E 'Unpacking initramfs|Trying to unpack rootfs|Freeing initrd memory|Run /init as init' |
    sed 's/^/LOWMEM-E2E: KERNEL /'
# Firmware and loader times come from Limine's Boot Loader Interface.
say "TIME $(systemd-analyze time 2>&1 | head -n 1)"

# The guided installer's first screen, as a person with this machine sees it.
systemctl mask --runtime --now getty@tty2.service autovt@tty2.service >/dev/null 2>&1 || true
TERM=linux openvt -c 2 -s -- /bin/bash -c \
    'env TERM=linux /usr/local/bin/simurvan-installer 2>/root/tui.err' &
sleep 8
echo "E2E-SHOT lowmem-welcome"
sleep 3
pkill -f '^/usr/local/bin/simurvan-installer' 2>/dev/null || true
chvt 1 2>/dev/null || true

cat >/root/answers <<'ANS'
DISK=/dev/vda
ERASE=/dev/vda
USERNAME=saman
PASSWORD=simurvan-e2e
HOSTNAME=simurvan-lowmem
TIMEZONE=UTC
ANS
chmod 600 /root/answers
say "TIME installer asked for an unattended install at $(uptime_s) s"
/usr/local/bin/simurvan-installer --answers /root/answers
say "installer exit status $? at $(uptime_s) s"
say "DONE"
sleep 2
e2e_finish
