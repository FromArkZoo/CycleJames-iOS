"""Reads a photograph of render.py: (colour, coverage, normal, sky), colour and normal already divided by the coverage."""
import json
from pathlib import Path

import numpy as np
import OpenEXR

SHOTS = Path(__file__).resolve().parents[2] / ".cache" / "plants" / "shots"


def shot(name):
    with OpenEXR.File(str(SHOTS / f"{name}.exr"), separate_channels=True) as f:
        ch = {}
        for part in f.parts:
            ch.update({k: np.asarray(v.pixels, np.float32) for k, v in part.channels.items()})

    def layer(n, cs):
        return np.stack([next(v for k, v in ch.items() if k.split(".")[-2:] == [n, c]) for c in cs], -1)
    # Blender turns nothing but its own axes: z up there is y up here.
    rgba = layer("Combined", "RGBA"); a = np.clip(rgba[..., 3], 0, 1); k = np.maximum(a, 1e-3)[..., None]
    names = {x.split(".")[-1] for x in ch if x.split(".")[-2:-1] == ["alb"]}; cs = "RGB" if "R" in names else "XYZ"
    n = layer("nrm", cs) / k
    return np.clip(layer("alb", cs) / k, 0, 4), a, np.stack([n[..., 0], n[..., 2], -n[..., 1]], -1), np.clip(rgba[..., 0] / k[..., 0], 0, 2), json.loads((SHOTS / f"{name}.json").read_text())
