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

# esp_add_options ISO WORDS: append WORDS to the options of the ISO's
# default entry, in the ESP's copy systemd-boot reads. The ISO's menu is
# hidden (ADR 0026), so the tests put their boot parameters (script=, a
# serial console) here instead of typing them at the menu.
esp_add_options() {
    local esp entry
    esp=$(esp_of "$1") || return 1
    entry=$(mktemp)
    if ! { mtype -i "$esp" ::/loader/entries/01-simurvan.conf >"$entry" &&
        grep -q '^options ' "$entry" &&
        sed -i "s|^options .*|& $2|" "$entry" &&
        mcopy -o -i "$esp" "$entry" ::/loader/entries/01-simurvan.conf; }; then
        printf 'error: cannot add boot options to the Simurvan entry of %s\n' "$1" >&2
        rm -f -- "$entry"
        return 1
    fi
    rm -f -- "$entry"
}
