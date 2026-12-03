#!/usr/bin/env python3
"""Was the desktop drawn? check_desktop.py PNG

A screen QEMU took (screendump) after the login is judged by its pixels:
Hyprland running and the shell's layers listed say nothing about what
reached the screen (ADR 0036). With Simurvan's default theme (Chini):

  rail     the Project Rail's track (border #D6DCE8), 6 px wide and 8 px
           in from the left edge, centred on the height: 16 rows or more
           of it in one column there (Rail.qml: margin 4, then 4; 48 rows
           tall with one project, 18 of them its accent).
  island   the Context Island's surface (#FFFDF8) in the middle column
           between its edges (56 px tall, 14 px above the bottom:
           Island.qml), and the cobalt accent (#1D44C2) and its soft fill
           (#DCE6FB) along its middle row (the project pill, the
           workspace in use).
  colours  not 99 % or more one colour. The bare desktop is its
           background and the two shell surfaces: 97.0 % of it is the
           background (run 47088517012), so the 95 % the greeter is held
           to would refuse a desktop that drew right; 99 % still refuses a
           black, grey or background-only screen.

Exit 0 when it is so, 1 with what was found, 2 when the file is not a PNG
this reads. Standard library only (check_shot_edge.read_png).
"""

import collections
import os
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_shot_edge import read_png  # noqa: E402

BORDER = (0xD6, 0xDC, 0xE8)
SURFACE = (0xFF, 0xFD, 0xF8)
ACCENT = (0x1D, 0x44, 0xC2)
ACCENT_SOFT = (0xDC, 0xE6, 0xFB)
TOL = 12  # per channel: the GPU and software renderers round differently
# The rail's track and the island's surface are flat fills, drawn exactly
# by both: held closer, as a window's shadow beside the rail (224, 224,
# 228) and the desktop's background (246, 243, 236) are 10 and 12 away.
FLAT_TOL = 5
MAX_ONE = 0.99
STEP = 2


def near(p, c, tol=TOL):
    return max(abs(p[k] - c[k]) for k in range(3)) <= tol


def judge(path):
    w, h, bpp, rows = read_png(path)
    px = lambda x, y: tuple(rows[y][x * bpp : x * bpp + 3])  # noqa: E731
    counts = collections.Counter(px(x, y) for y in range(0, h, STEP) for x in range(0, w, STEP))
    total = sum(counts.values())
    top, top_n = counts.most_common(1)[0]
    one = top_n / total

    # The rail: its track's colour in one column of the strip (x 8..13),
    # around the middle of the height. 30 rows of 800 on the bare desktop
    # (48 tall, 18 of them the accent of the project in use).
    rail = max(sum(1 for y in range(h // 4, h - h // 4) if near(px(x, y), BORDER, FLAT_TOL)) for x in range(8, 14))
    # The island: its surface down the middle column, between its edges.
    cx = w // 2
    span = range(h - 68, h - 16)
    surface = sum(1 for y in span if near(px(cx, y), SURFACE, FLAT_TOL)) / len(span)
    mid = h - 42
    row = [px(x, mid) for x in range(max(0, cx - w * 35 // 100), min(w, cx + w * 35 // 100))]
    accent = sum(1 for p in row if near(p, ACCENT))
    soft = sum(1 for p in row if near(p, ACCENT_SOFT))

    rail_ok = rail >= 16
    island_ok = surface >= 0.6 and accent >= 4 and soft >= 20
    ok = one < MAX_ONE and rail_ok and island_ok
    return ok, (
        f"desktop: {w}x{h}; most common rgb{top} {100 * one:.1f} %; "
        f"rail {rail} rows of its track; island surface {100 * surface:.0f} % of its middle column, "
        f"{accent} px accent and {soft} px soft accent along it"
    )


def main():
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        ok, what = judge(sys.argv[1])
    except (OSError, ValueError, zlib.error, IndexError) as e:
        print(f"{sys.argv[1]}: {e}", file=sys.stderr)
        return 2
    print(f"{os.path.basename(sys.argv[1])}: {'drawn' if ok else 'NOT as expected'}: {what}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
