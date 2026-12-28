#!/usr/bin/env python3
"""Generate TapeBar's original logo and matching menu-bar stencil.

Optional design-time dependency: Pillow. The generated PNGs are committed;
neither Python nor Pillow is needed to build or run TapeBar.
"""
from pathlib import Path
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent

def cassette_mask(width, height):
    # The exact same silhouette is used in the project logo and menu.
    # Oversampling keeps the small template legible at Retina resolutions.
    factor = 8
    mask = Image.new("L", (width * factor, height * factor), 0)
    d = ImageDraw.Draw(mask)
    def pt(x, y):
        return (round(x * mask.width / 100), round(y * mask.height / 76))
    def rect(a, b, c, e):
        return (*pt(a, b), *pt(c, e))
    d.rounded_rectangle(rect(5, 8, 95, 68), radius=round(10 * mask.width / 100), fill=255)
    # The cassette window and two visible spool hubs.
    d.rounded_rectangle(rect(14, 19, 86, 44), radius=round(7 * mask.width / 100), fill=0)
    d.rounded_rectangle(rect(25, 29, 75, 34), radius=round(2.5 * mask.width / 100), fill=255)
    for x in (29, 71):
        d.ellipse(rect(x - 9, 22, x + 9, 40), fill=255)
        d.ellipse(rect(x - 4, 27, x + 4, 35), fill=0)
    # The characteristic inset tape-head opening.
    d.polygon([pt(34, 53), pt(66, 53), pt(73, 63), pt(27, 63)], fill=0)
    return mask.resize((width, height), Image.Resampling.LANCZOS)

def cassette_image(width, height, color):
    image = Image.new("RGBA", (width, height), (*color, 255))
    image.putalpha(cassette_mask(width, height))
    return image

# A square identity mark for the README and repository. No text or existing
# proprietary brand glyphs; a red status dot complements the cassette.
S = 1024
logo = Image.new("RGBA", (S, S), (0, 0, 0, 0))
draw = ImageDraw.Draw(logo)
draw.rounded_rectangle((42, 42, 981, 981), radius=208, fill=(25, 30, 38, 255),
                       outline=(59, 67, 79, 255), width=6)
cassette = cassette_image(764, 581, (240, 242, 245))
logo.alpha_composite(cassette, (130, 230))
draw = ImageDraw.Draw(logo)
# A dark separation ring keeps the indicator crisp against the white shape.
draw.ellipse((759, 214, 902, 357), fill=(25, 30, 38, 255))
draw.ellipse((776, 231, 885, 340), fill=(255, 70, 68, 255))
logo.resize((512, 512), Image.Resampling.LANCZOS).save(ROOT / "assets" / "tapebar-logo.png", optimize=True)
# Monochrome alpha mask, with no coloured dot; macOS tints template images.
cassette_image(40, 30, (0, 0, 0)).save(ROOT / "TapeBar.spoon2" / "assets" / "cassette-template.png", optimize=True)
