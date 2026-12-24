# /// script
# requires-python = ">=3.10"
# dependencies = ["numpy", "scipy", "tifffile", "imagecodecs", "pyproj", "pillow"]
# ///
"""Bake the Stelvio Pass (24.3 km from Prato allo Stelvio) for the app's alpine world.

    uv run --script scripts/courses/stelvio_fetch.py         # once: open data into .cache/stelvio
    uv run --script scripts/courses/stelvio_build.py [route] [land] [photo] [mid] [trees] [buildings] [course]

With no arguments every step runs. The steps share .cache/stelvio/route.npz, so each can be rerun alone.
Coordinates are EPSG:25832 less ORIGIN; heights are metres on the province's (Italian) datum. The files are
described in FORMAT.md, "The alpine world".
"""
from __future__ import annotations

import json
import math
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import zlib
from datetime import date
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import stelvio_route as R  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
OUT = REPO / "CycleJames" / "Resources" / "Courses" / "stelvio"
CACHE = R.CACHE
T = 320                                    # terrain tile, metres
OI, OJ = 1928, 16122                       # ORIGIN in tiles
ORIGIN = (OI * T, OJ * T)                  # 616960, 5159040
NEAR_M, REACH_M = 120.0, 450.0             # 2.5 m terrain and 0.4 m photo within NEAR_M of the road; tiles to REACH_M
STRIP = np.array([0.15, 0.35, 0.6, 0.8, 1.0])
MAX_VERGE = 12.0
FINE10 = (610000, 5152500, 623750, 5165000)       # terrain.near, 10 m
MIDBOX = (605000, 5142500, 630000, 5170000)       # terrain.far, 25 m
HORIZON = (580000, 5110000, 650000, 5195000)      # terrain.horizon, 100 m
EDGE_NONE, EDGE_MERLON, EDGE_RAIL, EDGE_WALL = 0, 1, 2, 3


def smooth(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def deflate(b: bytes) -> bytes:
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return c.compress(b) + c.flush()


# ------------------------------------------------------------------ sources

_store = {}


def copernicus():
    """GLO-30 over the horizon box, sampled at UTM points."""
    if "cop" not in _store:
        import tifffile
        from pyproj import Transformer
        a = tifffile.imread(CACHE / "copernicus_glo30_N46_E010.tif").astype(np.float32)
        _store["cop"] = (a, Transformer.from_crs(25832, 4326, always_xy=True))
    a, tr = _store["cop"]

    def at(e, n):
        lon, lat = tr.transform(e, n)
        c = np.clip((np.asarray(lon) - 10.0) * 3600 - 0.5, 0, 3598.99)
        r = np.clip((47.0 - np.asarray(lat)) * 3600 - 0.5, 0, 3598.99)
        ci, ri = c.astype(int), r.astype(int)
        tx, ty = c - ci, r - ri
        return ((a[ri, ci] * (1 - tx) + a[ri, ci + 1] * tx) * (1 - ty)
                + (a[ri + 1, ci] * (1 - tx) + a[ri + 1, ci + 1] * tx) * ty)
    return at


def lidar(kind="DigitalTerrainModel-2.5m"):
    """The 2.5 m grid over FINE, with the Lombard and Swiss side filled from Copernicus and feathered in."""
    if kind in _store:
        return _store[kind]
    from scipy.ndimage import distance_transform_edt
    g = R.load_fine(kind)
    hole = ~np.isfinite(g)
    d, idx = distance_transform_edt(hole, return_indices=True)
    rr, cc = np.nonzero(hole)
    e, n = R.FGRID[0] + (cc + 0.5) * 2.5, R.FGRID[3] - (rr + 0.5) * 2.5
    cop = copernicus()
    v = np.empty(len(rr), np.float32)
    for k in range(0, len(rr), 1_000_000):
        s = slice(k, k + 1_000_000)
        v[s] = cop(e[s], n[s])
    # At the border the two differ by a few metres: carry the LiDAR's edge out and fade it over 150 m.
    ir, ic = idx[0][hole], idx[1][hole]
    ee, en = R.FGRID[0] + (ic + 0.5) * 2.5, R.FGRID[3] - (ir + 0.5) * 2.5
    near = d[hole] * 2.5 < 400
    off = np.zeros(len(rr), np.float32)
    off[near] = g[ir[near], ic[near]] - cop(ee[near], en[near])
    g[hole] = v + off * np.exp(-(d[hole] * 2.5) / 150)
    _store[kind] = g
    return g


def route() -> R.Route:
    if "route" not in _store:
        z = np.load(CACHE / "route.npz")
        r = R.Route(z["s"], z["e"], z["n"], z["z"], z["grade"], z["width"], z["re"], z["rn"], z["curv"], z["structure"],
                    tuple(z["climb"]), [tuple(h) for h in z["hairpins"]])
        _store["route"] = r
    return _store["route"]


def step_route(log):
    r = R.solve(R.load_fine("DigitalTerrainModel-2.5m"), log)
    # Numbered as on the road: 48 at the foot, 1 below the pass. One more bend turns through 118 degrees only and
    # has no number.
    h = [b for b in r.hairpins if b[1] > 130]
    assert len(h) == 48, len(h)
    r.hairpins = [(48 - i, b[0], b[2]) for i, b in enumerate(h)]
    np.savez(CACHE / "route.npz", s=r.s, e=r.e, n=r.n, z=r.z, grade=r.grade, width=r.width, re=r.re, rn=r.rn, curv=r.curv,
             structure=r.structure, climb=np.array(r.climb), hairpins=np.array(r.hairpins))
    log(f"[route] {len(r.s)} stations, climb {r.climb}, {len(h)} numbered hairpins")


# ------------------------------------------------------------------ corridor

class Clearance:
    """Distance from the edge of the nearest carriageway, and which station and side that is."""

    def __init__(self, r):
        from scipy.spatial import cKDTree
        self.r, self.tree = r, cKDTree(np.c_[r.e, r.n])

    def __call__(self, e, n):
        r = self.r
        d, k = self.tree.query(np.c_[np.ravel(e), np.ravel(n)], workers=-1)
        lat = (np.ravel(e) - r.e[k]) * r.re[k] + (np.ravel(n) - r.n[k]) * r.rn[k]
        sh = np.shape(e)
        return (d - r.width[k] / 2).reshape(sh), k.reshape(sh), np.where(lat >= 0, 1, 0).reshape(sh)


def runs(mask, least):
    """Boolean runs shorter than `least` dropped, then gaps shorter than `least` closed."""
    m = mask.copy()
    for want in (False, True):
        k = np.flatnonzero(np.diff(np.r_[-1, m.astype(int), -1]))
        for a, b in zip(k[:-1], k[1:]):
            if b - a < least and m[a] != want and a > 0 and b < len(m):
                m[a:b] = want
    return m


def corridor(log):
    if "corr" in _store:
        return _store["corr"]
    from scipy.ndimage import gaussian_filter1d, minimum_filter1d
    r, dtm, clr = route(), lidar(), None
    clr = Clearance(r)
    N = len(r.s)
    C = {"verge": np.zeros((2, N)), "foot": np.zeros((2, N)), "h": np.zeros((2, N, 5)),
         "edge": np.zeros((2, N), np.uint8), "bank": np.zeros((2, N))}
    structure = r.structure > 0
    for k, sg in ((0, -1.0), (1, 1.0)):
        hw = r.width / 2
        at = lambda d: (r.e + sg * r.re * (hw + d), r.n + sg * r.rn * (hw + d))
        # How far the verge reaches before another leg of the road is nearer.
        W = np.full(N, MAX_VERGE); live = np.ones(N, bool)
        for d in np.arange(0.5, MAX_VERGE + 0.01, 0.5):
            c, j, _ = clr(*at(d))
            stop = live & ((c < d - 0.4) | (np.abs(j - np.arange(N)) > 12 + d * 1.5))
            W[stop] = np.maximum(d - 0.5, 0.3); live &= ~stop
        W = gaussian_filter1d(minimum_filter1d(W, 5), 1.5)
        prof = lambda d: R.sample(dtm, *at(d)) - r.z
        near = np.minimum(W, 3.0)
        p2, p4 = prof(near), prof(np.minimum(W, 5.0))
        drop, rise = -p2, p2
        steep = gaussian_filter1d(np.minimum(drop, 6.0), 2.0)
        wall = runs((steep > 0.9) & ~structure, 12)
        foot = np.where(wall, -np.clip(steep + 0.2 * np.clip(-(p4 - p2), 0, 3), 0.6, 6.5), 0.0)
        foot = gaussian_filter1d(foot, 1.2) * wall
        up = gaussian_filter1d(np.clip(rise, 0, 5), 2.5)
        bank = runs((up > 1.1) & ~structure, 12)
        C["bank"][k] = gaussian_filter1d(np.where(bank, np.clip(up * 0.85, 0.7, 3.2), 0.0), 1.5) * bank
        # What stands on the edge. Above Trafoi the road's own crenellated parapet runs along every drop; below, a
        # steel rail, and a plain wall through the villages.
        drops = runs(gaussian_filter1d(drop, 4) > 0.45, 16) & ~structure
        up = r.s - R.APPROACH_M                     # from the timing line
        high = up > 9770
        village = ((up < 320) | ((up > 5720) & (up < 6320)) | ((up > 8820) & (up < 9770)))
        kind = np.where(high, EDGE_MERLON, np.where(village, EDGE_WALL, EDGE_RAIL))
        C["edge"][k] = np.where(drops, kind, EDGE_NONE)
        if k == 1:      # mapped guard rails
            for a, b in ((1694, 2827), (3187, 3304), (3313, 3589)):
                a, b = a + int(R.APPROACH_M), b + int(R.APPROACH_M)
                side = int(np.median(drop[a:b]) < np.median(-R.sample(dtm, r.e[a:b] - r.re[a:b] * (hw[a:b] + 3),
                                                                     r.n[a:b] - r.rn[a:b] * (hw[a:b] + 3)) + r.z[a:b]))
                C["edge"][1 - side][a:b] = EDGE_RAIL
        for q, f in enumerate(STRIP):
            h = prof(W * f)
            if q < 4:
                # Nothing of the LiDAR's blurred shelf above a wall's foot, nor under a bank wall's head.
                lim = foot + (q + 1) * 0.35
                h = np.where(wall, np.minimum(h, np.where(W * f < 3.0, foot + 0.1 * q, lim + 10)), h)
                h = np.where(bank & (W * f < 2.2), np.maximum(h, C["bank"][k]), h)
            C["h"][k][:, q] = np.where(structure, np.minimum(h, 40), h)
        C["verge"][k], C["foot"][k] = W, foot
        log(f"[corridor] side {'LR'[k]}: verge {np.percentile(W, 10):.1f}-{np.median(W):.1f} m; retaining wall on "
            f"{wall.mean() * 100:.0f} %, up to {-foot.min():.1f} m; bank wall {bank.mean() * 100:.0f} %; edge kinds "
            f"{[int((C['edge'][k] == q).sum()) for q in range(4)]}")
    _store["corr"] = C
    _store["clr"] = clr
    return C


def write_corridor(log):
    r, C = route(), corridor(log)
    N = len(r.s)
    rows = np.zeros(N, dtype=[("side", [("verge", "u1"), ("edge", "u1"), ("bank", "u1"), ("pad", "u1"), ("foot", "<i2"),
                                        ("h", "<i2", (5,))], (2,))])
    for k in (0, 1):
        s = rows["side"][:, k]
        s["verge"] = np.round(C["verge"][k] * 10)
        s["edge"] = C["edge"][k]
        s["bank"] = np.round(C["bank"][k] * 10)
        s["foot"] = np.round(C["foot"][k] * 100)
        s["h"] = np.round(np.clip(C["h"][k], -300, 300) * 100)
    blob = b"CJAC" + struct.pack("<II", 1, N) + r.structure.astype("u1").tobytes() + rows.tobytes()
    (OUT / "corridor.bin").write_bytes(b"CJAC" + struct.pack("<I", len(blob)) + deflate(blob))
    log(f"[corridor] {(OUT / 'corridor.bin').stat().st_size // 1000} KB")


# ------------------------------------------------------------------ tiles

def tile_list():
    """(i, j, distance from the road), tiles within REACH_M."""
    if "tiles" in _store:
        return _store["tiles"]
    r = route()
    e, n = r.e[::4], r.n[::4]
    out = []
    for i in range(int(e.min() // T) - 2, int(e.max() // T) + 3):
        for j in range(int(n.min() // T) - 2, int(n.max() // T) + 3):
            dx = np.maximum(np.maximum(i * T - e, e - (i + 1) * T), 0)
            dy = np.maximum(np.maximum(j * T - n, n - (j + 1) * T), 0)
            d = float(np.hypot(dx, dy).min())
            if d <= REACH_M:
                out.append((i, j, d))
    _store["tiles"] = out
    return out


def drawn_height(e, n, h, log):
    """Terrain vertices as drawn: true height away from the road; under the carriageway and its verge strips well
    below them. Returns the heights and how far (0-1) each vertex is under."""
    r, C = route(), corridor(log)
    c, k, side = _store["clr"](e, n)
    W = C["verge"][side, k]
    inside = W - c
    ends = (k == 0) | (k == len(r.s) - 1)
    cover = smooth(0.15, 1.7, inside) * ~ends
    f = np.clip(c / np.maximum(W, 0.3), 0, 1)
    H = np.concatenate([np.minimum(C["foot"][side, k], 0)[..., None], C["h"][side, k]], -1)
    x = np.r_[0.0, STRIP]
    q = np.clip(np.searchsorted(x, f, side="right") - 1, 0, 4)
    t = (f - x[q]) / (x[q + 1] - x[q])
    strip = r.z[k] + np.where(c <= 0, 0.0, np.take_along_axis(H, q[..., None], -1)[..., 0] * (1 - t)
                              + np.take_along_axis(H, (q + 1)[..., None], -1)[..., 0] * t)
    under = np.minimum(h, np.where(c <= 0, np.minimum(strip, r.z[k] + C["foot"][0, k] * 0), strip)) - 1.6
    # On a bridge the ground below stays where it is.
    bridge = (r.structure[k] == 1)
    cover = np.where(bridge, 0, cover)
    return h + (under - h) * cover, cover


def step_land(log):
    write_corridor(log)
    dtm = lidar()
    tiles = tile_list()
    head, blobs, off = [], [], 0
    for i, j, d in tiles:
        cell = 2.5 if d <= NEAR_M else 5.0
        m = int(T / cell)
        x = i * T + (np.arange(-1, m + 2)) * cell
        y = (j + 1) * T - (np.arange(-1, m + 2)) * cell
        E, N = np.meshgrid(x, y)
        h = R.sample(dtm, E, N)
        drawn, cover = drawn_height(E, N, h, log) if d < 30 else (h, np.zeros_like(h))
        base = math.floor(min(h.min(), drawn.min()) - 1)
        raw = np.round((h - base) * 100).astype("<u2")
        push = np.clip(np.round((h - drawn) * 10), 0, 255).astype("u1")          # dm
        cov = np.round(cover * 255).astype("u1")
        # Second differences along the rows, low and high bytes apart: deflates to about a quarter.
        dl = np.diff(np.diff(raw.astype(np.int32), axis=1, prepend=0), axis=0, prepend=0).astype("<i4")
        z = ((dl << 1) ^ (dl >> 31)).astype(np.uint32)
        z = np.minimum(z, 0xFFFFFF)
        b = deflate((z & 255).astype("u1").tobytes() + ((z >> 8) & 255).astype("u1").tobytes()
                    + ((z >> 16) & 255).astype("u1").tobytes() + push.tobytes() + cov.tobytes())
        head.append(struct.pack("<hhHHfII", i - OI, j - OJ, m + 3, int(cell * 10), base, off, len(b)))
        blobs.append(b); off += len(b)
    (OUT / "tiles.bin").write_bytes(b"CJAT" + struct.pack("<II", 1, len(tiles)) + b"".join(head) + b"".join(blobs))
    log(f"[land] {len(tiles)} tiles ({sum(d <= NEAR_M for *_, d in tiles)} at 2.5 m), {off // 1000} KB")


# ------------------------------------------------------------------ wider land

def raster_file(name, a, steps):
    base = math.floor(float(a.min()) - 1)
    (OUT / name).write_bytes(np.round((a - base) * steps).astype("<u2").tobytes())
    return base


def step_mid(log):
    """terrain.near (10 m, with the forest's canopy on it), terrain.far (25 m), terrain.horizon (100 m), sky view."""
    from scipy.ndimage import gaussian_filter
    dtm, dsm = lidar(), lidar("DigitalElevationModel-2.5m")
    cop = copernicus()
    heads = {}
    w, s, e, n = FINE10
    # Cells of 10 m, centres at +5: the 2.5 m cells nearest, averaged 4 x 4.
    can = np.clip(dsm - dtm, 0, 40)
    can[~np.isfinite(can)] = 0
    block = lambda g: g[:5000, :5500].reshape(1250, 4, 1375, 4).mean((1, 3))
    ground, tops = block(dtm), block(can)
    rough = block(np.minimum(can, 30) ** 2) ** 0.5
    near = ground + np.where(rough > 1.5, 0.8 * rough, 0)
    heads["near"] = dict(file="terrain_near.u16", encoding="u16le_dm", baseM=raster_file("terrain_near.u16", near, 10),
                         originEast=w - ORIGIN[0], originNorth=n - ORIGIN[1], cellM=10.0, cols=1375, rows=1250)
    # Sky view, 0-1: horizons in 16 directions out to 600 m, over the bare ground.
    sky = np.zeros_like(ground)
    for a in np.arange(16) / 16 * 2 * math.pi:
        t = np.zeros_like(ground)
        for q in (1, 2, 3, 5, 8, 13, 22, 36, 60):
            dr, dc = int(round(-math.cos(a) * q)), int(round(math.sin(a) * q))
            sh = np.roll(np.roll(ground, -dr, 0), -dc, 1)
            t = np.maximum(t, (sh - ground) / (10 * math.hypot(dr, dc) + 1e-6))
        sky += 1 / (1 + t * t)
    sky = gaussian_filter(sky / 16, 0.7)
    (OUT / "sky.u8").write_bytes(np.round(np.clip(sky, 0, 1) * 255).astype("u1").tobytes())
    w, s, e, n = MIDBOX
    cols, rows = int((e - w) / 25), int((n - s) / 25)
    E, N = np.meshgrid(w + (np.arange(cols) + 0.5) * 25, n - (np.arange(rows) + 0.5) * 25)
    import re
    import tifffile
    far = np.full((rows, cols), np.nan, np.float32)
    for f in CACHE.glob("DigitalElevationModel-2.5m_*_x0.25.tif"):
        x0, y0, x1, y1 = map(int, re.findall(r"_(\d+)", f.stem.replace("_x0.25", ""))[-4:])
        a = tifffile.imread(f).astype(np.float32)
        a[a < -1000] = np.nan
        c0, c1, r0, r1 = (x0 - w) // 25, (x1 - w) // 25, (n - y1) // 25, (n - y0) // 25
        cc = np.clip(((np.arange(c1 - c0) + 0.5) * 25 / 10).astype(int), 0, a.shape[1] - 1)
        rr = np.clip(((np.arange(r1 - r0) + 0.5) * 25 / 10).astype(int), 0, a.shape[0] - 1)
        far[r0:r1, c0:c1] = a[np.ix_(rr, cc)]
    hole = ~np.isfinite(far)
    far[hole] = cop(E[hole], N[hole])
    heads["far"] = dict(file="terrain_far.u16", encoding="u16le_dm", baseM=raster_file("terrain_far.u16", far, 10),
                        originEast=w - ORIGIN[0], originNorth=n - ORIGIN[1], cellM=25.0, cols=cols, rows=rows)
    w, s, e, n = HORIZON
    cols, rows = int((e - w) / 100), int((n - s) / 100)
    E, N = np.meshgrid(w + (np.arange(cols) + 0.5) * 100, n - (np.arange(rows) + 0.5) * 100)
    hz = cop(E, N)
    heads["horizon"] = dict(file="terrain_horizon.u16", encoding="u16le_dm",
                            baseM=raster_file("terrain_horizon.u16", hz, 10), originEast=w - ORIGIN[0],
                            originNorth=n - ORIGIN[1], cellM=100.0, cols=cols, rows=rows)
    (CACHE / "rasters.json").write_text(json.dumps(heads))
    log(f"[mid] near {near.min():.0f}-{near.max():.0f} m, far {far.min():.0f}-{far.max():.0f} m, sky "
        f"{np.percentile(sky, 5):.2f}-{np.percentile(sky, 95):.2f}")


# ------------------------------------------------------------------ photos

def grade_photo(a: np.ndarray) -> np.ndarray:
    """The aerial photo as ground colour (0-1 in, 0-1 out, sRGB): its deep blue shadows opened up and warmed, its
    greens held back to grass, since the app lights it again."""
    lum = a @ np.array([0.3, 0.6, 0.1], np.float32)
    k = 1 - smooth(0.12, 0.42, lum)
    lift = 1 + k * 0.85
    a = a * lift[..., None] * (1 + k[..., None] * np.array([0.16, 0.05, -0.26], np.float32))
    g = a.mean(-1, keepdims=True)
    a = g + (a - g) * 0.92
    return np.clip(a, 0, 1)


def fill_road(img, mask):
    """Paints the masked pixels from around them: coarse to fine, normalised averages, with the surroundings'
    grain put back."""
    from scipy.ndimage import gaussian_filter
    out = img.copy()
    keep = (~mask).astype(np.float32)
    acc = np.zeros_like(img); got = np.zeros(mask.shape, np.float32)
    for sig in (4, 9, 20, 45):
        w = gaussian_filter(keep, sig)
        c = np.stack([gaussian_filter(img[..., q] * keep, sig) for q in range(3)], -1) / np.maximum(w, 1e-4)[..., None]
        use = np.clip(w / 0.25, 0, 1) * (1 - got)
        acc += c * use[..., None]; got += use
    c = acc / np.maximum(got, 1e-3)[..., None]
    grain = img - np.stack([gaussian_filter(img[..., q], 3) for q in range(3)], -1)
    g2 = np.roll(np.roll(grain, 41, 0), 29, 1) * np.roll(np.roll(keep, 41, 0), 29, 1)[..., None]
    soft = gaussian_filter(mask.astype(np.float32), 1.2)[..., None]
    return out * (1 - soft) + np.clip(c + 0.8 * g2, 0, 1) * soft


def step_photo(log):
    """Aerial photo tiles, <i>_<j>.heic: the road and its walls painted out (the app builds them)."""
    from PIL import Image
    r = route(); P = R.Photo(); clr = Clearance(r)
    out = OUT / "photo"
    shutil.rmtree(out, ignore_errors=True); out.mkdir(parents=True)
    tmp = Path(tempfile.mkdtemp())
    for i, j, d in tile_list():
        mpp = 0.4 if d <= NEAR_M else 0.8
        pad = 20.0 if d < 30 else 0.0
        g = 8 * mpp + pad
        px = int(round((T + 2 * g) / mpp))
        x = i * T - g + (np.arange(px) + 0.5) * mpp
        y = (j + 1) * T + g - (np.arange(px) + 0.5) * mpp
        E, N = np.meshgrid(x, y)
        a = P.rgb(E, N)
        bad = ~np.isfinite(a[..., 0])
        a = np.nan_to_num(a, nan=110.0) / 255
        if pad:
            c, _, _ = clr(E, N)
            a = fill_road(a, (c < 1.9) | bad)
            q = int(round(pad / mpp)); a = a[q:-q, q:-q]
        a = grade_photo(a)
        Image.fromarray(np.round(a * 255).astype(np.uint8)).save(tmp / f"{i - OI}_{j - OJ}_{'a' if mpp < 0.5 else 'b'}.png",
                                                                  compress_level=1)
    names = sorted(tmp.glob("*.png"))
    procs = [subprocess.Popen(["sips", "-s", "format", "heic", "-s", "formatOptions", "58", *map(str, names[k::3]),
                               "--out", str(out)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) for k in range(3)]
    assert all(p.wait() == 0 for p in procs)
    for f in out.glob("*.heic"):
        f.rename(out / (f.stem.rsplit("_", 1)[0] + ".heic"))
    shutil.rmtree(tmp)
    log(f"[photo] {len(names)} tiles, {sum(f.stat().st_size for f in out.iterdir()) / 1e6:.1f} MB")


def main(argv):
    steps = {"route": step_route, "land": step_land, "mid": step_mid, "photo": step_photo}
    try:
        import stelvio_range as G
        import stelvio_scenery as S
        steps.update(S.STEPS)
        steps.update(G.STEPS)
    except ImportError:
        pass
    OUT.mkdir(parents=True, exist_ok=True)
    for name in argv or list(steps):
        t = time.time()
        steps[name](print)
        print(f"-- {name}: {time.time() - t:.1f} s", flush=True)


if __name__ == "__main__":
    main(sys.argv[1:])
