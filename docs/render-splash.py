#!/usr/bin/env python3
"""Render a README-only title card without running hardware-facing code.

Requires Pillow and a monospace TrueType font. Run from any directory:
    python3 docs/render-splash.py [path/to/monospace.ttf]
"""
from pathlib import Path
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[1]
source = (ROOT / 'host/cpu_usage_monitor.sh').read_text()
art = source.split("cat << 'title'\n", 1)[1].split('\ntitle', 1)[0]
# Underscores fill the negative space, not the slash-built 3D lettering.
# Replace rather than delete them to preserve the original character alignment.
lines = [line.replace('_', ' ').rstrip() for line in art.splitlines()]
font_path = sys.argv[1] if len(sys.argv) > 1 else '/usr/share/fonts/TTF/IBMPlexMono-Regular.ttf'
font = ImageFont.truetype(font_path, 24)
line_height = 32
padding = 64
width = int(max(font.getlength(line) for line in lines) + 2 * padding)
height = len(lines) * line_height + 2 * padding
background = Image.new('RGB', (width, height), '#0c0e12')
mask = Image.new('L', background.size)
draw = ImageDraw.Draw(mask)
for row, line in enumerate(lines):
    draw.text((padding, padding + row * line_height), line, font=font, fill=255)
# Restrained orange halo, with sharp full-brightness glyphs on top.
for radius, strength in ((12, 0.35), (4, 0.5)):
    glow = mask.filter(ImageFilter.GaussianBlur(radius)).point(lambda p: int(p * strength))
    background.paste('#ff6500', (0, 0), glow)
background.paste('#ff8a24', (0, 0), mask)
background.save(ROOT / 'docs/images/splash-screen.png', optimize=True)
print(f'Saved splash-screen.png ({width} x {height})')
