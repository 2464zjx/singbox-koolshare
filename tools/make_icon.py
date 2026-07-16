#!/usr/bin/env python3
"""Generate the project's original Koolshare icon.

The artwork deliberately avoids the sing-box upstream logo.  It is built from
simple geometric primitives so the checked-in PNG can be regenerated without
copying third-party branding.  Pillow is only a development-time dependency.
"""

from __future__ import annotations

import argparse
from pathlib import Path

from PIL import Image, ImageDraw


CANVAS = 1024


def generate(output: Path) -> None:
    image = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    draw = ImageDraw.Draw(image)

    # Dark router-style tile.
    draw.rounded_rectangle(
        (42, 42, 982, 982),
        radius=222,
        fill=(16, 27, 45, 255),
        outline=(48, 77, 105, 255),
        width=18,
    )

    # An original shield denotes the fail-open network boundary.
    shield = [(512, 154), (776, 256), (730, 660), (512, 842), (294, 660), (248, 256)]
    draw.polygon(shield, fill=(25, 196, 166, 255))
    draw.line(shield + [shield[0]], fill=(104, 238, 213, 255), width=18, joint="curve")

    # A small routed graph: three endpoints and one direct-path accent.
    route = [(360, 600), (475, 470), (620, 540), (692, 400)]
    draw.line(route, fill=(246, 250, 255, 255), width=42, joint="curve")
    for x, y in route:
        draw.ellipse((x - 46, y - 46, x + 46, y + 46), fill=(246, 250, 255, 255))
        draw.ellipse((x - 23, y - 23, x + 23, y + 23), fill=(16, 27, 45, 255))
    x, y = route[-1]
    draw.ellipse((x - 48, y - 48, x + 48, y + 48), fill=(255, 174, 66, 255))
    draw.ellipse((x - 22, y - 22, x + 22, y + 22), fill=(16, 27, 45, 255))

    # Downsample once for smooth, deterministic edges.
    image = image.resize((512, 512), Image.Resampling.LANCZOS)
    output.parent.mkdir(parents=True, exist_ok=True)
    image.save(output, format="PNG", optimize=True)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--output",
        type=Path,
        default=Path(__file__).resolve().parents[1] / "plugin" / "singbox" / "res" / "icon-singbox.png",
    )
    args = parser.parse_args()
    generate(args.output.resolve())
    print(args.output.resolve())


if __name__ == "__main__":
    main()
