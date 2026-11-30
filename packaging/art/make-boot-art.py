#!/usr/bin/env python3
"""Draw Simurvan's boot art (ADR 0023) from Libron and the Chini palette.

    python3 packaging/art/make-boot-art.py LIBRON_TTF OUT_DIR

    python3 packaging/art/make-boot-art.py LIBRON_TTF OUT_DIR PLYMOUTH_DIR

Writes OUT_DIR/limine.png: Limine's wallpaper, shown centered on the milk
glaze backdrop (`backdrop: F6F3EC`). The menu's text sits in the upper part
of the screen, so the name sits below the middle. With PLYMOUTH_DIR, also
the boot screen's images (ADR 0023 decision 5): the name in light ink, the
turquoise light that moves through it, the thread under it, the passphrase
prompt and its dots. Text is drawn here, not by Plymouth, so the boot
screen needs no font in the initramfs. The PNGs are committed under
system/; run this again (with the Libron release iso/fetch-fonts.sh pins)
only to change the art. Needs Pillow.
"""
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

BASE = (0xF6, 0xF3, 0xEC)       # milk glaze
INK = (0x13, 0x20, 0x3F)        # cobalt ink
COBALT = (0x1D, 0x44, 0xC2)
TURQUOISE = (0x0A, 0x6E, 0x6D)  # firuze
MUTED = (0x5D, 0x67, 0x85)

W, H = 1600, 900

# The name is set in capitals with open tracking, like letters cut into a
# tile frieze: SIMURVAN, never Simurvan, on every boot screen.
NAME = "SIMURVAN"
TRACKING = 0.14  # extra space between letters, as a fraction of the size


def tracked_box(draw, text: str, font, size: int):
    """(left, top, width, height) of text drawn with TRACKING."""
    gap = round(size * TRACKING)
    first = draw.textbbox((0, 0), text[0], font=font)
    last_x = sum(draw.textlength(c, font=font) + gap for c in text[:-1])
    last = draw.textbbox((last_x, 0), text[-1], font=font)
    whole = draw.textbbox((0, 0), text, font=font)
    return round(first[0]), round(whole[1]), round(last[2] - first[0]), round(whole[3] - whole[1])


def draw_tracked(draw, xy, text: str, font, size: int, fill) -> None:
    gap = round(size * TRACKING)
    x, y = xy
    for c in text:
        draw.text((x, y), c, font=font, fill=fill)
        x += draw.textlength(c, font=font) + gap


def wallpaper(font_path: str) -> Image.Image:
    img = Image.new("RGB", (W, H), BASE)
    # A faint cobalt glow behind the name, like glaze pooling in a bowl.
    glow = Image.new("L", (W, H), 0)
    ImageDraw.Draw(glow).ellipse((W // 2 - 520, 470, W // 2 + 520, 790), fill=46)
    glow = glow.filter(ImageFilter.GaussianBlur(90))
    img.paste(Image.new("RGB", (W, H), (0xDC, 0xE6, 0xFB)), (0, 0), glow)

    d = ImageDraw.Draw(img)
    size = 150
    name = ImageFont.truetype(font_path, size)
    left, top, tw, th = tracked_box(d, NAME, name, size)
    x = (W - tw) // 2 - left
    y = 560
    draw_tracked(d, (x, y), NAME, name, size, INK)
    box = (left, top, left + tw, top + th)
    # The thread of turquoise under the name, fading out at both ends.
    line = Image.new("L", (tw, 4), 0)
    for i in range(tw):
        t = i / max(tw - 1, 1)
        a = int(255 * min(1.0, 4 * t, 4 * (1 - t)))
        for j in range(4):
            line.putpixel((i, j), a)
    ty = y + (box[3] - box[1]) + 46
    img.paste(Image.new("RGB", (tw, 4), TURQUOISE), (x + box[0], ty), line)
    # Four cobalt dots, like the rim of a chini plate.
    for k in range(4):
        cx = W // 2 - 33 + k * 22
        d.ellipse((cx - 3, ty + 26, cx + 3, ty + 32), fill=COBALT if k % 3 == 0 else MUTED)
    return img


NIGHT_TEXT = (0xEE, 0xF1, 0xF8)
NIGHT_SUB = (0xB6, 0xC0, 0xDC)
NIGHT_FIRUZE = (0x4F, 0xD1, 0xC5)


def text_image(font_path: str, size: int, text: str, colour, tracked: bool = False) -> Image.Image:
    font = ImageFont.truetype(font_path, size)
    probe = ImageDraw.Draw(Image.new("L", (1, 1)))
    if tracked:
        left, top, tw, th = tracked_box(probe, text, font, size)
    else:
        b = probe.textbbox((0, 0), text, font=font)
        left, top, tw, th = b[0], b[1], b[2] - b[0], b[3] - b[1]
    img = Image.new("RGBA", (tw + 8, th + 8), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    if tracked:
        draw_tracked(d, (4 - left, 4 - top), text, font, size, colour + (255,))
    else:
        d.text((4 - left, 4 - top), text, font=font, fill=colour + (255,))
    return img


def plymouth(font_path: str, out: Path) -> None:
    out.mkdir(parents=True, exist_ok=True)
    word = text_image(font_path, 100, NAME, NIGHT_TEXT, tracked=True)
    word.save(out / "wordmark.png", optimize=True)
    # A soft turquoise light, brightest in the middle, gone at the edges.
    glow = Image.new("RGBA", (220, 150), NIGHT_FIRUZE + (0,))
    mask = Image.new("L", glow.size, 0)
    ImageDraw.Draw(mask).ellipse((40, 30, 180, 120), fill=120)
    glow.putalpha(mask.filter(ImageFilter.GaussianBlur(26)))
    glow.save(out / "light.png", optimize=True)
    # The thread is as wide as the name it sits under.
    tw = word.width - 8
    thread = Image.new("RGBA", (tw, 3), NIGHT_FIRUZE + (0,))
    a = Image.new("L", thread.size, 0)
    for x in range(tw):
        t = x / (tw - 1)
        v = int(255 * min(1.0, 4 * t, 4 * (1 - t)))
        for y in range(3):
            a.putpixel((x, y), v)
    thread.putalpha(a)
    thread.save(out / "thread.png", optimize=True)
    text_image(font_path, 26, "Passphrase", NIGHT_SUB).save(out / "prompt.png", optimize=True)
    dot = Image.new("RGBA", (14, 14), (0, 0, 0, 0))
    ImageDraw.Draw(dot).ellipse((2, 2, 11, 11), fill=NIGHT_TEXT + (255,))
    dot.save(out / "bullet.png", optimize=True)


def main() -> None:
    font, out = sys.argv[1], Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    wallpaper(font).save(out / "limine.png", optimize=True)
    if len(sys.argv) > 3:
        plymouth(font, Path(sys.argv[3]))


if __name__ == "__main__":
    main()
