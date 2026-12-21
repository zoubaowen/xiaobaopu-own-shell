#!/usr/bin/env python3
"""小宝噗 / 小宝科技 brand artwork generator (Pillow >= 9.1).

Draws the 2048x2048 icon master on a white page margin with a rounded plate so
the existing icon generators (generate_app_icons.py, generate_ios_app_icon.py,
generate_macos_app_icons.py) can consume it unchanged. Also writes the
horizontal brand lockup used in the README and the full-bleed SVGs used by the
Linux package.

Run from the repository root, then regenerate platform icons:
    python scripts/generate_xiaobaopu_brand.py
    python scripts/generate_app_icons.py
    python scripts/generate_ios_app_icon.py
    python scripts/generate_macos_app_icons.py
"""

from __future__ import annotations

from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent
MASTER = ROOT / "assets/branding/app_icon_source.png"
LOCKUP = ROOT / "assets/branding/brand_lockup.png"
SVG_TARGETS = (
    ROOT / "assets/branding/xiaobaopu_logo.svg",
    ROOT / "packaging/arch/com.fqapp.fqapp.svg",
)

SIZE = 2048
SS = 2  # mascot supersampling factor
STOPS = (
    (0.00, (255, 184, 77)),
    (0.50, (255, 130, 87)),
    (1.00, (255, 94, 122)),
)
INK = (71, 38, 28)
PAGE_INSET = 22
PLATE_RADIUS = 306


def _gradient(size: int) -> Image.Image:
    y, x = np.mgrid[0:size, 0:size].astype(np.float32)
    t = (x + y) / (2 * (size - 1))
    rgb = np.zeros((size, size, 3), dtype=np.float32)
    for i in range(len(STOPS) - 1):
        t0, c0 = STOPS[i]
        t1, c1 = STOPS[i + 1]
        mask = (t >= t0) & (t <= t1)
        f = ((t - t0) / (t1 - t0))[..., None]
        seg = np.array(c0, dtype=np.float32) * (1 - f) + np.array(
            c1, dtype=np.float32
        ) * f
        rgb = np.where(mask[..., None], seg, rgb)
    # Soft highlight in the upper-left keeps the plate from looking flat.
    cx, cy, spread = 560.0, 470.0, 1150.0
    dist = np.sqrt((x - cx) ** 2 + (y - cy) ** 2) / spread
    glow = np.clip(1 - dist, 0, 1) ** 2 * 0.24
    rgb = rgb * (1 - glow[..., None]) + 255 * glow[..., None]
    return Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8), "RGB")


def _scaled(points: list[tuple[float, float]]) -> list[tuple[float, float]]:
    return [(px * SS, py * SS) for px, py in points]


def _quad(p0, c, p1, steps=48):
    out = []
    for i in range(steps + 1):
        u = i / steps
        out.append(
            (
                (1 - u) ** 2 * p0[0] + 2 * (1 - u) * u * c[0] + u * u * p1[0],
                (1 - u) ** 2 * p0[1] + 2 * (1 - u) * u * c[1] + u * u * p1[1],
            )
        )
    return out


def _ellipse(draw, cx, cy, rx, ry, **kw):
    draw.ellipse(
        [(cx - rx) * SS, (cy - ry) * SS, (cx + rx) * SS, (cy + ry) * SS], **kw
    )


def _mascot_layers():
    """Return (shadow RGBA, bun mask L, features RGBA), all at SIZE*SS."""
    work = SIZE * SS
    shadow = Image.new("RGBA", (work, work), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).ellipse(
        [(1024 - 360) * SS, (1492 - 42) * SS, (1024 + 360) * SS, (1492 + 42) * SS],
        fill=(122, 30, 18, 96),
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=28 * SS))

    bun = Image.new("L", (work, work), 0)
    bd = ImageDraw.Draw(bun)
    _ellipse(bd, 1024, 1128, 418, 338, fill=255)
    _ellipse(bd, 1024, 1270, 438, 205, fill=255)

    feat = Image.new("RGBA", (work, work), (0, 0, 0, 0))
    fd = ImageDraw.Draw(feat)

    # Pleats gathered at the top of the bun.
    knot = (1024, 884)
    for endpoint, control in (
        ((884, 846), (952, 896)),
        ((944, 792), (988, 860)),
        ((1024, 772), (1024, 852)),
        ((1104, 792), (1060, 860)),
        ((1164, 846), (1096, 896)),
    ):
        pts = _scaled(_quad(knot, control, endpoint))
        fd.line(pts, fill=(246, 201, 166, 255), width=22 * SS, joint="curve")
    _ellipse(fd, knot[0], knot[1], 30, 30, fill=(251, 227, 205, 255))
    _ellipse(fd, knot[0] - 8, knot[1] - 10, 10, 8, fill=(255, 246, 235, 255))

    # Blush is blurred separately so it melts into the bun.
    blush = Image.new("RGBA", (work, work), (0, 0, 0, 0))
    bl = ImageDraw.Draw(blush)
    for cx in (822, 1226):
        _ellipse(bl, cx, 1216, 66, 35, fill=(255, 128, 136, 165))
    blush = blush.filter(ImageFilter.GaussianBlur(radius=5 * SS))
    feat.alpha_composite(blush)

    # Eyes with highlights.
    for cx in (900, 1148):
        _ellipse(fd, cx, 1130, 45, 54, fill=(*INK, 255))
        _ellipse(fd, cx - 14, 1110, 15, 16, fill=(255, 255, 255, 240))
        _ellipse(fd, cx + 17, 1150, 7, 7, fill=(255, 255, 255, 180))

    # Smile.
    smile = _scaled(_quad((978, 1208), (1024, 1276), (1070, 1208)))
    fd.line(smile, fill=(*INK, 255), width=19 * SS, joint="curve")
    for px, py in (smile[0], smile[-1]):
        r = 9.5 * SS
        fd.ellipse((px - r, py - r, px + r, py + r), fill=(*INK, 255))

    # Steam puff rising from the top-right of the bun.
    puff = (255, 255, 255, 250)
    for cx, cy, r in ((1340, 728, 58), (1408, 694, 78), (1468, 734, 52)):
        _ellipse(fd, cx, cy, r, r, fill=puff)
    fd.rounded_rectangle(
        [1320 * SS, 726 * SS, 1502 * SS, 782 * SS],
        radius=28 * SS,
        fill=puff,
    )
    _ellipse(fd, 1288, 806, 18, 18, fill=(255, 255, 255, 215))
    _ellipse(fd, 1262, 842, 10, 10, fill=(255, 255, 255, 170))

    # Sparkle on the left balances the puff.
    cx, cy, outer, inner = 626, 706, 46, 11
    star = []
    import math

    for i in range(8):
        ang = math.pi / 4 * i - math.pi / 2
        rad = outer if i % 2 == 0 else inner
        star.append((cx + math.cos(ang) * rad, cy + math.sin(ang) * rad))
    fd.polygon(_scaled(star), fill=(255, 255, 255, 235))
    _ellipse(fd, 706, 640, 9, 9, fill=(255, 255, 255, 205))
    return shadow, bun, feat


def _downscale(image: Image.Image) -> Image.Image:
    return image.resize((SIZE, SIZE), Image.Resampling.LANCZOS)


def build_master() -> Image.Image:
    plate = _gradient(SIZE)
    canvas = Image.new("RGB", (SIZE, SIZE), (255, 255, 255))
    mask = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [PAGE_INSET, PAGE_INSET, SIZE - 1 - PAGE_INSET, SIZE - 1 - PAGE_INSET],
        radius=PLATE_RADIUS,
        fill=255,
    )
    canvas.paste(plate, (0, 0), mask)
    base = canvas.convert("RGBA")

    shadow, bun_mask, feat = _mascot_layers()
    base.alpha_composite(_downscale(shadow))

    mask_small = _downscale(bun_mask)
    ys = np.linspace(0, 1, SIZE, dtype=np.float32)[:, None]
    top = np.array([255, 255, 253], dtype=np.float32)
    bottom = np.array([255, 238, 216], dtype=np.float32)
    rgb = top * (1 - ys[..., None]) + bottom * ys[..., None]
    rgb = np.broadcast_to(rgb, (SIZE, SIZE, 3))
    bun_layer = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8), "RGB")
    bun_layer.putalpha(mask_small)
    base.alpha_composite(bun_layer)

    base.alpha_composite(_downscale(feat))
    return base.convert("RGB")


def build_lockup(master: Image.Image) -> None:
    W, H = 1600, 560
    scale = 2
    bg = _gradient(1024).resize((W * scale, H * scale), Image.Resampling.LANCZOS)
    canvas = Image.new("RGBA", (W * scale, H * scale), (0, 0, 0, 0))
    mask = Image.new("L", canvas.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [0, 0, W * scale - 1, H * scale - 1], radius=72 * scale, fill=255
    )
    canvas.paste(bg, (0, 0), mask)

    # Crop the white page margin off the master so the lockup icon is full-bleed.
    inner = master.crop((PAGE_INSET,) * 2 + (SIZE - PAGE_INSET,) * 2)
    icon = inner.resize((416 * scale, 416 * scale), Image.Resampling.LANCZOS)
    icon_mask = Image.new("L", icon.size, 0)
    ImageDraw.Draw(icon_mask).rounded_rectangle(
        [0, 0, icon.width - 1, icon.height - 1], radius=62 * scale, fill=255
    )
    canvas.paste(icon, (72 * scale, 72 * scale), icon_mask)

    font_dir = ROOT / "assets/fonts"
    title_font = ImageFont.truetype(
        str(font_dir / "NotoSerifSC-Bold.otf"), 196 * scale
    )
    sub_font = ImageFont.truetype(
        str(font_dir / "NotoSerifSC-Regular.otf"), 47 * scale
    )
    draw = ImageDraw.Draw(canvas)
    draw.text(
        (566 * scale, 208 * scale),
        "小宝噗",
        font=title_font,
        fill=(255, 255, 255, 255),
        anchor="lm",
    )
    draw.text(
        (572 * scale, 388 * scale),
        "小宝科技 · 让阅读和追剧简单一点",
        font=sub_font,
        fill=(255, 255, 255, 238),
        anchor="lm",
    )
    LOCKUP.parent.mkdir(parents=True, exist_ok=True)
    flat = Image.new("RGB", (W * scale, H * scale), (255, 255, 255))
    flat.paste(canvas, (0, 0), canvas)
    flat.resize((W, H), Image.Resampling.LANCZOS).save(
        LOCKUP, format="PNG", optimize=True
    )
    print(f"{LOCKUP.relative_to(ROOT).as_posix()} ({W}x{H})")


SVG = '''<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512" viewBox="0 0 2048 2048">
  <defs>
    <linearGradient id="plate" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#FFB84D"/>
      <stop offset="0.5" stop-color="#FF8257"/>
      <stop offset="1" stop-color="#FF5E7A"/>
    </linearGradient>
    <radialGradient id="glow" cx="0.27" cy="0.23" r="0.62">
      <stop offset="0" stop-color="#FFFFFF" stop-opacity="0.26"/>
      <stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="bun" x1="0" y1="790" x2="0" y2="1475" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#FFFFFD"/>
      <stop offset="1" stop-color="#FFEED8"/>
    </linearGradient>
  </defs>
  <rect width="2048" height="2048" rx="306" fill="url(#plate)"/>
  <rect width="2048" height="2048" rx="306" fill="url(#glow)"/>
  <ellipse cx="1024" cy="1492" rx="360" ry="42" fill="#7A1E12" opacity="0.36"/>
  <g fill="url(#bun)">
    <ellipse cx="1024" cy="1128" rx="418" ry="338"/>
    <ellipse cx="1024" cy="1270" rx="438" ry="205"/>
  </g>
  <g fill="none" stroke="#F6C9A6" stroke-width="22" stroke-linecap="round">
    <path d="M1024 884 Q952 896 884 846"/>
    <path d="M1024 884 Q988 860 944 792"/>
    <path d="M1024 884 Q1024 852 1024 772"/>
    <path d="M1024 884 Q1060 860 1104 792"/>
    <path d="M1024 884 Q1096 896 1164 846"/>
  </g>
  <circle cx="1024" cy="884" r="30" fill="#FBE3CD"/>
  <circle cx="1016" cy="874" r="10" fill="#FFF6EB"/>
  <ellipse cx="822" cy="1216" rx="66" ry="35" fill="#FF8088" opacity="0.65"/>
  <ellipse cx="1226" cy="1216" rx="66" ry="35" fill="#FF8088" opacity="0.65"/>
  <g fill="#47261C">
    <ellipse cx="900" cy="1130" rx="45" ry="54"/>
    <ellipse cx="1148" cy="1130" rx="45" ry="54"/>
  </g>
  <g fill="#FFFFFF">
    <ellipse cx="886" cy="1110" rx="15" ry="16" opacity="0.94"/>
    <ellipse cx="1134" cy="1110" rx="15" ry="16" opacity="0.94"/>
    <ellipse cx="917" cy="1150" rx="7" ry="7" opacity="0.7"/>
    <ellipse cx="1165" cy="1150" rx="7" ry="7" opacity="0.7"/>
  </g>
  <path d="M978 1208 Q1024 1276 1070 1208" fill="none" stroke="#47261C" stroke-width="19" stroke-linecap="round"/>
  <g fill="#FFFFFF" opacity="0.98">
    <circle cx="1340" cy="728" r="58"/>
    <circle cx="1408" cy="694" r="78"/>
    <circle cx="1468" cy="734" r="52"/>
    <rect x="1320" y="726" width="182" height="56" rx="28"/>
  </g>
  <circle cx="1288" cy="806" r="18" fill="#FFFFFF" opacity="0.84"/>
  <circle cx="1262" cy="842" r="10" fill="#FFFFFF" opacity="0.67"/>
  <polygon points="626,660 635,697 672,706 635,715 626,752 617,715 580,706 617,697" fill="#FFFFFF" opacity="0.92"/>
  <circle cx="706" cy="640" r="9" fill="#FFFFFF" opacity="0.8"/>
</svg>
'''


def main() -> None:
    master = build_master()
    MASTER.parent.mkdir(parents=True, exist_ok=True)
    master.save(MASTER, format="PNG", optimize=True)
    print(f"{MASTER.relative_to(ROOT).as_posix()} ({SIZE}x{SIZE})")
    build_lockup(master)
    for target in SVG_TARGETS:
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(SVG, encoding="utf-8")
        print(target.relative_to(ROOT).as_posix())


if __name__ == "__main__":
    main()
