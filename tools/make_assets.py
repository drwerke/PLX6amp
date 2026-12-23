#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""Icon and launch images, drawn from scratch with Pillow (a record with an amber label). Output in res/img."""
import os
from PIL import Image, ImageDraw

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "res", "img")
BACK, AMBER = (27, 27, 29), (255, 171, 26)


def disc(size, label=AMBER):
    S = size * 4
    im = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    ring = lambda k, **kw: d.ellipse([S * (1 - k) / 2, S * (1 - k) / 2, S * (1 + k) / 2, S * (1 + k) / 2], **kw)
    ring(1.0, fill=(8, 8, 9, 255))
    for k in (0.9, 0.78, 0.66, 0.54):
        ring(k, outline=(52, 52, 56, 255), width=max(1, S // 160))
    ring(0.42, fill=label + (255,))
    ring(0.07, fill=BACK + (255,))
    return im.resize((size, size), Image.LANCZOS)


def icon(size):
    im = Image.new("RGB", (size, size), BACK)
    px = im.load()
    for y in range(size):
        v = int(62 - 34 * y / size)
        for x in range(size):
            px[x, y] = (v, v, v + 2)
    d = disc(int(size * 0.82))
    o = (size - d.width) // 2
    im.paste(d, (o, o), d)
    return im


def launch(w, h, scale, status):
    im = Image.new("RGB", (w, h), BACK)
    ImageDraw.Draw(im).rectangle([0, 0, w, (status + 44) * scale - 1], fill=(44, 44, 47))
    d = disc(96 * scale, (90, 90, 94))
    im.paste(d, ((w - d.width) // 2, (h - d.height) // 2), d)
    return im


os.makedirs(OUT, exist_ok=True)
for name, size in (("Icon", 57), ("Icon@2x", 114), ("Icon-72", 72), ("Icon-72@2x", 144)):
    icon(size).save(os.path.join(OUT, name + ".png"))
# iPhone: the image includes the status bar; iPad (~ipad names) does not
for name, w, h, scale, status in (("Default", 320, 480, 1, 20), ("Default@2x", 640, 960, 2, 20),
                                  ("Default-568h@2x", 640, 1136, 2, 20),
                                  ("Default-Portrait~ipad", 768, 1004, 1, 0), ("Default-Portrait@2x~ipad", 1536, 2008, 2, 0),
                                  ("Default-Landscape~ipad", 1024, 748, 1, 0), ("Default-Landscape@2x~ipad", 2048, 1496, 2, 0)):
    launch(w, h, scale, status).save(os.path.join(OUT, name + ".png"), optimize=True)
