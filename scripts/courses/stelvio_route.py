"""The Stelvio's road: centreline, elevation, width, structures and hairpins, from OSM and the 2.5 m LiDAR.

Imported by stelvio_build.py. `solve()` returns a Route with one station per metre from the start of the ride in
Prato allo Stelvio to a little past the pass.
"""
from __future__ import annotations

import heapq
import json
import math
import re
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

CACHE = Path(__file__).resolve().parent / ".cache" / "stelvio"
FINE = (610000, 5152500, 623750, 5165000)
CELL = 2.5
# The province's cells are centred on whole multiples of 2.5 m: the grid's north-west corner is half a cell out.
FGRID = (FINE[0] - CELL / 2, FINE[1] - CELL / 2, FINE[2] - CELL / 2, FINE[3] + CELL / 2)
CLIMB_M = 24300.0      # the climb as it is always quoted, back from the pass
APPROACH_M = 250.0
EXIT_M = 160.0
ONWARD_M = 220          # and the road drawn beyond the end of the ride, down towards Bormio
BEFORE_M = 96           # and before its start, through Prato (further back the houses stand in it), whole 16 m of `AlpsStreamer`
START_LL, END_LL = (46.6265, 10.5945), (46.5280, 10.4500)


def load_fine(cov: str) -> np.ndarray:
    w, s, e, n = FINE
    g = np.full((int((n - s) / CELL), int((e - w) / CELL)), np.nan, np.float32)
    import tifffile
    for f in CACHE.glob(f"{cov}_*.tif"):
        if "_x" in f.stem:
            continue
        x0, y0, x1, y1 = map(int, re.findall(r"_(\d+)", f.stem)[-4:])
        if x0 < w or y0 < s or x1 > e or y1 > n:       # the Ortler's, south of this box
            continue
        a = tifffile.imread(f).astype(np.float32)
        a[a < -1000] = np.nan
        r, c = int((n - y1) / CELL), int((x0 - w) / CELL)
        h, ww = int((y1 - y0) / CELL), int((x1 - x0) / CELL)
        g[r:r + h, c:c + ww] = a[:h, :ww]
    return g


def sample(g: np.ndarray, e, n, box=FGRID, cell=CELL):
    """Bilinear, cell centres."""
    e, n = np.asarray(e, np.float64), np.asarray(n, np.float64)
    fc = np.clip((e - box[0]) / cell - 0.5, 0, g.shape[1] - 1.001)
    fr = np.clip((box[3] - n) / cell - 0.5, 0, g.shape[0] - 1.001)
    c, r = fc.astype(int), fr.astype(int)
    tx, ty = fc - c, fr - r
    return (g[r, c] * (1 - tx) + g[r, c + 1] * tx) * (1 - ty) + (g[r + 1, c] * (1 - tx) + g[r + 1, c + 1] * tx) * ty


# Above Prato OSM still has the SS38 up to 15 m off its line of today: read off the 2023 photo instead (UTM 32N).
REALIGNED = np.array([
    (621105, 5163324.5), (621081, 5163302), (621060, 5163285.5), (621042, 5163269), (621024, 5163252.5),
    (621006, 5163236), (620985, 5163215), (620967, 5163199), (620951, 5163183.6), (620933, 5163169.5),
    (620919, 5163161), (620900, 5163154.5), (620876, 5163149.4), (620846, 5163143.4), (620816, 5163138),
    (620786, 5163131.4), (620762, 5163123.6), (620741, 5163115), (620714, 5163104), (620700, 5163098.4),
    (620674.5, 5163091.5), (620649, 5163084), (620625, 5163076.5), (620601, 5163069), (620580, 5163062),
    (620562, 5163052.5), (620544, 5163039), (620523, 5163026.4), (620500, 5163011.8), (620477, 5162994),
    (620454, 5162972.5), (620428.5, 5162949.1), (620403, 5162929), (620385, 5162912.5), (620367, 5162896),
    (620349, 5162878), (620334, 5162863), (620319, 5162850.4), (620301, 5162839)])


@dataclass
class Route:
    s: np.ndarray
    e: np.ndarray
    n: np.ndarray
    z: np.ndarray
    grade: np.ndarray
    width: np.ndarray
    re: np.ndarray           # unit vector to the rider's right
    rn: np.ndarray
    curv: np.ndarray         # signed curvature, 1/m, positive turning right
    structure: np.ndarray    # 0 ground, 1 bridge, 2 gallery / tunnel
    climb: tuple
    hairpins: list = field(default_factory=list)   # (number, s of the apex, side the outside is on)


def osm_line():
    from pyproj import Transformer
    d = json.loads((CACHE / "osm_ss38.json").read_text())
    T = Transformer.from_crs(4326, 25832, always_xy=True)
    pos, G, seg = {}, {}, {}
    for w in d["elements"]:
        one = w["tags"].get("oneway") == "yes" or w["tags"].get("junction") == "roundabout"
        ks = [(round(p["lat"], 7), round(p["lon"], 7)) for p in w["geometry"]]
        for k in ks:
            pos.setdefault(k, T.transform(k[1], k[0]))
        for a, b in zip(ks, ks[1:]):
            L = math.dist(pos[a], pos[b])
            G.setdefault(a, []).append((b, L)); seg[(a, b)] = w
            if not one:
                G.setdefault(b, []).append((a, L)); seg[(b, a)] = w
    near = lambda ll: min(pos, key=lambda k: math.dist(pos[k], T.transform(ll[1], ll[0])))
    A, B = near(START_LL), near(END_LL)
    D, P, h = {A: 0.0}, {}, [(0.0, A)]
    while h:
        c, u = heapq.heappop(h)
        if u == B:
            break
        if c > D[u]:
            continue
        for v, L in G.get(u, []):
            if c + L < D.get(v, 1e18):
                D[v] = c + L; P[v] = u; heapq.heappush(h, (c + L, v))
    path = [B]
    while path[-1] != A:
        path.append(P[path[-1]])
    path = path[::-1]
    xy = np.array([pos[k] for k in path])
    s = np.r_[0, np.cumsum(np.hypot(*np.diff(xy, axis=0).T))]
    kinds = []
    for a, b in zip(path, path[1:]):
        t = seg[(a, b)]["tags"]
        kinds.append(2 if t.get("tunnel") else 1 if t.get("bridge") else 0)
    kinds = np.array(kinds)
    i = int(np.hypot(*(xy - REALIGNED[0]).T).argmin())
    j = int(np.hypot(*(xy - REALIGNED[-1]).T).argmin())
    xy = np.r_[xy[:i], REALIGNED, xy[j + 1:]]
    kinds = np.r_[kinds[:i], np.zeros(len(REALIGNED), int), kinds[j + 1:]]
    s = np.r_[0, np.cumsum(np.hypot(*np.diff(xy, axis=0).T))]
    return xy, s, kinds, T


def gauss(v, sigma):
    from scipy.ndimage import gaussian_filter1d
    return gaussian_filter1d(np.asarray(v, np.float64), sigma, mode="nearest")


def respace(e, n, *others, step=1.0):
    s = np.r_[0, np.cumsum(np.hypot(np.diff(e), np.diff(n)))]
    ss = np.arange(0, s[-1], step)
    return (ss, np.interp(ss, s, e), np.interp(ss, s, n)) + tuple(np.interp(ss, s, o) for o in others)


def right_of(e, n, half=2):
    i = np.arange(len(e))
    a, b = np.clip(i - half, 0, len(e) - 1), np.clip(i + half, 0, len(e) - 1)
    de, dn = e[b] - e[a], n[b] - n[a]
    L = np.maximum(np.hypot(de, dn), 1e-9)
    return dn / L, -de / L


def align(e, n, dtm, structure, reach=3.0, step=0.5):
    """Slides the mapped line sideways onto the road's own shelf in the LiDAR: across a mountain road the
    ground is level only on the carriageway. A shortest path over (station, offset), so the line stays smooth."""
    re_, rn_ = right_of(e, n, 3)
    offs = np.arange(-reach, reach + 1e-6, step)
    lat = np.arange(-2.5, 2.51, 0.5)
    cost = np.zeros((len(e), len(offs)), np.float32)
    for j, o in enumerate(offs):
        h = np.stack([sample(dtm, e + re_ * (o + l), n + rn_ * (o + l)) for l in lat], 1)
        tilt = np.abs((h * lat).sum(1) / (lat ** 2).sum())
        bend = np.abs(h - h.mean(1, keepdims=True) - ((h * lat).sum(1) / (lat ** 2).sum())[:, None] * lat).mean(1)
        cost[:, j] = 6 * tilt + 6 * bend + 0.012 * o * o
    cost[structure > 0] = (0.2 * offs ** 2)[None]
    cost = np.nan_to_num(cost, nan=5.0)
    trans = 3.0 * np.abs(offs[:, None] - offs[None]) / step * 0.5
    acc = cost[0].astype(np.float64); back = np.zeros(cost.shape, np.int16)
    for i in range(1, len(e)):
        t = acc[None] + trans
        back[i] = t.argmin(1)
        acc = t[np.arange(len(offs)), back[i]] + cost[i]
    k = np.empty(len(e), int); k[-1] = acc.argmin()
    for i in range(len(e) - 1, 0, -1):
        k[i - 1] = back[i, k[i]]
    o = gauss(offs[k], 5)
    return e + re_ * o, n + rn_ * o, o


class Photo:
    """The 0.4 m aerial photo tiles along the road, sampled at points."""
    T, MPP, GUT = 320, 0.4, 3.2

    def __init__(self):
        self.tiles = {}

    def tile(self, i, j):
        if (i, j) not in self.tiles:
            from PIL import Image
            T, g = self.T, self.GUT
            f = CACHE / f"ortho_Aerial-2023-RGB_{i * T - g}_{j * T - g}_{(i + 1) * T + g}_{(j + 1) * T + g}_0.4.jpg"
            self.tiles[i, j] = np.asarray(Image.open(f).convert("RGB")) if f.exists() else None
        return self.tiles[i, j]

    def rgb(self, e, n):
        e, n = np.asarray(e, np.float64), np.asarray(n, np.float64)
        out = np.full(e.shape + (3,), np.nan, np.float32)
        ti, tj = np.floor(e / self.T).astype(int), np.floor(n / self.T).astype(int)
        for i, j in set(zip(ti.ravel().tolist(), tj.ravel().tolist())):
            a = self.tile(i, j)
            if a is None:
                continue
            m = (ti == i) & (tj == j)
            fc = np.clip((e[m] - (i * self.T - self.GUT)) / self.MPP - 0.5, 0, a.shape[1] - 1.01)
            fr = np.clip(((j + 1) * self.T + self.GUT - n[m]) / self.MPP - 0.5, 0, a.shape[0] - 1.01)
            c, r = fc.astype(int), fr.astype(int)
            tx, ty = (fc - c)[:, None], (fr - r)[:, None]
            out[m] = ((a[r, c] * (1 - tx) + a[r, c + 1] * tx) * (1 - ty)
                      + (a[r + 1, c] * (1 - tx) + a[r + 1, c + 1] * tx) * ty)
        return out


def track(cost, bend=1.2, maxstep=2):
    """Cheapest path through cost[station, state], moving at most `maxstep` states a station."""
    S = cost.shape[1]
    acc = cost[0].astype(np.float64)
    back = np.zeros(cost.shape, np.int8)
    moves = np.arange(-maxstep, maxstep + 1)
    for i in range(1, len(cost)):
        best = np.full(S, np.inf); arg = np.zeros(S, np.int8)
        for m in moves:
            t = np.full(S, np.inf)
            lo, hi = max(0, -m), min(S, S - m)
            t[lo:hi] = acc[lo + m:hi + m] + bend * abs(m)
            b = t < best
            best[b] = t[b]; arg[b] = m
        back[i] = arg
        acc = best + cost[i]
    k = np.empty(len(cost), int); k[-1] = int(acc.argmin())
    for i in range(len(cost) - 1, 0, -1):
        k[i - 1] = k[i] + back[i, k[i]]
    return k


def lateral_of(e, n, re_, rn_, oe, on):
    """Metres to the right of each station at which the polyline (oe, on) passes."""
    from scipy.spatial import cKDTree
    _, k = cKDTree(np.c_[oe, on]).query(np.c_[e, n])
    return (oe[k] - e) * re_ + (on[k] - n) * rn_


def road_edges(e, n, photo: Photo, structure, half0, reach, osm):
    """The carriageway's two edges, metres right of the line (left negative), from the aerial photo: the white
    edge line's ridge, and grey road inside against green, stone or shadow outside."""
    re_, rn_ = right_of(e, n, 3)
    ref = gauss(np.clip(lateral_of(e, n, re_, rn_, *osm), -6, 6), 4)
    x = np.arange(-reach - 3, reach + 3.01, 0.4)
    E, N = e[:, None] + re_[:, None] * x, n[:, None] + rn_[:, None] * x
    c = photo.rgb(E, N)
    c = np.where(np.isfinite(c), c, 90.0)
    lum = c.mean(-1)
    exg = (2 * c[..., 1] - c[..., 0] - c[..., 2]) / (lum + 12)
    warm = (c[..., 0] - c[..., 2]) / (lum + 12)
    k = 3       # +-1.2 m
    ridge = lum - 0.5 * (np.roll(lum, k, 1) + np.roll(lum, -k, 1))
    ridge = np.clip(ridge / (0.5 * (np.roll(lum, k, 1) + np.roll(lum, -k, 1)) + 14), -0.2, 0.5)
    ridge, exg, warm = (gauss_ax(v, 4) for v in (ridge, exg, warm))
    veg = np.clip(exg * 3 + np.abs(warm) * 1.0, 0, 1.2)
    csum = np.cumsum(veg, 1)
    band = lambda a, b: (np.take(csum, np.clip(np.arange(len(x)) + b, 0, len(x) - 1), 1)
                         - np.take(csum, np.clip(np.arange(len(x)) + a, 0, len(x) - 1), 1)) / (b - a)
    out = []
    for side in (-1, 1):
        inside = band(-9, -2) if side > 0 else band(2, 9)
        outside = band(2, 7) if side > 0 else band(-7, -2)
        cost = -3.2 * ridge + 1.6 * inside - 0.9 * outside + 0.012 * (x - side * half0[:, None]) ** 2
        # Never far from where OSM has the road: the Rio Solda beside it is as grey as tarmac.
        cost += 0.10 * np.clip(np.abs(x - ref[:, None] - side * half0[:, None]) - 1.8, 0, None) ** 2
        cost[:, np.sign(x) != side] += 0.6
        cost[structure > 0] = 0.3 * (x - side * half0[structure > 0, None]) ** 2
        out.append(x[track(cost)])
    return out[0], out[1]


def gauss_ax(v, sigma):
    from scipy.ndimage import gaussian_filter1d
    return gaussian_filter1d(v, sigma, axis=0, mode="nearest")


def bridged(z, structure, pad=9):
    """Carries the profile straight over bridges and through the gallery, where the LiDAR ground is not the road."""
    from scipy.ndimage import binary_dilation
    bad = binary_dilation(structure > 0, iterations=pad)
    i = np.arange(len(z))
    out = z.copy()
    out[bad] = np.interp(i[bad], i[~bad], z[~bad])
    return out, bad


def solve(dtm: np.ndarray, log=print) -> Route:
    xy, s, kinds, _ = osm_line()
    ss = np.arange(0, s[-1], 1.0)
    e, n = np.interp(ss, s, xy[:, 0]), np.interp(ss, s, xy[:, 1])
    st = kinds[np.clip(np.searchsorted(s, ss, side="right") - 1, 0, len(kinds) - 1)].astype(float)
    e, n = gauss(e, 1.5), gauss(n, 1.5)
    ss, e, n, st = respace(e, n, st)
    osm = (e, n)
    e2, n2, o = align(e, n, dtm, np.round(st))
    log(f"[route] moved onto the road's shelf: median {np.median(np.abs(o)):.2f} m, p95 {np.percentile(np.abs(o), 95):.2f} m")
    e, n = gauss(e2, 2.0), gauss(n2, 2.0)
    ss, e, n, st = respace(e, n, st)
    # Then onto the middle of the carriageway in the photo, three times over: each pass sees the bends squarer.
    photo = Photo()
    w = np.full(len(e), 6.2)
    for reach, sm in ((11, 5), (7, 3.5), (6, 3)):
        L, R = road_edges(e, n, photo, np.round(st), w / 2, reach, osm)
        w2, mid = np.clip(gauss(R - L, sm), 4.8, 13), gauss((L + R) / 2, sm)
        re_, rn_ = right_of(e, n, 3)
        ss, e, n, st, w = respace(gauss(e + re_ * mid, 1.6), gauss(n + rn_ * mid, 1.6), st, w2)
        log(f"[route] photo edges: moved median {np.median(np.abs(mid)):.2f} m, p95 {np.percentile(np.abs(mid), 95):.2f} m; "
            f"width median {np.median(w):.1f} m, p5-p95 {np.percentile(w, 5):.1f}-{np.percentile(w, 95):.1f} m")
    structure = (st > 0.5).astype(int) + (st > 1.5)
    re_, rn_ = right_of(e, n)
    from scipy.ndimage import median_filter
    lat = np.linspace(-1.5, 1.5, 7)
    raw = np.median(np.stack([sample(dtm, e + re_ * l, n + rn_ * l) for l in lat], 1), 1)
    z, bad = bridged(raw, structure)
    # Decks, parapets and walls the LiDAR caught instead of the road: off the running profile by over 0.7 m.
    i = np.arange(len(z))
    for sig, tol in ((45, 2.0), (30, 1.2), (22, 0.7), (22, 0.6)):
        off = np.abs(z - gauss(median_filter(z, 31, mode="nearest"), sig)) > tol
        off = np.convolve(off, np.ones(7), "same") > 0
        z = np.interp(i, i[~off], z[~off])
    z = gauss(z, 14)
    log(f"[route] {bad.sum()} m carried over structures; |road - LiDAR| on the ground: median "
        f"{np.median(np.abs(z - raw)[~bad]):.2f} m, p95 {np.percentile(np.abs(z - raw)[~bad], 95):.2f} m")
    # The pass: the highest point; the climb counted back from it.
    top = int(np.argmax(z))
    a, b = int(top - CLIMB_M - APPROACH_M), int(top + EXIT_M)
    past = slice(b + 1, b + 1 + ONWARD_M)
    for name, more in (("onward", past), ("before", slice(a - BEFORE_M, a))):
        np.savez(CACHE / f"{name}.npz", e=e[more], n=n[more], z=z[more], w=w[more], raw=raw[more])
    cut = slice(a, b + 1)
    e, n, z, structure, w = e[cut], n[cut], z[cut], structure[cut], w[cut]
    re_, rn_ = right_of(e, n)
    s = np.arange(len(e), dtype=float)
    hd = np.unwrap(np.arctan2(re_ * 0 + np.gradient(e), np.gradient(n)))
    curv = gauss(np.gradient(gauss(hd, 1.5)), 1.5)
    r = Route(s, e, n, z, np.gradient(z) * 100, w, re_, rn_, curv, structure, (APPROACH_M, float(top - a)))
    find_hairpins(r, log)
    return r


def find_hairpins(r: Route, log):
    """The 48 numbered bends: where the road turns through more than about 110 degrees within 70 m."""
    turn = np.cumsum(r.curv)
    k = 35
    t = np.zeros(len(turn)); t[k:-k] = turn[2 * k:] - turn[:-2 * k]
    cand = []
    i = 0
    a = np.abs(t)
    while i < len(a):
        if a[i] > math.radians(105):
            j = i
            while j < len(a) and a[j] > math.radians(105) and np.sign(t[j]) == np.sign(t[i]):
                j += 1
            seg = slice(max(i - 10, 0), j + 10)
            w = np.abs(r.curv[seg]) ** 2
            cand.append((float((r.s[seg] * w).sum() / w.sum()), math.degrees(a[i:j].max()), float(np.sign(t[i]))))
            i = j
        else:
            i += 1
    log(f"[route] {len(cand)} bends of a hairpin's turn")
    r.hairpins = cand
