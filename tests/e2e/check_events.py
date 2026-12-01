#!/usr/bin/env python3
"""Check the installer's events (ADR 0027 decision 2) as a VM wrote them.

Usage: check_events.py FILE [STEPS]

FILE is what QEMU's virtio-serial port org.simurvan.install.0 received:
JSON lines from simurvan-install-core::events. When several installs ran
(the interface first, then the unattended one), the last run counts: it
begins at the last line with "seq": 1. Passes when that run is exactly
start/done for steps 0..STEPS-1 in order (notes allowed between), then
"installed", with no "out-of-order" or "failed" line. Prints the time each
step took.
"""
import json
import sys


def main() -> int:
    path = sys.argv[1]
    steps = int(sys.argv[2]) if len(sys.argv) > 2 else 12
    try:
        raw = open(path, encoding="utf-8", errors="replace").read()
    except OSError as e:
        print(f"FAIL: {e}")
        return 1
    events = []
    for n, line in enumerate(raw.splitlines(), 1):
        line = line.strip().strip("\x00")
        if not line:
            continue
        try:
            ev = json.loads(line)
        except json.JSONDecodeError as e:
            print(f"FAIL: line {n} is not JSON: {e}: {line[:120]!r}")
            return 1
        if ev.get("v") != 1:
            print(f"FAIL: line {n}: not version 1: {line[:120]!r}")
            return 1
        if ev.get("seq") == 1:
            events = []
        events.append(ev)
    if not events:
        print("FAIL: no events")
        return 1
    got = [(e["event"], e.get("step")) for e in events if e["event"] != "note"]
    want = []
    for i in range(steps):
        want += [("start", i), ("done", i)]
    want.append(("installed", None))
    if got != want:
        for e in events[-5:]:
            print("  ", json.dumps(e))
        print(f"FAIL: events {got} are not {want}")
        return 1
    start = {}
    for e in events:
        if e["event"] == "start":
            start[e["step"]] = e["ms"]
        elif e["event"] == "done":
            print(f"step {e['step']:2} {e.get('name', '')}: {(e['ms'] - start[e['step']]) / 1000:.1f} s")
    print(f"PASS: {steps} steps in order, installed after {events[-1]['ms'] / 1000:.1f} s")
    return 0


if __name__ == "__main__":
    sys.exit(main())
