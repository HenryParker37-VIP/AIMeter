#!/usr/bin/env python3
"""Generates Resources/AppIcon.icns (Claude Meter's own visual identity: graphite tile + ember gauge)."""
import math, os, sys
from PIL import Image, ImageDraw, ImageFilter

S = 1024
out_dir = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "Resources")

def lerp(a, b, t): return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(len(a)))

def render(size=S):
    sc = 4  # supersample
    W = size * sc
    img = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    # macOS Big Sur+ grid: 824/1024 tile, ~185 radius
    inset = int(W * 100 / 1024); tile = W - 2 * inset; radius = int(W * 185 / 1024)
    # shadow
    sh = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle([inset, inset + W * 0.012, inset + tile, inset + tile + W * 0.012], radius, fill=(0, 0, 0, 120))
    img.alpha_composite(sh.filter(ImageFilter.GaussianBlur(W * 0.018)))
    # graphite gradient tile
    grad = Image.new("RGBA", (W, W))
    gd = ImageDraw.Draw(grad)
    top, bottom = (58, 58, 64), (22, 22, 26)
    for y in range(W):
        gd.line([(0, y), (W, y)], fill=lerp(top, bottom, y / W) + (255,))
    mask = Image.new("L", (W, W), 0)
    ImageDraw.Draw(mask).rounded_rectangle([inset, inset, inset + tile, inset + tile], radius, fill=255)
    img.paste(grad, (0, 0), mask)
    # Translucent strokes go on their own layer and are composited (ImageDraw doesn't blend).
    layer = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)

    cx, cy = W / 2, W * 0.555
    r = W * 0.285
    thick = int(W * 0.07)
    box = [cx - r, cy - r, cx + r, cy + r]
    start, end = 150, 390  # 240-degree gauge, PIL angles clockwise from 3 o'clock
    d.arc(box, start, end, fill=(255, 255, 255, 30), width=thick)
    img.alpha_composite(layer)
    layer = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    # ember fill with gradient segments
    ember_a, ember_b = (240, 170, 120), (226, 112, 74)
    fill_to = start + (end - start) * 0.68
    steps = 80
    for i in range(steps):
        a0 = start + (fill_to - start) * i / steps
        a1 = start + (fill_to - start) * (i + 1) / steps + 0.6
        d.arc(box, a0, a1, fill=lerp(ember_a, ember_b, i / steps) + (255,), width=thick)
    # round caps
    for ang, col in ((start, ember_a), (fill_to, ember_b)):
        rad = math.radians(ang)
        px, py = cx + (r - thick / 2) * math.cos(rad), cy + (r - thick / 2) * math.sin(rad)
        d.ellipse([px - thick / 2, py - thick / 2, px + thick / 2, py + thick / 2], fill=col + (255,))
    # tick marks
    for k in range(9):
        ang = math.radians(start + (end - start) * k / 8)
        r1, r2 = r - thick * 1.25, r - thick * 1.25 - W * 0.03
        d.line([(cx + r1 * math.cos(ang), cy + r1 * math.sin(ang)), (cx + r2 * math.cos(ang), cy + r2 * math.sin(ang))],
               fill=(255, 255, 255, 90), width=int(W * 0.008))
    img.alpha_composite(layer)
    d = ImageDraw.Draw(img)
    # needle
    ang = math.radians(fill_to)
    L = r * 0.78
    tip = (cx + L * math.cos(ang), cy + L * math.sin(ang))
    perp = ang + math.pi / 2
    bw = W * 0.022
    base1 = (cx + bw * math.cos(perp), cy + bw * math.sin(perp))
    base2 = (cx - bw * math.cos(perp), cy - bw * math.sin(perp))
    d.polygon([tip, base1, base2], fill=(245, 240, 235, 255))
    hub = W * 0.045
    d.ellipse([cx - hub, cy - hub, cx + hub, cy + hub], fill=(245, 240, 235, 255))
    d.ellipse([cx - hub * 0.45, cy - hub * 0.45, cx + hub * 0.45, cy + hub * 0.45], fill=(226, 112, 74, 255))
    return img.resize((size, size), Image.LANCZOS)

icon = render(1024)
os.makedirs(out_dir, exist_ok=True)
icon.save(os.path.join(out_dir, "AppIcon-1024.png"))
icon.save(os.path.join(out_dir, "AppIcon.icns"), sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
print("wrote", out_dir)
