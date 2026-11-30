#!/usr/bin/env python3
"""Save a QEMU VM's screen through QMP (screendump, PPM).

Usage: qmp_screen.py QMP_SOCKET OUT.ppm
"""

import json
import socket
import sys


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(10)
    s.connect(sys.argv[1])
    f = s.makefile("rw")
    f.readline()
    for cmd in ({"execute": "qmp_capabilities"}, {"execute": "screendump", "arguments": {"filename": sys.argv[2]}}):
        f.write(json.dumps(cmd) + "\n")
        f.flush()
        while True:
            msg = json.loads(f.readline())
            if "event" not in msg:
                break
        if "error" in msg:
            print(msg["error"], file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
