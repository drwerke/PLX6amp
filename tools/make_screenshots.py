#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""Turns the pictures of the demo tour into the ones of the README (needs Pillow on this computer, not in the app).

    python3 -I tools/make_screenshots.py FOLDER [FOLDER ...] [--out docs/screenshots] [--colors 256]

FOLDER holds the PNGs copied from a device (tools/demo_device.sh fetch); give one per device to combine them.
It writes a few side by side strips (and the two large iPad pictures), without any frame or logo, and prints the
section to paste into the README. Files are re-encoded, so no metadata of the originals is kept.
"""
import argparse, os, re, sys

from PIL import Image, ImageStat

NAME = re.compile(r"^(iphone|ipad-portrait|ipad-landscape)-(\d\d-[a-z-]+)\.png$")
GAP = 24
# output file, device, pictures side by side, width of each, text for readers who cannot see it
SHEETS = [
    ("iphone-playing", "iphone", ["01-home", "04-now-playing", "05-lyrics", "06-queue"], 320,
     "Home, Now Playing, timed lyrics and the queue on an iPhone"),
    ("iphone-library", "iphone", ["11-menu", "02-albums", "03-album", "10-genres"], 320,
     "Menu, albums, an album page and genres on an iPhone"),
    ("iphone-more", "iphone", ["07-equalizer", "08-history", "09-statistics", "13-downloads-search"], 320,
     "Equalizer, history, statistics and search in the downloads on an iPhone"),
    ("ipad-home", "ipad-landscape", ["01-home"], 1024, "Home on an iPad"),
    ("ipad-album", "ipad-landscape", ["03-album"], 1024, "An album page on an iPad"),
    ("ipad-portrait", "ipad-portrait", ["04-now-playing", "09-statistics"], 512, "Now Playing and statistics on an iPad"),
]


def collect(folders):
    found = {}
    for folder in folders:
        for file in sorted(os.listdir(folder)):
            m = NAME.match(file)
            if m:
                found[(m.group(1), m.group(2))] = os.path.join(folder, file)
        done = os.path.join(folder, "tour.done")
        if os.path.exists(done):
            with open(done, encoding="utf-8") as f:
                state = f.read().strip()
            if not state.startswith("OK"):
                print("WARNING: %s: the tour reported %s (see tour.log)" % (folder, state))
        else:
            print("WARNING: %s: no tour.done, the tour may be incomplete" % folder)
    return found


def load(path, width):
    with Image.open(path) as im:
        im = im.convert("RGB")
    if max(ImageStat.Stat(im).mean) < 4:
        print("WARNING: %s is almost black: was the screen off?" % path)
    if im.width > width:                        # never enlarged
        im = im.resize((width, round(im.height * width / im.width)), Image.LANCZOS)
    return im


def sheet(pictures):
    """Side by side on a transparent background, which suits a light and a dark page."""
    if len(pictures) == 1:
        return pictures[0]
    out = Image.new("RGBA", (sum(p.width for p in pictures) + GAP * (len(pictures) - 1),
                             max(p.height for p in pictures)), (0, 0, 0, 0))
    x = 0
    for p in pictures:
        out.paste(p, (x, 0))
        x += p.width + GAP
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("folders", nargs="+", help="folders with the PNGs of the tour")
    ap.add_argument("--out", default=os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                                                  "docs", "screenshots"))
    ap.add_argument("--colors", type=int, help="reduce to this many colours: smaller files, gradients may show bands")
    args = ap.parse_args()
    found = collect(args.folders)
    made = []
    for name, device, parts, width, alt in SHEETS:
        missing = [p for p in parts if (device, p) not in found]
        if len(missing) == len(parts):
            continue
        for p in missing:
            print("missing: %s-%s.png (left out of %s)" % (device, p, name))
        pictures = [load(found[device, p], width) for p in parts if (device, p) in found]
        out = sheet(pictures)
        if args.colors:
            out = out.quantize(args.colors, method=Image.Quantize.FASTOCTREE)
        os.makedirs(args.out, exist_ok=True)
        path = os.path.join(args.out, name + ".png")
        out.save(path, optimize=True)
        print("%s  %dx%d  %d KB" % (path, out.width, out.height, os.path.getsize(path) // 1024))
        made.append((name, alt))
    if not made:
        sys.exit("no picture of the tour in: %s" % ", ".join(args.folders))
    print("\n--- README section ---\n\n## Screenshots\n\nArtists, albums and artwork are invented "
          "([how they are made](docs/SCREENSHOTS.md)).\n")
    for name, alt in made:
        print("![%s](docs/screenshots/%s.png)\n" % (alt, name))


if __name__ == "__main__":
    main()
