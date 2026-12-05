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
  night   the boot screen's night and nothing else (NIGHT_SHARE of it
          within NIGHT_TOL of rgb(10, 16, 39)): the console with nothing
          on it, or a Hyprland background before anything is drawn
  text    the night with light marks on it (text): the console showing
          what was written to it, never meant to be seen (ADR 0048)
  dark    the rest of the dark screens: the greeter rising out of the
          night, the boot screen before its name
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
cannot be read.

check_handoff.py --login TSV judges the second watch of boot 1, from the
password to the desktop (ADR 0048; qmp_shots.py QMP_WATCH_LOGIN): the
guest says on its serial line when tty1, the VT of the login screen and
of the desktop, goes to text mode and back ("E2E-VT tty1 text|graphics",
kept in the TSV as "# vt MODE at SECONDS"). Exit 0 when the screens begin
on the login screen and end on the desktop (both light), none is black,
none shows text, and every screen taken while tty1 was in text mode (the
console holds the display) looks like the screens on either side of it:
the same kind as the last screen before the console took the display.
Standard library only.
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
NIGHT = (10, 16, 39)  # the boot screen's night (ADR 0040)
NIGHT_TOL = 3
NIGHT_SHARE = 0.995
TEXT_NIGHT_SHARE = 0.5  # text on the console leaves most of it the night
TEXT_MARK = 100  # a channel this bright is a mark on the night (text)
TEXT_MARKS = 16  # bytes over TEXT_MARK in the whole screen: a few pixels of one glyph
# Every byte of the screen at once (bytes.translate, fast): 1 for a
# channel of TEXT_MARK or more.
_MARK_TABLE = bytes(1 if v >= TEXT_MARK else 0 for v in range(256))
HEADER = "seconds\tkind\tblack\tmean\tpng"
VT_MARK = b"E2E-VT "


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


def _marks(rgb, size):
    """How many channels of the screen are TEXT_MARK or brighter."""
    return bytes(rgb[:size]).translate(_MARK_TABLE).count(1)


def kind_of(width, height, rgb):
    """(kind, black share, mean rgb) of a screen given as rgb bytes."""

    def px(x, y):
        i = (y * width + x) * 3
        return rgb[i : i + 3]

    n = black = night = 0
    sums = [0, 0, 0]
    nr, ng, nb = NIGHT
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
            elif abs(r - nr) <= NIGHT_TOL and abs(g - ng) <= NIGHT_TOL and abs(b - nb) <= NIGHT_TOL:
                night += 1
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
    elif night / n >= TEXT_NIGHT_SHARE and _marks(rgb, width * height * 3) >= TEXT_MARKS:
        # Mostly the night, with light marks anywhere on it (every pixel
        # looked at, not only the sampled ones: a line of text is thin).
        kind = "text"
    elif night / n >= NIGHT_SHARE:
        kind = "night"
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
        self.log_pos, self.log_tail, self.log_line = 0, b"", b""

    def _seen(self, seconds=0.0):
        try:
            with open(self.log, "rb") as f:
                f.seek(self.log_pos)
                new = f.read()
        except OSError:
            return False
        self.log_pos += len(new)
        found = self.until in self.log_tail + new
        self.log_tail = (self.log_tail + new)[-len(self.until) :]
        # The guest's word on tty1's mode (ADR 0048), kept with the time
        # it was read here: the screens after it were taken in that mode.
        lines = (self.log_line + new).split(b"\n")
        self.log_line = lines.pop()
        for line in lines:
            if VT_MARK in line:
                words = line[line.index(VT_MARK) + len(VT_MARK) :].split()
                mode = words[1].decode(errors="replace") if len(words) >= 2 else "unknown"
                if mode not in ("text", "graphics"):
                    mode = "unknown"
                self.tsv.write(f"# vt {mode} at {seconds:.3f}\n")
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
        if self._seen(seconds):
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
    text = [rows[i][0] for i in range(first, risen) if rows[i][1] == "text"]
    if text:
        shown = ", ".join(f"{t:.2f}" for t in text[:10])
        return False, f"{len(text)} screen(s) of console text after the boot screen, at {shown} s; {found}"
    if widest > MAX_GAP:
        return False, f"not watched closely enough to tell (a gap of {widest:.2f} s, at most {MAX_GAP} s); {found}"
    return True, found


def read_tsv(path, vt=None):
    """(rows, until); with a list as vt, the "# vt MODE at SECONDS" lines
    are added to it as (seconds, mode)."""
    rows, until = [], ""
    with open(path, encoding="ascii") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line or line == HEADER:
                continue
            if line.startswith("# vt "):
                words = line.split()
                if vt is not None and len(words) == 5 and words[3] == "at":
                    vt.append((float(words[4]), words[2]))
                continue
            if line.startswith("#"):
                until = line[1:].strip()
                continue
            fields = line.split("\t")
            rows.append((float(fields[0]), fields[1]))
    return rows, until


def judge_login(rows, vt, until):
    """The second watch, from the password to the desktop (ADR 0048).
    rows: [(seconds, kind)]; vt: [(seconds, mode)] of tty1, in order.
    (ok, what was found)."""
    if not rows:
        return False, "no screen was taken"
    if not vt:
        return False, "the guest never said which mode tty1 was in (no E2E-VT line): cannot tell when the console held the display"
    if any(m == "unknown" for _, m in vt):
        return False, "the guest could not read tty1's mode (E2E-VT tty1 unknown)"

    def mode_at(t):
        mode = "graphics"
        for when, m in vt:
            if when <= t:
                mode = m
        return mode

    console = [i for i, (t, _) in enumerate(rows) if mode_at(t) == "text"]
    windows = []
    start = None
    for when, m in vt:
        if m == "text" and start is None:
            start = when
        elif m != "text" and start is not None:
            windows.append((start, when))
            start = None
    if start is not None:
        windows.append((start, None))
    kinds = []
    for _, k in rows:
        if not kinds or kinds[-1] != k:
            kinds.append(k)
    first_change = next((i for i, (_, k) in enumerate(rows) if k != rows[0][1]), len(rows) - 1)
    last_change = max((i for i, (_, k) in enumerate(rows) if k != rows[-1][1]), default=0)
    span = range(max(first_change - 1, 0), min(last_change + 1, len(rows) - 1))
    gaps = [rows[i + 1][0] - rows[i][0] for i in span]
    widest = max(gaps) if gaps else 0.0
    shown = "; ".join(
        f"{a:.2f}-{b:.2f} s" if b is not None else f"{a:.2f} s to the end" for a, b in windows
    ) or "never"
    found = (
        f"{rows[0][0]:.2f}-{rows[-1][0]:.2f} s, {len(rows)} screens: {' -> '.join(kinds)}; "
        f"tty1 in text mode (the console holds the display): {shown}, {len(console)} screen(s) taken then"
        + (f" ({', '.join(sorted({rows[i][1] for i in console}))})" if console else "")
        + f"; widest gap {widest:.2f} s"
        + (f"; watched until {until}" if until else "")
    )
    if rows[0][1] != "light":
        return False, f"the watch did not begin on the login screen (first screen {rows[0][1]}); {found}"
    if rows[-1][1] != "light":
        return False, f"the watch did not end on the desktop (last screen {rows[-1][1]}); {found}"
    black = [t for t, k in rows if k == "black"]
    if black:
        return False, f"{len(black)} black screen(s), at {', '.join(f'{t:.2f}' for t in black[:10])} s; {found}"
    text = [t for t, k in rows if k == "text"]
    if text:
        return False, f"{len(text)} screen(s) of console text, at {', '.join(f'{t:.2f}' for t in text[:10])} s; {found}"
    if console:
        before = console[0] - 1
        if before < 0:
            return False, f"the console held the display from the first screen on; {found}"
        odd = [rows[i][0] for i in console if rows[i][1] != rows[before][1]]
        if odd:
            return False, (
                f"while the console held the display the screen was not what it was before "
                f"({rows[before][1]}), at {', '.join(f'{t:.2f}' for t in odd[:10])} s; {found}"
            )
    if widest > MAX_GAP:
        return False, f"not watched closely enough to tell (a gap of {widest:.2f} s, at most {MAX_GAP} s); {found}"
    return True, found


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
    if len(sys.argv) == 3 and sys.argv[1] == "--login":
        vt = []
        try:
            rows, until = read_tsv(sys.argv[2], vt)
        except (OSError, ValueError, IndexError) as e:
            print(f"{sys.argv[2]}: {e}", file=sys.stderr)
            return 2
        ok, what = judge_login(rows, vt, until)
        print(f"{'no console frame' if ok else 'NOT as expected'}: {what}")
        return 0 if ok else 1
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
