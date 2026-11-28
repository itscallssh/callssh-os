#!/usr/bin/env bash
# Runs inside the simurvan live ISO (archiso's script= boot parameter):
# install unattended to /dev/vda, then leave the test for the installed
# system to run at its first boot. See iso-x86_64.sh.
set -uo pipefail
exec > >(tee -a /dev/ttyS0) 2>&1  # and tty1, where this runs

say() { printf 'ISO-E2E: %s\n' "$*"; }
B=http://10.0.2.2:8000
curl -fsS --retry 5 -o /root/answers "$B/answers" && chmod 600 /root/answers
curl -fsS --retry 5 -o /root/guest.tar "$B/guest.tar" || { say "FAIL fetch test files"; poweroff; }

t0=$(date +%s)
if ! simurvan-install --answers /root/answers; then
    say "FAIL install"
    poweroff
fi
secs=$(($(date +%s) - t0))
say "PASS unattended install from the ISO in ${secs}s"

if ! { mount -o subvol=@ /dev/vda2 /mnt && mount -o subvol=@log /dev/vda2 /mnt/var/log; }; then
    say "FAIL mount the installed system"
    poweroff
fi
mkdir -p /mnt/root/e2e /mnt/var/log/e2e
tar -xf /root/guest.tar -C /mnt/root/e2e
install -m644 /mnt/root/e2e/iso-e2e.service /mnt/etc/systemd/system/iso-e2e.service
ln -sf ../iso-e2e.service /mnt/etc/systemd/system/multi-user.target.wants/iso-e2e.service
echo "$secs" >/mnt/var/log/e2e/install-seconds
sync
umount -R /mnt
say "INSTALL-DONE"
poweroff
