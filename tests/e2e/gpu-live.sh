#!/usr/bin/env bash
# Runs inside the simurvan live ISO (archiso's script= boot parameter) for
# the drawing test (ADR 0036, gpu-x86_64.sh): an unattended whole-disk
# install, then the test's service on the installed system. In the
# watchdog case also the test-only file that makes the greeter run and
# show nothing (/etc/simurvan/e2e/greeter-draws-nothing).
set -uo pipefail
exec > >(tee -a /dev/ttyS0) 2>&1

say() { printf 'GPU-E2E: %s\n' "$*"; }
B=http://10.0.2.2:8000
mode=$(curl -fsS --retry 5 "$B/mode")
curl -fsS --retry 5 -o /root/answers "$B/answers" && chmod 600 /root/answers
curl -fsS --retry 5 -o /root/gpu-guest.sh "$B/gpu-guest.sh"
curl -fsS --retry 5 -o /root/gpu-e2e.service "$B/gpu-e2e.service" || { say "FAIL fetch test files"; poweroff; }
[[ $mode == vmware || $mode == watchdog ]] || { say "FAIL unknown mode '$mode'"; poweroff; }

t0=$(date +%s)
if simurvan-install --answers /root/answers; then
    say "PASS installed in $(($(date +%s) - t0))s"
else
    say "FAIL the install"
    poweroff
fi

root=$(lsblk -n -l -p -o PATH,PARTLABEL /dev/vda | awk '$2 == "Simurvan" && NF == 2 {print $1}')
if ! mount -o subvol=@ "$root" /mnt || ! mount -o subvol=@log "$root" /mnt/var/log; then
    say "FAIL mount the installed system ($root)"
    poweroff
fi
mkdir -p /mnt/root/e2e /mnt/var/log/e2e
echo "$mode" >/mnt/var/log/e2e/mode
# Chromium from the network (simurvan-apps-online) is the ISO install
# test's to prove; here it would only take the CPU while the screens are
# timed.
rm -f /mnt/etc/systemd/system/multi-user.target.wants/simurvan-apps-online.service
ln -sf /dev/null /mnt/etc/systemd/system/simurvan-apps-online.service
install -m755 /root/gpu-guest.sh /mnt/root/e2e/gpu-guest.sh
install -m644 /root/gpu-e2e.service /mnt/etc/systemd/system/gpu-e2e.service
ln -sf ../gpu-e2e.service /mnt/etc/systemd/system/multi-user.target.wants/gpu-e2e.service
if [[ $mode == watchdog ]]; then
    mkdir -p /mnt/etc/simurvan/e2e
    : >/mnt/etc/simurvan/e2e/greeter-draws-nothing
fi
sync
umount -R /mnt
say "INSTALL-DONE"
poweroff
