#!/bin/bash
# repo_hygiene_test.sh: no build leftovers in git (ADR 0027 decision 1).
# Refuses tracked Python wheels and bytecode, and any tracked file over
# 1 MiB outside docs/assets/ (pictures for the docs). A big file that must
# be in git is added to ALLOWED below with a reason.
# Also keeps docs/ISO.md's *Virtual machines* section true to the code:
# every GPU quirk the machine layer writes is named there, and so are the
# installer's memory and disk minimums and the watchdogs' waits.
set -euo pipefail
cd "$(dirname "$0")/.."
LIMIT=$((1024 * 1024))
ALLOWED=()   # path patterns, e.g. 'docs/assets/*'
fail=0
while IFS= read -r -d '' f; do
    case "$f" in
    *.whl | *.pyc | */__pycache__/* | __pycache__/*)
        echo "FAIL: build leftover tracked: $f"
        fail=1
        continue
        ;;
    docs/assets/*) continue ;;
    esac
    for a in "${ALLOWED[@]}"; do
        # shellcheck disable=SC2053
        [[ $f == $a ]] && continue 2
    done
    [ -f "$f" ] || continue
    size=$(stat -c %s -- "$f")
    if [ "$size" -gt "$LIMIT" ]; then
        echo "FAIL: $f is $size bytes (over 1 MiB, outside docs/assets/)"
        fail=1
    fi
done < <(git ls-files -z)

# docs/ISO.md, section "Virtual machines" (gap 14).
doc=docs/ISO.md
# One line, spaces squeezed: a phrase is found however the text wraps.
vm=$(sed -n '/^## Virtual machines$/,/^## /p' "$doc" | tr -s ' \n' '  ')
[ -n "$vm" ] || { echo "FAIL: $doc has no '## Virtual machines' section"; fail=1; }
quirks=$(grep -oP 'quirk\\t\K[a-z0-9_-]+' crates/simurvan-cli/src/machine.rs | sort -u)
[ -n "$quirks" ] || { echo "FAIL: no quirk found in machine.rs (has its format changed?)"; fail=1; }
for q in $quirks; do
    grep -qE "quirk ${q}([^A-Za-z0-9_-]|$)" <<<"$vm" || { echo "FAIL: GPU quirk '$q' (machine.rs) is not named in $doc's Virtual machines"; fail=1; }
done
gib() { # gib FILE CONST: the constant written as `N << 30`, in GiB
    grep -oP "pub const $2: u64 = \K[0-9]+(?= << 30;)" "$1"
}
want() { # want TEXT WHAT
    grep -qF -- "$1" <<<"$vm" || { echo "FAIL: $doc's Virtual machines does not say '$1' ($2)"; fail=1; }
}
mem=$(gib crates/simurvan-install-core/src/preflight.rs MIN_MEMORY)
disk=$(gib crates/simurvan-install-core/src/disks.rs MIN_SIZE)
if [ -z "$mem" ] || [ -z "$disk" ]; then
    echo "FAIL: MIN_MEMORY or MIN_SIZE not found as 'N << 30'"
    fail=1
else
    want "| Memory | $mem GiB at least" "MIN_MEMORY"
    want "| Disk | $disk GiB at least" "MIN_SIZE"
fi
gw=$(grep -oP '^WAIT=\$\{SIMURVAN_GREETER_WAIT:-\K[0-9]+' system/usr/share/simurvan/bin/greeter)
sw=$(grep -oP '^WAIT=\$\{SIMURVAN_SHELL_WAIT:-\K[0-9]+' system/usr/share/simurvan/bin/shell-watch)
want "within ${gw:-?} s" "the login screen's watchdog, bin/greeter"
want "${sw:-?} s after the desktop starts" "the shell's watchdog, bin/shell-watch"

[ "$fail" = 0 ] && echo "PASS: repository hygiene"
exit "$fail"
