# shellcheck shell=bash
# ADR 0041 and ADR 0048: the boot screen's frame handed on to the desktop,
# proven by the ISO E2E. Test-only: nothing here is on the image.
#
# The screen is the proof (check_handoff.py --held: QEMU's screen every
# 0.1 s from the boot screen to the login screen, and from the password to
# the desktop, never a console frame). This file holds the two halves
# around it:
#
# Guest (iso-guest.sh, dual-guest.sh; served to the guest by the runners):
#   e2e_handoff_hops ROOT    what the installed system at ROOT carries of
#                            each hop of ADR 0041, as one line
#                            "retain=yes closefb=no ...", read from its unit
#                            files, greetd's configuration, the binaries'
#                            own strings and /proc/cmdline. The guests say
#                            it as "E2E-HANDOFF-HOPS <line>" on the serial
#                            console.
#   e2e_desktop_layers USER  0 once USER's newest Hyprland lists both of
#                            the shell's layers (simurvan-island,
#                            simurvan-rail): the desktop is on the screen.
#
# Runner (iso-x86_64.sh, dualboot-x86_64.sh), after the VM stopped:
#   e2e_handoff_verdict TSV LOG
#                            the verdict on boot 1's handoff, one line that
#                            starts PASS, MEASURE or FAIL. FAIL (exit 1)
#                            only when the guest said every hop is built
#                            and the screen still showed a console frame:
#                            until then a frame not held is a measurement
#                            (exit 0), never a red check (ADR 0048).
#
# The hops (ADR 0041's decisions 1 to 4), each a fact the installed system
# either carries or not:
#   retain       plymouth-quit.service quits with `--retain-splash`
#                (its effective ExecStart, drop-ins included)
#   closefb      Simurvan's Plymouth closes its last framebuffer instead of
#                removing it: its DRM renderer carries CLOSEFB
#                (DRM_IOCTL_MODE_CLOSEFB, Linux 6.8)
#   vt_graphics  greetd leaves the VT in graphics mode: the configuration
#                greetd.service runs with says `keep_graphics_mode = true`
#                in [terminal], and the greetd binary knows that key
#   same_vt      greetd's VT is the one Plymouth held (tty1, or the
#                plymouth.tty= on the command line), and is the active VT
#                once the login screen is up
#   adopt        Hyprland adopts a lit display: aquamarine knows
#                SIMURVAN_ADOPT_FRAME and both the greeter and the session
#                set it
#   leave        the greeter's Hyprland leaves its last frame as it exits:
#                aquamarine carries CLOSEFB too
#
# Stand-ins for tests (tests/handoff_test.sh): ROOT is a fake root; its
# proc/cmdline and sys/class/tty/tty0/active are read when they exist.
# HANDOFF_CHECK names check_handoff.py (default: beside this file).

E2E_HANDOFF_HOPS=(retain closefb vt_graphics same_vt adopt leave)

_handoff_unit_files() { # _handoff_unit_files ROOT UNIT: the unit's file and drop-ins, in systemd's order
    local root=$1 unit=$2 d f name
    local -A drop=()
    for d in usr/lib run etc; do
        [[ -f $root/$d/systemd/system/$unit ]] && f=$root/$d/systemd/system/$unit
    done
    [[ -n ${f:-} ]] && printf '%s\n' "$f"
    # A drop-in of one name in /etc wins over /run, which wins over /usr/lib;
    # they apply in the order of their names.
    for d in usr/lib run etc; do
        for f in "$root/$d/systemd/system/$unit.d"/*.conf; do
            [[ -f $f ]] || continue
            name=${f##*/}
            drop[$name]=$f
        done
    done
    for name in $(printf '%s\n' "${!drop[@]}" | LC_ALL=C sort); do
        printf '%s\n' "${drop[$name]}"
    done
}

_handoff_execstart() { # _handoff_execstart ROOT UNIT: its effective ExecStart= lines, one per line
    local root=$1 unit=$2 f line
    local -a cmds=()
    while IFS= read -r f; do
        while IFS= read -r line; do
            line=${line#"${line%%[![:space:]]*}"}
            [[ $line == ExecStart=* ]] || continue
            line=${line#ExecStart=}
            if [[ -z $line ]]; then
                cmds=()
            else
                cmds+=("$line")
            fi
        done <"$f"
    done < <(_handoff_unit_files "$root" "$unit")
    ((${#cmds[@]})) && printf '%s\n' "${cmds[@]}"
    return 0
}

_handoff_greetd_config() { # _handoff_greetd_config ROOT: the configuration greetd.service runs with
    local root=$1 cmd conf=/etc/greetd/config.toml
    cmd=$(_handoff_execstart "$root" greetd.service | tail -n 1)
    if [[ $cmd =~ (--config|-c)[[:space:]=]+([^[:space:]]+) ]]; then
        conf=${BASH_REMATCH[2]}
    fi
    printf '%s\n' "$root/${conf#/}"
}

_handoff_terminal() { # _handoff_terminal FILE KEY: KEY's value in [terminal] of a greetd TOML, quotes and comments off
    awk -v key="$2" '
        /^[[:space:]]*\[/ { inside = ($0 ~ /^[[:space:]]*\[terminal\][[:space:]]*(#.*)?$/); next }
        inside {
            line = $0
            sub(/#.*/, "", line)
            if (match(line, "^[[:space:]]*" key "[[:space:]]*=")) {
                v = substr(line, RLENGTH + 1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
                gsub(/"/, "", v)
                print v
                exit
            }
        }' "$1" 2>/dev/null
}

_handoff_has() { # _handoff_has STRING FILE...: some FILE holds STRING (binary files too)
    local s=$1 f
    shift
    for f in "$@"; do
        [[ -f $f ]] && grep -aqF -- "$s" "$f" && return 0
    done
    return 1
}

_handoff_yes() { if "$@"; then echo yes; else echo no; fi; }

_handoff_retain() {
    _handoff_execstart "$1" plymouth-quit.service | grep -E '(^|[[:space:]/-])plymouth[[:space:]]' | grep -qE '[[:space:]]quit([[:space:]]|$)' &&
        _handoff_execstart "$1" plymouth-quit.service | grep -qE '[[:space:]]--retain-splash([[:space:]]|$)'
}

_handoff_vt_graphics() {
    local conf
    conf=$(_handoff_greetd_config "$1")
    [[ $(_handoff_terminal "$conf" keep_graphics_mode) == true ]] && _handoff_has keep_graphics_mode "$1/usr/bin/greetd"
}

_handoff_same_vt() {
    local root=$1 conf vt tty=tty1 cmdline active
    conf=$(_handoff_greetd_config "$root")
    vt=$(_handoff_terminal "$conf" vt)
    [[ $vt =~ ^[0-9]+$ ]] || return 1
    cmdline=$(cat "$root/proc/cmdline" 2>/dev/null)
    if [[ " $cmdline " =~ [[:space:]]plymouth\.tty=(/dev/)?(tty[0-9]+)[[:space:]] ]]; then
        tty=${BASH_REMATCH[2]}
    fi
    [[ $tty == "tty$vt" ]] || return 1
    if [[ -f $root/sys/class/tty/tty0/active ]]; then
        active=$(cat "$root/sys/class/tty/tty0/active" 2>/dev/null)
        [[ $active == "tty$vt" ]] || return 1
    fi
    return 0
}

_handoff_adopt() {
    local root=$1
    _handoff_has SIMURVAN_ADOPT_FRAME "$root"/usr/lib/libaquamarine.so* &&
        _handoff_has SIMURVAN_ADOPT_FRAME "$root/usr/share/simurvan/bin/greeter" &&
        _handoff_has SIMURVAN_ADOPT_FRAME "$root/usr/share/simurvan/bin/session"
}

e2e_handoff_hops() { # e2e_handoff_hops ROOT: "retain=yes|no closefb=... vt_graphics=... same_vt=... adopt=... leave=..."
    local root=${1%/}
    printf 'retain=%s closefb=%s vt_graphics=%s same_vt=%s adopt=%s leave=%s\n' \
        "$(_handoff_yes _handoff_retain "$root")" \
        "$(_handoff_yes _handoff_has CLOSEFB "$root/usr/lib/plymouth/renderers/drm.so")" \
        "$(_handoff_yes _handoff_vt_graphics "$root")" \
        "$(_handoff_yes _handoff_same_vt "$root")" \
        "$(_handoff_yes _handoff_adopt "$root")" \
        "$(_handoff_yes _handoff_has CLOSEFB "$root"/usr/lib/libaquamarine.so*)"
}

e2e_desktop_layers() { # e2e_desktop_layers USER: 0 when USER's newest Hyprland lists both shell layers
    local user=$1 run sig lay
    run=/run/user/$(id -u "$user" 2>/dev/null) || return 1
    sig=$(find "$run/hypr" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' 2>/dev/null | sort -n | tail -n1 | cut -d' ' -f2)
    [[ -n $sig ]] || return 1
    lay=$(runuser -u "$user" -- env XDG_RUNTIME_DIR="$run" HYPRLAND_INSTANCE_SIGNATURE="$sig" hyprctl layers 2>/dev/null) || return 1
    grep -q 'namespace: simurvan-island' <<<"$lay" && grep -q 'namespace: simurvan-rail' <<<"$lay"
}

e2e_handoff_verdict() { # e2e_handoff_verdict TSV LOG: PASS|MEASURE|FAIL line; 1 only for FAIL
    local tsv=$1 log=$2 check hops='' line h missing='' verdict rc
    check=${HANDOFF_CHECK:-$(dirname -- "${BASH_SOURCE[0]}")/check_handoff.py}
    # The guest's last word on its hops (a boot says it once).
    line=$(grep -a 'E2E-HANDOFF-HOPS ' "$log" 2>/dev/null | tail -n 1 | tr -d '\r')
    [[ -n $line ]] && hops=${line##*E2E-HANDOFF-HOPS }
    for h in "${E2E_HANDOFF_HOPS[@]}"; do
        [[ " $hops " == *" $h=yes "* ]] || missing+=" $h"
    done
    if [[ ! -s $tsv ]]; then
        verdict="not watched (no $(basename -- "$tsv"))"
        rc=1
    else
        verdict=$(python3 "$check" --held "$tsv" 2>&1)
        rc=$?
    fi
    if ((rc == 0)); then
        echo "PASS boot 1 held the boot screen's frame to the desktop, no console frame (ADR 0041): $verdict; hops: ${hops:-not said}"
        return 0
    fi
    if [[ -n $missing ]]; then
        echo "MEASURE boot 1 did not hold its frame to the desktop, as expected until every hop of ADR 0041 is built (missing:$missing; ADR 0048): $verdict"
        return 0
    fi
    echo "FAIL boot 1 did not hold its frame to the desktop though every hop of ADR 0041 is built ($hops): $verdict"
    return 1
}
