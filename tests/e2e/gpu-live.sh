#!/usr/bin/env bash
# Runs inside the simurvan live ISO (archiso's script= boot parameter) for
# the drawing test (ADR 0036, gpu-x86_64.sh): an unattended whole-disk
# install, then the test's services on the installed system. Nothing here
# depends on the case: every case boots its own copy-on-write layer over
# this one disk, and gpu-e2e-prep.service reads the case at its first boot.
set -uo pipefail
# e2e_serial, e2e_fetch and e2e_finish: live-lib.sh, served in front of
# this file.
e2e_serial

say() { printf 'GPU-E2E: %s\n' "$*"; }
B=http://10.0.2.2:8000
for f in answers gpu-guest.sh gl_renderer.py gpu-e2e.service gpu-e2e-prep.service; do
    e2e_fetch "$B/$f" "/root/$f" || { say "FAIL fetch $f"; e2e_finish; }
done
chmod 600 /root/answers

t0=$(date +%s)
if simurvan-install --answers /root/answers; then
    say "PASS installed in $(($(date +%s) - t0))s"
else
    say "FAIL the install"
    e2e_finish
fi

root=$(lsblk -n -l -p -o PATH,PARTLABEL /dev/vda | awk '$2 == "Simurvan" && NF == 2 {print $1}')
if ! mount -o subvol=@ "$root" /mnt || ! mount -o subvol=@log "$root" /mnt/var/log; then
    say "FAIL mount the installed system ($root)"
    e2e_finish
fi
mkdir -p /mnt/root/e2e /mnt/var/log/e2e
# Chromium from the network (simurvan-apps-online) is the ISO install
# test's to prove; here it would only take the CPU while the screens are
# timed.
rm -f /mnt/etc/systemd/system/multi-user.target.wants/simurvan-apps-online.service
ln -sf /dev/null /mnt/etc/systemd/system/simurvan-apps-online.service
install -m755 /root/gpu-guest.sh /mnt/root/e2e/gpu-guest.sh
install -m755 /root/gl_renderer.py /mnt/root/e2e/gl_renderer.py
for u in gpu-e2e gpu-e2e-prep; do
    install -m644 "/root/$u.service" "/mnt/etc/systemd/system/$u.service"
    ln -sf "../$u.service" "/mnt/etc/systemd/system/multi-user.target.wants/$u.service"
done
sync
umount -R /mnt
say "INSTALL-DONE"
e2e_finish
