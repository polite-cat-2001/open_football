#!/usr/bin/env python3
"""Deterministic procedural vector-to-PNG generator for clean club crests and tournament badges.

Zero neural networks / AI models — pure parametric vector geometry rasterized at
4x supersampling (SSAA) with Pillow + NumPy for crisp anti-aliased edges and clean
alpha transparency.

Prototype / visual gate mode (Ticket 01):
  python tools/generate_clean_crests.py --sample 20 --out .scratch/patch-system-and-clean-base/preview_crests

Full build mode (Ticket 11) will invoke the same deterministic renderers for all
4,757+ clubs and ~300 tournaments.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import math
import os
import re
import sqlite3
import time
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
FONTS_DIR = REPO_ROOT / "assets" / "ui" / "fonts"

CREST_SIZE = 256
TOURNAMENT_SIZE = (139, 181)
SSAA = 4

# ---------------------------------------------------------------------------
# Color & hashing utilities
# ---------------------------------------------------------------------------

def stable_hash(key: str) -> int:
    return int.from_bytes(hashlib.sha256(key.encode("utf-8")).digest()[:8], "big")


def parse_hex_color(value: str, fallback: tuple[int, int, int]) -> tuple[int, int, int]:
    if not value:
        return fallback
    s = value.strip().lstrip("#")
    if len(s) != 6 or not re.fullmatch(r"[0-9a-fA-F]{6}", s):
        return fallback
    return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16))


def rel_luminance(rgb: tuple[int, int, int]) -> float:
    def _lin(c: int) -> float:
        x = c / 255.0
        return x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4
    r, g, b = rgb
    return 0.2126 * _lin(r) + 0.7152 * _lin(g) + 0.0722 * _lin(b)


def contrast_ratio(c1: tuple[int, int, int], c2: tuple[int, int, int]) -> float:
    l1 = rel_luminance(c1)
    l2 = rel_luminance(c2)
    hi, lo = max(l1, l2), min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)


def mix_rgb(a: tuple[int, int, int], b: tuple[int, int, int], t: float) -> tuple[int, int, int]:
    t = max(0.0, min(1.0, t))
    return (
        int(round(a[0] * (1.0 - t) + b[0] * t)),
        int(round(a[1] * (1.0 - t) + b[1] * t)),
        int(round(a[2] * (1.0 - t) + b[2] * t)),
    )


def clamp_rgb(r: float, g: float, b: float) -> tuple[int, int, int]:
    return (
        max(0, min(255, int(round(r)))),
        max(0, min(255, int(round(g)))),
        max(0, min(255, int(round(b)))),
    )


def color_distance(a: tuple[int, int, int], b: tuple[int, int, int]) -> float:
    return math.sqrt((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2)


def refine_club_palette(
    c1_hex: str, c2_hex: str, seed: int
) -> tuple[tuple[int, int, int], tuple[int, int, int], tuple[int, int, int], tuple[int, int, int]]:
    """Return (primary, secondary, trim/metal, plaque_bg) with guaranteed visual pop."""
    c1 = parse_hex_color(c1_hex, (24, 58, 128))
    c2 = parse_hex_color(c2_hex, (240, 240, 240))

    # Avoid ultra-harsh pure neon saturation slightly for a rich broadcast-style palette
    # while staying faithful to the club's colors.
    if color_distance(c1, c2) < 55:
        # Both colors nearly identical (e.g. white/white or black/black)
        if rel_luminance(c1) > 0.5:
            c2 = (22, 32, 54) if (seed % 2 == 0) else (168, 28, 40)
        else:
            c2 = (242, 244, 248)

    # Metallic or high-contrast trim for outer frame & accents
    gold = (218, 178, 72)
    silver = (216, 222, 232)
    dark_trim = (20, 24, 34)
    white_trim = (246, 248, 252)

    lum1 = rel_luminance(c1)
    lum2 = rel_luminance(c2)
    avg_lum = 0.5 * (lum1 + lum2)

    if avg_lum > 0.55:
        trim = dark_trim if contrast_ratio(c1, dark_trim) > 3.5 else mix_rgb(c1, (0, 0, 0), 0.65)
    elif (seed % 3) == 0 and contrast_ratio(c1, gold) >= 2.2:
        trim = gold
    elif contrast_ratio(c1, white_trim) >= 3.0:
        trim = silver
    else:
        trim = white_trim

    # Clean dark or deep-primary plaque for monogram legibility
    if lum1 < 0.22:
        plaque = mix_rgb(c1, (8, 10, 16), 0.25)
    elif lum2 < 0.22:
        plaque = mix_rgb(c2, (8, 10, 16), 0.25)
    else:
        plaque = mix_rgb(c1, (10, 14, 24), 0.62)

    return c1, c2, trim, plaque


def best_text_color(bg: tuple[int, int, int], accent: tuple[int, int, int]) -> tuple[int, int, int]:
    white = (250, 251, 253)
    dark = (16, 20, 28)
    if contrast_ratio(bg, accent) >= 4.8:
        return accent
    return white if contrast_ratio(bg, white) >= contrast_ratio(bg, dark) else dark


# ---------------------------------------------------------------------------
# Font loader
# ---------------------------------------------------------------------------

_FONT_CACHE: dict[tuple[str, int], ImageFont.FreeTypeFont | ImageFont.ImageFont] = {}


def load_font(style: str, size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    key = (style, size)
    if key in _FONT_CACHE:
        return _FONT_CACHE[key]

    candidates = {
        "display": [
            FONTS_DIR / "BarlowCondensed-ExtraBold.ttf",
            FONTS_DIR / "AlegreyaSansSC-ExtraBold.ttf",
            Path("C:/Windows/Fonts/arialbd.ttf"),
        ],
        "serif_sc": [
            FONTS_DIR / "AlegreyaSansSC-ExtraBold.ttf",
            FONTS_DIR / "BarlowCondensed-Bold.ttf",
            Path("C:/Windows/Fonts/georgiab.ttf"),
        ],
        "ui": [
            FONTS_DIR / "BarlowCondensed-Bold.ttf",
            FONTS_DIR / "Inter-Variable.ttf",
            Path("C:/Windows/Fonts/segoeui.ttf"),
        ],
    }.get(style, [FONTS_DIR / "BarlowCondensed-ExtraBold.ttf"])

    font: ImageFont.FreeTypeFont | ImageFont.ImageFont | None = None
    for p in candidates:
        if p.is_file():
            try:
                font = ImageFont.truetype(str(p), size=size)
                break
            except Exception:
                pass
    if font is None:
        font = ImageFont.load_default()
    _FONT_CACHE[key] = font
    return font


# ---------------------------------------------------------------------------
# Parametric vector geometry (normalized in [-1, 1] x [-1, 1])
# ---------------------------------------------------------------------------

def _cubic_bezier(p0, p1, p2, p3, steps: int = 24) -> list[tuple[float, float]]:
    pts = []
    for i in range(steps + 1):
        t = i / steps
        mt = 1.0 - t
        x = mt**3 * p0[0] + 3 * mt**2 * t * p1[0] + 3 * mt * t**2 * p2[0] + t**3 * p3[0]
        y = mt**3 * p0[1] + 3 * mt**2 * t * p1[1] + 3 * mt * t**2 * p2[1] + t**3 * p3[1]
        pts.append((x, y))
    return pts


def _mirror_right_half(right_pts: list[tuple[float, float]]) -> list[tuple[float, float]]:
    """Build closed symmetric polygon from top-center -> right side -> bottom-center."""
    left_pts = [(-x, y) for (x, y) in reversed(right_pts[1:-1])]
    return right_pts + left_pts


SHIELD_SHAPES = [
    "classic_heater",
    "pointed_gothic",
    "modern_hex",
    "roundel",
    "swiss_shield",
    "iberian_crest",
    "italian_oval",
    "diamond_lozenge",
    "kite_shield",
    "baroque_curved",
    "octagonal_badge",
    "pentagon_crest",
    "crowned_shield",
    "broad_modern",
]


def shield_polygon(shape: str) -> list[tuple[float, float]]:
    """Return closed vector polygon in normalized coordinates [-0.9, 0.9]."""
    if shape == "classic_heater":
        r = [(0.0, -0.84), (0.76, -0.84)]
        r += _cubic_bezier((0.76, -0.84), (0.78, -0.05), (0.64, 0.54), (0.0, 0.90), 28)[1:]
        return _mirror_right_half(r)

    if shape == "pointed_gothic":
        r = [(0.0, -0.86)]
        r += _cubic_bezier((0.0, -0.86), (0.38, -0.80), (0.64, -0.80), (0.78, -0.86), 14)[1:]
        r += _cubic_bezier((0.78, -0.86), (0.80, -0.15), (0.58, 0.56), (0.0, 0.92), 28)[1:]
        return _mirror_right_half(r)

    if shape == "modern_hex":
        r = [(0.0, -0.88), (0.78, -0.46), (0.78, 0.36), (0.0, 0.90)]
        return _mirror_right_half(r)

    if shape == "roundel":
        pts = []
        n = 96
        for i in range(n):
            a = 2.0 * math.pi * i / n - math.pi / 2.0
            pts.append((0.84 * math.cos(a), 0.84 * math.sin(a)))
        return pts

    if shape == "swiss_shield":
        r = [(0.0, -0.84), (0.56, -0.84), (0.76, -0.64), (0.76, -0.04)]
        r += _cubic_bezier((0.76, -0.04), (0.76, 0.50), (0.48, 0.76), (0.0, 0.90), 24)[1:]
        return _mirror_right_half(r)

    if shape == "iberian_crest":
        r = [(0.0, -0.82), (0.78, -0.82), (0.78, 0.20)]
        r += _cubic_bezier((0.78, 0.20), (0.78, 0.72), (0.36, 0.84), (0.0, 0.90), 24)[1:]
        return _mirror_right_half(r)

    if shape == "italian_oval":
        pts = []
        n = 96
        for i in range(n):
            a = 2.0 * math.pi * i / n - math.pi / 2.0
            pts.append((0.68 * math.cos(a), 0.88 * math.sin(a)))
        return pts

    if shape == "diamond_lozenge":
        r = [(0.0, -0.88)]
        r += _cubic_bezier((0.0, -0.88), (0.30, -0.62), (0.64, -0.26), (0.82, 0.0), 16)[1:]
        r += _cubic_bezier((0.82, 0.0), (0.64, 0.26), (0.30, 0.62), (0.0, 0.90), 16)[1:]
        return _mirror_right_half(r)

    if shape == "kite_shield":
        r = [(0.0, -0.88)]
        r += _cubic_bezier((0.0, -0.88), (0.44, -0.88), (0.72, -0.74), (0.74, -0.44), 16)[1:]
        r += _cubic_bezier((0.74, -0.44), (0.74, 0.14), (0.42, 0.64), (0.0, 0.92), 24)[1:]
        return _mirror_right_half(r)

    if shape == "baroque_curved":
        r = [(0.0, -0.88)]
        r += _cubic_bezier((0.0, -0.88), (0.32, -0.74), (0.62, -0.76), (0.82, -0.66), 14)[1:]
        r += _cubic_bezier((0.82, -0.66), (0.66, -0.34), (0.78, 0.16), (0.66, 0.44), 18)[1:]
        r += _cubic_bezier((0.66, 0.44), (0.50, 0.72), (0.20, 0.78), (0.0, 0.92), 16)[1:]
        return _mirror_right_half(r)

    if shape == "octagonal_badge":
        r = [(0.0, -0.86), (0.44, -0.86), (0.80, -0.48), (0.80, 0.36), (0.42, 0.80), (0.0, 0.90)]
        return _mirror_right_half(r)

    if shape == "pentagon_crest":
        r = [(0.0, -0.86), (0.78, -0.68), (0.72, 0.32), (0.0, 0.90)]
        return _mirror_right_half(r)

    if shape == "crowned_shield":
        r = [
            (0.0, -0.90), (0.20, -0.82), (0.44, -0.88), (0.64, -0.78),
            (0.76, -0.72), (0.76, -0.02),
        ]
        r += _cubic_bezier((0.76, -0.02), (0.76, 0.48), (0.44, 0.76), (0.0, 0.90), 24)[1:]
        return _mirror_right_half(r)

    # broad_modern
    r = [(0.0, -0.86)]
    r += _cubic_bezier((0.0, -0.86), (0.46, -0.86), (0.80, -0.76), (0.82, -0.58), 14)[1:]
    r += _cubic_bezier((0.82, -0.58), (0.84, 0.18), (0.58, 0.66), (0.0, 0.90), 26)[1:]
    return _mirror_right_half(r)


def _scale_poly(
    pts: list[tuple[float, float]], cx: float, cy: float, rx: float, ry: float, scale: float = 1.0
) -> list[tuple[float, float]]:
    return [(cx + x * rx * scale, cy + y * ry * scale) for (x, y) in pts]


# ---------------------------------------------------------------------------
# Heraldic patterns (12 distinct patterns drawn onto supersampled canvas)
# ---------------------------------------------------------------------------

PATTERNS = [
    "vertical_stripes",
    "hoops",
    "halves_vertical",
    "halves_horizontal",
    "quarters",
    "diagonal_sash",
    "reverse_sash",
    "chevron",
    "nordic_cross",
    "saltire",
    "central_pale",
    "chief_bar",
]


def draw_pattern(
    size: tuple[int, int],
    pattern: str,
    c1: tuple[int, int, int],
    c2: tuple[int, int, int],
    trim: tuple[int, int, int],
) -> Image.Image:
    w, h = size
    img = Image.new("RGBA", (w, h), (*c1, 255))
    d = ImageDraw.Draw(img)

    if pattern == "vertical_stripes":
        n = 5
        sw = w / n
        for i in range(n):
            if i % 2 == 1:
                d.rectangle([i * sw, 0, (i + 1) * sw, h], fill=(*c2, 255))

    elif pattern == "hoops":
        n = 6
        sh = h / n
        for i in range(n):
            if i % 2 == 1:
                d.rectangle([0, i * sh, w, (i + 1) * sh], fill=(*c2, 255))

    elif pattern == "halves_vertical":
        d.rectangle([w // 2, 0, w, h], fill=(*c2, 255))

    elif pattern == "halves_horizontal":
        d.rectangle([0, h // 2, w, h], fill=(*c2, 255))

    elif pattern == "quarters":
        d.rectangle([w // 2, 0, w, h // 2], fill=(*c2, 255))
        d.rectangle([0, h // 2, w // 2, h], fill=(*c2, 255))

    elif pattern == "diagonal_sash":
        bw = w * 0.22
        d.polygon([(-bw, 0), (bw, 0), (w + bw, h), (w - bw, h)], fill=(*c2, 255))
        # Subtle thin accent edges along the sash
        ew = w * 0.025
        d.line([(-bw, 0), (w - bw, h)], fill=(*trim, 220), width=max(2, int(ew)))
        d.line([(bw, 0), (w + bw, h)], fill=(*trim, 220), width=max(2, int(ew)))

    elif pattern == "reverse_sash":
        bw = w * 0.22
        d.polygon([(w - bw, 0), (w + bw, 0), (bw, h), (-bw, h)], fill=(*c2, 255))
        ew = w * 0.025
        d.line([(w - bw, 0), (-bw, h)], fill=(*trim, 220), width=max(2, int(ew)))
        d.line([(w + bw, 0), (bw, h)], fill=(*trim, 220), width=max(2, int(ew)))

    elif pattern == "chevron":
        y0 = h * 0.26
        th = h * 0.20
        d.polygon(
            [(0, y0), (w * 0.5, y0 + h * 0.30), (w, y0),
             (w, y0 + th), (w * 0.5, y0 + th + h * 0.30), (0, y0 + th)],
            fill=(*c2, 255),
        )

    elif pattern == "nordic_cross":
        cw = w * 0.22
        d.rectangle([w * 0.5 - cw * 0.5, 0, w * 0.5 + cw * 0.5, h], fill=(*c2, 255))
        d.rectangle([0, h * 0.44 - cw * 0.5, w, h * 0.44 + cw * 0.5], fill=(*c2, 255))

    elif pattern == "saltire":
        bw = w * 0.14
        d.polygon([(-bw, 0), (bw, 0), (w + bw, h), (w - bw, h)], fill=(*c2, 255))
        d.polygon([(w - bw, 0), (w + bw, 0), (bw, h), (-bw, h)], fill=(*c2, 255))

    elif pattern == "central_pale":
        pw = w * 0.30
        d.rectangle([w * 0.5 - pw * 0.5, 0, w * 0.5 + pw * 0.5, h], fill=(*c2, 255))
        pin = w * 0.03
        d.rectangle([w * 0.5 - pw * 0.5 - pin * 2.4, 0, w * 0.5 - pw * 0.5 - pin * 1.4, h], fill=(*c2, 255))
        d.rectangle([w * 0.5 + pw * 0.5 + pin * 1.4, 0, w * 0.5 + pw * 0.5 + pin * 2.4, h], fill=(*c2, 255))

    elif pattern == "chief_bar":
        d.rectangle([0, 0, w, int(h * 0.34)], fill=(*c2, 255))
        d.rectangle([0, int(h * 0.34), w, int(h * 0.375)], fill=(*trim, 255))
        # Subtle lower stripes
        sub = mix_rgb(c1, c2, 0.22)
        n = 7
        sw = w / n
        for i in range(n):
            if i % 2 == 1:
                d.rectangle([i * sw, int(h * 0.375), (i + 1) * sw, h], fill=(*sub, 255))

    return img


# ---------------------------------------------------------------------------
# Subtle vector icons (star, triple stars, crown, football, laurel, diamond)
# ---------------------------------------------------------------------------

ACCENTS = ["star", "triple_star", "crown", "ball", "laurel", "diamond"]


def _star_points(cx: float, cy: float, r_out: float, r_in: float, n: int = 5) -> list[tuple[float, float]]:
    pts = []
    for i in range(n * 2):
        a = math.pi * i / n - math.pi / 2.0
        r = r_out if i % 2 == 0 else r_in
        pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))
    return pts


def draw_accent(
    draw: ImageDraw.ImageDraw,
    accent: str,
    cx: float,
    cy: float,
    radius: float,
    color: tuple[int, int, int],
    outline: tuple[int, int, int],
) -> None:
    fill_rgba = (*color, 255)
    out_rgba = (*outline, 230)
    sw = max(2, int(radius * 0.12))

    if accent == "star":
        pts = _star_points(cx, cy, radius, radius * 0.42, 5)
        draw.polygon(pts, fill=fill_rgba, outline=out_rgba)

    elif accent == "triple_star":
        for dx, dy, sc in [(-radius * 1.45, radius * 0.2, 0.72), (0, -radius * 0.1, 0.95), (radius * 1.45, radius * 0.2, 0.72)]:
            pts = _star_points(cx + dx, cy + dy, radius * sc, radius * sc * 0.42, 5)
            draw.polygon(pts, fill=fill_rgba, outline=out_rgba)

    elif accent == "crown":
        w = radius * 1.7
        h = radius * 1.05
        pts = [
            (cx - w * 0.75, cy + h * 0.45),
            (cx - w * 0.92, cy - h * 0.45),
            (cx - w * 0.40, cy + h * 0.05),
            (cx, cy - h * 0.65),
            (cx + w * 0.40, cy + h * 0.05),
            (cx + w * 0.92, cy - h * 0.45),
            (cx + w * 0.75, cy + h * 0.45),
        ]
        draw.polygon(pts, fill=fill_rgba, outline=out_rgba)
        draw.rectangle(
            [cx - w * 0.76, cy + h * 0.48, cx + w * 0.76, cy + h * 0.68],
            fill=fill_rgba,
            outline=out_rgba,
        )

    elif accent == "ball":
        r = radius * 0.92
        draw.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(246, 248, 252, 255), outline=out_rgba, width=sw)
        pent = []
        for i in range(5):
            a = 2.0 * math.pi * i / 5.0 - math.pi / 2.0
            pent.append((cx + r * 0.42 * math.cos(a), cy + r * 0.42 * math.sin(a)))
        draw.polygon(pent, fill=(26, 30, 38, 255))
        for px, py in pent:
            vx, vy = px - cx, py - cy
            d = math.hypot(vx, vy) or 1.0
            draw.line([(px, py), (cx + vx / d * r * 0.96, cy + vy / d * r * 0.96)], fill=(26, 30, 38, 255), width=max(2, sw // 2))

    elif accent == "laurel":
        for side in (-1, 1):
            for k in range(4):
                ang = math.radians(24 + k * 24)
                lx = cx + side * radius * 1.45 * math.sin(ang)
                ly = cy + radius * 0.65 * math.cos(ang) - radius * 0.2
                rx = radius * 0.28
                ry = radius * 0.16
                draw.ellipse([lx - rx, ly - ry, lx + rx, ly + ry], fill=fill_rgba, outline=out_rgba)
        # Small center diamond
        d_r = radius * 0.36
        draw.polygon([(cx, cy - d_r), (cx + d_r * 0.8, cy), (cx, cy + d_r), (cx - d_r * 0.8, cy)], fill=fill_rgba)

    else:  # diamond
        pts = [(cx, cy - radius * 0.95), (cx + radius * 0.75, cy), (cx, cy + radius * 0.95), (cx - radius * 0.75, cy)]
        draw.polygon(pts, fill=fill_rgba, outline=out_rgba)


# ---------------------------------------------------------------------------
# Subtle matte/satin broadcast shading overlay (numpy, very fast)
# ---------------------------------------------------------------------------

def apply_subtle_shading(img: Image.Image) -> Image.Image:
    arr = np.asarray(img, dtype=np.float32)
    h, w, _ = arr.shape
    # Vertical gradient: slight top lift (+12), gentle bottom depth (-18)
    y = np.linspace(0.0, 1.0, h, dtype=np.float32)[:, None]
    x = np.linspace(-1.0, 1.0, w, dtype=np.float32)[None, :]
    # Subtle diagonal specular sheen on upper-left half
    sheen = np.where((x * 0.65 + (y - 0.35)) < 0.0, 10.0 * (1.0 - y), 0.0)
    shade = (1.0 - y) * 10.0 - (y ** 1.4) * 20.0 + sheen
    arr[:, :, 0] = np.clip(arr[:, :, 0] + shade, 0, 255)
    arr[:, :, 1] = np.clip(arr[:, :, 1] + shade, 0, 255)
    arr[:, :, 2] = np.clip(arr[:, :, 2] + shade, 0, 255)
    return Image.fromarray(arr.astype(np.uint8), mode="RGBA")


# ---------------------------------------------------------------------------
# Club crest renderer (256x256 RGBA PNG, transparent background)
# ---------------------------------------------------------------------------

def render_club_crest(
    team_id: int,
    shortname: str,
    color1_hex: str,
    color2_hex: str,
    size: int = CREST_SIZE,
) -> tuple[Image.Image, dict[str, str]]:
    h = stable_hash(f"crest:v1:{team_id}")
    shape = SHIELD_SHAPES[h % len(SHIELD_SHAPES)]
    pattern = PATTERNS[(h >> 8) % len(PATTERNS)]
    accent = ACCENTS[(h >> 16) % len(ACCENTS)]
    banner_style = (h >> 24) % 3  # 0: horizontal band, 1: sleek badge pill, 2: bold stroked direct text

    c1, c2, trim, plaque = refine_club_palette(color1_hex, color2_hex, h)
    c_dark_rim = (14, 18, 26)

    S = size * SSAA
    cx, cy = S * 0.5, S * 0.5
    rad = S * 0.455

    poly_norm = shield_polygon(shape)
    poly_outer = _scale_poly(poly_norm, cx, cy, rad, rad, 1.00)
    poly_rim = _scale_poly(poly_norm, cx, cy, rad, rad, 0.94)
    poly_inner = _scale_poly(poly_norm, cx, cy, rad, rad, 0.875)
    poly_hairline = _scale_poly(poly_norm, cx, cy, rad, rad, 0.84)

    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas)

    # 1. Crisp outer dark silhouette edge (keeps bright shields sharp on light UI)
    draw.polygon(poly_outer, fill=(*c_dark_rim, 255))
    # 2. Metallic / contrasting rim frame
    draw.polygon(poly_rim, fill=(*trim, 255))
    # 3. Inner pattern clipped cleanly to inner shield mask
    inner_mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(inner_mask).polygon(poly_inner, fill=255)
    pat_img = draw_pattern((S, S), pattern, c1, c2, trim)
    pat_img.putalpha(inner_mask)
    canvas = Image.alpha_composite(canvas, pat_img)
    draw = ImageDraw.Draw(canvas)

    # 4. Inner hairline accent ring
    draw.line(poly_hairline + [poly_hairline[0]], fill=(*trim, 190), width=max(2, S // 160), joint="curve")

    # 5. Subtle satin shading masked strictly inside outer shield
    outer_mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(outer_mask).polygon(poly_outer, fill=255)
    shaded = apply_subtle_shading(canvas)
    shaded.putalpha(outer_mask)
    canvas = shaded
    draw = ImageDraw.Draw(canvas)

    # 6. Heraldic accent icon (upper or lower focal point)
    accent_color = (242, 206, 86) if contrast_ratio(c1, (242, 206, 86)) > 2.2 else trim
    accent_outline = (16, 20, 28) if rel_luminance(accent_color) > 0.3 else (246, 248, 252)
    accent_y = cy - rad * 0.44 if banner_style != 1 else cy + rad * 0.45
    if shape == "crowned_shield":
        accent_y = cy + rad * 0.45
    draw_accent(draw, accent, cx, accent_y, rad * 0.145, accent_color, accent_outline)

    # 7. Crisp high-contrast monogram (2-3 letters)
    mono = re.sub(r"[^A-Za-z0-9]", "", (shortname or "FC").upper())[:3] or "FC"
    font_style = "serif_sc" if (h >> 28) % 2 == 0 else "display"

    if banner_style == 0:
        # Clean horizontal banner clipped to inner shield
        band_h = rad * 0.44
        band_y = cy + rad * 0.04
        band_layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        bd = ImageDraw.Draw(band_layer)
        bd.rectangle([0, band_y - band_h * 0.5, S, band_y + band_h * 0.5], fill=(*plaque, 242))
        bd.rectangle([0, band_y - band_h * 0.5, S, band_y - band_h * 0.5 + S * 0.012], fill=(*trim, 255))
        bd.rectangle([0, band_y + band_h * 0.5 - S * 0.012, S, band_y + band_h * 0.5], fill=(*trim, 255))
        band_layer.putalpha(Image.fromarray(np.minimum(np.asarray(band_layer.getchannel("A")), np.asarray(inner_mask))))
        canvas = Image.alpha_composite(canvas, band_layer)
        draw = ImageDraw.Draw(canvas)

        font_sz = int(rad * (0.42 if len(mono) <= 2 else 0.36))
        font = load_font(font_style, font_sz)
        txt_col = best_text_color(plaque, trim if contrast_ratio(plaque, trim) >= 5.5 else (250, 251, 253))
        draw.text((cx, band_y), mono, font=font, fill=(*txt_col, 255), anchor="mm")

    elif banner_style == 1:
        # Centered sleek rounded badge plaque (narrower on slim shield silhouettes)
        slim = shape in ("italian_oval", "kite_shield", "diamond_lozenge")
        pw = rad * (0.78 if slim else 0.94)
        ph = rad * (0.42 if slim else 0.46)
        by = cy - rad * 0.06
        draw.rounded_rectangle(
            [cx - pw * 0.5, by - ph * 0.5, cx + pw * 0.5, by + ph * 0.5],
            radius=ph * 0.28,
            fill=(*plaque, 245),
            outline=(*trim, 255),
            width=max(3, S // 110),
        )
        font_sz = int(rad * ((0.36 if len(mono) <= 2 else 0.30) if slim else (0.41 if len(mono) <= 2 else 0.34)))
        font = load_font(font_style, font_sz)
        txt_col = best_text_color(plaque, (250, 251, 253))
        draw.text((cx, by), mono, font=font, fill=(*txt_col, 255), anchor="mm")

    else:
        # Bold stroked monogram directly over shield with strong dark shadow & crisp halo
        by = cy + rad * 0.06
        font_sz = int(rad * (0.52 if len(mono) <= 2 else 0.44))
        font = load_font(font_style, font_sz)
        stroke_w = max(4, S // 55)
        draw.text(
            (cx, by + S * 0.012), mono, font=font,
            fill=(10, 12, 18, 175), anchor="mm",
            stroke_width=stroke_w + 2, stroke_fill=(10, 12, 18, 175),
        )
        draw.text(
            (cx, by), mono, font=font,
            fill=(252, 252, 254, 255), anchor="mm",
            stroke_width=stroke_w, stroke_fill=(16, 20, 28, 255),
        )

    out = canvas.resize((size, size), Image.Resampling.LANCZOS)
    meta = {"shape": shape, "pattern": pattern, "accent": accent}
    return out, meta


# ---------------------------------------------------------------------------
# Tournament badge renderer (139x181 RGBA PNG + _outline version)
# ---------------------------------------------------------------------------

TOURNAMENT_PALETTES: dict[str, tuple[tuple[int, int, int], tuple[int, int, int], tuple[int, int, int]]] = {
    "CL":   ((18, 36, 92),   (224, 186, 78), (242, 246, 255)),
    "EL":   ((32, 32, 38),   (236, 124, 26), (250, 246, 240)),
    "UCOL": ((18, 52, 42),   (46, 204, 113), (240, 252, 246)),
    "ESC":  ((26, 28, 72),   (210, 218, 232), (242, 204, 86)),
    "GB1":  ((58, 18, 86),   (226, 186, 70), (248, 246, 255)),
    "ES1":  ((158, 22, 36),  (234, 188, 62), (255, 250, 242)),
    "IT1":  ((16, 62, 124),  (228, 190, 74), (244, 248, 255)),
    "L1":   ((174, 20, 30),  (242, 244, 248), (22, 24, 30)),
    "FR1":  ((16, 44, 108),  (222, 178, 66), (245, 248, 255)),
    "FAC":  ((132, 18, 34),  (220, 226, 236), (242, 200, 80)),
}


def _draw_trophy_silhouette(
    draw: ImageDraw.ImageDraw, cx: float, cy: float, scale: float, fill: tuple[int, int, int], outline: tuple[int, int, int]
) -> None:
    f = (*fill, 255)
    o = (*outline, 230)
    # Cup bowl
    bowl = [
        (cx - 0.52 * scale, cy - 0.48 * scale),
        (cx + 0.52 * scale, cy - 0.48 * scale),
        (cx + 0.36 * scale, cy + 0.08 * scale),
        (cx + 0.14 * scale, cy + 0.22 * scale),
        (cx - 0.14 * scale, cy + 0.22 * scale),
        (cx - 0.36 * scale, cy + 0.08 * scale),
    ]
    draw.polygon(bowl, fill=f, outline=o)
    # Handles
    w = max(2, int(scale * 0.08))
    draw.arc([cx - 0.72 * scale, cy - 0.40 * scale, cx - 0.30 * scale, cy + 0.02 * scale], 90, 270, fill=f, width=w)
    draw.arc([cx + 0.30 * scale, cy - 0.40 * scale, cx + 0.72 * scale, cy + 0.02 * scale], 270, 90, fill=f, width=w)
    # Stem & base
    draw.rectangle([cx - 0.10 * scale, cy + 0.20 * scale, cx + 0.10 * scale, cy + 0.44 * scale], fill=f)
    draw.polygon(
        [(cx - 0.34 * scale, cy + 0.44 * scale), (cx + 0.34 * scale, cy + 0.44 * scale),
         (cx + 0.42 * scale, cy + 0.60 * scale), (cx - 0.42 * scale, cy + 0.60 * scale)],
        fill=f, outline=o,
    )


def render_tournament_badge(
    comp_id: str,
    label: str,
    short_label: str,
    size: tuple[int, int] = TOURNAMENT_SIZE,
) -> tuple[Image.Image, Image.Image]:
    """Return (normal_139x181, outline_139x181) RGBA PNGs."""
    h = stable_hash(f"tbadge:v1:{comp_id}")
    if comp_id in TOURNAMENT_PALETTES:
        c_bg, c_accent, c_light = TOURNAMENT_PALETTES[comp_id]
    else:
        hue_idx = h % 6
        base_choices = [
            ((20, 44, 96), (228, 188, 72)),
            ((128, 22, 36), (234, 196, 84)),
            ((18, 74, 54), (232, 200, 88)),
            ((48, 26, 86), (222, 186, 86)),
            ((34, 40, 52), (224, 146, 46)),
            ((18, 66, 98), (224, 232, 244)),
        ]
        c_bg, c_accent = base_choices[hue_idx]
        c_light = (246, 248, 252)

    w, th = size
    W, H = w * SSAA, th * SSAA
    cx, cy = W * 0.5, H * 0.5
    # Leave clean margin inside 139x181 so the 3px white outline fits without clipping!
    rx, ry = W * 0.41, H * 0.425

    t_shapes = ["pointed_gothic", "crowned_shield", "octagonal_badge", "classic_heater", "iberian_crest"]
    shape = t_shapes[h % len(t_shapes)]
    poly_norm = shield_polygon(shape)
    poly_outer = _scale_poly(poly_norm, cx, cy, rx, ry, 1.00)
    poly_trim = _scale_poly(poly_norm, cx, cy, rx, ry, 0.93)
    poly_inner = _scale_poly(poly_norm, cx, cy, rx, ry, 0.85)

    canvas = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas)
    draw.polygon(poly_outer, fill=(14, 18, 26, 255))
    draw.polygon(poly_trim, fill=(*c_accent, 255))
    draw.polygon(poly_inner, fill=(*c_bg, 255))

    # Subtle diagonal rays inside badge
    ray_layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    rd = ImageDraw.Draw(ray_layer)
    lighter = mix_rgb(c_bg, c_light, 0.14)
    rd.polygon([(cx, cy - ry), (cx + rx * 0.45, cy - ry), (cx - rx * 0.2, cy + ry), (cx - rx * 0.65, cy + ry)], fill=(*lighter, 180))
    rd.polygon([(cx + rx * 0.65, cy - ry), (cx + rx, cy - ry), (cx + rx * 0.35, cy + ry), (cx + rx * 0.05, cy + ry)], fill=(*lighter, 120))
    inner_mask = Image.new("L", (W, H), 0)
    ImageDraw.Draw(inner_mask).polygon(poly_inner, fill=255)
    ray_layer.putalpha(Image.fromarray(np.minimum(np.asarray(ray_layer.getchannel("A")), np.asarray(inner_mask))))
    canvas = Image.alpha_composite(canvas, ray_layer)

    outer_mask = Image.new("L", (W, H), 0)
    ImageDraw.Draw(outer_mask).polygon(poly_outer, fill=255)
    canvas = apply_subtle_shading(canvas)
    canvas.putalpha(outer_mask)
    draw = ImageDraw.Draw(canvas)

    # Top trophy or triple star motif
    if (h % 2) == 0 or comp_id in ("CL", "EL", "FAC", "CDR"):
        _draw_trophy_silhouette(draw, cx, cy - ry * 0.30, rx * 0.40, c_accent, (16, 20, 28))
    else:
        draw_accent(draw, "triple_star", cx, cy - ry * 0.32, rx * 0.21, c_accent, (16, 20, 28))

    # Crisp divider line
    draw.line([(cx - rx * 0.52, cy + ry * 0.08), (cx + rx * 0.52, cy + ry * 0.08)], fill=(*c_accent, 230), width=max(3, W // 110))

    # Competition short code
    code = re.sub(r"[^A-Za-z0-9]", "", (short_label or comp_id).upper())[:4] or "CUP"
    f_sz = int(rx * (0.54 if len(code) <= 2 else (0.44 if len(code) == 3 else 0.36)))
    font = load_font("display", f_sz)
    txt_col = best_text_color(c_bg, c_light)
    draw.text((cx, cy + ry * 0.35), code, font=font, fill=(*txt_col, 255), anchor="mm")

    normal = canvas.resize(size, Image.Resampling.LANCZOS)

    # Outline variant (same smooth white dilation as tools/outline_league_logos.py, fitted cleanly in 139x181)
    alpha = normal.getchannel("A")
    dilated = alpha.filter(ImageFilter.MaxFilter(7))  # radius 3
    dilated = dilated.filter(ImageFilter.GaussianBlur(0.5))
    white = Image.new("RGBA", size, (255, 255, 255, 0))
    white.putalpha(dilated)
    outlined = Image.alpha_composite(white, normal)

    return normal, outlined


# ---------------------------------------------------------------------------
# Sample 20 + Contact sheet builder
# ---------------------------------------------------------------------------

DEFAULT_SAMPLE_CLUBS = [
    (131,  "Barcelona Blau",     "BCB", "#004C99", "#A60042", "Spain 1"),
    (418,  "Madrid White",       "MDW", "#FFFFFF", "#004996", "Spain 1"),
    (985,  "Manchester Red",     "MCR", "#D9020D", "#FFFFFF", "England 1"),
    (281,  "Manchester Sky",     "MCS", "#84BBFF", "#FFFFFF", "England 1"),
    (11,   "London North",       "LDN", "#EF0107", "#FFFFFF", "England 1"),
    (631,  "London Blue",        "LDB", "#004793", "#FFFFFF", "England 1"),
    (31,   "Mersey Red",         "MRR", "#E6001E", "#39403B", "England 1"),
    (27,   "Munich Red",         "MNR", "#DB072D", "#FFFFFF", "Germany 1"),
    (16,   "Dortmund Yellow",    "DTY", "#FDF105", "#000000", "Germany 1"),
    (23826,"Leipzig White-Red",  "LWR", "#DD013E", "#FFFFFF", "Germany 1"),
    (5,    "Milan Red-Black",    "MRB", "#B50909", "#050505", "Italy 1"),
    (46,   "Milan Black-Blue",   "MBB", "#000000", "#0055A0", "Italy 1"),
    (506,  "Torino Black-White", "TBW", "#FFFFFF", "#0A0909", "Italy 1"),
    (430,  "Firenze Purple",     "FZP", "#5C2180", "#FFFFFF", "Italy 1"),
    (583,  "Paris Navy",         "PRN", "#1F3157", "#FCFCFC", "France 1"),
    (610,  "Amsterdam Red-White","ARW", "#FF0000", "#FFFFFF", "Netherlands 1"),
    (336,  "Lisbon Green",       "LBG", "#008056", "#FFFFFF", "Portugal 1"),
    (141,  "Istanbul Yellow-Red","IYR", "#FCB614", "#A32638", "Turkey 1"),
    (189,  "Buenos Aires Gold",  "BBG", "#0C41AB", "#FFEE00", "Argentina 1"),
    (69261,"Miami Pink",         "MMP", "#F5B6CD", "#231F20", "USA 1"),
]

SAMPLE_TOURNAMENTS = [
    ("CL",   "Champions Cup",  "CC"),
    ("EL",   "Europa Cup",     "EC"),
    ("UCOL", "Conference Cup", "CFC"),
    ("GB1",  "England 1",      "ENG1"),
    ("ES1",  "Spain 1",        "ESP1"),
]


def run_sample(sample_count: int, out_dir: Path) -> int:
    emblems_dir = out_dir / "teams_emblems"
    tourn_dir = out_dir / "tournaments"
    tourn_out_dir = out_dir / "tournaments_outline"
    emblems_dir.mkdir(parents=True, exist_ok=True)
    tourn_dir.mkdir(parents=True, exist_ok=True)
    tourn_out_dir.mkdir(parents=True, exist_ok=True)

    clubs = DEFAULT_SAMPLE_CLUBS[: max(1, min(sample_count, len(DEFAULT_SAMPLE_CLUBS)))]
    rendered_clubs: list[tuple[tuple[Any, ...], Image.Image, dict[str, str]]] = []
    for item in clubs:
        tid, cname, short, c1, c2, league_lbl = item
        img, meta = render_club_crest(tid, short, c1, c2, CREST_SIZE)
        img.save(emblems_dir / f"{tid}.png", "PNG", optimize=True)
        rendered_clubs.append((item, img, meta))

    rendered_tourns: list[tuple[tuple[str, str, str], Image.Image, Image.Image]] = []
    for cid, label, short_lbl in SAMPLE_TOURNAMENTS:
        normal, outlined = render_tournament_badge(cid, label, short_lbl, TOURNAMENT_SIZE)
        normal.save(tourn_dir / f"{cid}.png", "PNG", optimize=True)
        outlined.save(tourn_out_dir / f"{cid}.png", "PNG", optimize=True)
        rendered_tourns.append(((cid, label, short_lbl), normal, outlined))

    # Build clean high-res presentation contact_sheet.png
    cols = 5
    club_rows = math.ceil(len(rendered_clubs) / cols)
    card_w, card_h = 260, 290
    gap = 18
    pad = 36
    header_h = 84
    tourn_header_h = 64
    tourn_row_h = 260

    sheet_w = pad * 2 + cols * card_w + (cols - 1) * gap
    sheet_h = (
        pad * 2
        + header_h
        + club_rows * card_h
        + (club_rows - 1) * gap
        + tourn_header_h
        + tourn_row_h
    )

    sheet = Image.new("RGBA", (sheet_w, sheet_h), (16, 20, 28, 255))
    draw = ImageDraw.Draw(sheet)

    title_font = load_font("display", 38)
    sub_font = load_font("ui", 20)
    card_title_font = load_font("display", 22)
    card_meta_font = load_font("ui", 15)

    draw.text((pad, pad), "OPENFOOTBALL — CLEAN BASE PROCEDURAL CRESTS & BADGES (SAMPLE 20 + 5)", font=title_font, fill=(244, 247, 252, 255))
    draw.text((pad, pad + 44), "Deterministic 4x SSAA parametric vector shields (256x256 RGBA) & tournament badges (139x181 normal + outline)", font=sub_font, fill=(148, 162, 184, 255))

    y_start = pad + header_h
    for idx, (item, img, meta) in enumerate(rendered_clubs):
        tid, cname, short, c1, c2, league_lbl = item
        r = idx // cols
        c = idx % cols
        x0 = pad + c * (card_w + gap)
        y0 = y_start + r * (card_h + gap)

        # Card background (alternate dark & subtle light-tinted top half on last row to check contrast!)
        card_bg = (25, 31, 44, 255)
        draw.rounded_rectangle([x0, y0, x0 + card_w, y0 + card_h], radius=14, fill=card_bg, outline=(46, 56, 76, 255), width=2)
        # Split subtle preview backdrop (left dark, right mid-light) behind crest so contrast on both is visible
        preview_box = [x0 + 16, y0 + 14, x0 + card_w - 16, y0 + 206]
        draw.rounded_rectangle(preview_box, radius=10, fill=(20, 24, 34, 255))
        draw.rectangle([x0 + card_w // 2, y0 + 14, x0 + card_w - 22, y0 + 206], fill=(224, 229, 238, 255))

        crest_disp = img.resize((172, 172), Image.Resampling.LANCZOS)
        sheet.alpha_composite(crest_disp, (x0 + (card_w - 172) // 2, y0 + 24))

        draw.text((x0 + card_w // 2, y0 + 226), cname, font=card_title_font, fill=(242, 245, 250, 255), anchor="mm")
        draw.text(
            (x0 + card_w // 2, y0 + 252),
            f"#{tid} · {short} · {league_lbl}",
            font=card_meta_font, fill=(156, 170, 192, 255), anchor="mm",
        )
        draw.text(
            (x0 + card_w // 2, y0 + 272),
            f"{meta['shape']} / {meta['pattern']}",
            font=card_meta_font, fill=(112, 128, 152, 255), anchor="mm",
        )

    # Tournament badges section
    ty_head = y_start + club_rows * card_h + (club_rows - 1) * gap + 22
    draw.text((pad, ty_head), "TOURNAMENT BADGES (139x181 — NORMAL LEFT · WHITE OUTLINE RIGHT)", font=load_font("display", 28), fill=(244, 247, 252, 255))
    ty_row = ty_head + tourn_header_h - 14
    for idx, ((cid, label, short_lbl), normal, outlined) in enumerate(rendered_tourns):
        x0 = pad + idx * (card_w + gap)
        draw.rounded_rectangle([x0, ty_row, x0 + card_w, ty_row + tourn_row_h], radius=14, fill=(25, 31, 44, 255), outline=(46, 56, 76, 255), width=2)
        draw.rounded_rectangle([x0 + 12, ty_row + 12, x0 + card_w - 12, ty_row + 186], radius=10, fill=(14, 18, 26, 255))
        n_disp = normal.resize((104, 136), Image.Resampling.LANCZOS)
        o_disp = outlined.resize((104, 136), Image.Resampling.LANCZOS)
        sheet.alpha_composite(n_disp, (x0 + 20, ty_row + 30))
        sheet.alpha_composite(o_disp, (x0 + card_w - 20 - 104, ty_row + 30))
        draw.text((x0 + card_w // 2, ty_row + 208), label, font=card_title_font, fill=(242, 245, 250, 255), anchor="mm")
        draw.text((x0 + card_w // 2, ty_row + 236), f"{cid} · {short_lbl}", font=card_meta_font, fill=(156, 170, 192, 255), anchor="mm")

    contact_path = out_dir / "contact_sheet.png"
    sheet.convert("RGB").save(contact_path, "PNG", optimize=True)
    print(f"Generated {len(rendered_clubs)} crests (256x256), {len(rendered_tourns)} tournament badge pairs (139x181), and {contact_path}")
    return 0


# ---------------------------------------------------------------------------
# Full Clean-Base Build (Ticket 11)
# ---------------------------------------------------------------------------

def _render_club_worker(task: tuple[int, str, str, str, str]) -> int:
    tid, short, c1, c2, dst_str = task
    img, _meta = render_club_crest(tid, short, c1, c2, CREST_SIZE)
    img.save(dst_str, "PNG", optimize=False, compress_level=6)
    return tid


def _render_tournament_worker(task: tuple[str, str, str, str, str]) -> str:
    cid, label, short_lbl, dst_norm, dst_out = task
    normal, outlined = render_tournament_badge(cid, label, short_lbl, TOURNAMENT_SIZE)
    normal.save(dst_norm, "PNG", optimize=False, compress_level=6)
    outlined.save(dst_out, "PNG", optimize=False, compress_level=6)
    return cid


def _short_code_for_comp(comp_id: str, label: str, maps_short: str = "") -> str:
    if maps_short:
        return maps_short[:4]
    cleaned = re.sub(r"[^A-Za-z0-9]", "", comp_id.upper())
    if 1 <= len(cleaned) <= 4:
        return cleaned
    words = [w for w in re.split(r"[^A-Za-z0-9]+", label) if w]
    if len(words) >= 2:
        return (words[0][0] + words[1][0] + (words[2][0] if len(words) >= 3 else "")).upper()[:4]
    return (cleaned[:4] or "CUP")


def run_full_build(
    db_path: Path,
    out_data: Path,
    competitions_path: Path | None,
    workers: int,
) -> int:
    t0 = time.perf_counter()
    emblems_dir = out_data / "raster" / "teams_emblems"
    tourn_dir = out_data / "raster" / "tournaments"
    tourn_out_dir = out_data / "raster" / "tournaments_outline"
    emblems_dir.mkdir(parents=True, exist_ok=True)
    tourn_dir.mkdir(parents=True, exist_ok=True)
    tourn_out_dir.mkdir(parents=True, exist_ok=True)

    # Read clubs and leagues from the built clean SQLite (read-only)
    uri = db_path.resolve().as_uri() + "?mode=ro"
    conn = sqlite3.connect(uri, uri=True)
    conn.row_factory = sqlite3.Row
    try:
        clubs = list(
            conn.execute(
                "SELECT id, name, shortname, color1, color2 FROM teams WHERE league_id != 'NAT' ORDER BY id"
            )
        )
        leagues = list(
            conn.execute("SELECT id, name FROM leagues WHERE id != 'NAT' ORDER BY id")
        )
    finally:
        conn.close()

    # Load clean tournament short codes from tournaments_top.json
    tmaps_path = SCRIPT_DIR / "clean_base_maps" / "tournaments_top.json"
    tmaps = json.loads(tmaps_path.read_text(encoding="utf-8")) if tmaps_path.is_file() else {}
    top_leagues = tmaps.get("leagues", {})
    top_cups = tmaps.get("cups", {})
    continental = tmaps.get("continental", {})

    # Collect unique tournaments: all leagues + all competitions.json + 14 continental
    tourn_map: dict[str, tuple[str, str]] = {}
    for cid, entry in continental.items():
        tourn_map[str(cid)] = (str(entry.get("name", cid)), str(entry.get("short_name", cid)))
    for r in leagues:
        lid = str(r["id"])
        lbl = str(r["name"] or lid)
        sh = str(top_leagues.get(lid, {}).get("short_name", ""))
        tourn_map[lid] = (lbl, _short_code_for_comp(lid, lbl, sh))
    if competitions_path is not None and competitions_path.is_file():
        comp_data = json.loads(competitions_path.read_text(encoding="utf-8"))
        for cid, entry in (comp_data.get("competitions") or {}).items():
            cid_s = str(cid)
            lbl = str(entry.get("label", cid_s)) if isinstance(entry, dict) else cid_s
            sh = str(top_cups.get(cid_s, {}).get("short_name", ""))
            tourn_map[cid_s] = (lbl, _short_code_for_comp(cid_s, lbl, sh))

    club_tasks: list[tuple[int, str, str, str, str]] = []
    for r in clubs:
        tid = int(r["id"])
        short = str(r["shortname"] or "").strip()
        if not short:
            short = re.sub(r"[^A-Za-z]", "", str(r["name"] or "FC")).upper()[:3] or "FC"
        c1 = str(r["color1"] or "#1A3C80")
        c2 = str(r["color2"] or "#F2F4F8")
        club_tasks.append((tid, short, c1, c2, str(emblems_dir / f"{tid}.png")))

    tourn_tasks: list[tuple[str, str, str, str, str]] = [
        (cid, lbl, sh, str(tourn_dir / f"{cid}.png"), str(tourn_out_dir / f"{cid}.png"))
        for cid, (lbl, sh) in sorted(tourn_map.items())
    ]

    max_workers = max(1, workers or (os.cpu_count() or 4))
    with concurrent.futures.ProcessPoolExecutor(max_workers=max_workers) as pool:
        for _ in pool.map(_render_club_worker, club_tasks, chunksize=32):
            pass
        for _ in pool.map(_render_tournament_worker, tourn_tasks, chunksize=16):
            pass

    elapsed = time.perf_counter() - t0
    print(
        f"Generated {len(club_tasks)} club crests (256x256) and "
        f"{len(tourn_tasks)} tournament badge pairs (139x181) into {out_data / 'raster'} "
        f"in {elapsed:.1f}s (workers={max_workers})"
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sample", type=int, default=0, help="Generate N sample crests + 5 tournament badges + contact_sheet.png")
    parser.add_argument("--out", type=Path, default=Path(".scratch/patch-system-and-clean-base/preview_crests"), help="Sample output directory")
    parser.add_argument("--db", type=Path, default=None, help="Clean open_football.sqlite path for full raster build")
    parser.add_argument("--competitions", type=Path, default=None, help="Clean competitions.json path for domestic cup badges")
    parser.add_argument("--out-data", type=Path, default=None, help="Output data/ directory (writes raster/teams_emblems, tournaments, tournaments_outline)")
    parser.add_argument("--workers", type=int, default=0, help="Worker processes for full build (0 = CPU count)")
    args = parser.parse_args()

    if args.sample > 0:
        return run_sample(args.sample, args.out)

    if args.db is not None and args.out_data is not None:
        return run_full_build(args.db, args.out_data, args.competitions, args.workers)

    parser.error("Pass --sample <N> or (--db <clean_sqlite> --out-data <data_dir>)")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
