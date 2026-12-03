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

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
