#!/usr/bin/env python3
"""Zeichnet das App-Symbol (Bordeaux, weißes Mikrofon, Textzeilen) für Android und Mac."""
import os
from PIL import Image, ImageDraw

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.join(here, "..")
S = 1024
BD, BD2, AC = (0x5E, 0x1A, 0x2B), (0x4A, 0x12, 0x20), (0xC9, 0x56, 0x6E)


def draw(size, rounded=True):
    k = 4  # Überabtastung für weiche Kanten
    s = size * k
    im = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    u = s / S
    m = 100 * u if rounded else 0
    r = 210 * u
    d.rounded_rectangle([m, m, s - m, s - m], radius=r, fill=BD2)
    d.rounded_rectangle([m, m, s - m, s - m - 26 * u], radius=r, fill=BD)
    # Mikrofon
    cx = 400 * u
    d.rounded_rectangle([cx - 95 * u, 250 * u, cx + 95 * u, 560 * u], radius=95 * u, fill="white")
    w = 34 * u
    d.arc([cx - 165 * u, 330 * u, cx + 165 * u, 660 * u], 0, 180, fill="white", width=int(w))
    d.line([cx, 660 * u, cx, 760 * u], fill="white", width=int(w))
    d.rounded_rectangle([cx - 90 * u, 745 * u, cx + 90 * u, 779 * u], radius=17 * u, fill="white")
    # Textzeilen
    x0 = 610 * u
    for i, (y, ln) in enumerate([(330, 210), (440, 250), (550, 180), (660, 230)]):
        d.rounded_rectangle([x0, y * u, x0 + ln * u, y * u + 46 * u], radius=23 * u,
                            fill=AC if i == 3 else (255, 255, 255, 235))
    return im.resize((size, size), Image.LANCZOS)


if __name__ == "__main__":
    for name, px in [("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)]:
        p = os.path.join(root, "android", "res", "drawable-" + name)
        os.makedirs(p, exist_ok=True)
        draw(px).save(os.path.join(p, "ic_launcher.png"))
    big = draw(1024)
    big.save(os.path.join(root, "mac", "AppIcon.icns"),
             sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
    big.save(os.path.join(here, "icon-preview.png"))
    print("Symbole geschrieben")
