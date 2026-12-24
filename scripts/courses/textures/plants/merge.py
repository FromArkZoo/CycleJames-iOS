# /// script
# requires-python = ">=3.10"
# dependencies = ["numpy"]
# ///
"""Puts each bough and tuft of grow.py together into one mesh for Blender: .cache/plants/meshes/<name>.npz (as parts.py's, and c, a
tint for every point).

    uv run --script scripts/courses/textures/plants/merge.py [name ...]
"""
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import grow
from tubes import tube

CACHE = Path(__file__).resolve().parents[2] / ".cache" / "plants"
store = {}


def part(name):
    if name not in store:
        if name.startswith("larch"):
            t = grow.larch_twig(500 + int(name[5:])); t["uv"] = np.zeros((len(t["p"]), 2), np.float32); t["m"] = np.zeros(len(t["f"]), np.int32); t["mats"] = ["||"]
            store[name] = t
        else:
            dry = name.startswith("dry"); d = np.load(CACHE / "parts" / f"{name[3:] if dry else name}.npz"); t = {k: d[k] for k in d.files}
            t["length"] = float(t["length"]); t["mats"] = [str(x).replace("_diff_2k", "_dry_diff_2k", 1) if dry else str(x) for x in t["mats"]]
            store[name] = t
    return store[name]


WOOD = "fir_sapling_medium/textures/fir_sapling_medium_branches_diff_2k.jpg||"


def merge(name):
    items, wood = (grow.BOUGHS.get(name) or grow.TUFTS[name])()
    p, n, uv, c, f, m, mats, count = [], [], [], [], [], [], [], 0

    def index(mat):
        if mat not in mats:
            mats.append(mat)
        return mats.index(mat)
    for nm, l, o, R, tint in items:
        t = part(nm); s = 1. if l is None else l / t["length"]
        rot = R / np.cbrt(np.linalg.det(R))
        p.append(t["p"] @ R.T * s + o); n.append(t["n"] @ rot.T); uv.append(t["uv"])
        c.append(np.clip((t["c"] if "c" in t else np.ones((len(t["p"]), 3))) * np.array(tint), 0, 4))
        f.append(t["f"] + count); m.append(np.array([index(x) for x in t["mats"]], np.int32)[t["m"]]); count += len(t["p"])
    for P, R in wood:
        a, b, e, g = tube(np.asarray(P), np.asarray(R))
        p.append(a); n.append(b); uv.append(e); c.append(np.full((len(a), 3), 1.)); f.append(g + count); m.append(np.full(len(g), index(WOOD), np.int32)); count += len(a)
    p = np.concatenate(p).astype(np.float32)
    (CACHE / "meshes").mkdir(parents=True, exist_ok=True)
    np.savez(CACHE / "meshes" / f"{name}.npz", p=p, n=np.concatenate(n).astype(np.float32), uv=np.concatenate(uv).astype(np.float32), c=np.concatenate(c).astype(np.float32),
             f=np.concatenate(f).astype(np.int32), m=np.concatenate(m), mats=np.array(mats))
    # Its outline, a couple of hundred points of it: the furthest one every way.
    d = np.random.default_rng(1).standard_normal((160, 3)).astype(np.float32); q = p[::max(len(p) // 60000, 1)]
    e = CACHE / "extents.json"; ext = json.loads(e.read_text()) if e.exists() else {}
    ext[name] = np.unique(q[np.argmax(q @ d.T, axis=0)], axis=0).round(3).tolist(); e.write_text(json.dumps(ext))
    print(f"{name}: {len(items)} parts, {sum(map(len, f)) // 1000}k triangles, x {p[:, 0].min():.2f}..{p[:, 0].max():.2f} y {p[:, 1].min():.2f}..{p[:, 1].max():.2f} "
          f"z {p[:, 2].min():.2f}..{p[:, 2].max():.2f}", flush=True)


if __name__ == "__main__":
    for x in sys.argv[1:] or [*grow.BOUGHS, *grow.TUFTS]:
        merge(x)
