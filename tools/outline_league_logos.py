#!/usr/bin/env python3
"""Bake a thin white outline into the imported league logos.

A runtime shader dilates the logo's alpha at texture resolution; the league
logos are small bitmaps, so the result follows their pixel steps and looks
jagged. This tool does the same dilation once, with a sub-pixel blur, and
writes padded RGBA images:

    <data>/databases/default/images_leagues/<id>.png
        -> <data>/databases/default/images_leagues_outline/<id>.png

`UiAssets.league_logo` prefers the outlined image. Run after
`import_prototype_images.py` (or whenever the league logos change):

    python tools/outline_league_logos.py

Requires Pillow (`pip install pillow`).
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path

from PIL import Image, ImageFilter

DEFAULT_DATA = Path("data") if Path("data").is_dir() else Path("C:/Users/Egor/Desktop/projects/GameplayFootball-of_port/data")
PAIRS = [
    ("databases/default/images_leagues", "databases/default/images_leagues_outline"),
    ("raster/tournaments", "raster/tournaments_outline"),
]
PADDING = 10
DILATE_RADIUS = 3


def _outline_dir(source_dir: Path, output_dir: Path, force: bool) -> tuple[int, int]:
    if not source_dir.is_dir():
        return (0, 0)
    output_dir.mkdir(parents=True, exist_ok=True)
    copied = 0
    skipped = 0
    for source_path in sorted(source_dir.glob("*.png")):
        output_path = output_dir / source_path.name
        if output_path.is_file() and not force:
            skipped += 1
            continue
        source = Image.open(source_path).convert("RGBA")
        # Pad first, then dilate: a logo that touches its own bitmap edge must
        # still get an outline in the padding instead of being clipped by the
        # source rectangle.
        canvas = Image.new("RGBA",
                           (source.width + PADDING * 2, source.height + PADDING * 2),
                           (0, 0, 0, 0))
        canvas.paste(source, (PADDING, PADDING), source)
        alpha = canvas.getchannel("A")
        dilated = alpha.filter(ImageFilter.MaxFilter(DILATE_RADIUS * 2 + 1))
        dilated = dilated.filter(ImageFilter.GaussianBlur(0.5))
        white = Image.new("RGBA", canvas.size, (255, 255, 255, 0))
        white.putalpha(dilated)
        outlined = Image.alpha_composite(white, canvas)
        outlined.save(output_path, "PNG", optimize=True)
        copied += 1
    print(f"league logos ({source_dir.name}): outlined={copied} skipped={skipped} -> {output_dir}")
    return (copied, skipped)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-root", type=Path,
                        default=Path(os.environ.get("GPF_DATA_ROOT", DEFAULT_DATA)))
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    found_any = False
    for src_rel, dst_rel in PAIRS:
        src_dir = args.data_root / src_rel
        if src_dir.is_dir():
            found_any = True
            _outline_dir(src_dir, args.data_root / dst_rel, args.force)
    if not found_any:
        print(f"no source directories found under: {args.data_root}")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
