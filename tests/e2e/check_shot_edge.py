#!/usr/bin/env python3
"""A screen shot holds nothing right of a column: check_shot_edge.py PNG X.

The installer's card ends at a known column; text past it is text the
console drew where the interface never wrote (a tool's tab moving the
cursor, 2026-12-02: "0x800..." left on Done). Every pixel from X to the
right edge must be the background (the colour of the top right pixel).
Exit 0 when clean, 1 with where it is not, 2 when the file is not a PNG
this reads (8-bit RGB or RGBA, not interlaced). Standard library only.
"""

import struct
import sys
import zlib


def read_png(path):
    with open(path, "rb") as f:
        data = f.read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos, idat, w = 8, b"", None
    while pos < len(data):
        (n,) = struct.unpack(">I", data[pos : pos + 4])
        kind, body = data[pos + 4 : pos + 8], data[pos + 8 : pos + 8 + n]
        pos += 12 + n
        if kind == b"IHDR":
            w, h, depth, colour, _, _, interlace = struct.unpack(">IIBBBBB", body)
            if depth != 8 or colour not in (2, 6) or interlace:
                raise ValueError(f"unsupported PNG (depth {depth}, colour {colour}, interlace {interlace})")
            bpp = 3 if colour == 2 else 4
        elif kind == b"IDAT":
            idat += body
        elif kind == b"IEND":
            break
    if w is None:
        raise ValueError("no IHDR")
    raw, stride, rows, prev, i = zlib.decompress(idat), w * bpp, [], bytearray(w * bpp), 0
    for _ in range(h):
        ft, line = raw[i], bytearray(raw[i + 1 : i + 1 + stride])
        i += 1 + stride
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0
            b = prev[x]
            c = prev[x - bpp] if x >= bpp else 0
            if ft == 1:
                line[x] = (line[x] + a) & 255
            elif ft == 2:
                line[x] = (line[x] + b) & 255
            elif ft == 3:
                line[x] = (line[x] + (a + b) // 2) & 255
            elif ft == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
            elif ft != 0:
                raise ValueError(f"bad filter {ft}")
        rows.append(bytes(line))
        prev = line
    return w, h, bpp, rows


def main():
    if len(sys.argv) != 3:
        print("usage: check_shot_edge.py PNG X", file=sys.stderr)
        return 2
    try:
        w, h, bpp, rows = read_png(sys.argv[1])
    except (OSError, ValueError, zlib.error) as e:
        print(f"{sys.argv[1]}: {e}", file=sys.stderr)
        return 2
    x0 = int(sys.argv[2])
    bg = rows[0][(w - 1) * bpp : (w - 1) * bpp + 3]
    for y, row in enumerate(rows):
        for x in range(x0, w):
            px = row[x * bpp : x * bpp + 3]
            if max(abs(px[k] - bg[k]) for k in range(3)) > 24:
                print(f"{sys.argv[1]}: drawn at x={x} y={y} (right of {x0}): rgb{tuple(px)}, background rgb{tuple(bg)}")
                return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
