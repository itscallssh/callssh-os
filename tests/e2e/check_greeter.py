#!/usr/bin/env python3
"""Was the login screen drawn? check_greeter.py PNG [--text-login]

A screen QEMU took (screendump) is judged by its pixels, not by the
processes behind it (ADR 0036: on VMware the greeter ran and the screen was
black with a cursor):

  default       Simurvan's greeter (the Chini theme the login screen
                uses): not 95 % or more one colour; its milk-glaze
                background (#F6F3EC) in the top right corner, where the
                two lights never reach; the background fills the screen
                (60 % or more of it light); the name area drawn: dark
                ink in the middle column above the centre (the name
                "Simurvan" and the time) and below it (the person's
                name), as Greeter.qml lays them out at any size.
  --text-login  the text login on tty1 instead: mostly the console's
                black, with some light text on it.

Exit 0 when it is so, 1 with what was found, 2 when the file is not a PNG
this reads. Standard library only (check_shot_edge.read_png).
"""

import collections
import os
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_shot_edge import read_png  # noqa: E402

BASE = (0xF6, 0xF3, 0xEC)
STEP = 2  # every second pixel each way: plenty for fractions


def lum(p):
    return (299 * p[0] + 587 * p[1] + 114 * p[2]) // 1000


def pixels(w, h, bpp, rows):
    for y in range(0, h, STEP):
        row = rows[y]
        for x in range(0, w, STEP):
            yield tuple(row[x * bpp : x * bpp + 3])


def name_area(w, h, bpp, rows):
    """Rows with dark ink in the middle column (30 % to 70 % of the width):
    (above the centre, from 10 % of the height; below it, to 80 %)."""
    x0, x1 = int(w * 0.3), int(w * 0.7)
    above = below = 0
    for y in range(int(h * 0.1), int(h * 0.8)):
        row = rows[y]
        n = 0
        for x in range(x0, x1):
            if lum(row[x * bpp : x * bpp + 3]) < 110:
                n += 1
                if n >= 3:
                    break
        if n >= 3:
            if y < h // 2:
                above += 1
            else:
                below += 1
    return above, below


def judge(path, text_login):
    w, h, bpp, rows = read_png(path)
    counts = collections.Counter(pixels(w, h, bpp, rows))
    total = sum(counts.values())
    top, top_n = counts.most_common(1)[0]
    frac = lambda pred: sum(n for p, n in counts.items() if pred(p)) / total  # noqa: E731
    light, dark = frac(lambda p: lum(p) >= 170), frac(lambda p: lum(p) < 110)
    black = frac(lambda p: lum(p) < 40)
    found = (
        f"{w}x{h}; most common rgb{top} {100 * top_n / total:.1f} %; "
        f"light {100 * light:.1f} %, dark {100 * dark:.2f} %, black {100 * black:.1f} %"
    )
    if text_login:
        ok = black >= 0.80 and light >= 0.0005
        return ok, f"text login: {found}"
    # The top right corner, 24x24 px in from the edge.
    corner = [tuple(rows[y][x * bpp : x * bpp + 3]) for y in range(4, 28) for x in range(w - 28, w - 4)]
    mean = tuple(sum(c[k] for c in corner) // len(corner) for k in range(3))
    corner_ok = max(abs(mean[k] - BASE[k]) for k in range(3)) <= 16
    # The name ("Simurvan", 1/17 of the width) and the time above the
    # centre: 136 ink rows of 800 on QEMU's screen; the person's name and
    # the avatar's letter below it: 100 (runs 47088517012, 47072889356).
    above, below = name_area(w, h, bpp, rows)
    name_ok = above >= 0.06 * h and below >= 0.03 * h
    ok = top_n / total < 0.95 and corner_ok and light >= 0.60 and dark >= 0.0005 and name_ok
    return ok, (
        f"greeter: {found}; top right corner rgb{mean} (background rgb{BASE}); "
        f"name area: {above} ink rows above the centre, {below} below"
    )


def main():
    args = sys.argv[1:]
    text_login = "--text-login" in args
    args = [a for a in args if a != "--text-login"]
    if len(args) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        ok, what = judge(args[0], text_login)
    except (OSError, ValueError, zlib.error, IndexError) as e:
        print(f"{args[0]}: {e}", file=sys.stderr)
        return 2
    print(f"{os.path.basename(args[0])}: {'drawn' if ok else 'NOT as expected'}: {what}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
