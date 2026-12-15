#!/usr/bin/env python3
"""Generates Vesper's 1024x1024 iPadOS app icon and docs/icon.png (256x256).

The mark is a folded two-tone V ribbon (cinema white + warm amber) over a
true-black obsidian background with a subtle amber radial glow and bloom.
Rendered with 4x supersampled masks for crisp anti-aliased geometry.
"""

from __future__ import annotations

import math
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
ICON_SET_DIR = ROOT / "Vesper" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset"
ICON_1024 = ICON_SET_DIR / "AppIcon-1024.png"
DOCS_ICON = ROOT / "docs" / "icon.png"

SIZE = 1024
SUPERSAMPLE = 4
SS = SIZE * SUPERSAMPLE

AMBER = np.array([230, 170, 90], dtype=np.float32)
WHITE_TOP = np.array([251, 247, 240], dtype=np.float32)
WHITE_BOTTOM = np.array([210, 201, 188], dtype=np.float32)
AMBER_TOP = np.array([247, 205, 144], dtype=np.float32)
AMBER_BOTTOM = np.array([210, 136, 54], dtype=np.float32)
BG = np.array([8, 8, 10], dtype=np.float32)


def _sub(a, b):
    return (a[0] - b[0], a[1] - b[1])


def _add(a, b):
    return (a[0] + b[0], a[1] + b[1])


def _mul(a, s):
    return (a[0] * s, a[1] * s)


def _normalize(v):
    length = math.hypot(v[0], v[1])
    return (v[0] / length, v[1] / length)


def _left_normal(v):
    return (-v[1], v[0])


def _line_intersection(p, d, q, e):
    """Intersection of p + t*d and q + s*e."""
    cross = d[0] * e[1] - d[1] * e[0]
    t = ((q[0] - p[0]) * e[1] - (q[1] - p[1]) * e[0]) / cross
    return (p[0] + t * d[0], p[1] + t * d[1])


def build_geometry():
    # Folded V ribbon centered horizontally, optically centered vertically.
    a = (352.0, 196.0)
    b = (512.0, 666.0)
    c = (672.0, 196.0)
    half_width = 61.0

    d1 = _normalize(_sub(b, a))
    d2 = _normalize(_sub(c, b))
    n1_out = _left_normal(d1)  # outer left flank
    n1_in = _mul(n1_out, -1.0)  # face toward the V center
    n2_out = _left_normal(d2)  # outer right flank
    n2_in = _mul(n2_out, -1.0)  # face toward the V center

    a_out = _add(a, _mul(n1_out, half_width))
    a_in = _add(a, _mul(n1_in, half_width))
    c_in = _add(c, _mul(n2_in, half_width))
    c_out = _add(c, _mul(n2_out, half_width))

    inner_miter = _line_intersection(
        _add(a, _mul(n1_in, half_width)), d1, _add(c, _mul(n2_in, half_width)), d2
    )
    outer_miter = _line_intersection(
        _add(a, _mul(n1_out, half_width)), d1, _add(c, _mul(n2_out, half_width)), d2
    )

    top_y = min(a_in[1], a_out[1], c_in[1], c_out[1])
    bottom_y = outer_miter[1]
    shift_y = (SIZE / 2.0) - (top_y + bottom_y) / 2.0

    def shift(p):
        return (p[0], p[1] + shift_y)

    a_out, a_in = shift(a_out), shift(a_in)
    c_in, c_out = shift(c_in), shift(c_out)
    inner_miter, outer_miter = shift(inner_miter), shift(outer_miter)

    left_poly = [a_out, a_in, inner_miter, outer_miter]
    right_poly = [inner_miter, c_in, c_out, outer_miter]
    return left_poly, right_poly, inner_miter, outer_miter


def mask_from_polygon(points):
    img = Image.new("L", (SS, SS), 0)
    draw = ImageDraw.Draw(img)
    draw.polygon([(x * SUPERSAMPLE, y * SUPERSAMPLE) for x, y in points], fill=255)
    return img.resize((SIZE, SIZE), Image.LANCZOS)


def vertical_gradient(top_color, bottom_color):
    t = np.linspace(0.0, 1.0, SIZE, dtype=np.float32)[:, None, None]
    return top_color[None, None, :] * (1.0 - t) + bottom_color[None, None, :] * t


def main():
    ICON_SET_DIR.mkdir(parents=True, exist_ok=True)
    DOCS_ICON.parent.mkdir(parents=True, exist_ok=True)

    left_poly, right_poly, inner_miter, outer_miter = build_geometry()
    left_mask_img = mask_from_polygon(left_poly)
    right_mask_img = mask_from_polygon(right_poly)

    left_mask = np.asarray(left_mask_img, dtype=np.float32) / 255.0
    right_mask = np.asarray(right_mask_img, dtype=np.float32) / 255.0

    # --- Background: obsidian base + subtle amber radial glow + vignette ---
    yy, xx = np.mgrid[0:SIZE, 0:SIZE].astype(np.float32)
    cx, cy = SIZE / 2.0, 468.0
    radius = np.sqrt((xx - cx) ** 2 + ((yy - cy) * 1.06) ** 2) / 620.0

    glow_tight = np.exp(-((radius * 2.35) ** 2)) * 0.155
    glow_wide = np.exp(-((radius * 1.15) ** 2)) * 0.055
    glow = glow_tight + glow_wide

    canvas = np.empty((SIZE, SIZE, 3), dtype=np.float32)
    canvas[:] = BG
    canvas += glow[:, :, None] * AMBER[None, None, :]

    # Gentle corner vignette so the icon reads as obsidian rather than flat grey.
    corner_r = np.sqrt((xx - SIZE / 2) ** 2 + (yy - SIZE / 2) ** 2) / (SIZE * 0.72)
    vignette = 1.0 - np.clip((corner_r - 0.55) / 0.45, 0.0, 1.0) ** 1.6 * 0.35
    canvas *= vignette[:, :, None]
    canvas = np.clip(canvas, 0, 255)

    # --- Bloom from the ribbons onto the background ---
    amber_bloom = np.asarray(
        right_mask_img.filter(ImageFilter.GaussianBlur(radius=46)), dtype=np.float32
    ) / 255.0
    white_bloom = np.asarray(
        left_mask_img.filter(ImageFilter.GaussianBlur(radius=46)), dtype=np.float32
    ) / 255.0
    canvas += amber_bloom[:, :, None] * AMBER[None, None, :] * 0.34
    canvas += white_bloom[:, :, None] * np.array([245, 235, 220], dtype=np.float32) * 0.06
    canvas = np.clip(canvas, 0, 255)

    # --- Ribbon fills ---
    left_fill = vertical_gradient(WHITE_TOP, WHITE_BOTTOM)
    right_fill = vertical_gradient(AMBER_TOP, AMBER_BOTTOM)

    canvas = canvas * (1.0 - left_mask[:, :, None]) + left_fill * left_mask[:, :, None]
    canvas = canvas * (1.0 - right_mask[:, :, None]) + right_fill * right_mask[:, :, None]

    # Subtle inner edge sheen along the outer flanks for a machined-ribbon feel.
    left_edge = Image.new("L", (SS, SS), 0)
    ImageDraw.Draw(left_edge).line(
        [(x * SUPERSAMPLE, y * SUPERSAMPLE) for x, y in [left_poly[0], left_poly[3]]],
        fill=255,
        width=2 * SUPERSAMPLE,
    )
    left_edge = np.asarray(
        left_edge.resize((SIZE, SIZE), Image.LANCZOS), dtype=np.float32
    ) / 255.0
    right_edge = Image.new("L", (SS, SS), 0)
    ImageDraw.Draw(right_edge).line(
        [(x * SUPERSAMPLE, y * SUPERSAMPLE) for x, y in [right_poly[2], right_poly[3]]],
        fill=255,
        width=2 * SUPERSAMPLE,
    )
    right_edge = np.asarray(
        right_edge.resize((SIZE, SIZE), Image.LANCZOS), dtype=np.float32
    ) / 255.0
    canvas += left_edge[:, :, None] * np.array([255, 252, 246], dtype=np.float32) * 0.16
    canvas += right_edge[:, :, None] * np.array([255, 224, 170], dtype=np.float32) * 0.22
    canvas = np.clip(canvas, 0, 255)

    # --- Crisp seam slit between the two folded ribbon halves ---
    final = Image.fromarray(canvas.astype(np.uint8))
    seam = Image.new("L", (SS, SS), 0)
    ImageDraw.Draw(seam).line(
        [
            (inner_miter[0] * SUPERSAMPLE, inner_miter[1] * SUPERSAMPLE),
            (outer_miter[0] * SUPERSAMPLE, outer_miter[1] * SUPERSAMPLE),
        ],
        fill=255,
        width=int(4.5 * SUPERSAMPLE),
    )
    seam_mask = np.asarray(seam.resize((SIZE, SIZE), Image.LANCZOS), dtype=np.float32) / 255.0
    seam_color = np.array([8, 8, 10], dtype=np.float32)
    arr = np.asarray(final, dtype=np.float32)
    arr = arr * (1.0 - seam_mask[:, :, None] * 0.92) + seam_color[None, None, :] * (
        seam_mask[:, :, None] * 0.92
    )
    final = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))

    final.save(ICON_1024, "PNG", optimize=True)
    final.resize((256, 256), Image.LANCZOS).save(DOCS_ICON, "PNG", optimize=True)

    print(f"Wrote {ICON_1024.relative_to(ROOT)} ({ICON_1024.stat().st_size} bytes)")
    print(f"Wrote {DOCS_ICON.relative_to(ROOT)} ({DOCS_ICON.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
