#!/usr/bin/env python3
"""A PNG of text in a console font, to look at a glyph before it ships.

    packaging/console-font/preview.py FONT.psf.gz OUT.png "TEXT" [SCALE]
"""
import struct
import sys
import zlib

sys.path.insert(0, __file__.rsplit("/", 1)[0])
from make import bits, load  # noqa: E402


def main():
    font, out, text = sys.argv[1:4]
    scale = int(sys.argv[4]) if len(sys.argv) > 4 else 2
    glyphs, w, h, uni = load(open(font, "rb").read())
    find = {e[0]: g for g, es in enumerate(uni) for e in es if len(e) == 1}
    lines = text.split("\n")
    cols = max(len(l) for l in lines)
    W, H = cols * w * scale, len(lines) * h * scale
    fg, bg = (0x86, 0xA8, 0xFF), (0x0C, 0x14, 0x30)
    rows = [[bg] * W for _ in range(H)]
    for ln, l in enumerate(lines):
        for c, ch in enumerate(l):
            px = bits(glyphs[find.get(ord(ch), find[ord("?")])], w, h)
            for y in range(h):
                for x in range(w):
                    if px[y][x]:
                        for dy in range(scale):
                            for dx in range(scale):
                                rows[(ln * h + y) * scale + dy][(c * w + x) * scale + dx] = fg
    raw = b"".join(b"\x00" + bytes(v for p in r for v in p) for r in rows)

    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    open(out, "wb").write(png)


if __name__ == "__main__":
    main()
