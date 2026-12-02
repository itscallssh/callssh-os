#!/usr/bin/env bash
# Runs inside the simurvan live ISO (archiso's script= boot parameter) for
# the migration test: an unattended whole-disk install, then the installed
# system is turned into what machines installed before 2026-11-30 are:
# systemd-boot (bootctl, its firmware entry first, one entry with the same
# command line), no Limine anywhere (files, firmware entry, package). See
# migrate-x86_64.sh.
set -uo pipefail
exec > >(tee -a /dev/ttyS0) 2>&1

say() { printf 'MIGRATE-E2E: %s\n' "$*"; }
B=http://10.0.2.2:8000
curl -fsS --retry 5 -o /root/answers "$B/answers" && chmod 600 /root/answers
curl -fsS --retry 5 -o /root/migrate-guest.sh "$B/migrate-guest.sh"
curl -fsS --retry 5 -o /root/migrate-e2e.service "$B/migrate-e2e.service" || { say "FAIL fetch test files"; poweroff; }

t0=$(date +%s)
if simurvan-install --answers /root/answers; then
    say "PASS installed in $(($(date +%s) - t0))s"
else
    say "FAIL the install"
    poweroff
fi

root=$(lsblk -n -l -p -o PATH,PARTLABEL /dev/vda | awk '$2 == "Simurvan" && NF == 2 {print $1}')
if ! mount -o subvol=@ "$root" /mnt || ! mount /dev/vda1 /mnt/boot || ! mount -o subvol=@log "$root" /mnt/var/log; then
    say "FAIL mount the installed system ($root)"
    poweroff
fi
conf=/mnt/boot/limine/limine.conf
entry=$(awk '/^\/simurvan$/ { f = 1; next } /^\// { f = 0 } f' "$conf")
cmdline=$(sed -n 's/^    cmdline: //p' <<<"$entry")
mapfile -t mods < <(sed -n 's|^    module_path: boot():/||p' <<<"$entry")
[[ -n $cmdline && ${#mods[@]} -ge 1 ]] || { say "FAIL read the installed Limine entry: $entry"; poweroff; }

# Limine out: its firmware entry, its files, its package.
while read -r n; do
    efibootmgr -q -b "$n" -B
done < <(efibootmgr | sed -n 's/^Boot\([0-9A-Fa-f]\{4\}\)\*\{0,1\} Simurvan\([[:space:]].*\)\{0,1\}$/\1/p')
rm -rf /mnt/boot/limine /mnt/boot/EFI/simurvan /mnt/boot/simurvan /mnt/boot/EFI/BOOT
arch-chroot /mnt pacman -Rdd --noconfirm limine >/dev/null || { say "FAIL remove the limine package"; poweroff; }
# systemd-boot in, as bootctl installs it: its files, the removable copy and
# "Linux Boot Manager" first in BootOrder.
if ! arch-chroot /mnt bootctl install >/dev/null &&
    ! arch-chroot /mnt bootctl install --no-variables >/dev/null; then
    say "FAIL bootctl install"
    poweroff
fi
if ! efibootmgr | grep -q 'Linux Boot Manager'; then
    efibootmgr -q --create --disk /dev/vda --part 1 --loader '\EFI\systemd\systemd-bootx64.efi' --label 'Linux Boot Manager' --unicode
fi
mkdir -p /mnt/boot/loader/entries
printf 'default simurvan.conf\ntimeout 0\n' >/mnt/boot/loader/loader.conf
{
    printf 'title   Simurvan\nlinux   /vmlinuz-linux\n'
    for m in "${mods[@]}"; do printf 'initrd  /%s\n' "$m"; done
    printf 'options %s\n' "$cmdline"
} >/mnt/boot/loader/entries/simurvan.conf
cat /mnt/boot/loader/entries/simurvan.conf
efibootmgr
if [[ -f /mnt/boot/EFI/systemd/systemd-bootx64.efi && ! -e /mnt/boot/limine ]] &&
    efibootmgr | grep -q 'BootOrder: '"$(efibootmgr | sed -n 's/^Boot\([0-9A-F]\{4\}\)\* Linux Boot Manager.*/\1/p' | head -n1)" &&
    ! efibootmgr | grep -q ' Simurvan'; then
    say "PASS the installed system is a systemd-boot install now (Linux Boot Manager first, no Limine)"
else
    say "FAIL the systemd-boot setup"
fi

mkdir -p /mnt/root/e2e /mnt/var/log/e2e
# Chromium from the network (simurvan-apps-online) is the ISO install
# test's to prove; here it would only race this test's own updates for the
# update lock and spend the boot's time limit on a download.
rm -f /mnt/etc/systemd/system/multi-user.target.wants/simurvan-apps-online.service
ln -sf /dev/null /mnt/etc/systemd/system/simurvan-apps-online.service
install -m755 /root/migrate-guest.sh /mnt/root/e2e/migrate-guest.sh
install -m644 /root/migrate-e2e.service /mnt/etc/systemd/system/migrate-e2e.service
ln -sf ../migrate-e2e.service /mnt/etc/systemd/system/multi-user.target.wants/migrate-e2e.service
sync
umount -R /mnt
say "INSTALL-DONE"
poweroff
