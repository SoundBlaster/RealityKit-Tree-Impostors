"""Bake directional forest groups from the existing TreeGen canopy atlas."""
import json
import math
from pathlib import Path
import random

import numpy as np
from PIL import Image


def bake(resources):
    source = Image.open(resources / "taiga-canopy.png").convert("RGBA")
    frames = json.loads((resources / "taiga-views.json").read_text())
    tile = source.height // 8
    for level, count, radius, span in (("middle", 6, .49, 2.3), ("horizon", 27, 1.28, 3.9)):
        atlas = Image.new("RGBA", source.size)
        for variant in range(3):
            rng = random.Random(931 + variant)
            stems = []
            for i in range(count):
                angle = i * 2.4 + rng.uniform(-.25, .25)
                r = radius * math.sqrt(i / (count - 1))
                stems.append((np.array([r * math.cos(angle), -.42, r * math.sin(angle)]),
                              rng.uniform(.68, 1.06), rng.choices(range(3), [48, 36, 16])[0]))
            for frame in frames:
                dx, dy, dz = frame["direction"]
                view = np.array([dx, dz, -dy])
                right = np.cross([0, 1, 0], view)
                right = right / np.linalg.norm(right) if np.linalg.norm(right) > 1e-5 else np.array([1, 0, 0])
                up = np.cross(view, right)
                x = frame["col"] * tile
                y = (7 - frame["row"]) * tile
                group = Image.new("RGBA", (tile, tile))
                for pos, size, species in sorted(stems, key=lambda stem: np.dot(stem[0], view)):
                    sx = species * source.height + x
                    pixels = round(tile * size / span)
                    crown = source.crop((sx, y, sx + tile, y + tile)).resize((pixels, pixels), Image.Resampling.LANCZOS)
                    u, v = frame["rootUV"]
                    left = round(tile * (.5 + np.dot(pos, right) / span) - pixels * u)
                    top = round(tile * (.5 - np.dot(pos, up) / span) - pixels * (1 - v))
                    group.alpha_composite(crown, (left, top))
                alpha = np.asarray(group.getchannel("A"))
                assert alpha.max() > 61 and max(alpha[[0, -1], :].max(), alpha[:, [0, -1]].max()) <= 61
                if frame["direction"][2] == 0:
                    # Match distantStand in Metal, with a four-pixel filter margin.
                    extent = (.92, .36) if level == "horizon" else (.84, .50)
                    ys, xs = np.where(alpha > 5)
                    for coordinates, fraction in zip((xs, ys), extent):
                        assert max(abs(coordinates + .5 - tile / 2)) <= tile * fraction / 2 - 4
                atlas.paste(group, (variant * source.height + x, y))
        atlas.save(resources / f"taiga-stand-{level}.png")


if __name__ == "__main__":
    bake(Path(__file__).resolve().parents[2] / "Resources/Karelia")
