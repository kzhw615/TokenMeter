#!/usr/bin/env python3
"""Export the native flame sprite sheets. The app ships only the rendered PNGs."""
import base64
import subprocess
from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory

from PIL import Image
from playwright.sync_api import sync_playwright


ROOT = Path(__file__).resolve().parents[1]
# Tier, suffix, cell width in pixels, artwork variant in points.
# Only the two tiers with sparks need a different silhouette at panel size.
SHEETS = (
    (0, "calm", 52, 26),
    (1, "warm", 52, 26),
    (2, "hot", 52, 26),
    (3, "inferno", 32, 12),
    (3, "inferno_big", 52, 26),
    # Blast keeps the two original canvas sizes before its AppKit resize.
    (4, "blast", 88, 12),
    (4, "blast_big", 112, 26),
)


def main():
    assets = ROOT / "Assets"
    with TemporaryDirectory(dir=assets) as stage, sync_playwright() as api:
        browser = api.chromium.launch(channel="chrome")
        page = browser.new_page()
        page.add_script_tag(path=str(ROOT / "Scripts" / "flame_frames.js"))
        blast_sheets = []
        for tier, suffix, pixels, size in SHEETS:
            png = page.evaluate('opts => renderFlameSheet(opts).toDataURL().split(",")[1]',
                                {"tier": tier, "pixels": pixels, "sizePt": size})
            path = Path(stage) / f"menubar_flame_{suffix}@2x.png"
            data = base64.b64decode(png, validate=True)
            if tier == 4:
                path.write_bytes(data)
                blast_sheets.append(path)
                continue
            with Image.open(BytesIO(data)) as sheet:
                sheet.save(path, optimize=True)
                if tier == 0:
                    poster = sheet.crop((0, 0, pixels, pixels))
                    poster.save(Path(stage) / "menubar_flame@2x.png", optimize=True)
        browser.close()
        subprocess.run(["swift", ROOT / "Scripts" / "pack_blast.swift", *blast_sheets], check=True)
        for path in Path(stage).iterdir():
            path.replace(assets / path.name)


if __name__ == "__main__":
    main()
