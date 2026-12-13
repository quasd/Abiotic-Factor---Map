#!/usr/bin/env python3
"""Save map layers as 256-colour palette PNGs (with per-entry alpha).

The game decodes a layer PNG on the game thread when it is first shown
(ImportFileAsTexture2D). A palette PNG decodes about 5x faster than RGBA
and is about 5x smaller; libimagequant keeps it visually identical (mean
error under 0.1 of 255 on the layers).

Usage: palette_png.py FILE.png...   (converts the files in place)
"""
import sys

from PIL import Image


def save_layer_png(img, path):
    img = img.convert('RGBA')
    try:
        q = img.quantize(256, method=Image.Quantize.LIBIMAGEQUANT, dither=Image.Dither.NONE)
    except (ValueError, OSError):   # PIL built without libimagequant: keep RGBA
        img.save(path, optimize=True)
        return False
    q.save(path, optimize=True)
    return True


def main():
    for path in sys.argv[1:]:
        img = Image.open(path)
        if img.mode == 'P':
            continue
        if not save_layer_png(img, path):
            sys.exit('libimagequant is not available in this PIL build')
        print(path)


if __name__ == '__main__':
    main()
