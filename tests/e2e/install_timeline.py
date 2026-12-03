#!/usr/bin/env python3
"""Where the install's time goes (ADR 0039), from what the ISO E2E install
left behind. Prints, and writes as TSV for the run's speed summary:

* each step's seconds, from the installer's events over virtio-serial
  (the last run in the file: the one that finished; ms resolution);
* inside the steps, each command the installer ran and each stretch of
  files (from the image's archive, or copied from the live system), with
  how long it lasted until the next line, from the installer's own log
  as tests/e2e/iso-live.sh printed it (E2E-TL lines; 1 s resolution).

Usage: install_timeline.py EVENTS.jsonl SERIAL.log OUT_DIR

Writes OUT_DIR/install-steps.tsv (index, name, seconds) and
OUT_DIR/install-timeline.tsv (start s, seconds, step, what). A missing
input leaves its file out; this never fails a run (exit 0), it only
measures.
"""
import json
import re
import sys

TL = re.compile(r"E2E-TL \[ *(\d+)s\] (.*)$")


def steps_of(path):
    try:
        raw = open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return []
    events = []
    for line in raw.splitlines():
        line = line.strip().strip("\x00")
        if not line:
            continue
        try:
            ev = json.loads(line)
        except json.JSONDecodeError:
            continue
        if ev.get("seq") == 1:
            events = []
        events.append(ev)
    start, out = {}, []
    for e in events:
        if e.get("event") == "start":
            start[e.get("step")] = e.get("ms", 0)
        elif e.get("event") == "done" and e.get("step") in start:
            out.append((e["step"], e.get("name", ""), (e["ms"] - start[e["step"]]) / 1000))
    return out


def timeline_of(path):
    """(start, seconds, step, what) for each line of the timeline."""
    try:
        raw = open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return []
    lines = []
    for l in raw.splitlines():
        m = TL.search(l.replace("\r", ""))
        if m:
            lines.append((int(m.group(1)), m.group(2).strip()))
    out, step = [], ""
    for i, (t, what) in enumerate(lines):
        if what.startswith("==> "):
            step = what[4:].split("]", 1)[0].lstrip("[")
        if what.startswith(("==>", " ok", "ok", "===")):
            continue
        end = next((u for u, w in lines[i + 1:]), t)
        out.append((t, end - t, step, what))
    return out


def main(argv):
    if len(argv) != 4:
        print(__doc__)
        return 0
    events, serial, out = argv[1], argv[2], argv[3]
    steps = steps_of(events)
    if steps:
        with open(f"{out}/install-steps.tsv", "w") as f:
            for i, name, s in steps:
                f.write(f"{i + 1}\t{name}\t{s:.1f}\n")
        print("install steps (installer events, s):")
        for i, name, s in steps:
            print(f"  {i + 1:2} {s:6.1f}  {name}")
        print(f"  sum {sum(s for _, _, s in steps):.1f}")
    tl = timeline_of(serial)
    if tl:
        with open(f"{out}/install-timeline.tsv", "w") as f:
            for t, d, step, what in tl:
                f.write(f"{t}\t{d}\t{step}\t{what}\n")
        print("inside the steps, 1 s or more (installer log, s):")
        for t, d, step, what in tl:
            if d >= 1:
                print(f"  +{t:4} {d:4}  [{step}] {what[:150]}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
