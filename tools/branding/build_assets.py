#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Derive the branding assets that Windows needs from the owner's source images.

Sources (provisioning/branding/source/) are committed as delivered. Outputs go to
provisioning/branding/generated/ and are committed too, so provisioning on Windows needs no
Python. Re-run after replacing a source image:  python3 tools/branding/build_assets.py
"""
from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "provisioning" / "branding" / "source"
OUT = ROOT / "provisioning" / "branding" / "generated"
# The Tauri chat window (ADR-0015) reads its icons from its own folder at build time.
TAURI_ICONS = ROOT / "src" / "guilda-ui" / "tauri" / "app" / "src-tauri" / "icons"
# The Explorer menu's sparse package needs its own logos (ADR-0015).
EXPLORER_ASSETS = ROOT / "src" / "guilda-ui" / "explorer" / "package" / "Assets"

ICON = SRC / "guilda-icon-128.png"
WALLPAPER = SRC / "guilda-wallpaper-1366x768.png"


def flatten(img: Image.Image, background: tuple[int, int, int]) -> Image.Image:
    """Composite RGBA onto a solid background (BMP has no alpha)."""
    rgba = img.convert("RGBA")
    base = Image.new("RGBA", rgba.size, background + (255,))
    return Image.alpha_composite(base, rgba).convert("RGB")


def main() -> int:
    for f in (ICON, WALLPAPER):
        if not f.is_file():
            print(f"missing source image: {f}", file=sys.stderr)
            return 1
    OUT.mkdir(parents=True, exist_ok=True)

    icon = Image.open(ICON)
    # Settings > System > About shows the OEM logo at 120x120 and requires a .bmp.
    oem = flatten(icon, (255, 255, 255)).resize((120, 120), Image.Resampling.LANCZOS)
    oem.save(OUT / "oem-logo.bmp", format="BMP")

    # Multi-size .ico for shortcuts, the tray and installers (sizes above the source are not upscaled).
    icon.convert("RGBA").save(OUT / "guilda.ico", format="ICO", sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128)])

    # Tauri: the window and taskbar icon (.ico on Windows, .png elsewhere).
    TAURI_ICONS.mkdir(parents=True, exist_ok=True)
    rgba = icon.convert("RGBA")
    rgba.save(TAURI_ICONS / "icon.ico", format="ICO", sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128)])
    rgba.save(TAURI_ICONS / "icon.png", format="PNG")
    rgba.save(TAURI_ICONS / "128x128.png", format="PNG")
    rgba.resize((32, 32), Image.Resampling.LANCZOS).save(TAURI_ICONS / "32x32.png", format="PNG")

    # Explorer menu package logos (sizes named in package/AppxManifest.xml).
    EXPLORER_ASSETS.mkdir(parents=True, exist_ok=True)
    for name, size in (("StoreLogo.png", 50), ("Square44x44Logo.png", 44), ("Square150x150Logo.png", 150)):
        resized = rgba.resize((size, size), Image.Resampling.LANCZOS)
        resized.save(EXPLORER_ASSETS / name, format="PNG")

    # Wallpaper, also used as lock screen where the edition supports it. JPEG keeps it small.
    wall = Image.open(WALLPAPER).convert("RGB")
    wall.save(OUT / "wallpaper.jpg", format="JPEG", quality=95, optimize=True)

    for f in sorted([*OUT.iterdir(), *TAURI_ICONS.iterdir(), *EXPLORER_ASSETS.iterdir()]):
        print(f"{f.relative_to(ROOT)}  {f.stat().st_size} bytes")
    if wall.width < 1920:
        print(f"note: wallpaper is {wall.width}x{wall.height}; it will be upscaled on larger screens.", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
