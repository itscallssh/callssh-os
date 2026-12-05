#!/usr/bin/env bash
# shellcheck disable=SC2016  # the greps below look for the scripts' literal text
# ADR 0041, ADR 0048: the ISO E2E's proof that the boot screen's frame is
# handed on to the desktop (tests/e2e/handoff-lib.sh, check_handoff.py
# --held), checked here before it runs in a VM:
#   - each hop's probe (e2e_handoff_hops) against fake roots: the repo's
#     own system/ tree as Simurvan ships it today, over Arch's builds and
#     over Simurvan's own (the strings its patches add, ADR 0049), and each
#     hop built or broken by hand;
#   - the runner's verdict (e2e_handoff_verdict): PASS when the screen held
#     the frame, MEASURE (never red) while a hop is missing, FAIL only when
#     every hop is built and a console frame still showed;
#   - the wiring: both guests say their hops and when the desktop is up,
#     both runners serve the file, watch boot 1 to the desktop and judge it;
#     iso-guest.sh writes nothing on tty1 while boot 1 is watched;
#   - the judge's night is the colour ADR 0040 paints.
# Needs bash, python3, coreutils; no root, no VM.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
E2E=$ROOT/tests/e2e
PASSED=0 FAILED=0
ok() { PASSED=$((PASSED + 1)); }
bad() { FAILED=$((FAILED + 1)); printf 'FAIL %s\n' "$1"; [[ -n ${2:-} ]] && printf '  %s\n' "$2"; }
check() { # check NAME CMD...
    local name=$1
    shift
    if "$@"; then ok; else bad "$name"; fi
}
same() { # same NAME GOT WANT
    if [[ $2 == "$3" ]]; then ok; else bad "$1" "got '$2', wanted '$3'"; fi
}

W=$(mktemp -d)
trap 'rm -rf -- "$W"' EXIT
# shellcheck source=tests/e2e/handoff-lib.sh
source "$E2E/handoff-lib.sh"

# --- the hops on a fake root ------------------------------------------------
# A root as an install has it: Arch's own units for Plymouth's quit and
# greetd (as their packages ship them), then the repo's system/ tree over
# them (greetd's drop-in and configuration, Plymouth's drop-in, the
# greeter and the session).
fresh() { # fresh DIR: a root as Simurvan ships it today
    local r=$1
    rm -rf -- "$r"
    mkdir -p -- "$r/usr/lib/systemd/system" "$r/proc" "$r/usr/bin" "$r/usr/lib/plymouth/renderers"
    printf '%s\n' '[Unit]' 'Description=Terminate Plymouth Boot Screen' '[Service]' 'ExecStart=-/usr/bin/plymouth quit' 'Type=oneshot' \
        >"$r/usr/lib/systemd/system/plymouth-quit.service"
    printf '%s\n' '[Unit]' 'Description=Greeter daemon' '[Service]' 'ExecStart=/usr/bin/greetd' >"$r/usr/lib/systemd/system/greetd.service"
    cp -a -- "$ROOT/system/." "$r/"
    printf 'greetd 0.10 [terminal] vt switch\n' >"$r/usr/bin/greetd"
    printf 'plymouth drm renderer RMFB\n' >"$r/usr/lib/plymouth/renderers/drm.so"
    printf 'aquamarine\n' >"$r/usr/lib/libaquamarine.so.9"
    printf 'quiet splash loglevel=3\n' >"$r/proc/cmdline"
}
hop() { # hop ROOT NAME: yes or no
    local line
    line=$(e2e_handoff_hops "$1")
    sed -n "s/.*\\b$2=\\([a-z]*\\).*/\\1/p" <<<"$line"
}
R=$W/root
fresh "$R"
same "Simurvan's system/ over Arch's Plymouth and greetd: it quits retaining, the rest needs Simurvan's builds" "$(e2e_handoff_hops "$R")" \
    "retain=yes closefb=no vt_graphics=no same_vt=yes adopt=no leave=no"
# Simurvan's Plymouth and greetd (ADR 0049): the renderer and the binary
# carry what their patches add (packaging/plymouth, packaging/greetd; their
# PKGBUILDs check the built files for it, tests/handoff_patches_test.sh the
# patches): the strings, taken from the patches themselves.
own=$R.own
fresh "$own"
grep '^+' "$ROOT/packaging/plymouth/closefb-retain-splash.patch" | grep -o '\[simurvan\] CLOSEFB[^"]*' >"$own/usr/lib/plymouth/renderers/drm.so"
grep '^+' "$ROOT/packaging/greetd/keep-graphics-mode.patch" | grep -o '"keep_graphics_mode"' >"$own/usr/bin/greetd"
same "Simurvan today (its system/ and its Plymouth and greetd): only Hyprland's hops are missing" "$(e2e_handoff_hops "$own")" \
    "retain=yes closefb=yes vt_graphics=yes same_vt=yes adopt=no leave=no"
rm -f -- "$own/usr/lib/systemd/system/plymouth-quit.service.d/simurvan-retain.conf"
same "without Simurvan's retain drop-in Plymouth quits as Arch's unit says" "$(hop "$own" retain)" no
same "the line names every hop the verdict asks for" "$(e2e_handoff_hops "$R" | sed 's/=[a-z]*//g')" "${E2E_HANDOFF_HOPS[*]}"
same "a trailing slash on the root is the same root" "$(e2e_handoff_hops "$R/")" "$(e2e_handoff_hops "$R")"

# retain: plymouth quit --retain-splash, drop-ins in systemd's order.
rm -f -- "$R/usr/lib/systemd/system/plymouth-quit.service.d/simurvan-retain.conf"
same "Arch's unit alone: no" "$(hop "$R" retain)" no
mkdir -p -- "$R/usr/lib/systemd/system/plymouth-quit.service.d"
printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=-/usr/bin/plymouth quit --retain-splash' \
    >"$R/usr/lib/systemd/system/plymouth-quit.service.d/50-retain.conf"
same "a drop-in that quits with --retain-splash: retain" "$(hop "$R" retain)" yes
mkdir -p -- "$R/etc/systemd/system/plymouth-quit.service.d"
printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=-/usr/bin/plymouth quit' >"$R/etc/systemd/system/plymouth-quit.service.d/50-retain.conf"
same "the admin's drop-in of the same name in /etc wins" "$(hop "$R" retain)" no
rm -f -- "$R/etc/systemd/system/plymouth-quit.service.d/50-retain.conf"
printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=-/usr/bin/plymouth quit' >"$R/usr/lib/systemd/system/plymouth-quit.service.d/90-later.conf"
same "a later drop-in that resets ExecStart takes it away" "$(hop "$R" retain)" no
rm -f -- "$R/usr/lib/systemd/system/plymouth-quit.service.d/90-later.conf"
printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=-/usr/bin/plymouth --retain-splash' >"$R/usr/lib/systemd/system/plymouth-quit.service.d/50-retain.conf"
same "--retain-splash without quit is not a quit" "$(hop "$R" retain)" no

# closefb: Plymouth's DRM renderer.
fresh "$R"
printf 'drm renderer CLOSEFB\n' >"$R/usr/lib/plymouth/renderers/drm.so"
same "Plymouth's renderer with CLOSEFB: closefb" "$(hop "$R" closefb)" yes
same "and only that hop" "$(e2e_handoff_hops "$R")" "retain=yes closefb=yes vt_graphics=no same_vt=yes adopt=no leave=no"

# vt_graphics: the configuration greetd.service really runs with, and a
# greetd that knows the key.
fresh "$R"
conf=$R/usr/share/simurvan/config/greetd.toml
check "Simurvan's configuration has the key" grep -qx 'keep_graphics_mode = true' "$conf"
same "the key without a greetd that knows it: no" "$(hop "$R" vt_graphics)" no
printf 'greetd keep_graphics_mode\n' >"$R/usr/bin/greetd"
same "the key and a greetd that knows it: vt_graphics" "$(hop "$R" vt_graphics)" yes
printf '%s\n' '[terminal]' 'vt = 1' '' '[default_session]' 'keep_graphics_mode = true' >"$conf"
same "the key outside [terminal]: no" "$(hop "$R" vt_graphics)" no
printf '%s\n' '[terminal]' 'vt = 1' '# keep_graphics_mode = true' >"$conf"
same "a key commented out: no" "$(hop "$R" vt_graphics)" no
printf '%s\n' '[terminal]' 'vt = 1' 'keep_graphics_mode = false' >"$conf"
same "the key false: no" "$(hop "$R" vt_graphics)" no
mkdir -p -- "$R/etc/greetd"
printf '%s\n' '[terminal]' 'vt = 1' 'keep_graphics_mode = true' >"$R/etc/greetd/config.toml"
same "a config.toml greetd is not started with does not count" "$(hop "$R" vt_graphics)" no
rm -f -- "$R/usr/lib/systemd/system/greetd.service.d/simurvan.conf"
same "without Simurvan's drop-in greetd reads /etc/greetd/config.toml" "$(hop "$R" vt_graphics)" yes

# same_vt: greetd's VT is Plymouth's, and the active one.
fresh "$R"
mkdir -p -- "$R/sys/class/tty/tty0"
echo tty1 >"$R/sys/class/tty/tty0/active"
same "greetd on tty1, Plymouth on tty1, tty1 active: same_vt" "$(hop "$R" same_vt)" yes
echo tty2 >"$R/sys/class/tty/tty0/active"
same "another VT active once the login screen is up: no" "$(hop "$R" same_vt)" no
echo tty1 >"$R/sys/class/tty/tty0/active"
printf 'quiet splash plymouth.tty=tty2\n' >"$R/proc/cmdline"
same "Plymouth asked for tty2 on the command line: no" "$(hop "$R" same_vt)" no
printf 'quiet splash plymouth.tty=/dev/tty1\n' >"$R/proc/cmdline"
same "plymouth.tty=/dev/tty1 is tty1" "$(hop "$R" same_vt)" yes
sed -i 's/^vt = 1$/vt = "next"/' "$R/usr/share/simurvan/config/greetd.toml"
same "greetd on the next free VT: no" "$(hop "$R" same_vt)" no

# adopt and leave: aquamarine, the greeter and the session.
fresh "$R"
printf 'aquamarine SIMURVAN_ADOPT_FRAME\n' >"$R/usr/lib/libaquamarine.so.9"
same "aquamarine alone: no adoption" "$(hop "$R" adopt)" no
echo 'export SIMURVAN_ADOPT_FRAME=1' >>"$R/usr/share/simurvan/bin/greeter"
same "and the greeter: still not the session" "$(hop "$R" adopt)" no
echo 'export SIMURVAN_ADOPT_FRAME=1' >>"$R/usr/share/simurvan/bin/session"
same "aquamarine, the greeter and the session: adopt" "$(hop "$R" adopt)" yes
same "adopting is not leaving" "$(hop "$R" leave)" no
printf 'aquamarine SIMURVAN_ADOPT_FRAME CLOSEFB\n' >"$R/usr/lib/libaquamarine.so.9"
same "aquamarine with CLOSEFB: leave" "$(hop "$R" leave)" yes

# --- the runner's verdict ---------------------------------------------------
tsv() { # tsv FILE ROWS...: a watch TSV ("seconds kind", "#mark seconds")
    local f=$1 r
    shift
    printf 'seconds\tkind\tblack\tmean\tpng\n' >"$f"
    for r in "$@"; do
        if [[ $r == '#'* ]]; then
            printf '# %s at %s\n' "$(cut -d' ' -f1 <<<"${r#\#}")" "$(cut -d' ' -f2 <<<"$r")" >>"$f"
        else
            printf '%s\t%s\t0\t0,0,0\t-\n' "${r% *}" "${r#* }" >>"$f"
        fi
    done
}
held_rows=('1.0 splash' '1.1 splash' '1.2 dark' '1.3 light' '#E2E-GREETER-READY 1.35' '#typed 3.0' '3.1 light' '3.2 light' '#E2E-DESKTOP-SHOWN 3.25' '3.3 light')
night_rows=('1.0 splash' '1.1 splash' '1.2 night' '1.3 light' '#E2E-GREETER-READY 1.35' '#typed 3.0' '3.1 night' '3.2 light' '#E2E-DESKTOP-SHOWN 3.25' '3.3 light')
tsv "$W/held.tsv" "${held_rows[@]}"
tsv "$W/night.tsv" "${night_rows[@]}"
all="retain=yes closefb=yes vt_graphics=yes same_vt=yes adopt=yes leave=yes"
today="retain=yes closefb=yes vt_graphics=yes same_vt=yes adopt=no leave=no"  # ADR 0049
printf 'E2E: PASS ...\r\nE2E: E2E-HANDOFF-HOPS %s\r\n' "$today" >"$W/today.log"
printf 'E2E: E2E-HANDOFF-HOPS %s\n' "$all" >"$W/all.log"
printf 'E2E: PASS ...\n' >"$W/silent.log"
verdict() { # verdict CODE START TSV LOG
    local out rc
    out=$(e2e_handoff_verdict "$3" "$4")
    rc=$?
    if [[ $rc == "$1" && $out == "$2"* ]]; then ok; else bad "verdict $3 $4" "exit $rc: $out"; fi
}
verdict 0 PASS "$W/held.tsv" "$W/today.log"
verdict 0 PASS "$W/held.tsv" "$W/all.log"
verdict 0 MEASURE "$W/night.tsv" "$W/today.log"
verdict 0 MEASURE "$W/night.tsv" "$W/silent.log"
verdict 1 FAIL "$W/night.tsv" "$W/all.log"
verdict 0 MEASURE "$W/none.tsv" "$W/today.log"
verdict 1 FAIL "$W/none.tsv" "$W/all.log"
out=$(e2e_handoff_verdict "$W/night.tsv" "$W/today.log")
check "a measurement names the hops still missing" grep -q 'missing: adopt leave;' <<<"$out"
check "and the frames not held, in both spans" grep -q 'boot screen -> login screen: night x1 (1.20-1.20 s); password -> desktop: night x1 (3.10-3.10 s)' <<<"$out"
out=$(e2e_handoff_verdict "$W/night.tsv" "$W/all.log")
check "a failure says every hop was built" grep -q "though every hop of ADR 0041 is built ($all)" <<<"$out"
printf 'E2E: E2E-HANDOFF-HOPS %s\nE2E: E2E-HANDOFF-HOPS %s\n' "$all" "${all/leave=yes/leave=no}" >"$W/last.log"
verdict 0 MEASURE "$W/night.tsv" "$W/last.log"

# --- the wiring in the real scripts ----------------------------------------
G=$E2E/iso-guest.sh D=$E2E/dual-guest.sh X=$E2E/iso-x86_64.sh B=$E2E/dualboot-x86_64.sh L=$E2E/dual-live.sh
flat() { tr '\n' ' ' <"$1" | tr -s ' '; }
body() { sed -n "/^$2() {/,/^}/p" "$1" | tr '\n' ' ' | tr -s ' '; }
for f in "$G" "$D"; do
    n=$(basename "$f")
    check "$n sources handoff-lib.sh" grep -q '^source "$(dirname -- "${BASH_SOURCE\[0\]}")/handoff-lib.sh"' "$f"
    check "$n says its hops" grep -q 'say "E2E-HANDOFF-HOPS $(e2e_handoff_hops /)"' "$f"
    check "$n says when the desktop is up" grep -q 'say "E2E-DESKTOP-SHOWN"' "$f"
done
check "iso-guest.sh says its hops before the password is asked" grep -q 'E2E-HANDOFF-HOPS .* say "E2E-GREETER-READY"' <<<"$(body "$G" login_screen)"
check "iso-guest.sh says the desktop is up once both layers are seen, after the password" \
    grep -q 'say "E2E-GREETER-READY".*simurvan-island.*simurvan-rail.*shown=.*if \[\[ -n $shown \]\]; then say "E2E-DESKTOP-SHOWN"' <<<"$(body "$G" login_screen)"
check "dual-guest.sh says its hops before the password is asked, the desktop after" \
    grep -q 'E2E-HANDOFF-HOPS .* say "E2E-GREETER-READY" .* e2e_desktop_layers saman.* say "E2E-DESKTOP-SHOWN"' <<<"$(body "$D" greeter_login)"
check "iso-guest.sh writes on tty1 only through E2E_TTY1" test "$(grep -c '/dev/tty1' "$G")" -eq 1
check "say writes on tty1 only while E2E_TTY1 is set" grep -q 'if ((E2E_TTY1)); then printf .* >/dev/tty1' <<<"$(body "$G" say)"
check "boot 1 of the canary chain starts with tty1 quiet, before any stage" \
    grep -q 'if \[\[ $chain == canary && $stage == 1 \]\]; then E2E_TTY1=0 fi .*e2e_boot_screen_quit 5000.* case $stage in' <<<"$(flat "$G")"
check "tty1 is the test's again once the desktop is up" grep -q 'say "E2E-DESKTOP-SHOWN" fi E2E_TTY1=1' <<<"$(body "$G" login_screen)"
check "iso-x86_64.sh serves handoff-lib.sh to the guest" grep -q 'install -m644 "$HERE/handoff-lib.sh" "$WORK/www/guest/handoff-lib.sh"' "$X"
check "dualboot-x86_64.sh serves handoff-lib.sh" grep -q 'install -m644 "$HERE/handoff-lib.sh" "$WORK/www/handoff-lib.sh"' "$B"
check "dual-live.sh fetches it and puts it beside dual-guest.sh" bash -c \
    "grep -q 'e2e_fetch \"\$B/handoff-lib.sh\" /root/handoff-lib.sh' '$L' && grep -q 'install -m644 /root/handoff-lib.sh /mnt/root/e2e/handoff-lib.sh' '$L'"
for f in "$X" "$B"; do
    n=$(basename "$f")
    check "$n sources handoff-lib.sh" grep -q '^source "$HERE/handoff-lib.sh"' "$f"
    check "$n watches boot 1 on to the desktop" grep -q 'QMP_WATCH=$watch QMP_WATCH_UNTIL=E2E-DESKTOP-SHOWN QMP_WATCH_MARKS=E2E-GREETER-READY QMP_WATCH_TAIL=2 QMP_WATCH_LIMIT=180' "$f"
    check "$n types the password on the watched boot (the typed mark)" grep -qF '"$log" E2E-GREETER-READY "$' <<<"$(flat "$f")"
    check "$n judges boot 1's handoff to the desktop" grep -q 'if verdict=$(e2e_handoff_verdict "$WORK/handoff.tsv" "$WORK/boot1.log"); then' "$f"
    check "$n still judges ADR 0040's part" grep -q 'verdict=$(python3 "$HERE/check_handoff.py" "$WORK/handoff.tsv")' "$f"
done
check "iso-x86_64.sh fails the run on a FAIL verdict" grep -q 'e2e_handoff_verdict .* else say "$verdict (handoff.tsv, shots/boot1-handoff-\*.png)" ok=0 fi' <<<"$(flat "$X")"
check "dualboot-x86_64.sh's FAIL verdict reaches host.log as E2E: FAIL" grep -q 'e2e_handoff_verdict .* echo "E2E: $verdict' <<<"$(flat "$B")"
check "qmp_shots.py writes the typed mark after the keys" grep -q 'typed = True .* watcher.note("typed", time.time() - t0)' <<<"$(flat "$E2E/qmp_shots.py")"

# --- the judge's colours -----------------------------------------------------
night=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import check_handoff as c; print("%02x%02x%02x" % c.NIGHT, " ".join(c.NOT_HELD))' "$E2E")
check "the judge's night is the greeter's background (ADR 0040)" grep -q "background_color = \"rgb(${night%% *})\"" "$ROOT/system/usr/share/simurvan/greeter/hyprland.lua"
same "a frame not held is black, night, text or blank" "${night#* }" "black night text blank"

printf '%s passed, %s failed\n' "$PASSED" "$FAILED"
((FAILED == 0))
