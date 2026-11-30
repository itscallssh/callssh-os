#!/usr/bin/env bash
# shellcheck disable=SC2015  # `A && pass || fail` is intended: pass never fails
# End-to-end test of a dual-boot, encrypted install (ADR 0023, 0024), started
# at every boot by dual-e2e.service. The disk was prepared like a Windows
# laptop (EFI system partition with Windows Boot Manager, MSR, NTFS,
# recovery, free space between), and the installer put Simurvan into the
# free space, encrypted. State lives in /var/log/e2e (@log, never rolled
# back). Prints "E2E: PASS|FAIL <name>", then "E2E-STAGE-DONE <n>" or
# "E2E-RESULT PASS|FAIL". See dualboot-x86_64.sh.
#
#   boot 1  the passphrase opened the root; Simurvan's partitions are inside
#           the gap and every other partition is there; Limine lists Windows
#           (by its partition GUID) after Simurvan, 5 s menu; doctor; a
#           snapshot, a change, and a rollback to the snapshot
#   boot 2  the passphrase again; the change is gone (rolled back inside
#           the encrypted root); Windows is booted once (LoaderEntryOneShot)
#
# Never run this on a real machine.

set -uo pipefail

STATE=/var/log/e2e
mkdir -p "$STATE"
FAILS=0
EFI_GUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
DISK=/dev/vda

say() { printf 'E2E: %s\n' "$*"; printf '%s\n' "$*" >>"$STATE/log"; }
pass() { say "PASS $1"; }
fail() { say "FAIL $1: $(printf '%s' "${2:-}" | tr '\n' ' ' | cut -c1-3000)"; FAILS=$((FAILS + 1)); echo "$1" >>"$STATE/failed"; }
efivar() { [[ -f /sys/firmware/efi/efivars/$1-$EFI_GUID ]] && tail -c +5 "/sys/firmware/efi/efivars/$1-$EFI_GUID" | iconv -f UTF-16LE -t UTF-8 | tr -d '\0'; }
setvar() { # setvar NAME VALUE: a Boot Loader Interface string variable
    local f=/sys/firmware/efi/efivars/$1-$EFI_GUID tmp
    [[ -e $f ]] && chattr -i "$f"
    # efivarfs takes a variable in a single write (attributes, then the
    # value): build it in a file first, then copy it in with one write.
    tmp=$(mktemp)
    { printf '\x07\x00\x00\x00'; printf '%s\0' "$2" | iconv -f UTF-8 -t UTF-16LE; } >"$tmp"
    dd if="$tmp" of="$f" bs=4096 count=1 status=none
    local rc=$?
    rm -f -- "$tmp"
    return "$rc"
}
finish() {
    if [[ -s $STATE/failed ]] || ((FAILS)); then say "E2E-RESULT FAIL"; else say "E2E-RESULT PASS"; fi
    touch "$STATE/finished"
    sync
}

stage=$(cat "$STATE/stage" 2>/dev/null || echo 1)
say "dual-boot stage $stage"

root_on_luks() {
    [[ $(findmnt -n -o SOURCE /) == /dev/mapper/simurvan* ]] &&
        cryptsetup status simurvan | grep -q 'type: *LUKS2'
}

stage1() {
    root_on_luks && pass "the root is the LUKS2 container, opened with the passphrase at boot" ||
        fail "encrypted root" "$(findmnt -n -o SOURCE /); $(cryptsetup status simurvan 2>&1)"
    local parts
    parts=$(lsblk -n -P -o NAME,PARTLABEL,FSTYPE "$DISK")
    echo "$parts" >"$STATE/partitions"
    grep -q '^NAME="vda1" .*FSTYPE="vfat"' <<<"$parts" && grep -q '^NAME="vda3" .*FSTYPE="ntfs"' <<<"$parts" &&
        grep -q '^NAME="vda4" ' <<<"$parts" &&
        grep -q '^NAME="vda5" PARTLABEL="Simurvan EFI" FSTYPE="vfat"' <<<"$parts" &&
        grep -q '^NAME="vda6" PARTLABEL="Simurvan" FSTYPE="crypto_LUKS"' <<<"$parts" &&
        pass "Simurvan took partitions 5 and 6; Windows' 1 to 4 are all there" || fail "partitions" "$parts"
    local wuuid conf
    wuuid=$(lsblk -n -o PARTUUID /dev/vda1 | tr '[:upper:]' '[:lower:]')
    conf=$(cat /boot/limine/limine.conf)
    grep -qx 'timeout: 5' <<<"$conf" && grep -q "path: guid($wuuid):/EFI/Microsoft/Boot/bootmgfw.efi" <<<"$conf" &&
        [[ $(grep -n '^/windows' <<<"$conf" | cut -d: -f1) -gt $(grep -n '^/simurvan$' <<<"$conf" | cut -d: -f1) ]] &&
        pass "Limine lists Windows by its partition GUID after Simurvan, with a 5 s menu" || fail "Windows in the menu" "$conf"
    grep -q '^    cmdline: rd.luks.name=.*=simurvan rd.luks.options=tries=0 root=/dev/mapper/simurvan ' <<<"$conf" &&
        pass "every Simurvan entry opens the encrypted root" || fail "cmdline" "$conf"
    [[ $(efibootmgr | grep -c Simurvan) -ge 1 ]] && efibootmgr -v | grep Simurvan | grep -qi "$(lsblk -n -o PARTUUID /dev/vda5)" &&
        pass "the firmware entry points at Simurvan's own EFI partition" || fail "firmware entry" "$(efibootmgr -v)"
    out=$(simurvan boot config 2>&1) && grep -q 'Simurvan, then Windows' <<<"$out" &&
        pass "simurvan boot config finds Windows again" || fail "boot config" "$out"
    doc=$(simurvan doctor 2>&1)
    echo "$doc" >"$STATE/doctor"
    ! grep -q '^\[FAIL\] \(root-fs\|rollback\|boot\)' <<<"$doc" &&
        grep -q '^\[ ok \] boot .*firmware entry in order.*this boot came through Limine' <<<"$doc" &&
        pass "doctor: root, rollback and boot checks pass on the encrypted root" || fail "doctor" "$(grep -v '^\[ ok' <<<"$doc" | tr '\n' ';')"
    # A snapshot, a change after it, then a rollback to the snapshot.
    local n
    n=$(snapper -c root create -p -d "e2e before the change" 2>&1)
    echo "e2e" >/etc/simurvan-e2e-change
    sync
    o=$(simurvan rollback "$n" 2>&1; echo "exit=$?")
    grep -q 'exit=0' <<<"$o" && pass "rollback to snapshot $n prepared on the encrypted root" || fail "rollback" "$o"
    echo 2 >"$STATE/stage"
    sync
    say "E2E-STAGE-DONE 1"
    systemctl reboot
}

stage2() {
    root_on_luks && pass "boot 2: the passphrase opened the root again" || fail "encrypted root, boot 2" "$(findmnt -n -o SOURCE /)"
    [[ ! -e /etc/simurvan-e2e-change ]] && pass "the change after the snapshot is gone: the rollback worked inside LUKS" ||
        fail "rollback result" "$(ls -la /etc/simurvan-e2e-change)"
    setvar LoaderEntryOneShot windows
    [[ $(efivar LoaderEntryOneShot) == windows ]] && pass "Windows asked for the next boot (one-shot)" || fail "one-shot" "$(efivar LoaderEntryOneShot)"
    echo 3 >"$STATE/stage"
    finish
    say "E2E-STAGE-DONE 2"
    systemctl reboot
}

case $stage in
    1) stage1 ;;
    2) stage2 ;;
    *) say "nothing left to do" ;;
esac
