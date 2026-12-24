# /// script
# requires-python = ">=3.10"
# dependencies = ["numpy", "scipy"]
# ///
"""Cuts the scanned plants (see scans.json, fetch_scans.py) into parts a tree can be put together from: boughs with their twigs and
needles, sprays of leaves, whole small plants. `render.py` builds the Stelvio's trees out of them.

    uv run --script scripts/courses/textures/plants/parts.py [name ...]

Written to scripts/courses/.cache/plants/parts/<name>.npz: p, n (y up; a bough's root at the origin, its tip along +x), uv, f
(triangles), m (a triangle's material: a row of `mats`, "colour picture|coverage picture|normal picture"), length.
"""
import json
import sys
from pathlib import Path

import numpy as np
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components
from scipy.spatial import cKDTree

CACHE = Path(__file__).resolve().parents[2] / ".cache"
SCANS, OUT = CACHE / "scans", CACHE / "plants" / "parts"


def load(asset):
    """{node: [(material, positions, normals, uv, triangles)]}"""
    d = SCANS / asset
    g = json.loads((d / f"{asset}.gltf").read_text())
    buf = [np.fromfile(d / b["uri"], np.uint8) for b in g["buffers"]]
    kind = {5126: np.float32, 5125: np.uint32, 5123: np.uint16, 5121: np.uint8}

    def acc(i):
        a = g["accessors"][i]; v = g["bufferViews"][a["bufferView"]]; n = {"VEC4": 4, "VEC3": 3, "VEC2": 2, "SCALAR": 1}[a["type"]]
        t = kind[a["componentType"]]
        assert v.get("byteStride", 0) in (0, n * np.dtype(t).itemsize)
        return np.frombuffer(buf[v["buffer"]], t, a["count"] * n, v.get("byteOffset", 0) + a.get("byteOffset", 0)).reshape(-1, n)

    def pic(tex):
        return g["images"][g["textures"][tex["index"]]["source"]]["uri"] if tex else ""

    def material(m):
        c = pic(m["pbrMetallicRoughness"].get("baseColorTexture"))
        a = c.replace("_diff_2k.jpg", "_alpha_2k.png")
        return "|".join(f"{asset}/{x}" if x and (d / x).exists() else "" for x in (c, a, pic(m.get("normalTexture"))))

    out = {}
    for nd in g["nodes"]:
        if "mesh" in nd:
            out[nd["name"]] = [(material(g["materials"][p["material"]]), acc(p["attributes"]["POSITION"]), acc(p["attributes"]["NORMAL"]),
                                acc(p["attributes"]["TEXCOORD_0"]), acc(p["indices"]).reshape(-1, 3).astype(np.int64)) for p in g["meshes"][nd["mesh"]]["primitives"]]
    return out


def islands(p, f):
    _, inv = np.unique(np.round(p * 2e4).astype(np.int64), axis=0, return_inverse=True)
    inv = inv.ravel(); j = inv[f]; n = inv.max() + 1
    k, l = connected_components(coo_matrix((np.ones(len(j) * 2), (np.r_[j[:, 0], j[:, 1]], np.r_[j[:, 1], j[:, 2]])), (n, n)), False)
    return k, l[inv]


class Part:
    def __init__(self):
        self.p, self.n, self.uv, self.f, self.m, self.mats, self.count = [], [], [], [], [], [], 0

    def add(self, prim, take):
        """The triangles of a primitive whose first corner is taken."""
        mat, p, n, uv, f = prim
        f = f[take[f[:, 0]]]
        if not len(f):
            return
        used, inv = np.unique(f, return_inverse=True)
        if mat not in self.mats:
            self.mats.append(mat)
        self.p.append(p[used]); self.n.append(n[used]); self.uv.append(uv[used]); self.f.append(inv.reshape(-1, 3) + self.count)
        self.m.append(np.full(len(f), self.mats.index(mat), np.int32)); self.count += len(used)

    def save(self, name, root=None, tip=None):
        p, n = np.concatenate(self.p).astype(np.float64), np.concatenate(self.n).astype(np.float64)
        L = 1.0
        if root is not None:
            p = p - root
            d = tip - root; a = np.arctan2(d[2], d[0]); c, s = np.cos(a), np.sin(a)
            R = np.array([[c, 0, s], [0, 1, 0], [-s, 0, c]])
            p, n = p @ R.T, n @ R.T
            L = float(np.percentile(p[:, 0], 99.7))
        OUT.mkdir(parents=True, exist_ok=True)
        np.savez(OUT / f"{name}.npz", p=p.astype(np.float32), n=n.astype(np.float32), uv=np.concatenate(self.uv), f=np.concatenate(self.f).astype(np.int32),
                 m=np.concatenate(self.m), mats=np.array(self.mats), length=L)
        return L, len(np.concatenate(self.f))


def boughs(asset, node, wood, leaf, prefix, shortest, start=0):
    """A conifer sapling's boughs: each branch that leaves the trunk, with every twig and needle nearest to it."""
    prims = load(asset)[node]
    W = next(x for x in prims if x[0].split("|")[0].endswith(wood)); T = next(x for x in prims if x[0].split("|")[0].endswith(leaf))
    k, l = islands(W[1], W[4])
    size = np.array([np.ptp(W[1][l == q], axis=0).max() if (l == q).any() else 0 for q in range(k)])
    trunk = int(np.argmax([np.ptp(W[1][l == q][:, 1]) if (l == q).any() else 0 for q in range(k)]))
    tp = W[1][l == trunk]; tree = cKDTree(tp)
    main, root, tip = {}, {}, {}
    for q in range(k):
        if q == trunk or not (l == q).any():
            continue
        v = W[1][l == q]; d, _ = tree.query(v)
        root[q], tip[q] = v[np.argmin(d)], v[np.argmax(d)]
        if d.min() < .05:
            main[q] = v
    # A branch off a branch belongs to that one.
    owner = np.full(k, -1); mk = list(main)
    mt = cKDTree(np.concatenate([main[q] for q in mk])); mid = np.concatenate([np.full(len(main[q]), q) for q in mk])
    for q in range(k):
        if q == trunk:
            continue
        owner[q] = q if q in main else mid[mt.query(root[q])[1]] if q in root else -1
    wood_owner = owner[l]
    ok = wood_owner >= 0
    # Twigs go with the wood nearest to where they grow, needles with their twig.
    n, tl = islands(T[1], T[4]); size_t = np.bincount(tl, minlength=n)
    wt = cKDTree(W[1][ok]); wo = wood_owner[ok]
    stem = size_t[tl] > 24
    first = np.full(n, -1)
    d, j = wt.query(T[1][stem]); s = tl[stem]
    order = np.argsort(-d); first[s[order]] = wo[j[order]]                                    # the nearest one is written last
    st = cKDTree(T[1][stem]); so = first[s]
    centre = np.zeros((n, 3)); np.add.at(centre, tl, T[1]); centre /= np.maximum(size_t, 1)[:, None]
    free = first < 0
    first[free] = so[st.query(centre[free])[1]]
    out = start
    for q in sorted(mk, key=lambda q: -np.linalg.norm(tip[q] - root[q])):
        L = np.linalg.norm(tip[q] - root[q])
        if L < shortest:
            continue
        a = Part(); a.add(W, wood_owner == q); a.add(T, first[tl] == q)
        L, t = a.save(f"{prefix}{out}", root[q], tip[q])
        print(f"{prefix}{out}: {L:.2f} m, {t} triangles", flush=True); out += 1
    return out


def sprays(asset, node, leaf, wood, prefix, reach, count, seed=3):
    """Ends of a leafy tree's limbs: balls of branches and leaves round points spread over the outside of its crown."""
    prims = load(asset)[node]
    T = next(x for x in prims if x[0].split("|")[0].endswith(leaf)); W = next(x for x in prims if x[0].split("|")[0].endswith(wood))
    wk, wl = islands(W[1], W[4]); tk, tl = islands(T[1], T[4])

    def middles(p, l, k):
        c = np.zeros((k, 3)); np.add.at(c, l, p); return c / np.maximum(np.bincount(l, minlength=k), 1)[:, None]
    wc, tc = middles(W[1], wl, wk), middles(T[1], tl, tk)
    crown = np.median(tc, axis=0); far = np.linalg.norm(tc - crown, axis=1)
    r = np.random.default_rng(seed); outer = tc[far > np.percentile(far, 55)]
    pts = [outer[r.integers(len(outer))]]
    while len(pts) < count:                                         # as far from one another as may be
        d = cKDTree(np.array(pts)).query(outer)[0]; pts.append(outer[np.argmax(d * r.uniform(.8, 1, len(d)))])
    for k, c in enumerate(pts):
        out = c - crown; out /= np.linalg.norm(out)
        root = c - out * reach * .55
        a = Part()
        # A cone opening outwards from the root: a spray, narrow where it grows.
        def inside(q):
            v = q - root; t = v @ out; w = np.linalg.norm(v - t[:, None] * out, axis=1)
            return (t > -.02) & (t < reach) & (w < .10 * reach + .62 * t)
        a.add(W, inside(wc)[wl]); a.add(T, inside(tc)[tl])
        # Laid along +x, its up kept.
        L, t = a.save(f"{prefix}{k}", root, root + out)
        print(f"{prefix}{k}: {L:.2f} m, {t} triangles, pitch {np.degrees(np.arcsin(out[1])):.0f}", flush=True)


def whole(asset, prefix):
    for k, (node, prims) in enumerate(sorted(load(asset).items())):
        a = Part()
        for x in prims:
            a.add(x, np.ones(len(x[1]), bool))
        L, t = a.save(f"{prefix}{k}"); p = np.concatenate(a.p)
        print(f"{prefix}{k} ({node}): {np.ptp(p, axis=0).round(2).tolist()} m, {t} triangles", flush=True)


def fir():
    n = 0
    for t in "abc":
        n = boughs("fir_sapling_medium", f"fir_sapling_medium_{t}_LOD0", "branches_diff_2k.jpg", "twigs_diff_2k.jpg", "fir", .75, n)


def pine():
    n = 0
    for t in "bc":
        n = boughs("pine_sapling_medium", f"pine_sapling_medium_{t}_LOD0", "bark_diff_2k.jpg", "twig_diff_2k.jpg", "pine", .55, n)


JOBS = dict(fir=fir, pine=pine,
            ash=lambda: sprays("tree_small_02", "tree_small_02_LOD0", "leaves_diff_2k.jpg", "branch_diff_2k.jpg", "ash", 1.0, 6),
            oval=lambda: sprays("island_tree_01", "island_tree_01_LOD0", "leaves_diff_2k.jpg", "branches_diff_2k.jpg", "oval", 1.1, 6),
            grassA=lambda: whole("grass_medium_01", "grassA"), grassB=lambda: whole("grass_medium_02", "grassB"), fern=lambda: whole("fern_02", "fern"),
            nettle=lambda: whole("nettle_plant", "nettle"), weed=lambda: whole("weed_plant_02", "weed"), dandelion=lambda: whole("dandelion_01", "dandelion"),
            celandine=lambda: whole("celandine_01", "celandine"), willow=lambda: whole("shrub_02", "willow"), heath=lambda: whole("shrub_04", "heath"),
            sage=lambda: whole("shrub_03", "sage"), young=lambda: whole("fir_sapling", "young"), dwarf=lambda: whole("pine_sapling_small", "dwarf"))

if __name__ == "__main__":
    for j in sys.argv[1:] or JOBS:
        JOBS[j]()
