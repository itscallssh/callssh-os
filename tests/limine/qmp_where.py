#!/usr/bin/env python3
"""Watch a probe VM over QMP from its start: its run state every second,
and, if it is still running at DEADLINE seconds, each CPU's registers twice,
a second apart, with the instructions at each RIP. Says when and how QEMU
went away, if it did. Everything goes to stdout.

Usage: qmp_where.py QMP_SOCKET DEADLINE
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
        self.events: list[str] = []
        self._read()  # greeting
        self.cmd("qmp_capabilities")

    def _read(self) -> dict:
        while True:
            line = self.f.readline()
            if not line:
                raise ConnectionError("QEMU closed the QMP socket")
            msg = json.loads(line)
            if "event" in msg:
                self.events.append(f"{msg['event']} {json.dumps(msg.get('data', {}))}")
                continue
            return msg

    def cmd(self, name: str, **args: object) -> object:
        self.f.write(json.dumps({"execute": name, "arguments": args}) + "\n")
        self.f.flush()
        return self._read().get("return")

    def hmp(self, line: str) -> str:
        out = self.cmd("human-monitor-command", **{"command-line": line})
        return out if isinstance(out, str) else ""


def where(q: Qmp) -> None:
    cpus = q.cmd("query-cpus-fast") or []
    for rnd in (1, 2):
        for c in cpus:
            idx = c.get("cpu-index", 0)
            q.hmp(f"cpu {idx}")
            print(f"=== round {rnd}, cpu {idx}")
            for line in q.hmp("info registers").splitlines():
                if line.startswith(("RAX", "RSI", "R8 ", "R12", "RIP", "CS ", "CR0", "EFER", "GDT", "IDT")):
                    print(line)
            if rnd == 1:
                print(q.hmp("x/12i $pc"))
        time.sleep(1)


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    sock, deadline = sys.argv[1], float(sys.argv[2])
    t0 = time.monotonic()
    q = None
    while q is None and time.monotonic() - t0 < 10:
        try:
            q = Qmp(sock)
        except OSError:
            time.sleep(0.1)
    if q is None:
        print("no QMP connection within 10 s")
        return 1
    last = ""
    try:
        while time.monotonic() - t0 < deadline:
            st = json.dumps(q.cmd("query-status"))
            if st != last:
                print(f"{time.monotonic() - t0:6.1f}s status {st}")
                last = st
            for e in q.events:
                print(f"{time.monotonic() - t0:6.1f}s event {e}")
            q.events.clear()
            time.sleep(1)
        print(f"{time.monotonic() - t0:6.1f}s still running at the deadline: where it is")
        where(q)
    except (OSError, ValueError, ConnectionError) as e:
        for ev in q.events:
            print(f"event {ev}")
        print(f"{time.monotonic() - t0:6.1f}s QMP ended: {e}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
