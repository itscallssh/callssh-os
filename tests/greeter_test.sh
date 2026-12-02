#!/usr/bin/env bash
# The login screen's launcher (system/usr/share/simurvan/bin/greeter, ADR 0014)
# with stand-ins for Hyprland, qs and agreety: the graphical greeter runs
# when it can, and every failure ends at the text login, never at nothing.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
GREETER=$ROOT/system/usr/share/simurvan/bin/greeter
GREETER_LUA=$ROOT/system/usr/share/simurvan/greeter/hyprland.lua
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
bin=$work/bin
mkdir -p "$bin"
# Hyprland: exits with $HYPR_RC; with HYPR_GREETER_FAILS, the greeter
# inside it "failed" the way greeter/hyprland.lua records it.
cat >"$bin/Hyprland" <<'S'
#!/usr/bin/env bash
echo "$*" >"$WORK/hyprland-args"
echo "${QT_QUICK_BACKEND:-}/${GSK_RENDERER:-}" >"$WORK/hyprland-env"
[[ -n ${HYPR_GREETER_FAILS:-} ]] && echo 1 >"$SIMURVAN_GREETER_STATE/failed"
exit "${HYPR_RC:-0}"
S
printf '#!/bin/sh\nexit 0\n' >"$bin/qs"
cat >"$bin/agreety" <<'S'
#!/usr/bin/env bash
echo "$*" >"$WORK/agreety-args"
S
chmod +x "$bin"/*

run() { # run [VAR=value...]: the launcher with the stand-ins, fresh state
    rm -f -- "$work/hyprland-args" "$work/agreety-args" "$work/hyprland-env"
    env -i PATH="$bin:/usr/bin:/bin" WORK="$work" XDG_RUNTIME_DIR="$work/run" \
        SIMURVAN_SYS="$work/sys" "$@" bash "$GREETER" 2>"$work/stderr"
}

mkdir -p "$work/run"
run
check "a good login: exits 0" test $? -eq 0
check "Hyprland got the greeter's config" grep -qx -- '--config /usr/share/simurvan/greeter/hyprland.lua' "$work/hyprland-args"
check "no text login" test ! -e "$work/agreety-args"
check "an ordinary GPU: Qt and GTK draw on it" grep -qx / "$work/hyprland-env"

# VMware's GPU (vmwgfx): software rendering before Hyprland starts.
mkdir -p "$work/sys/class/drm/card0/device" "$work/sys/bus/pci/drivers/vmwgfx"
ln -s "$work/sys/bus/pci/drivers/vmwgfx" "$work/sys/class/drm/card0/device/driver"
run
check "vmwgfx: Qt and GTK draw in software" grep -qx software/cairo "$work/hyprland-env"
rm -rf -- "$work/sys"

run HYPR_RC=3
check "Hyprland failing: the text login" grep -qx -- '--cmd /usr/share/simurvan/bin/session' "$work/agreety-args"
check "says why" grep -q 'Hyprland exited with 3' "$work/stderr"

run HYPR_GREETER_FAILS=1
check "the greeter failing: the text login" grep -qx -- '--cmd /usr/share/simurvan/bin/session' "$work/agreety-args"

run
check "the next start tries the graphical login again" test ! -e "$work/agreety-args"

rm "$bin/qs"
run
check "quickshell missing: the text login" grep -qx -- '--cmd /usr/share/simurvan/bin/session' "$work/agreety-args"
check "without starting Hyprland" test ! -e "$work/hyprland-args"

# The greeter's Hyprland must leave when the greeter does: since Hyprland
# 0.55 `hyprctl dispatch` takes a Lua dispatcher, and the bare word exit
# is an error that leaves a black screen instead of the text login.
check "the greeter's Hyprland exits with a Lua dispatcher" grep -qF 'hyprctl dispatch \"hl.dsp.exit()\"' "$GREETER_LUA"
no_bare_exit() { ! grep -qE 'hyprctl dispatch (exit|\\"exit)' "$GREETER_LUA"; }
check "never with the bare word" no_bare_exit

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
