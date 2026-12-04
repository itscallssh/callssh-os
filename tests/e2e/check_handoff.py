#!/usr/bin/env python3
"""From the boot screen to the login screen without a black frame (ADR 0040).

While the VM boots, qmp_shots.py (QMP_WATCH) asks QEMU for the screen every
QMP_WATCH_EVERY seconds (0.1) as raw PPM, until the guest says
E2E-GREETER-READY. Each screen is sorted here (kind_of) and written as one
line of a TSV: seconds since the VM started, kind, the share of black
pixels, the mean colour and the PNG kept of it, if any. The kinds:

  splash  Simurvan's boot screen (check_splash.py's own test)
  black   BLACK_SHARE or more of the screen is black (no channel above
          BLACK_MAX): the firmware's screen, a console with nothing on it,
          a display that was let go of
  light   the mean is light (luminance 170 or more): the login screen
          (Chini) has risen
  dark    the rest of the dark screens: the boot screen's night on the
          console or under the greeter, the greeter rising out of it
  other   anything else

Only screens that differ from the one before are kept as PNG (the first of
each new kind, the one before it, and every black one), so the frames of a
handoff can be looked at; the TSV has every screen.

check_handoff.py --kind PNG... prints the kind of each picture.

check_handoff.py TSV judges the TSV: exit 0 when the boot screen was seen,
the login screen (light) was seen after it, no screen from the first boot
screen to the end of the watch is black, and the screens were taken close
enough to see a short black frame: no gap over MAX_GAP seconds from the last
boot screen to the first light one. 1 with what was found, 2 when the file
cannot be read. Standard library only.
"""

import os
import statistics
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_splash import shows_boot_screen  # noqa: E402

BLACK_MAX = 12  # the boot screen's darkest colour, rgb(7, 12, 30), is not black
BLACK_SHARE = 0.98
STEP = 8  # every 8th pixel each way: 16,000 of a 1280x800 screen
MAX_GAP = 0.75
HEADER = "seconds\tkind\tblack\tmean\tpng"


def lum(p):
    return (299 * p[0] + 587 * p[1] + 114 * p[2]) // 1000


def read_ppm(data):
    """QEMU's screendump in PPM (P6, 8 bits): (width, height, rgb bytes)."""
    if data[:2] != b"P6":
        raise ValueError("not a P6 PPM")
    fields, pos = [], 2
    while len(fields) < 3:
        while data[pos : pos + 1].isspace():
            pos += 1
        if data[pos : pos + 1] == b"#":
            pos = data.index(b"\n", pos) + 1
            continue
        start = pos
        while not data[pos : pos + 1].isspace():
            pos += 1
        fields.append(int(data[start:pos]))
    width, height, maxval = fields
    if maxval != 255:
        raise ValueError(f"PPM with maxval {maxval}")
    pixels = data[pos + 1 :]
    if len(pixels) < width * height * 3:
        raise ValueError("PPM shorter than its size")
    return width, height, pixels


def kind_of(width, height, rgb):
    """(kind, black share, mean rgb) of a screen given as rgb bytes."""

    def px(x, y):
        i = (y * width + x) * 3
        return rgb[i : i + 3]

    n = black = 0
    sums = [0, 0, 0]
    for y in range(STEP // 2, height, STEP):
        row = y * width * 3
        for x in range(STEP // 2, width, STEP):
            i = row + x * 3
            r, g, b = rgb[i], rgb[i + 1], rgb[i + 2]
            n += 1
            sums[0] += r
            sums[1] += g
            sums[2] += b
            if r <= BLACK_MAX and g <= BLACK_MAX and b <= BLACK_MAX:
                black += 1
    if not n:
        return "other", 0.0, (0, 0, 0)
    share = black / n
    mean = tuple(s // n for s in sums)
    if share >= BLACK_SHARE:
        kind = "black"
    elif shows_boot_screen(width, height, px):
        kind = "splash"
    elif lum(mean) >= 170:
        kind = "light"
    elif lum(mean) < 60:
        kind = "dark"
    else:
        kind = "other"
    return kind, share, mean


def write_png(path, width, height, rgb):
    """rgb bytes as an 8-bit RGB PNG (filter 0), standard library only."""
    import struct

    stride = width * 3
    raw = b"".join(b"\x00" + rgb[y * stride : (y + 1) * stride] for y in range(height))

    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body) & 0xFFFFFFFF)

    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)))
        f.write(chunk(b"IDAT", zlib.compress(raw, 3)))
        f.write(chunk(b"IEND", b""))


class Watcher:
    """The screens of one boot, as qmp_shots.py takes them: tick() asks
    QEMU for one, sorts it and writes its line; keep() decides which are
    kept as PNG. Ends when `until` appears in the serial log."""

    MAX_KEPT = 40

    def __init__(self, tsv, shots, prefix, log, until, every):
        self.tsv = open(tsv, "w", encoding="ascii")
        self.tsv.write(HEADER + "\n")
        self.tsv.flush()
        self.shots, self.prefix, self.log, self.until = shots, prefix, log, until.encode()
        self.every = every
        self.tmp = os.path.join(shots, f".{prefix}.watch.ppm")
        self.done = False
        self.prev = None  # (seconds, kind, width, height, rgb, kept)
        self.kept = 0
        self.log_pos, self.log_tail = 0, b""

    def _seen(self):
        try:
            with open(self.log, "rb") as f:
                f.seek(self.log_pos)
                new = f.read()
        except OSError:
            return False
        self.log_pos += len(new)
        found = self.until in self.log_tail + new
        self.log_tail = (self.log_tail + new)[-len(self.until) :]
        return found

    def _keep(self, seconds, kind, width, height, rgb):
        if self.kept >= self.MAX_KEPT:
            return "-"
        name = f"{self.prefix}-handoff-{seconds:08.3f}s-{kind}.png"
        write_png(os.path.join(self.shots, name), width, height, rgb)
        self.kept += 1
        return name

    def tick(self, call, seconds):
        if self.done:
            return
        if self._seen():
            self.tsv.write(f"# {self.until.decode()} at {seconds:.3f}\n")
            self.stop()
            return
        r = call({"execute": "screendump", "arguments": {"filename": self.tmp, "format": "ppm"}})
        if "return" not in r:
            return
        try:
            with open(self.tmp, "rb") as f:
                width, height, rgb = read_ppm(f.read())
        except (OSError, ValueError):
            return
        kind, share, mean = kind_of(width, height, rgb)
        png = "-"
        prev = self.prev
        if prev is None or kind != prev[1] or kind == "black":
            if prev is not None and not prev[5] and kind != prev[1]:
                # The screen just before the change, kept late (its line
                # is already written; the PNG's name says its time).
                self._keep(prev[0], prev[1], prev[2], prev[3], prev[4])
            png = self._keep(seconds, kind, width, height, rgb)
        self.tsv.write(f"{seconds:.3f}\t{kind}\t{share:.4f}\t{mean[0]},{mean[1]},{mean[2]}\t{png}\n")
        self.tsv.flush()
        self.prev = (seconds, kind, width, height, rgb, png != "-")

    def stop(self):
        if not self.done:
            self.done = True
            self.tsv.close()
            try:
                os.remove(self.tmp)
            except OSError:
                pass


def judge(rows, until):
    """rows: [(seconds, kind)], in order. (ok, what was found)."""
    if not rows:
        return False, "no screen was taken"
    splash = [i for i, (_, k) in enumerate(rows) if k == "splash"]
    if not splash:
        return False, f"the boot screen was never seen ({len(rows)} screens)"
    first = splash[0]
    light = [i for i in range(first, len(rows)) if rows[i][1] == "light"]
    if not light:
        return False, f"the login screen was never seen after the boot screen ({len(rows) - first} screens after {rows[first][0]:.1f} s)"
    risen = light[0]
    last_splash = max(i for i in splash if i < risen)
    black = [rows[i][0] for i in range(first, len(rows)) if rows[i][1] == "black"]
    gaps = [rows[i + 1][0] - rows[i][0] for i in range(last_splash, risen)]
    widest = max(gaps) if gaps else 0.0
    kinds = []
    for i in range(last_splash, risen + 1):
        if not kinds or kinds[-1] != rows[i][1]:
            kinds.append(rows[i][1])
    found = (
        f"boot screen {rows[first][0]:.2f}-{rows[last_splash][0]:.2f} s, login screen risen {rows[risen][0]:.2f} s; "
        f"between: {' -> '.join(kinds)}; {risen - last_splash - 1} screens, widest gap {widest:.2f} s"
        + (f", median {statistics.median(gaps):.2f} s" if gaps else "")
        + (f"; watched until {until}" if until else "")
    )
    if black:
        shown = ", ".join(f"{t:.2f}" for t in black[:10])
        return False, f"{len(black)} black screen(s) after the boot screen, at {shown} s; {found}"
    if widest > MAX_GAP:
        return False, f"not watched closely enough to tell (a gap of {widest:.2f} s, at most {MAX_GAP} s); {found}"
    return True, found


def read_tsv(path):
    rows, until = [], ""
    with open(path, encoding="ascii") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line or line == HEADER:
                continue
            if line.startswith("#"):
                until = line[1:].strip()
                continue
            fields = line.split("\t")
            rows.append((float(fields[0]), fields[1]))
    return rows, until


def kind_of_png(path):
    """kind_of for a PNG on disk (check_handoff.py --kind PNG...)."""
    from check_shot_edge import read_png

    width, height, bpp, rows = read_png(path)
    rgb = b"".join(bytes(r[x * bpp : x * bpp + 3]) for r in rows for x in range(width)) if bpp == 4 else b"".join(rows)
    return kind_of(width, height, rgb)


def main():
    if len(sys.argv) >= 3 and sys.argv[1] == "--kind":
        for path in sys.argv[2:]:
            try:
                kind, share, mean = kind_of_png(path)
            except (OSError, ValueError, zlib.error) as e:
                print(f"{path}: {e}", file=sys.stderr)
                return 2
            print(f"{os.path.basename(path)}\t{kind}\t{share:.4f}\t{mean[0]},{mean[1]},{mean[2]}")
        return 0
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        rows, until = read_tsv(sys.argv[1])
    except (OSError, ValueError, IndexError) as e:
        print(f"{sys.argv[1]}: {e}", file=sys.stderr)
        return 2
    ok, what = judge(rows, until)
    print(f"{'no black frame' if ok else 'NOT as expected'}: {what}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
