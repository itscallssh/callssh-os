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


def wallpaper(font_path: str) -> Image.Image:
    img = Image.new("RGB", (W, H), BASE)
    # A faint cobalt glow behind the name, like glaze pooling in a bowl.
    glow = Image.new("L", (W, H), 0)
    ImageDraw.Draw(glow).ellipse((W // 2 - 520, 470, W // 2 + 520, 790), fill=46)
    glow = glow.filter(ImageFilter.GaussianBlur(90))
    img.paste(Image.new("RGB", (W, H), (0xDC, 0xE6, 0xFB)), (0, 0), glow)

    d = ImageDraw.Draw(img)
    name = ImageFont.truetype(font_path, 132)
    word = "Simurvan"
    box = d.textbbox((0, 0), word, font=name)
    tw = box[2] - box[0]
    x = (W - tw) // 2 - box[0]
    y = 560
    d.text((x, y), word, font=name, fill=INK)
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


def text_image(font_path: str, size: int, text: str, colour) -> Image.Image:
    font = ImageFont.truetype(font_path, size)
    box = ImageDraw.Draw(Image.new("L", (1, 1))).textbbox((0, 0), text, font=font)
    w, h = box[2] - box[0] + 8, box[3] - box[1] + 8
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    ImageDraw.Draw(img).text((4 - box[0], 4 - box[1]), text, font=font, fill=colour + (255,))
    return img


def plymouth(font_path: str, out: Path) -> None:
    out.mkdir(parents=True, exist_ok=True)
    text_image(font_path, 88, "Simurvan", NIGHT_TEXT).save(out / "wordmark.png", optimize=True)
    # A soft turquoise light, brightest in the middle, gone at the edges.
    glow = Image.new("RGBA", (220, 150), NIGHT_FIRUZE + (0,))
    mask = Image.new("L", glow.size, 0)
    ImageDraw.Draw(mask).ellipse((40, 30, 180, 120), fill=120)
    glow.putalpha(mask.filter(ImageFilter.GaussianBlur(26)))
    glow.save(out / "light.png", optimize=True)
    thread = Image.new("RGBA", (420, 3), NIGHT_FIRUZE + (0,))
    a = Image.new("L", thread.size, 0)
    for x in range(420):
        t = x / 419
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
