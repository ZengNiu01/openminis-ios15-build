#!/usr/bin/env python3
"""Rebuild the legacy AppIcon sizes the iOS 15 asset catalog still needs.

The appiconset held only three 1024x1024 universal images (the iOS 26 single
size format). A deployment target of 15.0 reads the classic idiom/scale grid
instead, so Assets.car carried no icon SpringBoard could use and the installed
app showed a blank tile. This regenerates that grid from the same 1024 source,
leaving the iOS 26 entries in place.
"""
import json
from pathlib import Path
from PIL import Image

SET = Path(__file__).resolve().parent.parent / "src/ios/Assets.xcassets/AppIcon.appiconset"
SRC = SET / "Icon-1024.png"

# (idiom, size, scale, pixel, filename)
GRID = [
    ("iphone", "20x20", "2x", 40, "Icon-20@2x.png"),
    ("iphone", "20x20", "3x", 60, "Icon-20@3x.png"),
    ("iphone", "29x29", "2x", 58, "Icon-29@2x.png"),
    ("iphone", "29x29", "3x", 87, "Icon-29@3x.png"),
    ("iphone", "40x40", "2x", 80, "Icon-40@2x.png"),
    ("iphone", "40x40", "3x", 120, "Icon-40@3x.png"),
    ("iphone", "60x60", "2x", 120, "Icon-60@2x.png"),
    ("iphone", "60x60", "3x", 180, "Icon-60@3x.png"),
    ("ipad", "20x20", "1x", 20, "Icon-20-ipad.png"),
    ("ipad", "20x20", "2x", 40, "Icon-20@2x-ipad.png"),
    ("ipad", "29x29", "1x", 29, "Icon-29-ipad.png"),
    ("ipad", "29x29", "2x", 58, "Icon-29@2x-ipad.png"),
    ("ipad", "40x40", "1x", 40, "Icon-40-ipad.png"),
    ("ipad", "40x40", "2x", 80, "Icon-40@2x-ipad.png"),
    ("ipad", "76x76", "1x", 76, "Icon-76-ipad.png"),
    ("ipad", "76x76", "2x", 152, "Icon-76@2x-ipad.png"),
    ("ipad", "83.5x83.5", "2x", 167, "Icon-83.5@2x-ipad.png"),
    ("ios-marketing", "1024x1024", "1x", 1024, "Icon-1024-marketing.png"),
]

src = Image.open(SRC).convert("RGBA")
if src.size != (1024, 1024):
    raise SystemExit(f"source must be 1024x1024, got {src.size}")

images = []
for idiom, size, scale, px, name in GRID:
    out = SET / name
    src.resize((px, px), Image.LANCZOS).save(out, "PNG", optimize=True)
    images.append({"filename": name, "idiom": idiom, "scale": scale, "size": size})
    print(f"{name:26s} {px}x{px}")

# Keep the iOS 26 single-size entries that already shipped.
for name, dark in (("Icon-1024.png", None),
                   ("Icon-1024-Dark.png", "dark"),
                   ("Icon-1024-Tinted.png", "tinted")):
    entry = {"filename": name, "idiom": "universal", "platform": "ios", "size": "1024x1024"}
    if dark:
        entry["appearances"] = [{"appearance": "luminosity", "value": dark}]
    images.append(entry)

contents = {"images": images, "info": {"author": "xcode", "version": 1}}
(SET / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")
print(f"\nwrote {len(images)} entries")
