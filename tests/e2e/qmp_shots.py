#!/usr/bin/env python3
"""Take screenshots of a QEMU VM through its QMP socket while it runs.

Every INTERVAL seconds the screen is dumped as PNG; a frame identical to
the previous one is dropped, so what is kept is the screen each time it
changed (boot menu, kernel messages, consoles). Stops when the VM exits.

Usage: qmp_shots.py SOCKET OUT_DIR PREFIX [INTERVAL]
"""

import hashlib
import json
import os
import socket
import sys
import time

MAX_FRAMES = 400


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
    if len(sys.argv) not in (4, 5):
        print(__doc__, file=sys.stderr)
        return 2
    path, out, prefix = sys.argv[1:4]
    interval = float(sys.argv[4]) if len(sys.argv) == 5 else 1.0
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
        while n < MAX_FRAMES:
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
