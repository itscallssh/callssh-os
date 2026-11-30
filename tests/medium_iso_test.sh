#!/usr/bin/env bash
# The medium check (ADR 0025) on a real ISO, made by xorriso with the boot
# options mkarchiso uses (bios.syslinux, an appended EFI partition) and read
# back with bsdtar, as iso/build.sh does. xorriso writes a boot information
# table into isolinux.bin as it makes the ISO, so that one file is not on
# the medium byte for byte as built: the check must still call the medium
# good, and still call it bad for a changed byte anywhere, a false table,
# a changed manifest or another key. Minutes faster than ISO E2E, which
# found this on 2026-12-01.
# Needs xorriso, bsdtar, gpg, gpgv and syslinux's isolinux.bin and
# isohdpfx.bin; INSTALLER is the simurvan-installer binary (default
# target/debug). Writes only to a temporary directory.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
INSTALLER=${INSTALLER:-$ROOT/target/debug/simurvan-installer}
SYSLINUX=${SYSLINUX:-/usr/lib/syslinux/bios}
PASS=0 FAIL=0

for f in "$INSTALLER" "$SYSLINUX/isolinux.bin" "$SYSLINUX/isohdpfx.bin"; do
    [[ -f $f ]] || { echo "missing: $f"; exit 1; }
done
for c in xorriso bsdtar gpg gpgv python3; do
    command -v "$c" >/dev/null || { echo "missing: $c"; exit 1; }
done

W=$(mktemp -d)
trap 'chmod -R u+w "$W" 2>/dev/null; rm -rf -- "$W"' EXIT

good() { # good <name> <medium>
    local out
    if out=$("$INSTALLER" --medium-verify "$2" "$W/key.gpg" 2>&1) && grep -q 'as built' <<<"$out"; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1)); printf 'FAIL %s (refused)\n%s\n' "$1" "$out"
    fi
}
bad() { # bad <name> <pattern> <medium> [keyring]
    local out
    if out=$("$INSTALLER" --medium-verify "$3" "${4:-$W/key.gpg}" 2>&1) || ! grep -qE -- "$2" <<<"$out"; then
        FAIL=$((FAIL + 1)); printf 'FAIL %s (accepted, or refused for another reason)\n%s\n' "$1" "$out"
    else
        PASS=$((PASS + 1))
    fi
}
# changed <file> <offset> [xor]: a fresh copy of the read-back medium
# with one byte of <file> changed; prints its path.
changed() {
    local d
    d=$(mktemp -d "$W/changed.XXXXXX") || return 1
    cp -a "$W/readback/." "$d" && chmod -R u+w "$d"
    python3 - "$d/$1" "$2" "${3:-1}" <<'EOF'
import sys
p, at, x = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
with open(p, "r+b") as f:
    f.seek(at)
    b = f.read(1)[0]
    f.seek(at)
    f.write(bytes([b ^ x]))
EOF
    echo "$d"
}

# The ISO's tree, as mkarchiso's first pass leaves it.
T=$W/iso
mkdir -p "$T/arch/x86_64" "$T/arch/boot/x86_64" "$T/boot/syslinux" "$T/EFI/BOOT" "$T/simurvan"
head -c 3000000 /dev/urandom >"$T/arch/x86_64/airootfs.sfs"
head -c 200000 /dev/urandom >"$T/arch/boot/x86_64/vmlinuz-linux"
cp "$SYSLINUX/isolinux.bin" "$SYSLINUX/isohdpfx.bin" "$T/boot/syslinux/"
printf 'loader\n' >"$T/EFI/BOOT/BOOTx64.EFI"
head -c 1048576 /dev/zero >"$W/efiboot.img"

"$INSTALLER" --medium-manifest "$T" >"$W/medium.sha256" || { echo "FAIL --medium-manifest"; exit 1; }
install -m644 "$W/medium.sha256" "$T/simurvan/medium.sha256"
grep -q '  boot/syslinux/isolinux.bin$' "$T/simurvan/medium.sha256" ||
    { echo "FAIL the manifest does not cover isolinux.bin"; exit 1; }

for k in key other; do
    install -d -m700 "$W/$k-gnupg"
    gpg --homedir "$W/$k-gnupg" --batch --passphrase '' \
        --quick-generate-key "Simurvan medium test ($k)" ed25519 sign never 2>/dev/null
    fpr=$(gpg --homedir "$W/$k-gnupg" --list-secret-keys --with-colons | awk -F: '/^fpr/ {print $10; exit}')
    gpg --homedir "$W/$k-gnupg" --batch --export "$fpr" >"$W/$k.gpg"
    [[ $k == key ]] && gpg --homedir "$W/$k-gnupg" --batch --quiet --local-user "$fpr" --detach-sign \
        --output "$T/simurvan/medium.sha256.sig" "$T/simurvan/medium.sha256"
    gpgconf --homedir "$W/$k-gnupg" --kill all 2>/dev/null || true
done

xorriso -as mkisofs -iso-level 3 -full-iso9660-filenames -joliet -joliet-long -rational-rock \
    -volid SIMURVAN_TEST -appid 'Simurvan installer' \
    -isohybrid-mbr "$T/boot/syslinux/isohdpfx.bin" --mbr-force-bootable -partition_offset 16 \
    -eltorito-boot boot/syslinux/isolinux.bin -eltorito-catalog boot/syslinux/boot.cat \
    -no-emul-boot -boot-load-size 4 -boot-info-table \
    -append_partition 2 C12A7328-F81F-11D2-BA4B-00A0C93EC93B "$W/efiboot.img" \
    -eltorito-alt-boot -e --interval:appended_partition_2:all:: -no-emul-boot -isohybrid-gpt-basdat \
    -output "$W/test.iso" "$T" >"$W/xorriso.log" 2>&1 || { cat "$W/xorriso.log"; echo "FAIL xorriso"; exit 1; }
install -d "$W/readback"
bsdtar -xf "$W/test.iso" -C "$W/readback" || { echo "FAIL bsdtar"; exit 1; }

# The premise: xorriso changed isolinux.bin (its boot information table).
if cmp -s "$T/boot/syslinux/isolinux.bin" "$W/readback/boot/syslinux/isolinux.bin"; then
    FAIL=$((FAIL + 1)); echo "FAIL xorriso left isolinux.bin as built (no boot information table?)"
else PASS=$((PASS + 1)); fi
cmp -s "$T/arch/x86_64/airootfs.sfs" "$W/readback/arch/x86_64/airootfs.sfs" ||
    { FAIL=$((FAIL + 1)); echo "FAIL the root image did not survive the ISO"; }

good "the ISO as made" "$W/readback"
bad "a changed byte of isolinux.bin's code" 'isolinux.bin is not as built' "$(changed boot/syslinux/isolinux.bin 3000)"
bad "a table that names another length" 'isolinux.bin .*names a length' "$(changed boot/syslinux/isolinux.bin 16)"
bad "a table with a wrong checksum" 'isolinux.bin .*checksum' "$(changed boot/syslinux/isolinux.bin 20)"
bad "a table that names another descriptor" 'isolinux.bin .*sector 16' "$(changed boot/syslinux/isolinux.bin 8)"
bad "a reserved byte of the table" 'isolinux.bin .*zeros' "$(changed boot/syslinux/isolinux.bin 40)"
bad "a changed byte of the root image" 'airootfs.sfs is not as built' "$(changed arch/x86_64/airootfs.sfs 2000000)"
bad "a changed byte of the kernel" 'vmlinuz-linux is not as built' "$(changed arch/boot/x86_64/vmlinuz-linux 100)"
bad "a changed manifest" 'medium.sha256 is not signed' "$(changed simurvan/medium.sha256 3)"
bad "another key" 'medium.sha256 is not signed' "$W/readback" "$W/other.gpg"
# The built image, never on an ISO, has syslinux's own table: refused.
d=$W/as-built
mkdir "$d" && cp -a "$W/readback/." "$d" && chmod -R u+w "$d" && cp "$T/boot/syslinux/isolinux.bin" "$d/boot/syslinux/isolinux.bin"
bad "isolinux.bin as built, not as on an ISO" 'isolinux.bin .*boot information table' "$d"

echo "medium on a real ISO: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
