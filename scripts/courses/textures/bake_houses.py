"""The alpine world's house walls, timber and roofs, made from photo-scanned surfaces (all CC0: see scans.json).

    python3 -I scripts/courses/textures/fetch_scans.py
    uv run --with numpy --with pillow python -I scripts/courses/textures/bake_houses.py

What goes into the app, the layers in `AlpsHouses.layers`' order:

- cj_house_{plaster,stucco,render,boards,planks,joinery}.jpg, 1024 px, and cj_house_{slate,shingle,flat,roman}.jpg, 512 px:
  red and green the normal (x right, y up, a half none), blue the surface's fine light and dark, a half the mean
- cj_house_colour.jpg: a sheet of 4 x 3 tiles of 256 px, each surface's colour as a share of its own mean (a quarter is the
  mean): its hue, and what light and dark is broader than the blue channel's

So that the houses' own colours can be laid under them, nothing of the scans' lighting or overall colour is kept.
"""
from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
from bake_scans import LUM, OUT, Scan, resize, share, srgb  # noqa: E402

# name in the app, scan, pixels, how far its hue is taken out, how far its broad light and dark is, strength of the fine part
LAYERS = [
    ("plaster", "plastered_wall", 1024, .7, .9, 1.3),
    ("stucco", "white_stucco_02", 1024, .8, .9, 1.),
    ("render", "white_plaster_02", 1024, .7, .85, 1.),
    ("boards", "weathered_brown_planks", 1024, .62, .75, 1.),
    ("planks", "weathered_planks", 1024, .35, .7, 1.),
    ("joinery", "wood_shutter", 1024, .5, .7, 1.),
    ("slate", "grey_roof_01", 512, .2, .85, 1.),
    ("shingle", "roof_slates_02", 512, .1, .75, 1.),
    ("flat", "clay_roof_tiles_03", 512, .45, .75, 1.),
    ("roman", "roof_09", 512, .35, .7, 1.),
]
TILE = 256


def bake(name, scan, n, grey, even, gain):
    s = Scan(scan, n)
    c = share(s.colour, even=even, grey=grey)
    if scan == "weathered_brown_planks":
        # Rests of red paint: the boards of one house would all have peeled alike.
        l = (c @ LUM)[..., None]
        red = np.clip((c[..., :1] / np.maximum(c[..., 1:2], .05) - 1.12) * 4, 0, 1)
        c = c + (l * np.array([1.02, 1., .97]) - c) * red * .8
        c /= c.mean((0, 1))
    small = resize(c, TILE, TILE)
    wide = resize(small, n, n) @ LUM
    fine = (c @ LUM) / np.maximum(wide, .08)
    a = np.stack([s.normal[..., 0] + .5, s.normal[..., 1] + .5, np.clip(.5 + (fine - 1) * .5 * gain, 0, 1)], -1)
    f = OUT / f"cj_house_{name}.jpg"
    Image.fromarray(np.round(np.clip(a, 0, 1) * 255).astype(np.uint8)).save(f, quality=86, subsampling=0, optimize=True)
    print(f"cj_house_{name}: {f.stat().st_size / 1e6:.2f} MB, {s.metres} m, normal's spread {s.normal.std():.3f}, fine {fine.std():.3f}")
    return srgb(np.clip(small, 0, 4) * .25)


if __name__ == "__main__":
    sheet = np.zeros((TILE * 3, TILE * 4, 3))
    for k, row in enumerate(LAYERS):
        y, x = divmod(k, 4)
        sheet[y * TILE:(y + 1) * TILE, x * TILE:(x + 1) * TILE] = bake(*row)
    f = OUT / "cj_house_colour.jpg"
    Image.fromarray(np.round(sheet * 255).astype(np.uint8)).save(f, quality=92, subsampling=0, optimize=True)
    print(f"cj_house_colour: {f.stat().st_size / 1e6:.2f} MB")
