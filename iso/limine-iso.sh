#!/usr/bin/env bash
# Put Limine in place of systemd-boot on the ISO (ADR 0021, amendment of
# 2026-12-01). iso/build.sh runs it between mkarchiso's two passes, after
# mkarchiso has written its systemd-boot entries (UUID filled in) and its
# ESP image, and before the medium's manifest is made.
#
#   iso/limine-iso.sh TREE EFIBOOT LIMINE_SHARE WALLPAPER
#
# TREE          the ISO 9660 tree (mkarchiso's work/iso)
# EFIBOOT       the ESP image firmware starts (mkarchiso's work/efiboot.img)
# LIMINE_SHARE  /usr/share/limine of the pinned limine package
# WALLPAPER     Simurvan's menu wallpaper (system/usr/share/simurvan/boot/limine.png)
#
# Writes EFI/BOOT/limine.conf from TREE/loader/entries/*.conf (the entries
# of ADR 0026, one source), replaces EFI/BOOT/BOOT{X64,IA32}.EFI with
# Limine's, adds limine/simurvan.png and removes loader/, in TREE and in
# EFIBOOT alike, then reads EFIBOOT back. Needs mtools.

set -Eeuo pipefail
shopt -s inherit_errexit nullglob

die() { printf 'limine-iso: %s\n' "$*" >&2; exit 1; }
(($# == 4)) || die "usage: limine-iso.sh TREE EFIBOOT LIMINE_SHARE WALLPAPER"
TREE=$1 IMG=$2 SHARE=$3 WALL=$4
export MTOOLS_SKIP_CHECK=1
for c in mcopy mtype mmd mdeltree mdir; do
    command -v "$c" >/dev/null || die "$c not found (install mtools)"
done
[[ -d $TREE/loader/entries ]] || die "no systemd-boot entries in $TREE/loader/entries (did mkarchiso run its UEFI boot mode?)"
[[ -f $IMG ]] || die "no ESP image at $IMG"
[[ -s $WALL ]] || die "no wallpaper at $WALL"

# Simurvan's look in Limine's menu: the same values as LOOK in
# crates/simurvan-system/src/limine.rs (tests/iso_limine_test.sh compares).
LOOK='interface_branding: Simurvan
interface_branding_colour: 1D44C2
interface_help_hidden: yes
wallpaper: boot():/limine/simurvan.png
wallpaper_style: centered
backdrop: F6F3EC
term_foreground: 13203F
term_foreground_bright: 1D44C2
term_background: 80F6F3EC
term_palette: 13203F;B3261E;23774A;9A5B00;1D44C2;7B2E8F;0A6E6D;D6DCE8
term_palette_bright: 5D6785;8E1D17;1A6440;7A4800;15339A;5E2070;08585A;FFFDF8
terse: yes'

conf=$(mktemp)
grubcfg=$(mktemp)
trap 'rm -f -- "$conf" "$conf.back" "$grubcfg"' EXIT
# The same entries as a GRUB menu, read by tools that start an ISO through
# their own GRUB instead of its firmware loader: Ventoy (its GRUB2 mode, and
# its fallback when normal mode cannot chain-load Limine), and GRUB-based
# multiboot sticks (loopback.cfg). Nothing on the ISO runs GRUB itself; the
# live initramfs then finds the ISO file (hooks/simurvan-medium).
{
    printf '%s\n' '# Simurvan live ISO, written by iso/limine-iso.sh: the Limine entries for' \
        '# GRUB-based USB tools (Ventoy, loopback.cfg). Limine boots the ISO itself.' \
        'set default=0' 'set timeout=3'
} >"$grubcfg"
{
    printf '%s\n' '# Simurvan live ISO (ADR 0021, 0026), written by iso/build.sh from' \
        '# iso/profile/efiboot/loader/entries. Nothing shows; a key pressed in the' \
        '# first second opens the menu.' \
        'timeout: 1' 'quiet: yes'
    printf '%s\n' "$LOOK"
} >"$conf"

entries=("$TREE"/loader/entries/*.conf)
((${#entries[@]})) || die "no entries in $TREE/loader/entries"
mapfile -t entries < <(printf '%s\n' "${entries[@]}" | LC_ALL=C sort)
for e in "${entries[@]}"; do
    title=$(sed -n 's/^title[[:space:]]\{1,\}//p' "$e")
    linux=$(sed -n 's/^linux[[:space:]]\{1,\}//p' "$e")
    options=$(sed -n 's/^options[[:space:]]\{1,\}//p' "$e")
    options=${options%"${options##*[![:space:]]}"}
    mapfile -t initrds < <(sed -n 's/^initrd[[:space:]]\{1,\}//p' "$e")
    [[ -n $title && -n $linux && -n $options ]] || die "${e##*/}: needs title, linux and options"
    (($(grep -c '^linux[[:space:]]' "$e") == 1)) || die "${e##*/}: more than one linux line"
    [[ $title != *[/\\#]* ]] || die "${e##*/}: title '$title' has a character Limine reads as a path"
    ! grep -qE "%[A-Z_]+%" -- "$e" || die "${e##*/}: a placeholder is left: $(grep -oE "%[A-Z_]+%" -- "$e" | head -n1)"
    [[ -f $TREE/${linux#/} ]] || die "${e##*/}: $linux is not on the ISO"
    printf '\n/%s\n    protocol: linux\n    path: boot():/%s\n' "$title" "${linux#/}" >>"$conf"
    for i in "${initrds[@]}"; do
        [[ -f $TREE/${i#/} ]] || die "${e##*/}: $i is not on the ISO"
        printf '    module_path: boot():/%s\n' "${i#/}" >>"$conf"
    done
    printf '    cmdline: %s\n' "$options" >>"$conf"
    {
        printf '\nmenuentry "%s" {\n' "$title"
        printf '    linux /%s %s\n' "${linux#/}" "$options"
        printf '    initrd'
        for i in "${initrds[@]}"; do printf ' /%s' "${i#/}"; done
        printf '\n}\n'
    } >>"$grubcfg"
done

# Limine's binaries for every UEFI architecture the ISO carries. archiso
# names them BOOTx64.EFI and BOOTIA32.EFI, Limine BOOTX64.EFI and
# BOOTIA32.EFI; the names on the ISO are kept (FAT ignores case).
bins=()
for b in "$TREE"/EFI/BOOT/[Bb][Oo][Oo][Tt]*.[Ee][Ff][Ii]; do
    name=${b##*/}
    [[ -s $SHARE/${name^^} ]] || die "the ISO has EFI/BOOT/$name but limine ships no $SHARE/${name^^}"
    bins+=("$name")
done
[[ " ${bins[*]^^} " == *' BOOTX64.EFI '* ]] || die "no EFI/BOOT/BOOTX64.EFI in $TREE"

# The ISO 9660 tree.
for name in "${bins[@]}"; do install -m644 -- "$SHARE/${name^^}" "$TREE/EFI/BOOT/$name"; done
install -m644 -- "$conf" "$TREE/EFI/BOOT/limine.conf"
install -D -m644 -- "$WALL" "$TREE/limine/simurvan.png"
install -D -m644 -- "$grubcfg" "$TREE/boot/grub/grub.cfg"
install -D -m644 -- "$grubcfg" "$TREE/boot/grub/loopback.cfg"
rm -rf -- "$TREE/loader"

# The ESP image.
for name in "${bins[@]}"; do mcopy -o -i "$IMG" "$SHARE/${name^^}" "::/EFI/BOOT/$name"; done
mcopy -o -i "$IMG" "$conf" ::/EFI/BOOT/limine.conf
mdir -i "$IMG" ::/limine >/dev/null 2>&1 || mmd -i "$IMG" ::/limine
mcopy -o -i "$IMG" "$WALL" ::/limine/simurvan.png
if mdir -i "$IMG" ::/loader >/dev/null 2>&1; then mdeltree -i "$IMG" ::/loader; fi

# Read the ESP image back: what firmware starts is what was meant.
same() { mtype -i "$IMG" "::/$1" >"$conf.back" 2>/dev/null && cmp -s -- "$conf.back" "$2"; }
for name in "${bins[@]}"; do same "EFI/BOOT/$name" "$SHARE/${name^^}" || die "the ESP image's EFI/BOOT/$name is not Limine's"; done
same EFI/BOOT/limine.conf "$conf" || die "the ESP image's limine.conf is not the one written"
same limine/simurvan.png "$WALL" || die "the ESP image's wallpaper is not Simurvan's"
! mdir -i "$IMG" ::/loader >/dev/null 2>&1 || die "systemd-boot's loader/ is still in the ESP image"
for e in "${entries[@]}"; do
    while read -r f; do
        same "${f#/}" "$TREE/${f#/}" || die "the ESP image's ${f#/} differs from the ISO's (Limine reads it from there)"
    done < <(sed -n 's/^\(linux\|initrd\)[[:space:]]\{1,\}//p' "$e")
done
printf 'limine-iso: %s with %d entries, binaries %s\n' "EFI/BOOT/limine.conf" "${#entries[@]}" "${bins[*]}"
