#!/usr/bin/env python3
"""Generate iOS Scheme 4 (Clear Liquid Glass) AppIcon and LaunchLogo assets.

Outputs:
  - ios/Runner/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
      1024x1024 opaque RGB PNG (NO alpha channel; full-bleed #FFFFFF -> #DCEEFF
      gradient so iOS applies its own Squircle mask cleanly).
  - ios/Runner/Assets.xcassets/LaunchLogo.imageset/LaunchLogo{,@2x,@3x}.png
      88pt (@1x=88px, @2x=176px, @3x=264px) RGBA PNGs matching BrandLogoV4
      64x64 vector geometry for LaunchScreen.storyboard and SceneDelegate cover.
"""

from __future__ import annotations

import struct
import sys
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
APP_ICON_PATH = (
    ROOT / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon-1024.png"
)
LAUNCH_LOGO_DIR = (
    ROOT / "ios" / "Runner" / "Assets.xcassets" / "LaunchLogo.imageset"
)

# Scheme 4 color tokens
GRAD_TOP_LEFT = (0xFF, 0xFF, 0xFF)
GRAD_BOTTOM_RIGHT = (0xDC, 0xEE, 0xFF)
STROKE_BLUE = (0x93, 0xC5, 0xFD, 0xFF)
MUTED_LINE_RGBA = (0x94, 0xA3, 0xB8, round(0.62 * 255))
ACCENT_BLUE_RGBA = (0x0A, 0x84, 0xFF, 0xFF)
SAFETY_EMERALD_RGBA = (0x10, 0xB9, 0x81, 0xFF)


def _make_diagonal_gradient(size: int) -> Image.Image:
    """Create a top-left (#FFFFFF) to bottom-right (#DCEEFF) diagonal gradient."""
    img = Image.new("RGBA", (size, size))
    px = img.load()
    denom = float(max(1, 2 * (size - 1)))
    r0, g0, b0 = GRAD_TOP_LEFT
    r1, g1, b1 = GRAD_BOTTOM_RIGHT
    for y in range(size):
        for x in range(size):
            t = (x + y) / denom
            r = round(r0 + (r1 - r0) * t)
            g = round(g0 + (g1 - g0) * t)
            b = round(b0 + (b1 - b0) * t)
            px[x, y] = (r, g, b, 255)
    return img


def _draw_foreground_elements(
    base: Image.Image,
    scale: float,
    offset: float,
) -> Image.Image:
    """Composite the 3 document bars + emerald safety dot onto `base`."""
    overlay = Image.new("RGBA", base.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)

    def map_rect(x: float, y: float, w: float, h: float) -> list[float]:
        x0 = (x - offset) * scale
        y0 = (y - offset) * scale
        return [x0, y0, x0 + w * scale, y0 + h * scale]

    # Top document line: Rect(15.5, 17.5, 22, 5.4), rx = 2.7
    draw.rounded_rectangle(
        map_rect(15.5, 17.5, 22.0, 5.4),
        radius=2.7 * scale,
        fill=MUTED_LINE_RGBA,
    )
    # Center redaction bar: Rect(15.5, 28.0, 33, 8.6), rx = 4.3
    draw.rounded_rectangle(
        map_rect(15.5, 28.0, 33.0, 8.6),
        radius=4.3 * scale,
        fill=ACCENT_BLUE_RGBA,
    )
    # Bottom document line: Rect(15.5, 41.8, 18, 5.4), rx = 2.7
    draw.rounded_rectangle(
        map_rect(15.5, 41.8, 18.0, 5.4),
        radius=2.7 * scale,
        fill=MUTED_LINE_RGBA,
    )
    # Bottom-right safety emerald dot: Circle(cx=44, cy=44.5, r=4.8)
    cx = (44.0 - offset) * scale
    cy = (44.5 - offset) * scale
    r = 4.8 * scale
    draw.ellipse([cx - r, cy - r, cx + r, cy + r], fill=SAFETY_EMERALD_RGBA)

    return Image.alpha_composite(base, overlay)


def generate_app_icon(out_path: Path) -> None:
    """Render 1024x1024 opaque RGB AppIcon with 2x supersampling."""
    target_size = 1024
    ss_size = target_size * 2
    # Map the 56x56 inner plate (4..60 on 64x64 grid) to full-bleed ss_size
    scale = ss_size / 56.0
    grad = _make_diagonal_gradient(ss_size)
    composited = _draw_foreground_elements(grad, scale=scale, offset=4.0)
    downsampled = composited.resize((target_size, target_size), Image.Resampling.LANCZOS)
    rgb = downsampled.convert("RGB")

    out_path.parent.mkdir(parents=True, exist_ok=True)
    rgb.save(out_path, format="PNG", optimize=True)

    # Hard self-verification: 1024x1024, RGB mode, PNG color_type == 2 (no alpha)
    raw = out_path.read_bytes()
    if raw[:8] != b"\x89PNG\r\n\x1a\n":
        raise RuntimeError(f"Invalid PNG signature: {out_path}")
    width, height, bit_depth, color_type = struct.unpack_from(">IIBB", raw, 16)
    if (width, height) != (1024, 1024):
        raise RuntimeError(f"Expected 1024x1024, got {width}x{height}")
    if color_type != 2 or bit_depth != 8:
        raise RuntimeError(
            f"AppIcon must be opaque 8-bit RGB (color_type=2), got color_type={color_type}, bit_depth={bit_depth}"
        )
    print(f"[OK] Generated opaque RGB AppIcon: {out_path} ({len(raw):,} bytes)")


def generate_launch_logo(out_dir: Path) -> None:
    """Render BrandLogoV4 64x64 rounded plate + foreground at 1x/2x/3x (88pt)."""
    out_dir.mkdir(parents=True, exist_ok=True)
    # Render once at high resolution (1024x1024) for crisp downsampling
    hi_size = 1024
    scale = hi_size / 64.0

    # Rounded plate mask: Rect(4, 4, 56, 56), rx=16
    grad = _make_diagonal_gradient(hi_size)
    mask = Image.new("L", (hi_size, hi_size), 0)
    mask_draw = ImageDraw.Draw(mask)
    mask_draw.rounded_rectangle(
        [4.0 * scale, 4.0 * scale, 60.0 * scale, 60.0 * scale],
        radius=16.0 * scale,
        fill=255,
    )
    plate = Image.new("RGBA", (hi_size, hi_size), (0, 0, 0, 0))
    plate.paste(grad, (0, 0), mask)

    # 1.5px stroke (#93C5FD)
    stroke_layer = Image.new("RGBA", (hi_size, hi_size), (0, 0, 0, 0))
    stroke_draw = ImageDraw.Draw(stroke_layer)
    stroke_draw.rounded_rectangle(
        [4.0 * scale, 4.0 * scale, 60.0 * scale, 60.0 * scale],
        radius=16.0 * scale,
        outline=STROKE_BLUE,
        width=max(1, round(1.5 * scale)),
    )
    plate = Image.alpha_composite(plate, stroke_layer)
    full = _draw_foreground_elements(plate, scale=scale, offset=0.0)

    for suffix, px_size in (("", 88), ("@2x", 176), ("@3x", 264)):
        dest = out_dir / f"LaunchLogo{suffix}.png"
        resized = full.resize((px_size, px_size), Image.Resampling.LANCZOS)
        resized.save(dest, format="PNG", optimize=True)
        print(f"[OK] Generated LaunchLogo ({px_size}x{px_size}): {dest}")


def main() -> int:
    generate_app_icon(APP_ICON_PATH)
    generate_launch_logo(LAUNCH_LOGO_DIR)
    return 0


if __name__ == "__main__":
    sys.exit(main())
