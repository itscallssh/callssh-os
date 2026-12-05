#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ and backticks, as the files hold them
# The login screen's launcher (system/usr/share/simurvan/bin/greeter, ADR 0014,
# ADR 0036) with stand-ins for Hyprland, hyprctl, qs, agreety and the
# journal: the graphical greeter runs when it can, every failure ends at the
# text login, never at nothing, and a greeter that runs but shows nothing
# is caught by the watchdog, retried once in software and remembered for
# that GPU only.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
GREETER=$ROOT/system/usr/share/simurvan/bin/greeter
CLIENT_ENV=$ROOT/system/usr/share/simurvan/bin/client-env
GREETER_LUA=$ROOT/system/usr/share/simurvan/greeter/hyprland.lua
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

work=$(mktemp -d)
trap '[[ -n ${KEEP:-} ]] || rm -rf -- "$work"' EXIT
bin=$work/bin
mkdir -p "$bin"
# Hyprland: writes its instance as greeter/hyprland.lua does, keeps its own
# environment, then as HYPR_MODE says: "draws" (the greeter's layer is
# there, then a login ends it with $HYPR_RC), "nothing" (runs, shows
# nothing, until stopped), "quiet" (ends with 0, never shown).
cat >"$bin/Hyprland" <<'S'
#!/usr/bin/env bash
echo "$*" >"$WORK/hyprland-args"
env | sort >"$WORK/hyprland-env"
echo sig-1 >"$SIMURVAN_GREETER_STATE/instance"
case ${HYPR_MODE:-draws} in
    draws)
        touch "$WORK/drawn"
        sleep 0.7
        [[ -n ${HYPR_GREETER_FAILS:-} ]] && echo 1 >"$SIMURVAN_GREETER_STATE/failed"
        exit "${HYPR_RC:-0}"
        ;;
    nothing)
        trap 'echo TERM >"$WORK/hyprland-stopped"; exit 0' TERM
        while :; do sleep 0.1; done
        ;;
    quiet) exit 0 ;;
esac
S
cat >"$bin/hyprctl" <<'S'
#!/usr/bin/env bash
[[ $HYPRLAND_INSTANCE_SIGNATURE == sig-1 ]] || exit 1
case $* in
    "-j layers")
        if [[ -e $WORK/drawn ]]; then
            echo '{"Virtual-1":{"levels":{"3":[{"address":"0x1","namespace": "simurvan-greeter"}]}}}'
        else
            echo '{"Virtual-1":{"levels":{}}}'
        fi
        ;;
    "-j clients") echo '[]' ;;
esac
S
printf '#!/bin/sh\nexit 0\n' >"$bin/qs"
cat >"$bin/agreety" <<'S'
#!/usr/bin/env bash
echo "$*" >"$WORK/agreety-args"
S
# systemd-cat: runs the command after --; without one, keeps what it reads.
cat >"$bin/journal" <<'S'
#!/usr/bin/env bash
tag=
while (($#)); do
    case $1 in
        -t) tag=$2; shift 2 ;;
        -p) shift 2 ;;
        --) shift; exec "$@" ;;
        *) shift ;;
    esac
done
while IFS= read -r l; do echo "$tag: $l" >>"$WORK/journal"; done
S
# client-env from the checkout (installed 755; 644 here).
printf '#!/bin/sh\nexec bash %q "$@"\n' "$CLIENT_ENV" >"$bin/client-env"
chmod +x "$bin"/*

run() { # run [VAR=value...]: the launcher with the stand-ins
    rm -f -- "$work/hyprland-args" "$work/agreety-args" "$work/hyprland-env" "$work/drawn" "$work/hyprland-stopped" "$work/journal"
    env -i PATH="$bin:/usr/bin:/bin" WORK="$work" XDG_RUNTIME_DIR="$work/run" HOME=/ \
        SIMURVAN_SYS="$work/sys" SIMURVAN_GREETER_LIB="$work/lib" SIMURVAN_JOURNAL=journal \
        SIMURVAN_CLIENT_ENV_CMD="$bin/client-env" SIMURVAN_GREETER_WAIT=2 "$@" bash "$GREETER" 2>"$work/stderr"
}
gpu() { # gpu DRIVER VENDOR DEVICE: card0 of the fake machine
    rm -rf -- "$work/sys"
    mkdir -p "$work/sys/class/drm/card0/device" "$work/sys/class/drm/card0-Virtual-1" "$work/sys/bus/pci/drivers/$1"
    ln -s "$work/sys/bus/pci/drivers/$1" "$work/sys/class/drm/card0/device/driver"
    echo "$2" >"$work/sys/class/drm/card0/device/vendor"
    echo "$3" >"$work/sys/class/drm/card0/device/device"
}
in_env() { grep -qx -- "$1" "$work/hyprland-env"; }
no_env() { ! grep -q -- "^$1=" "$work/hyprland-env"; }
text_login() { grep -qx -- '--cmd /usr/share/simurvan/bin/session' "$work/agreety-args"; }
no_text_login() { test ! -e "$work/agreety-args"; }

mkdir -p "$work/run"
gpu virtio-pci 0x1af4 0x1050
run
check "a good login: exits 0" test $? -eq 0
check "Hyprland got the greeter's config" grep -qx -- '--config /usr/share/simurvan/greeter/hyprland.lua' "$work/hyprland-args"
check "no text login" no_text_login
check "an ordinary GPU: nothing in software" no_env SIMURVAN_CLIENT_SOFTWARE
check "the greeter has a home of its own, not /" in_env "HOME=$work/run/simurvan-greeter/home"
check "and its caches under it" test -d "$work/run/simurvan-greeter/home/.cache"
check "nothing remembered" test ! -e "$work/lib/drew-nothing" -a ! -e "$work/lib/software"

# VMware's GPU (vmwgfx): the greeter draws in software, Hyprland does not.
gpu vmwgfx 0x15ad 0x0405
run
check "vmwgfx: the greeter's clients draw in software" in_env SIMURVAN_CLIENT_SOFTWARE=1
for v in LIBGL_ALWAYS_SOFTWARE QT_QUICK_BACKEND GSK_RENDERER; do
    check "vmwgfx: Hyprland itself never gets $v" no_env "$v"
done
check "vmwgfx: drawn, no text login" no_text_login
gpu virtio-pci 0x1af4 0x1050

run HYPR_RC=3
check "Hyprland failing: the text login" text_login
check "says why" grep -q 'Hyprland exited with 3' "$work/stderr"
check "in the journal too" grep -q '^simurvan-greeter: the graphical login could not start (Hyprland exited with 3)' "$work/journal"

run HYPR_GREETER_FAILS=1
check "the greeter failing: the text login" text_login

run
check "the next start tries the graphical login again" no_text_login

run HYPR_MODE=quiet
check "a greeter that ends before it is on the screen: the text login" text_login

# The watchdog: a greeter that runs and shows nothing.
t0=$SECONDS
run HYPR_MODE=nothing
check "drew nothing: the text login" text_login
check "within the wait and a short stop ($((SECONDS - t0)) s)" test $((SECONDS - t0)) -le 8
check "Hyprland was stopped first" test -e "$work/hyprland-stopped"
check "the journal names the GPU" grep -qx 'simurvan-greeter: the graphical login drew nothing (GPU: virtio-pci 0x1af4:0x1050)' "$work/journal"
check "remembered for the next start" grep -qx 'virtio-pci 0x1af4:0x1050' "$work/lib/drew-nothing"
check "not yet as software" test ! -e "$work/lib/software"

run
check "the next start: once more in software" in_env SIMURVAN_CLIENT_SOFTWARE=1
check "says so" grep -q 'drew nothing at its last start (GPU: virtio-pci 0x1af4:0x1050); trying once more with software rendering' "$work/journal"
check "it drew: kept for this GPU" grep -qx 'virtio-pci 0x1af4:0x1050' "$work/lib/software"
check "and the retry is over" test ! -e "$work/lib/drew-nothing"
check "Hyprland still never draws in software" no_env LIBGL_ALWAYS_SOFTWARE

run
check "kept: the start after that is in software too" in_env SIMURVAN_CLIENT_SOFTWARE=1
check "without a retry" test ! -e "$work/lib/drew-nothing"

gpu i915 0x8086 0x46a6
run
check "a new GPU: drawn with it again" no_env SIMURVAN_CLIENT_SOFTWARE
check "the old GPU's memory is gone" test ! -e "$work/lib/software"
check "and the journal says why" grep -q 'the GPU changed (was: virtio-pci 0x1af4:0x1050; now: i915 0x8086:0x46a6)' "$work/journal"

# Nothing drawn, then nothing in software either: software is kept and
# every start still ends at a login.
run HYPR_MODE=nothing
run HYPR_MODE=nothing
check "the retry drew nothing either: the text login" text_login
check "software is kept for that GPU" grep -qx 'i915 0x8086:0x46a6' "$work/lib/software"
check "no retry left" test ! -e "$work/lib/drew-nothing"
rm -rf -- "${work:?}/lib"

# A state directory it cannot write: still a login.
mkdir -p "$work/ro" && chmod 555 "$work/ro"
run HYPR_MODE=nothing SIMURVAN_GREETER_LIB="$work/ro/lib"
check "an unwritable memory: still the text login" text_login
chmod 755 "$work/ro"

rm "$bin/qs"
run
check "quickshell missing: the text login" text_login
check "without starting Hyprland" test ! -e "$work/hyprland-args"

# The greeter's Hyprland must leave when the greeter does: since Hyprland
# 0.55 `hyprctl dispatch` takes a Lua dispatcher, and the bare word exit
# is an error that leaves a black screen instead of the text login.
check "the greeter's Hyprland exits with a Lua dispatcher" grep -qF 'hyprctl dispatch \"hl.dsp.exit()\"' "$GREETER_LUA"
no_bare_exit() { ! grep -qE 'hyprctl dispatch (exit|\\"exit)' "$GREETER_LUA"; }
check "never with the bare word" no_bare_exit
check "qs starts through client-env" grep -qF '/usr/share/simurvan/bin/client-env "' "$GREETER_LUA"
check "qs's output goes to the journal" grep -qF 'systemd-cat -t simurvan-greeter-qs -- /usr/share/simurvan/bin/client-env' "$GREETER_LUA"
check "the instance is written for the watchdog" grep -qF '$SIMURVAN_GREETER_STATE/instance' "$GREETER_LUA"
check "the greeter's layer is the one the watchdog looks for" grep -qF 'WlrLayershell.namespace: "simurvan-greeter"' "$ROOT/shell/greeter/Greeter.qml"

# ADR 0040: one night from the boot screen to the login screen. The
# console's colour 0 (the kernel's command line, as the installer and the
# machine state write it) and the greeter's Hyprland background are the
# same colour, the middle of the boot screen's gradient; the greeter's
# window is transparent and rises over it.
STATE_RS=$ROOT/crates/simurvan-system/src/state.rs
STEPS_RS=$ROOT/crates/simurvan-install-core/src/steps.rs
SCRIPT=$ROOT/system/usr/share/simurvan/boot/plymouth/simurvan.script
# The machine state's parameters (CMDLINE_PARAMS), one a line.
params() { sed -n '/^pub const CMDLINE_PARAMS/,/^];/p' "$STATE_RS" | grep -oP '^ +"\K[^"]+(?=",$)'; }
# colour N of the palette those parameters give (0 based), as hex.
colour() { # colour <N>
    local c out=''
    for c in red grn blu; do
        out+=$(printf '%02x' "$(params | grep -oP "^vt\\.default_$c=\\K[0-9,]+\$" | cut -d, -f$(($1 + 1)))")
    done
    printf '%s\n' "$out"
}
night=$(colour 0)
check "the machine state gives the console's colour 0" test "$night" = 0a1027
for p in $(params | grep -E '^vt\.default_(red|grn|blu)='); do
    check "the installer's command line has $p" grep -qE "pub const QUIET: &str = \".* $p( |\")" "$STEPS_RS"
done
check "the palette parameters are three" test "$(params | grep -cE '^vt\.default_(red|grn|blu)=[0-9,]+$')" = 3
check "the greeter's Hyprland shows the same night" grep -qF "background_color = \"rgb($night)\"" "$GREETER_LUA"
# Within 1 of it on each channel (the script's colours are fractions).
near_middle() {
    python3 - "$SCRIPT" "$night" <<'PY'
import re
import sys

text = open(sys.argv[1]).read()
top = [float(v) for v in re.search(r"SetBackgroundTopColor\(([^)]*)\)", text).group(1).split(",")]
bottom = [float(v) for v in re.search(r"SetBackgroundBottomColor\(([^)]*)\)", text).group(1).split(",")]
night = bytes.fromhex(sys.argv[2])
sys.exit(0 if all(abs((t + b) / 2 * 255 - n) <= 1 for t, b, n in zip(top, bottom, night)) else 1)
PY
}
check "the night is the middle of the boot screen's gradient" near_middle
check "the greeter's window is transparent over it" grep -qF 'color: "transparent"' "$ROOT/shell/greeter/Greeter.qml"
check "and its background rises with the rest" grep -qF 'id: face' "$ROOT/shell/greeter/Greeter.qml"

# ADR 0040, decision 6: before Plymouth quits, the console's framebuffer is
# painted the same night (console-night, from plymouth-quit.service), so
# the console never shows an unpainted, all-zero buffer.
NIGHT_SH=$ROOT/system/usr/share/simurvan/bin/console-night
QUIT_CONF=$ROOT/system/usr/lib/systemd/system/plymouth-quit.service.d/simurvan-night.conf
check "console-night's pixel is the night, XRGB8888 (blue, green, red, unused)" \
    test "$(bash "$NIGHT_SH" --pixel | cut -c1-6)" = "${night:4:2}${night:2:2}${night:0:2}"
check "Plymouth's quit paints it first, and never fails for it" grep -qx 'ExecStartPre=-/usr/share/simurvan/bin/console-night' "$QUIT_CONF"
nwork=$(mktemp -d)
fbsys=$nwork/sys/class/graphics/fb0
mkdir -p -- "$fbsys"
paint() { # paint <bpp> <w,h> <stride>: run console-night on a stand-in framebuffer
    printf '%s\n' "$1" >"$fbsys/bits_per_pixel"
    printf '%s\n' "$2" >"$fbsys/virtual_size"
    printf '%s\n' "$3" >"$fbsys/stride"
    : >"$nwork/fb0"
    SIMURVAN_SYS=$nwork/sys SIMURVAN_FB=$nwork/fb0 bash "$NIGHT_SH"
}
paint 32 640,400 2560
check "a 32-bit framebuffer is painted whole (stride x height)" test "$(stat -c %s "$nwork/fb0")" = $((2560 * 400))
check "every pixel is the night" python3 -c '
import sys
d = open(sys.argv[1], "rb").read()
sys.exit(0 if d and all(d[i:i + 3] == bytes.fromhex(sys.argv[2]) for i in range(0, len(d), 4)) else 1)' \
    "$nwork/fb0" "${night:4:2}${night:2:2}${night:0:2}"
paint 32 640,400 2600
check "a padded stride is covered too" test "$(stat -c %s "$nwork/fb0")" = $((2600 * 400))
paint 16 640,400 1280
check "a 16-bit framebuffer is left alone" test ! -s "$nwork/fb0"
paint 32 640,400 100
check "a stride shorter than a row is left alone" test ! -s "$nwork/fb0"
rm -f -- "$nwork/fb0"
check "no framebuffer: nothing written, no failure" env "SIMURVAN_SYS=$nwork/sys" "SIMURVAN_FB=$nwork/fb0" bash "$NIGHT_SH"
check "and nothing created" test ! -e "$nwork/fb0"

# ADR 0048: before Plymouth lets go, systemd's status lines are turned off
# (SIGRTMIN+21), so nothing is printed on the console it shows next; only
# PID 1, and only when it is systemd.
init_stub() { # init_stub <comm>: a stand-in init that writes "got" on SIGRTMIN+21
    mkdir -p -- "$nwork/proc/$1"
    bash -c 'trap "echo got >\"$0\"; exit 0" SIGRTMIN+21; while :; do sleep 0.05; done' "$nwork/signalled" &
    stub=$!
    mkdir -p -- "$nwork/proc/$stub"
    printf '%s\n' "$1" >"$nwork/proc/$stub/comm"
    sleep 0.3
}
init_stub systemd
SIMURVAN_SYS=$nwork/sys SIMURVAN_FB=$nwork/fb0 SIMURVAN_PROC=$nwork/proc SIMURVAN_INIT_PID=$stub bash "$NIGHT_SH"
for _ in $(seq 1 40); do [[ -s $nwork/signalled ]] && break; sleep 0.05; done
check "systemd's status lines are turned off before the quit (SIGRTMIN+21 to PID 1)" grep -qx got "$nwork/signalled"
kill "$stub" 2>/dev/null; wait "$stub" 2>/dev/null
rm -f -- "$nwork/signalled"
init_stub bash
SIMURVAN_SYS=$nwork/sys SIMURVAN_FB=$nwork/fb0 SIMURVAN_PROC=$nwork/proc SIMURVAN_INIT_PID=$stub bash "$NIGHT_SH"
sleep 0.3
check "a PID 1 that is not systemd is not signalled" test ! -e "$nwork/signalled"
kill "$stub" 2>/dev/null; wait "$stub" 2>/dev/null
check "a missing PID 1 is no failure" env "SIMURVAN_SYS=$nwork/sys" "SIMURVAN_FB=$nwork/fb0" "SIMURVAN_PROC=$nwork/proc" SIMURVAN_INIT_PID=999999999 bash "$NIGHT_SH"
check "console-night signals before it paints (the order in the script)" python3 -c '
import sys
t = open(sys.argv[1]).read()
sys.exit(0 if 0 < t.index("kill -s SIGRTMIN+21") < t.index("head -c \"$total\"") else 1)' "$NIGHT_SH"
rm -rf -- "$nwork"

# ADR 0048: the login screen leaves its VT the paper it ends on. Colour 7
# of the palette is Chini's base, the login screen's and the desktop's
# Hyprland's first colour; console-paper clears the VT with colour 7
# behind it when the login screen launches the desktop.
PAPER_SH=$ROOT/system/usr/share/simurvan/bin/console-paper
paper=$(grep -oP '^base *= *"#\K[0-9A-Fa-f]{6}' "$ROOT/themes/chini.toml" | tr 'A-F' 'a-f')
check "colour 7 is Chini's base, the login screen's paper" test "$(colour 7)" = "$paper"
check "colours 1 to 6 are the kernel's own" test "$(colour 1)$(colour 2)$(colour 3)$(colour 4)$(colour 5)$(colour 6)" = aa000000aa00aa55000000aaaa00aa00aaaa
check "the login screen leaves the paper as it launches the desktop" python3 -c '
import re, sys
t = open(sys.argv[1]).read()
m = re.search(r"function onReadyToLaunch\(\) \{(.*?)\n        \}", t, re.S)
sys.exit(0 if m and "consolePaper.running = true" in m.group(1) and "launchTimer.start()" in m.group(1) else 1)' "$ROOT/shell/greeter/Greeter.qml"
check "through console-paper" grep -qF 'Process { id: consolePaper; command: ["/usr/share/simurvan/bin/console-paper"] }' "$ROOT/shell/greeter/Greeter.qml"
pwork=$(mktemp -d)
: >"$pwork/tty"
SIMURVAN_TTY=$pwork/tty bash "$PAPER_SH"
check "console-paper: default attributes, colour 7 behind, cleared, cursor home" test "$(od -An -c "$pwork/tty" | tr -s ' \n' ' ')" = " 033 [ 0 ; 4 7 m 033 [ 2 J 033 [ H "
check "console-paper: no VT number, nothing done, no failure" env -u XDG_VTNR bash "$PAPER_SH"
check "console-paper: a VT it cannot write is no failure" env SIMURVAN_TTY=/nonexistent/tty1 bash "$PAPER_SH"
check "console-paper: an odd VT number is ignored" env XDG_VTNR='1;rm' bash "$PAPER_SH"
rm -rf -- "$pwork"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
