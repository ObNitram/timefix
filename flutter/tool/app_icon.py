#!/usr/bin/env python3
"""Draws the iOS app icons, with the shapes of the Android one
(android/app/src/main/res/drawable/ic_launcher_foreground.xml).

Needs Pillow. Run from anywhere: python3 tool/app_icon.py
"""
import json
from pathlib import Path

from PIL import Image, ImageDraw

ICONS = Path(__file__).parent.parent / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
BLUE, WHITE, AMBER = "#1B4F9C", "#FFFFFF", "#FFB545"

# Android crops its 108 x 108 canvas to about 72 x 72; iOS shows everything.
LEFT, SIDE = 18, 72
SMOOTHING = 4


def draw(size: int) -> Image.Image:
    scale = size * SMOOTHING / SIDE
    image = Image.new("RGB", (size * SMOOTHING,) * 2, BLUE)
    canvas = ImageDraw.Draw(image)

    def at(*points):
        return [(v - LEFT) * scale for v in points]

    def line(width, color, *points):
        canvas.line(at(*points), fill=color, width=round(width * scale), joint="curve")
        for x, y in zip(points[::2], points[1::2]):
            r = width / 2
            canvas.ellipse(at(x - r, y - r, x + r, y + r), fill=color)

    canvas.rounded_rectangle(at(33, 33, 75, 75), 6 * scale, fill=WHITE)
    canvas.rounded_rectangle(at(33, 33, 75, 44), 6 * scale, fill=AMBER, corners=(True, True, False, False))
    line(3.6, WHITE, 44, 30, 44, 37)
    line(3.6, WHITE, 64, 30, 64, 37)
    canvas.ellipse(at(42.3, 47.8, 65.7, 71.2), outline=BLUE, width=round(3.4 * scale))
    line(3, BLUE, 54, 54.5, 54, 59.5, 57.8, 62.1)
    return image.resize((size, size), Image.Resampling.LANCZOS)


if __name__ == "__main__":
    for entry in json.loads((ICONS / "Contents.json").read_text())["images"]:
        points = float(entry["size"].split("x")[0])
        draw(round(points * int(entry["scale"][0]))).save(ICONS / entry["filename"], optimize=True)
