#!/usr/bin/env bash
# tests/e2e/qmp_shots.py against a stand-in QEMU monitor: the screenshot
# helper ends when the VM goes away, also after its last frame while it
# still waits for a marker to type on (2026-12-03: an install drew 400
# frames before its reboot, the helper outlived QEMU and the ISO E2E job
# hung until it was cancelled). A screen the guest asks for is acknowledged
# where the guest can read it (QMP_SHOT_ACKS).
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SHOTS=$ROOT/tests/e2e/qmp_shots.py
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

work=$(mktemp -d)
monitor_pid=
trap '[[ -n $monitor_pid ]] && kill "$monitor_pid" 2>/dev/null; rm -rf -- "$work"' EXIT
# The stand-in monitor: a QMP greeting, then an answer to each command;
# every screendump writes a picture unlike the one before. After FRAMES
# screendumps it answers EXTRA more commands of any kind, then hangs up,
# as QEMU does when the guest powers off (-no-reboot).
cat >"$work/monitor.py" <<'PY'
import json
import os
import socket
import sys

path, frames, extra = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
server.listen(1)
conn, _addr = server.accept()
stream = conn.makefile("rw")
stream.write(json.dumps({"QMP": {"version": {}, "capabilities": []}}) + "\n")
stream.flush()
dumps = 0
after = 0
for line in stream:
    command = json.loads(line)
    if command.get("execute") == "screendump":
        dumps += 1
        with open(command["arguments"]["filename"], "wb") as picture:
            picture.write(b"frame %d" % dumps)
    elif dumps >= frames:
        after += 1
    stream.write(json.dumps({"return": {}}) + "\n")
    stream.flush()
    if dumps >= frames and after >= extra:
        break
conn.close()
server.close()
os.unlink(path)
PY

run() { # run FRAMES EXTRA [LOG MARKER TEXT]: the helper's exit code, 124 when it outlived the monitor
    local frames=$1 extra=$2 waited
    shift 2
    rm -rf -- "$work/shots" "$work/qmp.sock"
    python3 "$work/monitor.py" "$work/qmp.sock" "$frames" "$extra" &
    monitor_pid=$!
    timeout 30 python3 "$SHOTS" "$work/qmp.sock" "$work/shots" vm 0 "$@"
    waited=$?
    kill "$monitor_pid" 2>/dev/null
    wait "$monitor_pid" 2>/dev/null
    monitor_pid=
    return "$waited"
}

: >"$work/serial.log"
run 30 0 "$work/serial.log" E2E-GREETER-READY secret
check "the VM exits before the frame limit: the helper ends" test $? -eq 0
check "a frame kept for each change" test "$(find "$work/shots" -name 'vm-*.png' | wc -l)" -eq 30

run 400 3 "$work/serial.log" E2E-GREETER-READY secret
check "the VM exits after the frame limit, marker never seen: the helper ends" test $? -eq 0
check "no frame past the limit" test "$(find "$work/shots" -name 'vm-*.png' | wc -l)" -eq 400

run 400 0
check "nothing to type: the helper ends at the frame limit" test $? -eq 0

# A screen the guest asks for is acknowledged once it is taken, where the
# guest reads it (iso-live.sh waits for it before it changes the screen).
mkdir -p -- "$work/acks"
printf 'ISO-E2E: E2E-SHOT installer-9-done\n' >"$work/serial.log"
QMP_SHOT_ACKS=$work/acks run 30 0 "$work/serial.log" E2E-GREETER-READY secret
check "an asked-for screen: the helper ends" test $? -eq 0
check "the asked-for screen is saved" test -s "$work/shots/installer-9-done.png"
check "the asked-for screen is acknowledged" grep -qx taken "$work/acks/installer-9-done"
check "nothing else is acknowledged" test "$(find "$work/acks" -type f | wc -l)" -eq 1

# The desktop's keys: Super held with a key (ADR 0036's E2E opens Nautilus
# with Super+E, as a person does).
keys() { python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import qmp_shots; print(qmp_shots.keys_of(sys.argv[2], sys.argv[3]))' "$ROOT/tests/e2e" "$1" "$2"; }
check "{super-e} is Super with E" test "$(keys '{super-e}' us)" = "[['meta_l', 'e']]"
check "and types nothing else" test "$(keys 'a{super-1}' de)" = "[['a'], ['meta_l', '1']]"
check "an unknown name types nothing" test "$(keys '{super-?}{hyper-e}' us)" = "[]"
# The terminal (Super+Enter) and a window to workspace 2 and back
# (Super+Shift+digit), as keys.lua binds them.
check "{super-space} is Super with Space (the launcher)" test "$(keys '{super-space}{space}' de)" = "[['meta_l', 'spc'], ['spc']]"
check "{super-t} and {super-q} are Super with T and Q on either keyboard" test "$(keys '{super-t}{super-q}' de)" = "[['meta_l', 't'], ['meta_l', 'q']]"
check "{super-ret} is Super with Enter" test "$(keys '{super-ret}' de)" = "[['meta_l', 'ret']]"
check "{super-shift-2} is Super and Shift with 2" test "$(keys '{super-shift-2}{super-shift-1}' de)" = "[['meta_l', 'shift', '2'], ['meta_l', 'shift', '1']]"
check "Super with two keys or an unknown key types nothing" test "$(keys '{super-ab}{super-shift-}{super-shift-?}{super--}' us)" = "[]"

# The handoff watch (ADR 0040): a stand-in monitor that shows the screens
# SEQ names, one per raw (PPM) screendump, and writes the guest's ready
# line to LOG after the last; it hangs up after the first PNG screendump
# that comes after the ready line. check_handoff.py judges what was seen.
cat >"$work/screens.py" <<'PY'
import json
import os
import socket
import sys

path, seq, log = sys.argv[1], sys.argv[2].split(","), sys.argv[3]
W, H = 160, 100
TOP, BOTTOM = (12, 20, 48), (7, 12, 30)


def screen(kind):
    rows = []
    for y in range(H):
        f = y / (H - 1)
        for x in range(W):
            if kind == "black":
                p = (0, 0, 0)
            elif kind == "splash":
                p = tuple(round(TOP[k] + (BOTTOM[k] - TOP[k]) * f) for k in range(3))
                if 60 <= x < 100 and 45 <= y < 55:
                    p = (238, 241, 248)
            elif kind == "dark":
                p = (10, 16, 39)
            else:
                p = (246, 243, 236)
            rows.append(bytes(p))
    return b"P6\n%d %d\n255\n" % (W, H) + b"".join(rows)


server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
server.listen(1)
conn, _addr = server.accept()
stream = conn.makefile("rw")
stream.write(json.dumps({"QMP": {"version": {}, "capabilities": []}}) + "\n")
stream.flush()
shown, ready = 0, False
for line in stream:
    command = json.loads(line)
    end = False
    if command.get("execute") == "screendump":
        args = command["arguments"]
        if args.get("format") == "ppm":
            with open(args["filename"], "wb") as picture:
                picture.write(screen(seq[min(shown, len(seq) - 1)]))
            shown += 1
            if shown >= len(seq) and not ready:
                with open(log, "a") as l:
                    l.write("E2E: PASS ...\nE2E-GREETER-READY\n")
                ready = True
        else:
            with open(args["filename"], "wb") as picture:
                picture.write(b"png %d" % shown)
            end = ready
    stream.write(json.dumps({"return": {}}) + "\n")
    stream.flush()
    if end:
        break
conn.close()
server.close()
os.unlink(path)
PY
watch() { # watch SEQ: the helper with the handoff watch; then check_handoff.py's verdict
    rm -rf -- "$work/shots" "$work/qmp.sock" "$work/handoff.tsv"
    : >"$work/boot.log"
    python3 "$work/screens.py" "$work/qmp.sock" "$1" "$work/boot.log" &
    monitor_pid=$!
    QMP_WATCH=$work/handoff.tsv QMP_WATCH_EVERY=0.02 timeout 30 python3 "$SHOTS" "$work/qmp.sock" "$work/shots" boot1 0.5 "$work/boot.log"
    kill "$monitor_pid" 2>/dev/null
    wait "$monitor_pid" 2>/dev/null
    monitor_pid=
    python3 "$ROOT/tests/e2e/check_handoff.py" "$work/handoff.tsv" >"$work/verdict"
}
kinds() { grep -v '^[#s]' "$work/handoff.tsv" | cut -f2 | uniq | paste -sd, -; }

watch black,splash,splash,splash,dark,dark,light,light
check "the boot screen, its night, the login screen: no black frame" test $? -eq 0
check "every screen sorted" test "$(kinds)" = "black,splash,dark,light"
check "the watch ends at the ready line" grep -qx '# E2E-GREETER-READY at [0-9.]*' "$work/handoff.tsv"
check "the verdict says what was between" grep -q 'between: splash -> dark -> light' "$work/verdict"
check "the first screen of each kind is kept" test -s "$work/shots/$(grep -P '\tlight\t' "$work/handoff.tsv" | head -n1 | cut -f5)"
check "the black screen before the boot screen does not count" grep -q '^no black frame' "$work/verdict"

watch black,splash,splash,black,dark,light,light
check "a black frame between the boot screen and the login screen fails" test $? -eq 1
check "and says when" grep -q '1 black screen(s) after the boot screen' "$work/verdict"
check "the black frame is kept to look at" test "$(find "$work/shots" -name 'boot1-handoff-*-black.png' | wc -l)" -eq 2
check "with the boot screen just before it" test "$(find "$work/shots" -name 'boot1-handoff-*-splash.png' | wc -l)" -eq 2

watch black,dark,light,light
check "no boot screen seen: fails" test $? -eq 1
check "and says so" grep -q 'the boot screen was never seen' "$work/verdict"

watch black,splash,splash,dark,dark
check "no login screen after the boot screen: fails" test $? -eq 1

# Screens taken too far apart cannot tell: a gap over the limit fails.
printf '%s\n' 'seconds	kind	black	mean	png' '1.0	splash	0	0,0,0	-' '2.0	dark	0	0,0,0	-' '2.1	light	0	0,0,0	-' >"$work/sparse.tsv"
python3 "$ROOT/tests/e2e/check_handoff.py" "$work/sparse.tsv" >"$work/verdict"
check "a 1 s gap is too wide to tell" test $? -eq 1
check "and says so" grep -q 'not watched closely enough' "$work/verdict"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
