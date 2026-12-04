#!/usr/bin/env bash
# packaging/hardware-coverage.sh (ADR 0044) on a copy of packaging/, against
# a file:// archive with made-up databases and a made-up linux whose modules
# are built here (gcc: an object with a .modinfo section is all depmod and
# modinfo read). No root, no network. The real data is tested by cargo test
# (crates/simurvan-install-core/src/hardware_coverage.rs).
# Needs bash, gcc, zstd, tar, kmod (depmod, modinfo), python3, curl.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PATH=$PATH:/usr/sbin:/sbin
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 12 <<<"$out")"
    fi
}
refuse() { # refuse <name> <pattern> <cmd...>: must fail, saying pattern
    local name=$1 pat=$2 out
    shift 2
    if out=$("$@" 2>&1) || ! grep -qE -- "$pat" <<<"$out"; then
        FAIL=$((FAIL + 1)); printf 'FAIL %s (accepted, or refused for another reason)\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    else PASS=$((PASS + 1)); fi
}
has() { grep -qxF -- "$1" "$2"; }
hasnt() { ! grep -qxF -- "$1" "$2"; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
DAY=2026/11/29
KVER=9.9.9-test1-1
A=$work/archive/$DAY

# ---------------------------------------------------------- the kernel
# module NAME DIR MODINFO...: kernel/DIR/NAME.ko.zst with those entries.
mods=$work/pkg/usr/lib/modules/$KVER
module() {
    local name=$1 dir=$2 c=$work/src/$1.c
    shift 2
    mkdir -p "$work/src" "$mods/kernel/$dir"
    {
        printf '%s\n' "${EXTRA:-}"
        printf '__attribute__((section(".modinfo"), used, aligned(1))) static const char m[] = "license=GPL'
        printf '\\0%s' "$@"
        printf '\\0";\n'
    } >"$c"
    gcc -c -o "$work/src/$name.ko" "$c" && zstd -qf "$work/src/$name.ko" -o "$mods/kernel/$dir/$name.ko.zst"
}
module i915 drivers/gpu/drm/i915 \
    'alias=pci:v00008086d00007D67sv*sd*bc03sc*i*' 'alias=pci:v00008086d00007D67sv00001028sd*bc03sc*i*' \
    'firmware=i915/test_dmc.bin' 'firmware=i915/gone.bin'
module bochs drivers/gpu/drm/tiny 'alias=pci:v00001234d00001111sv*sd*bc*sc*i*'
module drm_helper drivers/gpu/drm 'firmware=never/read.bin'
module thunderbolt drivers/thunderbolt 'alias=pci:v*d*sv*sd*bc0Csc03i40*' 'alias=pci:v00008086d00001513sv00002222sd00001111bc08sc80i00*'
# A Wi-Fi driver whose firmware is named by a module it needs (as ath12k's
# is by ath12k), with an older firmware API than it asks for.
EXTRA='int fake_core_init(void) { return 1; }
__attribute__((section("__ksymtab_strings"), used, aligned(1))) static const char ks[] = "fake_core_init";' \
    module fakecore net/wireless 'firmware=regulatory.db' 'firmware=fake/WCN0000/*'
EXTRA='extern int fake_core_init(void); int probe(void) { return fake_core_init(); }' \
    module fakewifi drivers/net/wireless/fake 'alias=pci:v000017CBd00001107sv*sd*bc*sc*i*' \
    'firmware=iwlwifi-so-a0-gf-a0-c99.ucode' 'firmware=mrvl/pcie8897_uapsta.bin'
module btusb drivers/bluetooth 'alias=usb:v8087p0036d*dc*dsc*dp*ic*isc*ip*in*' 'firmware=intel/ibt-0040-0041.sfi'
# Outside every directory of scope.conf: never read.
module e1000e drivers/net/ethernet/intel/e1000e 'alias=pci:v00008086d000010D3sv*sd*bc*sc*i*'
# A built-in Wi-Fi driver: its alias and firmware come from the kernel image.
printf 'kernel/drivers/net/wireless/built/builtwifi.ko\n' >"$mods/modules.builtin"
printf 'builtwifi.alias=pci:v000010ECd00008922sv*sd*bc*sc*i*\0builtwifi.firmware=rtw89/rtw8922a_fw.bin\0' >"$mods/modules.builtin.modinfo"
printf '7.3' >"$mods/pkgbase"
tar --zstd -cf "$work/linux.pkg" -C "$work/pkg" usr || exit 1
SUM=$(sha256sum "$work/linux.pkg" | cut -d' ' -f1)

# ---------------------------------------------------------- the archive
# desc DIR NAME VERSION [FIELD VALUE...]: a database entry.
desc() {
    local d=$1 name=$2 ver=$3
    shift 3
    mkdir -p "$d/$name-${ver#*:}"
    {
        printf '%%NAME%%\n%s\n\n%%VERSION%%\n%s\n\n' "$name" "$ver"
        while (($#)); do printf '%%%s%%\n%s\n\n' "$1" "$2"; shift 2; done
    } >"$d/$name-${ver#*:}/desc"
}
# files DIR PKG-VER PATH...: a files-database entry.
files() {
    local d=$1/$2
    shift 2
    mkdir -p "$d"
    printf '%%FILES%%\n%s\n' "$@" >"$d/files"
}
db() { tar -czf "$2" -C "$1" .; }
make_day() {
    rm -rf "$work/db" && mkdir -p "$work/db"/{core,extra,corefiles,extrafiles} "$A/core/os/x86_64" "$A/extra/os/x86_64"
    desc "$work/db/core" linux 9.9.9.test1-1 FILENAME linux-9.9.9.test1-1-x86_64.pkg.tar.zst SHA256SUM "${1:-$SUM}"
    desc "$work/db/core" linux-firmware 20991231-1 DEPENDS "$(printf 'linux-firmware-intel\nlinux-firmware-atheros')"
    desc "$work/db/core" linux-firmware-intel 20991231-1
    # A package whose name starts like the kernel's: never mistaken for it.
    desc "$work/db/core" linux-api-headers 9.9-1
    desc "$work/db/extra" nvidia-open 620.1.2-3
    files "$work/db/corefiles" linux-firmware-intel-20991231-1 usr/lib/firmware/ usr/lib/firmware/i915/test_dmc.bin.zst \
        usr/lib/firmware/iwlwifi-so-a0-gf-a0-c86.ucode.zst usr/lib/firmware/iwlwifi-so-a0-gf-a0-c100.ucode.zst \
        usr/lib/firmware/intel/ibt-0040-0041.sfi.zst
    files "$work/db/corefiles" linux-firmware-atheros-20991231-1 usr/lib/firmware/fake/WCN0000/amss.bin.zst
    files "$work/db/corefiles" linux-firmware-marvell-20991231-1 usr/lib/firmware/mrvl/pcie8897_uapsta.bin.zst
    files "$work/db/corefiles" wireless-regdb-2099-1 usr/lib/firmware/regulatory.db
    files "$work/db/extrafiles" linux-firmware-realtek-x-20991231-1 usr/lib/firmware/rtw89/rtw8922a_fw.bin.xz
    db "$work/db/core" "$A/core/os/x86_64/core.db"
    db "$work/db/corefiles" "$A/core/os/x86_64/core.files"
    db "$work/db/extra" "$A/extra/os/x86_64/extra.db"
    db "$work/db/extrafiles" "$A/extra/os/x86_64/extra.files"
    cp "$work/linux.pkg" "$A/core/os/x86_64/linux-9.9.9.test1-1-x86_64.pkg.tar.zst"
}
make_day
readme() { # readme VERSION COUNT: NVIDIA's README with COUNT GPUs
    {
        printf 'NVIDIA Linux Open GPU Kernel Module Source\n\nThis is the source release of the NVIDIA Linux open GPU kernel modules,\nversion %s.\n\n' "$1"
        printf '| Product Name | PCI ID |\n| --- | --- |\n'
        for ((i = 0; i < $2; i++)); do printf '| NVIDIA Test %d | %04X |\n' "$i" $((0x2b80 + i)); done
        printf '| NVIDIA Test sub | 2B80 10DE 1234 |\n\nAfter the table.\n'
    } >"$work/nv-$1.md"
}
readme 620.1.2 120

rm -rf "$work/p" && mkdir -p "$work/p"
cp -a "$ROOT/packaging/." "$work/p/"
sed -i "s|^SNAPSHOT=.*|SNAPSHOT=$DAY|" "$work/p/snapshot.conf"
rm -f "$work/p/hardware-coverage/linux.tsv"
OUT=$work/p/hardware-coverage/linux.tsv
gen() { HWCOV_ARCHIVE_URL=file://$work/archive HWCOV_NVIDIA_README="file://$work/nv-@VERSION@.md" bash "$work/p/hardware-coverage.sh" "$@"; }

check "a day is read" gen "$OUT"
check "the snapshot and the kernel are named" has "snapshot	$DAY" "$OUT"
check "with the package's SHA-256" has "linux	9.9.9.test1-1	$SUM" "$OUT"
check "linux-firmware's parts are the base set's" bash -c "grep -P '^base-firmware' '$OUT' | cut -f2 | tr '\n' ' ' | grep -qx 'linux-firmware-atheros linux-firmware-intel '"
check "a GPU id with its class" has "pci	i915	8086	7d67	03...." "$OUT"
check "a subsystem's alias is the same id, once" bash -c "[[ \$(grep -c '^pci	i915	8086	7d67' '$OUT') == 1 ]]"
check "a class-only alias is any vendor and device" has "pci	thunderbolt	*	*	0c0340" "$OUT"
check "an alias with no class takes scope.conf's, marked" has "pci	fakewifi	17cb	1107	~0280.." "$OUT"
check "a virtual GPU is read too" has "pci	bochs	1234	1111	~03...." "$OUT"
check "a built-in driver is read from the kernel image" has "pci	builtwifi	10ec	8922	~0280.." "$OUT"
check "its firmware too, from extra.files, .xz" has "fw-package	builtwifi	linux-firmware-realtek-x" "$OUT"
check "outside scope.conf: not read" hasnt "driver	e1000e	kernel/drivers/net/ethernet/intel/e1000e" "$OUT"
check "a module with no PCI id is not a driver" bash -c "! grep -q '^driver	drm_helper' '$OUT'"
check "unless scope.conf names it (btusb)" has "driver	btusb	kernel/drivers/bluetooth" "$OUT"
check "btusb's firmware package" has "fw-package	btusb	linux-firmware-intel" "$OUT"
check "firmware by exact name" has "fw-package	i915	linux-firmware-intel" "$OUT"
check "firmware no package has is said" has "fw-missing	i915	i915/gone.bin" "$OUT"
check "a module's firmware includes what the modules it needs name" has "fw-package	fakewifi	wireless-regdb" "$OUT"
check "a directory pattern" has "fw-package	fakewifi	linux-firmware-atheros" "$OUT"
check "an older firmware API is what the driver loads" bash -c "grep -qx 'fw-package	fakewifi	linux-firmware-intel' '$OUT' && ! grep -q 'fw-missing	fakewifi	iwlwifi' '$OUT'"
check "a part the base set lacks is named" has "fw-package	fakewifi	linux-firmware-marvell" "$OUT"
check "NVIDIA's README ids, the subsystem row once" bash -c "[[ \$(grep -c '^pci	nvidia	10de	' '$OUT') == 120 ]] && grep -qx 'pci	nvidia	10de	2b80	~03....' '$OUT'"
cp "$OUT" "$work/first.tsv"
gen "$OUT" >"$work/second.log" 2>&1
check "a second run changes nothing" bash -c "grep -q ': unchanged' '$work/second.log' && cmp -s '$OUT' '$work/first.tsv'"
check "sorted the same way every time" bash -c "grep -n '^driver' '$OUT' | cut -f2 | head -n -1 | LC_ALL=C sort -c"

make_day 0000000000000000000000000000000000000000000000000000000000000000
refuse "a kernel package that is not the database's: refused" 'does not have the SHA-256' gen "$work/x.tsv"
check "and nothing written" test ! -e "$work/x.tsv"
make_day
readme 620.1.2 5
refuse "NVIDIA's table not found: refused" 'lists 5 GPUs' gen "$work/x.tsv"
readme 620.9.9 120 && cp "$work/nv-620.9.9.md" "$work/nv-620.1.2.md"
refuse "another version's README: refused" 'not the one of 620.1.2' gen "$work/x.tsv"
readme 620.1.2 120
printf 'module  nosuchmodule  0d11..\n' >>"$work/p/hardware-coverage/scope.conf"
refuse "scope.conf naming a module the kernel lacks: refused" 'nosuchmodule' gen "$work/x.tsv"
cp "$ROOT/packaging/hardware-coverage/scope.conf" "$work/p/hardware-coverage/scope.conf"
sed -i "s|^SNAPSHOT=.*|SNAPSHOT=2026/11/30|" "$work/p/snapshot.conf"
refuse "a day not in the archive: refused" 'cannot download' gen "$work/x.tsv"

# A new kernel with a new Wi-Fi driver: the run says what came.
sed -i "s|^SNAPSHOT=.*|SNAPSHOT=$DAY|" "$work/p/snapshot.conf"
module newwifi drivers/net/wireless/new 'alias=pci:v000014C3d00007935sv*sd*bc*sc*i*'
tar --zstd -cf "$work/linux.pkg" -C "$work/pkg" usr || exit 1
SUM=$(sha256sum "$work/linux.pkg" | cut -d' ' -f1)
make_day
gen "$OUT" >"$work/third.log" 2>&1
check "a new driver is said" grep -q '^    + driver newwifi' "$work/third.log"
check "with its ids" grep -q '^    + pci newwifi	14c3	7935' "$work/third.log"
check "and written" has "pci	newwifi	14c3	7935	~0280.." "$OUT"

# ---------------------------------------------------- the real file's place
# The weekly snapshot move makes the data again and commits it.
W=$ROOT/.github/workflows/move-snapshot.yml
check "move-snapshot.yml runs the script after the move" bash -c "grep -q 'bash packaging/hardware-coverage.sh' '$W'"
check "and commits what it wrote" bash -c "grep -E '^ +git add ' '$W' | grep -q 'packaging/hardware-coverage/linux.tsv'"
check "the committed data is the snapshot's" bash -c "grep -qx \"snapshot	\$(sed -n 's/^SNAPSHOT=//p' '$ROOT/packaging/snapshot.conf')\" '$ROOT/packaging/hardware-coverage/linux.tsv'"

printf 'hardware_coverage_test: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL == 0 ]]
