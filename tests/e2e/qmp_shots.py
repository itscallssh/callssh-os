#!/usr/bin/env python3
"""Take screenshots of a QEMU VM through its QMP socket while it runs.

Every INTERVAL seconds the screen is dumped as PNG; a frame identical to
the previous one is dropped, so what is kept is the screen each time it
changed (boot menu, kernel messages, consoles). Stops when the VM exits.

With LOG MARKER TEXT it also types: once MARKER appears in the serial log
LOG, TEXT and Enter are sent as key presses (the login screen test).

Usage: qmp_shots.py SOCKET OUT_DIR PREFIX [INTERVAL [LOG MARKER TEXT]]
"""

import hashlib
import json
import os
import socket
import sys
import time

MAX_FRAMES = 400
# Characters TEXT may hold, as QEMU key codes.
QCODES = {c: c for c in "abcdefghijklmnopqrstuvwxyz0123456789"}
QCODES.update({"-": "minus", ".": "dot", " ": "spc", "_": None})


def connect(path: str, wait: float = 60.0) -> socket.socket:
    end = time.time() + wait
    while True:
        try:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.connect(path)
            return s
        except OSError:
            if time.time() > end:
                raise
            time.sleep(0.2)


def main() -> int:
    if len(sys.argv) not in (4, 5, 8):
        print(__doc__, file=sys.stderr)
        return 2
    path, out, prefix = sys.argv[1:4]
    interval = float(sys.argv[4]) if len(sys.argv) >= 5 else 1.0
    typing = sys.argv[5:8] if len(sys.argv) == 8 else None
    if typing and any(QCODES.get(c) is None for c in typing[2]):
        print("qmp_shots: TEXT may only hold a-z, 0-9, '-', '.', ' '", file=sys.stderr)
        return 2
    os.makedirs(out, exist_ok=True)
    try:
        s = connect(path)
    except OSError:
        return 0
    f = s.makefile("rw")

    def call(cmd: dict) -> dict:
        f.write(json.dumps(cmd) + "\n")
        f.flush()
        while True:
            line = f.readline()
            if not line:
                raise EOFError
            msg = json.loads(line)
            if "return" in msg or "error" in msg:
                return msg

    try:
        f.readline()  # greeting
        call({"execute": "qmp_capabilities"})
        last, n, t0 = None, 0, time.time()
        tmp = os.path.join(out, f".{prefix}.tmp.png")
        typed = False
        while True:
            if typing and not typed:
                log, marker, text = typing
                try:
                    with open(log, "rb") as lf:
                        seen = marker.encode() in lf.read()
                except OSError:
                    seen = False
                if seen:
                    time.sleep(2)  # let the field take focus
                    for c in list(text) + ["ret"]:
                        key = "ret" if c == "ret" else QCODES[c]
                        call({"execute": "send-key", "arguments": {"keys": [{"type": "qcode", "data": key}]}})
                        time.sleep(0.08)
                    typed = True
            if n >= MAX_FRAMES:
                if not typing or typed:
                    break
                time.sleep(interval)
                continue
            r = call({"execute": "screendump", "arguments": {"filename": tmp, "format": "png"}})
            if "return" in r and os.path.exists(tmp):
                data = open(tmp, "rb").read()
                h = hashlib.sha256(data).hexdigest()
                if h != last:
                    n += 1
                    name = f"{prefix}-{n:03d}-{int(time.time() - t0):04d}s.png"
                    os.replace(tmp, os.path.join(out, name))
                    last = h
            time.sleep(interval)
    except (EOFError, OSError, ValueError):
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
