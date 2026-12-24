#!/usr/bin/env python3
"""Makes the Workshop preview image and shrinks screenshots below the 1 MB upload limit.

Usage:
  tools/images.py preview [ART]   renders release/images/preview.svg to preview.jpg (1024x1024) and copies it to mod/Images
                                  ART replaces preview-art.jpg, the picture behind the title
  tools/images.py shots FILE...   writes release/images/shot-N.jpg (1920 wide)

The Mod Editor refuses a preview image or a screenshot over 1 MB.
"""
import pathlib
import shutil
import subprocess
import sys
import tempfile

from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "release/images"
LIMIT = 1024 * 1024


def save_under_limit(img, path):
    for quality in range(92, 40, -4):
        img.save(path, "JPEG", quality=quality, optimize=True)
        if path.stat().st_size <= LIMIT:
            return quality
    sys.exit(f"{path} is still over 1 MB at quality 44")


def preview(art=None):
    if art:
        img = Image.open(art).convert("RGB")
        side = min(img.size)
        left, top = (img.width - side) // 2, (img.height - side) // 2
        img = img.crop((left, top, left + side, top + side)).resize((1024, 1024), Image.LANCZOS)
        img.save(OUT / "preview-art.jpg", "JPEG", quality=95)

    chrome = shutil.which("google-chrome-stable") or shutil.which("chromium")
    if not chrome:
        sys.exit("preview needs google-chrome-stable or chromium")
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
        png = pathlib.Path(tmp) / "preview.png"
        subprocess.run(
            [chrome, "--headless", "--disable-gpu", "--hide-scrollbars", f"--user-data-dir={tmp}/profile",
             "--window-size=1024,1024", f"--screenshot={png}", (OUT / "preview.svg").as_uri()],
            check=True, capture_output=True, timeout=60,
        )
        img = Image.open(png).convert("RGB")
    path = OUT / "preview.jpg"
    q = save_under_limit(img, path)
    shutil.copyfile(path, ROOT / "mod/Images/preview.jpg")
    print(f"{path.relative_to(ROOT)}: {path.stat().st_size // 1024} KB, quality {q}, copied to mod/Images")


def shots(files):
    OUT.mkdir(parents=True, exist_ok=True)
    for i, f in enumerate(files, 1):
        img = Image.open(f).convert("RGB")
        if img.width > 1920:
            img = img.resize((1920, round(img.height * 1920 / img.width)), Image.LANCZOS)
        path = OUT / f"shot-{i}.jpg"
        q = save_under_limit(img, path)
        print(f"{path.relative_to(ROOT)}: {img.width}x{img.height}, {path.stat().st_size // 1024} KB, quality {q}")


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "preview":
        preview(sys.argv[2] if len(sys.argv) > 2 else None)
    elif len(sys.argv) >= 3 and sys.argv[1] == "shots":
        shots(sys.argv[2:])
    else:
        sys.exit(__doc__)
