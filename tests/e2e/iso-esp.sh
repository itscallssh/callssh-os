# shellcheck shell=bash
# The ISO's EFI system partition (its El Torito UEFI image, what OVMF
# starts from a CD), for the ISO end-to-end tests. Sourced; needs sfdisk,
# mtools and python3, and MTOOLS_SKIP_CHECK=1.

# The ESP of ISO as an mtools image spec (ISO@@OFFSET).
esp_of() {
    local off
    off=$(sfdisk -J -- "$1" | python3 -c '
import json, sys
t = json.load(sys.stdin)["partitiontable"]
for p in t["partitions"]:
    if p["type"].lower() in ("ef", "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"):
        print(p["start"] * t.get("sectorsize", 512)); break')
    [[ -n $off ]] || { printf 'error: no EFI system partition in %s\n' "$1" >&2; return 1; }
    printf '%s@@%s' "$1" "$off"
}

# esp_add_options ISO WORDS: append WORDS to the command line of the ISO's
# Simurvan entry, in the ESP's limine.conf, the copy Limine reads (ADR 0021,
# amendment of 2026-12-01). The ISO's menu is hidden (ADR 0026), so the
# tests put their boot parameters (script=, a serial console) here instead
# of typing them at the menu.
esp_add_options() {
    local esp conf
    esp=$(esp_of "$1") || return 1
    conf=$(mktemp)
    if ! { mtype -i "$esp" ::/EFI/BOOT/limine.conf >"$conf" &&
        awk -v add="$2" '
            /^\/Simurvan$/ { f = 1; print; next }
            /^\// { f = 0 }
            f && /^    cmdline: / { sub(/[[:space:]]*$/, ""); $0 = $0 " " add; n++ }
            { print }
            END { exit n == 1 ? 0 : 1 }' "$conf" >"$conf.new" &&
        mcopy -o -i "$esp" "$conf.new" ::/EFI/BOOT/limine.conf; }; then
        printf 'error: cannot add boot options to the Simurvan entry of %s\n' "$1" >&2
        rm -f -- "$conf" "$conf.new"
        return 1
    fi
    rm -f -- "$conf" "$conf.new"
}
