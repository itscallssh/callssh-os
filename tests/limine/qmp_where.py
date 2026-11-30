#!/usr/bin/env python3
"""Where a hung probe VM is: each CPU's registers twice, a second apart,
and the instructions at each RIP, through QMP's human monitor.

Usage: qmp_where.py QMP_SOCKET
"""

import json
import socket
import sys
import time


class Qmp:
    def __init__(self, path: str) -> None:
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.settimeout(10)
        self.s.connect(path)
        self.f = self.s.makefile("rw")
        self._read()  # greeting
        self.cmd("qmp_capabilities")

    def _read(self) -> dict:
        while True:
            msg = json.loads(self.f.readline())
            if "event" not in msg:
                return msg

    def cmd(self, name: str, **args: object) -> object:
        self.f.write(json.dumps({"execute": name, "arguments": args}) + "\n")
        self.f.flush()
        return self._read().get("return")

    def hmp(self, line: str) -> str:
        out = self.cmd("human-monitor-command", **{"command-line": line})
        return out if isinstance(out, str) else ""


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    q = Qmp(sys.argv[1])
    cpus = q.cmd("query-cpus-fast") or []
    print(f"status: {q.cmd('query-status')}")
    for rnd in (1, 2):
        for c in cpus:
            idx = c.get("cpu-index", 0)
            q.hmp(f"cpu {idx}")
            regs = q.hmp("info registers")
            print(f"=== round {rnd}, cpu {idx}")
            for line in regs.splitlines():
                if line.startswith(("RAX", "RSI", "R8 ", "R12", "RIP", "CS ", "CR0", "EFER")):
                    print(line)
            if rnd == 1:
                print(q.hmp("x/12i $pc"))
        time.sleep(1)
    return 0


if __name__ == "__main__":
    sys.exit(main())
