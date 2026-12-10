# Branding

- `source/` — images supplied by the owner, committed as delivered:
  - `guilda-icon-128.png` (128×128 app icon)
  - `guilda-wallpaper-1366x768.png` (wallpaper)
- `generated/` — derived assets that Windows needs, built with `python3 tools/branding/build_assets.py`
  (Pillow) and committed, so provisioning needs no Python:
  - `wallpaper.jpg` — desktop wallpaper (and lock screen on Enterprise/Education)
  - `oem-logo.bmp` — 120×120 BMP for Settings > System > About (the only format Windows accepts)
  - `guilda.ico` — 16–128 px icon for shortcuts, the tray and installers

To replace an image, overwrite the file in `source/` (same name), re-run the script and commit both.

Known limits of the current sources:
- At 1366×768 the wallpaper is upscaled, and so softer, on 1080p/4K screens. A ≥ 3840×2160
  version (or an SVG) would fix it.
- At 128 px the icon is too small for a 256 px `.ico` layer or for account pictures (448 px).
  The account picture is not set until there is a larger source.
