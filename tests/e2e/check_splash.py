#!/usr/bin/env python3
"""Did a screen show Simurvan's boot screen? check_splash.py PNG...

Simurvan's Plymouth theme (system/usr/share/simurvan/boot/plymouth/
simurvan.script) fills the screen with a vertical gradient from rgb(12, 20,
48) at the top to rgb(7, 12, 30) at the bottom and draws the wordmark in
light ink at the centre. Nothing else the machine shows has both: the
firmware and the kernel console are black, the installer's screens are one
flat colour. Exit 0 when at least one PNG shows it (its name is printed),
1 when none does, 2 when a file cannot be read. Standard library only.
"""

import os
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_shot_edge import read_png  # noqa: E402

TOP = (12, 20, 48)
BOTTOM = (7, 12, 30)
SLACK = 4
INK = 150


def near(px, want):
    return all(abs(px[k] - want[k]) <= SLACK for k in range(3))


def is_boot_screen(path):
    width, height, bpp, rows = read_png(path)

    def px(x, y):
        return rows[y][x * bpp : x * bpp + 3]

    return shows_boot_screen(width, height, px)


def shows_boot_screen(width, height, px):
    """The test itself, on a screen given as px(x, y) -> (r, g, b): also
    used on the raw screens check_handoff.py sorts while the VM runs."""
    corners = [(1, 1), (width - 2, 1), (1, height - 2), (width - 2, height - 2)]
    top = all(near(px(x, y), TOP) for x, y in corners[:2])
    bottom = all(near(px(x, y), BOTTOM) for x, y in corners[2:])
    if not (top and bottom):
        return False
    # The wordmark: light pixels in the middle third of the screen.
    for y in range(height // 3, 2 * height // 3, 2):
        for x in range(width // 4, 3 * width // 4, 2):
            if max(px(x, y)) >= INK:
                return True
    return False


def main():
    if len(sys.argv) < 2:
        print("usage: check_splash.py PNG...", file=sys.stderr)
        return 2
    for path in sys.argv[1:]:
        try:
            if is_boot_screen(path):
                print(f"boot screen: {os.path.basename(path)}")
                return 0
        except (OSError, ValueError, zlib.error) as e:
            print(f"{path}: {e}", file=sys.stderr)
            return 2
    print(f"none of {len(sys.argv) - 1} screens shows Simurvan's boot screen")
    return 1


if __name__ == "__main__":
    sys.exit(main())
