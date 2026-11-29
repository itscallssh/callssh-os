#!/usr/bin/env bash
# The login screen's launcher (system/usr/lib/simurvan/greeter, ADR 0014)
# with stand-ins for Hyprland, qs and agreety: the graphical greeter runs
# when it can, and every failure ends at the text login, never at nothing.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
GREETER=$ROOT/system/usr/lib/simurvan/greeter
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
# inside it "failed" the way greeter.lua records it.
cat >"$bin/Hyprland" <<'S'
#!/usr/bin/env bash
echo "$*" >"$WORK/hyprland-args"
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
    rm -f -- "$work/hyprland-args" "$work/agreety-args"
    env -i PATH="$bin:/usr/bin:/bin" WORK="$work" XDG_RUNTIME_DIR="$work/run" \
        SIMURVAN_SESSION=/usr/lib/simurvan/session "$@" bash "$GREETER" 2>"$work/stderr"
}

mkdir -p "$work/run"
run
check "a good login: exits 0" test $? -eq 0
check "Hyprland got the greeter's config" grep -qx -- '--config /usr/share/simurvan/hypr/greeter.lua' "$work/hyprland-args"
check "no text login" test ! -e "$work/agreety-args"

run HYPR_RC=3
check "Hyprland failing: the text login" grep -qx -- '--cmd /usr/lib/simurvan/session' "$work/agreety-args"
check "says why" grep -q 'Hyprland exited with 3' "$work/stderr"

run HYPR_GREETER_FAILS=1
check "the greeter failing: the text login" grep -qx -- '--cmd /usr/lib/simurvan/session' "$work/agreety-args"

run
check "the next start tries the graphical login again" test ! -e "$work/agreety-args"

rm "$bin/qs"
run
check "quickshell missing: the text login" grep -qx -- '--cmd /usr/lib/simurvan/session' "$work/agreety-args"
check "without starting Hyprland" test ! -e "$work/hyprland-args"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
