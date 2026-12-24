"""The houses along the Stelvio road (step `buildings` of stelvio_build.py), as South Tyrol builds them.

Outlines come from OSM, heights, ridges and pitches from the province's 2.5 m surface model, the roofs' colours from its aerial
photo. What none of them shows (windows, shutters, balconies, doors) is made up, house by house, from what is usual there.

A house is written in three parts. Its shell is always drawn: walls with their windows flush in them (the shader sets the glass
back into the wall), roof, balcony floors, chimneys. The `coarse` part (shutters and railings as single faces) is drawn from
afar; close by the `fine` part takes its place. The fine part is mostly pieces, which `AlpsHouses` turns into joinery: beams,
rows of balusters, gutters, troughs of geraniums.

Local axes throughout: x east, y up, z south, metres from the house's own middle at its ground.
"""
from __future__ import annotations

import json
import math
import struct

import numpy as np

import stelvio_build as B
import stelvio_route as R

T, OI, OJ, ORIGIN = B.T, B.OI, B.OJ, B.ORIGIN
CELL = 80                                   # the coarse and fine parts come and go by squares of this
FINE_M, TRIM_M, REACH_M, SIGN_M = 150.0, 600.0, 900.0, 90.0    # joinery only this near the road; what else hangs on a house; houses
                                            # at all; and inns with their names on them
UNIT = 0.0025                               # positions, metres

# What a face is (`AlpsHouses.Kind`), and the scanned surface on it (bake_houses.py's order).
(WALL, WINDOW, SILLED, ROOF, SOFFIT, BEAM, SHUTTER, METAL, STONE, MASS, LEAF, PANEL, SNOW, GRAVEL, RAIL, DOOR, LOGS, CLOCK, CLOTH,
 GARAGE, SIGN) = range(21)
PLASTER, STUCCO, RENDER, BOARDS, PLANKS, JOINERY, SLATE, SHINGLE, FLAT, ROMAN = range(10)
# Pieces: a beam, a round bar, a gutter, sawn balusters, turned ones, a trough of flowers, a shutter's leaf.
BOX, BAR, GUTTER, SAWN, TURNED, TROUGH, SLAB = range(7)
SHELL, COARSE, FINE = range(3)

UP = np.array([0., 1., 0.])


def lin(h):
    c = np.array([int(h[k:k + 2], 16) for k in (0, 2, 4)]) / 255
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


# Lime plaster as it stands in the sun: off-white first, then cream, ochre and the odd pastel.
WALLS = [(lin(h), w) for h, w in (("e4dfd3", 6), ("e2dac6", 5), ("dcd1ba", 3), ("d6c6a2", 1.4), ("e3e0da", 4.5), ("d3bd97", .8), ("dcc8b3", 1.),
                                  ("cfc8ba", 1.6), ("ccb58f", .5), ("cbcdc3", .5))]
TIMBER = [lin(h) for h in ("54422f", "644d38", "493a2f", "75593f", "685a4e", "7d6850")]
GREYED = [lin(h) for h in ("7a7067", "6b5f54", "857a6e")]
SHUTTERS = [(lin(h), w) for h, w in (("4a3a2d", 5), ("594939", 4), ("382e27", 2), ("3f4a3c", 2.2), ("4d5545", 1.2), ("6b5c4a", 1.5), ("4c352a", .7), ("8a8378", .6))]
WHITE, ZINC, COPPER, IRON, CLAY = lin("dedbd2"), lin("8b8f91"), lin("4d3c33"), lin("2c2a28"), lin("5e4234")
CONCRETE, GRANITE = lin("a39d92"), lin("8e8981")


def pick(rng, table):
    w = np.array([q[1] for q in table], float)
    return table[rng.choice(len(table), p=w / w.sum())][0]


# ------------------------------------------------------------------ writing

class Model:
    """One house: faces of four corners by class, and pieces."""

    def __init__(self, seed, near):
        self.faces, self.pieces = ([], [], []), []
        self.seed = seed
        self.wanted = (True, near < TRIM_M, near < FINE_M)

    def quad(self, cls, p, uv, kind, layer, rgb, aux=0, w=0, ground=9., shelter=25., seed=None):
        """Corners counter-clockwise from the front; `ground` and `shelter`: metres above the ground and under what keeps the
        rain off, one for all or one a corner. `aux` and `w` are the kind's own (see the shader)."""
        if not self.wanted[cls]:
            return
        self.faces[cls].append((np.asarray(p, float), np.asarray(uv, float), np.broadcast_to(ground, 4), np.broadcast_to(shelter, 4),
                                int(kind), int(layer), self.seed & 127 if seed is None else int(seed) & 127, rgb, int(aux), int(w)))

    def poly(self, cls, p, uv, *a, ground=9., shelter=25., **k):
        """A convex polygon as faces of four corners (the last may be a triangle: two corners alike)."""
        n = len(p)
        g, s = np.broadcast_to(ground, n), np.broadcast_to(shelter, n)
        for q in range(1, n - 1, 2):
            i = [0, q, q + 1, min(q + 2, n - 1)]
            self.quad(cls, [p[j] for j in i], [uv[j] for j in i], *a, ground=g[i], shelter=s[i], **k)

    def flat(self, cls, p, kind, layer, rgb, along=None, uv0=(0., 0.), **k):
        """A face with its uv in metres from its first corner, along its first edge or `along`."""
        p = np.asarray(p, float)
        t = p[1] - p[0] if along is None else np.asarray(along, float)
        t = t / max(np.linalg.norm(t), 1e-9)
        n = np.cross(p[1] - p[0], p[2] - p[0])
        b = np.cross(n / max(np.linalg.norm(n), 1e-9), t)
        self.poly(cls, p, np.c_[(p - p[0]) @ t + uv0[0], (p - p[0]) @ b + uv0[1]], kind, layer, rgb, **k)

    def box(self, cls, c, ax, ay, az, kind, layer, rgb, skip="", **k):
        """Centre and three half axes (right-handed); `skip` leaves out faces: xX yY zZ, the small letter the far side."""
        c, ax, ay, az = (np.asarray(q, float) for q in (c, ax, ay, az))
        for name, w, u, v in (("X", ax, -az, ay), ("x", -ax, az, ay), ("Y", ay, ax, -az), ("y", -ay, ax, az), ("Z", az, ax, ay), ("z", -az, -ax, ay)):
            if name not in skip:
                self.flat(cls, [c + w - u - v, c + w + u - v, c + w + u + v, c + w - u + v], kind, layer, rgb, **k)

    def piece(self, form, a, b, side, w, h, kind, layer, rgb, count=1, step=(0., 0., 0.), aux=0, shade=1., seed=None, ends=True):
        """From a to b, `w` wide along `side` and `h` across it; `count` of them, the last `step` away from the first."""
        a, b, side = (np.asarray(q, float) for q in (a, b, side))
        if not self.wanted[FINE] or np.linalg.norm(b - a) < 0.02:
            return
        self.pieces.append((a, b - a, np.asarray(step, float), side, w, h, int(count), form | (0 if ends else 16), shade, int(kind), int(layer),
                            self.seed & 127 if seed is None else int(seed) & 127, rgb, int(aux)))


FACE = np.dtype([("p", "<i2", (4, 3)), ("uv", "<i2", (4, 2)), ("g", "u1", 4), ("s", "u1", 4), ("k", "<u2"), ("rg", "<u2"), ("ba", "<u2"), ("w", "<u2")])
PIECE = np.dtype([("a", "<i2", 3), ("d", "<i2", 3), ("t", "<i2", 3), ("side", "i1", 3), ("shade", "u1"), ("w", "<u2"), ("h", "<u2"),
                  ("n", "u1"), ("form", "u1"), ("k", "<u2"), ("rg", "<u2"), ("ba", "<u2")])


def pack(m: Model):
    """The two record arrays of a house. A face's corners, and what its uv differs by from plain metres along and up it, are kept
    as steps from corner to corner: nearly all noughts, for rectangles."""
    root = lambda c: np.clip(np.round(np.sqrt(np.clip(c, 0, 1)) * 255), 0, 255).astype(int)
    fs = [f for part in m.faces for f in part]
    q = np.zeros(len(fs), FACE)
    p = np.clip(np.round(np.array([f[0] for f in fs]) / UNIT), -32767, 32767)
    uv = np.array([f[1] for f in fs])
    metres = p * UNIT
    n, o = np.cross(metres[:, 1] - metres[:, 0], metres[:, 2] - metres[:, 0]), np.cross(metres[:, 2] - metres[:, 0], metres[:, 3] - metres[:, 0])
    n = np.where(((o ** 2).sum(1) > (n ** 2).sum(1))[:, None], o, n)
    n = n / np.maximum(np.linalg.norm(n, axis=1), 1e-9)[:, None]
    t = np.where(np.abs(n[:, 1:2]) < 0.97, np.c_[n[:, 2], 0 * n[:, 0], -n[:, 0]], [[1., 0., 0.]])
    t = t / np.maximum(np.linalg.norm(t, axis=1), 1e-9)[:, None]
    b = np.cross(n, t)
    rest = np.round((uv - np.stack([np.einsum("fcx,fx->fc", metres, t), np.einsum("fcx,fx->fc", metres, b)], -1)) / 0.005)
    wrap = lambda v, size: v.astype(np.int64).astype(size)          # (steps may overflow: they come back when they are summed)
    q["p"] = wrap(np.stack([p[:, 0], p[:, 1] - p[:, 0], p[:, 2] - p[:, 1], p[:, 3] - p[:, 0] - p[:, 2] + p[:, 1]], 1), "<i2")
    q["uv"] = wrap(np.stack([rest[:, 0], *(rest[:, k] - rest[:, 0] for k in (1, 2, 3))], 1), "<i2")
    for name, k, add in (("g", 2, 1), ("s", 3, 0)):
        v = np.clip(np.round((np.array([f[k] for f in fs]) + add) * 20), 0, 255)
        q[name] = wrap(np.stack([v[:, 0], v[:, 1] - v[:, 0], v[:, 2] - v[:, 1], v[:, 3] - v[:, 0] - v[:, 2] + v[:, 1]], 1), "u1")
    c = root(np.array([f[7] for f in fs]))
    q["k"] = [f[4] + 32 * f[5] + 512 * f[6] for f in fs]; q["rg"] = c[:, 0] + 256 * c[:, 1]
    q["ba"] = c[:, 2] + 256 * np.array([f[8] for f in fs]); q["w"] = [f[9] for f in fs]
    a = np.zeros(len(m.pieces), PIECE)
    for r, (p, d, t, side, w, h, count, form, shade, kind, layer, seed, rgb, aux) in zip(a, m.pieces):
        r["a"], r["d"], r["t"] = (np.clip(np.round(v / UNIT), -32767, 32767) for v in (p, d, t))
        r["side"] = np.round(side / max(np.linalg.norm(side), 1e-9) * 127); r["shade"] = round(min(max(shade, 0), 1) * 255)
        r["w"], r["h"], r["n"], r["form"] = round(w * 1000), round(h * 1000), min(count, 255), form
        c = root(rgb)
        r["k"] = kind + 32 * layer + 512 * seed; r["rg"] = c[0] + 256 * c[1]; r["ba"] = c[2] + 256 * aux
    return q, a


def planes(a):
    """Records byte plane by byte plane, each the difference from the record before: that packs far better."""
    if not len(a):
        return b""
    b = np.frombuffer(a.tobytes(), "u1").reshape(len(a), -1).T
    return np.diff(b, axis=1, prepend=np.zeros((len(b), 1), "u1")).astype("u1").tobytes()


# ------------------------------------------------------------------ outlines

def inside(ring, p):
    """Which points lie in a ring."""
    x, y = p[:, 0][:, None], p[:, 1][:, None]
    a, b = ring, np.roll(ring, -1, 0)
    up = (a[:, 1] > y) != (b[:, 1] > y)
    with np.errstate(divide="ignore", invalid="ignore"):
        at = a[:, 0] + (y - a[:, 1]) * (b[:, 0] - a[:, 0]) / (b[:, 1] - a[:, 1])
    return (up & (x < at)).sum(1) % 2 == 1


def smallest_rect(ring):
    """Smallest rectangle round a ring: centre, long axis, half length, half width."""
    from scipy.spatial import ConvexHull
    h = ring[ConvexHull(ring).vertices]
    best = None
    for k in range(len(h)):
        t = h[(k + 1) % len(h)] - h[k]
        t = t / np.hypot(*t)
        q = np.array([-t[1], t[0]])
        a, b = h @ t, h @ q
        size = np.ptp(a) * np.ptp(b)
        if best is None or size < best[0]:
            best = (size, t, q, (a.max() + a.min()) / 2, (b.max() + b.min()) / 2, np.ptp(a) / 2, np.ptp(b) / 2)
    _, t, q, ca, cb, la, lb = best
    return Rect(ca * t + cb * q, t, la, lb).long()


class Rect:
    """A wing: centre (east, north), axis, half length along it, half width."""

    def __init__(self, c, t, la, lb):
        self.c, self.t, self.la, self.lb = np.asarray(c, float), np.asarray(t, float), la, lb

    @property
    def q(self):
        return np.array([-self.t[1], self.t[0]])

    def long(self):
        return self if self.la >= self.lb else self.turned()

    def turned(self):
        return Rect(self.c, self.q, self.lb, self.la)

    def ring(self, grow=0.):
        a, b = self.la + grow, self.lb + grow
        return np.array([self.c + self.t * x + self.q * y for x, y in ((-a, -b), (a, -b), (a, b), (-a, b))])

    def at(self, p):
        d = np.asarray(p) - self.c
        return d @ self.t, d @ self.q

    @property
    def area(self):
        return 4 * self.la * self.lb


def wings(ring, area):
    """The outline as rectangles, the largest first; None when it isn't made of any."""
    r = smallest_rect(ring)
    if area / r.area > 0.88 or area < 30:
        return [r]
    e = np.roll(ring, -1, 0) - ring
    l, a = np.hypot(*e.T), np.arctan2(e[:, 1], e[:, 0])
    mean = np.angle((l * np.exp(4j * a)).sum()) / 4
    off = np.abs((a - mean + np.pi / 4) % (np.pi / 2) - np.pi / 4)
    if l[off < math.radians(9)].sum() / l.sum() < 0.82:
        return None
    t = np.array([math.cos(mean), math.sin(mean)]); q = np.array([-t[1], t[0]])
    P = np.c_[ring @ t, ring @ q]

    def lines(v):
        out = []
        for x in np.sort(v):
            if not out or x - out[-1][-1] > 0.7:
                out.append([x])
            else:
                out[-1].append(x)
        return np.array([np.mean(g) for g in out])
    X, Y = lines(P[:, 0]), lines(P[:, 1])
    cx, cy = (X[1:] + X[:-1]) / 2, (Y[1:] + Y[:-1]) / 2
    gx, gy = np.meshgrid(cx, cy, indexing="ij")
    full = inside(P, np.c_[gx.ravel(), gy.ravel()]).reshape(gx.shape)
    size = np.outer(np.diff(X), np.diff(Y))
    left, out = full.copy(), []
    S = lambda m: np.pad(np.cumsum(np.cumsum(m, 0), 1), ((1, 0), (1, 0)))
    hole = S(size * ~full)
    while len(out) < 6:
        new, best = S(size * left), None
        for i0 in range(len(cx)):
            for i1 in range(i0 + 1, len(X)):
                for j0 in range(len(cy)):
                    for j1 in range(j0 + 1, len(Y)):
                        s = lambda m: m[i1, j1] - m[i0, j1] - m[i1, j0] + m[i0, j0]
                        w, h = X[i1] - X[i0], Y[j1] - Y[j0]
                        if min(w, h) < 2.2 or s(hole) > 0.02 * w * h:
                            continue
                        score = s(new) - 0.02 * w * h
                        if best is None or score > best[0]:
                            best = (score, i0, i1, j0, j1)
        if best is None or best[0] < max(7, 0.045 * area):
            break
        _, i0, i1, j0, j1 = best
        left[i0:i1, j0:j1] = False
        c = (X[i0] + X[i1]) / 2 * t + (Y[j0] + Y[j1]) / 2 * q
        out.append(Rect(c, t, (X[i1] - X[i0]) / 2, (Y[j1] - Y[j0]) / 2).long())
    return out or None


# ------------------------------------------------------------------ roofs, as the surface model has them

class Roof:
    """A wing's roof: ridge along `rect.t`; heights over the house's ground. `pitch` the rise a metre."""

    def __init__(self, rect, form, eave, pitch):
        self.rect, self.form, self.eave, self.pitch = rect, form, eave, pitch

    @property
    def ridge(self):
        return self.eave + self.pitch * (2 * self.rect.lb if self.form == "lean" else self.rect.lb if self.form != "flat" else 0)


def fit_roof(rect, dsm, zg):
    """Ridge direction, pitch and height that agree best with the surface model."""
    # (Not its outermost metres, where a cell holds some of the ground too.)
    i = min(0.9 + max(rect.lb - 3, 0) * 0.35, 1.7)
    a, b = np.meshgrid(np.arange(-rect.la + i, rect.la - i + 0.05, 1.0), np.arange(-rect.lb + i, rect.lb - i + 0.05, 1.0))
    a, b = a.ravel(), b.ravel()
    if len(a) < 4:
        return None
    z = R.sample(dsm, *(rect.c[:, None] + rect.t[:, None] * a + rect.q[:, None] * b)) - zg
    if np.median(z) < 1.8:
        return None
    best = None
    for form, r, s in (("gable", rect, b), ("gable", rect.turned(), a), ("hip", rect, None), ("flat", rect, None)):
        if form == "flat":
            c, p = float(np.median(z)), 0.
            miss = np.abs(z - c).mean() + 0.10
        else:
            x = np.abs(s) if s is not None else np.maximum(np.abs(b), np.abs(a) - (rect.la - rect.lb))
            keep = np.ones(len(z), bool)
            for _ in range(3):
                p, c = np.polyfit(-x[keep], z[keep], 1) if np.ptp(x[keep]) > 1 else (0., z.mean())
                d = np.abs(z - (c - p * x))
                keep = d < max(2.2 * np.median(d), 0.35)
                if keep.sum() < 4:
                    break
            miss = d.mean() + (0.13 if form == "hip" else 0.) + (0.10 if s is a and rect.la > 1.25 * rect.lb else 0.)
            if not 0.10 < p < 1.6:
                continue
        if best is None or miss < best[0]:
            best = (miss, form, r, c, p)
    if best is None:
        return None
    _, form, r, c, p = best
    if form == "flat":
        return Roof(rect, "flat", max(c, 2.2), 0.)
    # (The 2.5 m cells round a roof off: it is steeper than it looks, and its ridge a little higher.)
    p = float(np.clip(p * 1.08, 0.26, 0.95))
    return Roof(r, form, max(c + 0.15 - p * r.lb, 2.1), p)


class Paint:
    """A roof's covering and its colour, off the aerial photo."""

    def __init__(self, photo, ring, rng, flat, shed, alt):
        lo, hi = ring.min(0), ring.max(0)
        p = rng.uniform(lo, hi, (300, 2))
        p = p[inside(ring * 0.8 + ring.mean(0) * 0.2, p)]
        c = photo.rgb(p[:, 0], p[:, 1]) / 255 if len(p) > 8 else np.full((1, 3), np.nan)
        c = c[np.isfinite(c).all(1)]
        self.known = len(c) > 8
        if self.known:
            c = np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)
            l = c.mean(1)
            c = np.median(c[l >= np.quantile(l, 0.45)], 0)
            c = c * np.array([1.04, 1.0, 0.94])         # the photo's blue air
        else:
            c = pick(rng, [(lin(h), w) for h, w in (("8a7a6c", 5), ("7a7470", 4), ("9a6a50", 2), ("6e6a68", 3), ("a0988c", 1))])
        warm, l = c[0] / max(c[2], 0.02), float(c.mean())
        u = rng.random()
        if flat:
            self.layer = GRAVEL
        elif warm > 2.4:
            self.layer = ROMAN if u < 0.5 else FLAT
        elif warm > 1.35:
            self.layer = FLAT if u < 0.45 else ROMAN if u < 0.9 else SHINGLE
        elif l > 0.42:
            self.layer = METAL
        else:
            self.layer = SHINGLE if u < (0.5 if shed or alt > 1700 else 0.12) else SLATE if u < 0.62 else FLAT
        # The picture was brightened for print: tiles send back a sixth of the sun, not a third.
        want = float(np.clip(l * 0.55, 0.055, 0.30))
        c = c / max(l, 1e-3)
        c = c.mean() + (c - c.mean()) * 0.85
        self.rgb = np.clip(c * want, 0.02, 0.6)
        self.kind = METAL if self.layer == METAL else GRAVEL if self.layer == GRAVEL else ROOF
        if self.kind != ROOF:
            self.layer = 0


# ------------------------------------------------------------------ what a house is like

class Style:
    """The builder's choices, the same all round one house."""

    def __init__(self, rng, tags, area, alt, age):
        kind = tags.get("building")
        self.rng = rng
        self.hotel = tags.get("tourism") in ("hotel", "guest_house", "apartment") or kind == "hotel" or area > 380
        self.shop = kind == "commercial" or "shop" in tags
        self.shed = (kind in ("garage", "garages", "shed", "farm_auxiliary", "barn", "hut", "roof", "carport", "greenhouse", "cabin") or area < 42)
        self.barn = kind in ("farm_auxiliary", "barn") or (self.shed and area > 90)
        self.modern = kind in ("apartments", "terrace", "commercial", "industrial", "service") or rng.random() < 0.2
        self.pass_, self.church, self.quoins = alt > 2400, False, False
        rustic = alt > 1100
        u = rng.random
        self.layer = [PLASTER, STUCCO, RENDER][rng.choice(3, p=[.5, .3, .2])]
        self.wall = pick(rng, WALLS) * rng.uniform(0.90, 1.0)
        self.timber = (TIMBER[rng.integers(len(TIMBER))] if u() < 0.8 else GREYED[rng.integers(len(GREYED))]) * rng.uniform(0.85, 1.15)
        self.boards = BOARDS if u() < 0.45 else PLANKS
        self.age = age
        self.old = not self.modern and u() < 0.6
        # Timbered upper storeys and gables.
        self.upper = not self.modern and not self.pass_ and u() < (0.42 if rustic else 0.22)
        self.gable = self.upper or (not self.modern and u() < 0.45)
        self.base = None
        v = u()
        if v < (0.30 if rustic else 0.12):
            self.base = (STONE, 0, GRANITE * 1.2, 0)
        elif v < 0.8:
            self.base = (WALL, RENDER, self.wall, 255)   # (the shader stains it)
        # Windows.
        self.W, self.H = (rng.uniform(1.0, 1.25), rng.uniform(1.25, 1.42)) if not self.old else (rng.uniform(0.85, 1.05), rng.uniform(1.15, 1.32))
        if self.modern:
            self.W, self.H = rng.uniform(1.1, 1.5), rng.uniform(1.3, 1.5)
        self.leaves = 2 if self.W > 0.98 or self.old else 1
        self.bars = 0 if self.modern else int(rng.choice(4, p=[.30, .42, .16, .12]))
        self.depth = int(rng.integers(1, 3)) if not self.old else int(rng.integers(2, 4))
        self.frame = int(rng.choice(4, p=[.44, .32, .07, .17])) if not self.modern else int(rng.choice(4, p=[.42, .1, .38, .1]))
        self.surround = 0 if self.modern else int(rng.choice(4, p=[.38, .30, .20, .12]))
        self.trim = {0: self.wall, 1: self.wall * 0.5 + WHITE * 0.55 if self.wall.mean() < .62 else self.wall * np.array([.80, .72, .60]), 2: self.timber * 1.3, 3: GRANITE * 1.25}[self.surround]
        self.arched = self.old and u() < 0.14
        self.quoins = self.old and not self.pass_ and u() < .28
        self.shutters = None if self.modern and u() < .75 or self.pass_ and u() < 0.6 or u() < 0.2 else pick(rng, SHUTTERS) * rng.uniform(.9, 1.15)
        self.louvred = u() < 0.6
        self.pitch = rng.uniform(2.55, 3.15) if not self.hotel else rng.uniform(2.7, 3.3)
        self.flowers = 0. if alt > 1700 or self.modern and u() < .5 else (rng.uniform(.25, .95) if u() < .75 else 0.)
        self.flower = int(rng.integers(4))
        self.balcony = u() < (0.62 if not self.hotel else 0.85) and not self.shed and not self.pass_
        self.rail = int(rng.choice(4, p=[.42, .22, .16, .20])) if not self.modern else int(rng.choice([1, 3]))
        self.railing = self.timber * rng.uniform(.9, 1.35)
        self.metal = [ZINC, COPPER, COPPER, lin("4a4038")][rng.integers(4)]
        self.eaves = rng.uniform(.85, 1.25) if not (self.pass_ or self.modern) else rng.uniform(.35, .75)
        self.verge = self.eaves * rng.uniform(1.0, 1.3)
        self.thick = rng.uniform(.20, .28)
        self.verge_board = self.timber * .9


# ------------------------------------------------------------------ walls

class Face:
    """One wall seen from outside: `u` metres to the right along it, y up. Its top is `top`, or a gable's two slopes."""

    def __init__(self, house, a, n, length, top, gable=None, first=0.):
        self.h = house
        self.n = np.array([n[0], 0., n[1]]); self.t = np.array([n[1], 0., -n[0]])
        self.a, self.L, self.top, self.gable = np.array([a[0], 0., a[1]]), length, top, gable
        self.first = first                          # the lowest the wall is seen (a wing behind stands lower)
        k = np.linspace(0, length, max(3, int(length / 2.5) + 2))
        self.gu, self.gy = k, house.ground(self.a[None] + self.t * k[:, None] + self.n * 0.5)
        # A foot of rough render or stone: right up to the ground floor where the cellar stands free, or a hand over the soil.
        self.plinth = house.plinth if house.cellar else max(self.gy.max(), self.gy.min() + .1) + house.foot
        self.covers = []                            # (u0, u1, y): what keeps the rain off: balconies

    def at(self, u, y, out=0.):
        return self.a + self.t * u + UP * y + self.n * out

    def soil(self, u):
        return np.interp(u, self.gu, self.gy)

    def roof(self, u):
        if self.gable is None:
            return self.top
        mid, pitch, ridge = self.gable
        return ridge - pitch * abs(u - mid)

    def shelter(self, u, y):
        s = self.roof(u) - y
        for u0, u1, c in self.covers:
            if u0 - .1 <= u <= u1 + .1 and y <= c + .02:
                s = min(s, c - y)
        return max(s, 0.)

    def plain(self, u0, u1, y0, y1):
        """The wall between its openings; its corners may have painted stones."""
        a, b = u0, u1
        if self.h.st.quoins and self.L > 2.5:
            if u0 < .01 and u1 > .52:
                self.sheet(0., .5, y0, y1, corner=0.); a = .5
            if u1 > self.L - .01 and u1 - a > .52:
                self.sheet(self.L - .5, self.L, y0, y1, corner=self.L); b = self.L - .5
        self.sheet(a, b, y0, y1)

    def sheet(self, u0, u1, y0, y1, silled=None, corner=None, cls=SHELL):
        """A piece of the wall itself, in whatever it is made of at that height, cut to the roof."""
        cuts = sorted({y0, y1, *(y for y in self.h.bands(self) if y0 + .01 < y < y1 - .01), *(c for _, _, c in self.covers if y0 + .01 < c < y1 - .01)})
        for lo, hi in zip(cuts, cuts[1:]):
            if hi - lo < 0.012 or u1 - u0 < 0.012:
                continue
            kind, layer, rgb, aux = self.h.made_of(self, (lo + hi) / 2)
            # (Each a hair larger than its place: no light shows between it and the next.)
            p = [(u0 - .003, lo - .003), (u1 + .003, lo - .003), (u1 + .003, hi + .003), (u0 - .003, hi + .003)]
            if self.gable:
                mid, k, ridge = self.gable
                p = clip(p, lambda q: ridge - k * (q[0] - mid) - q[1])
                p = clip(p, lambda q: ridge + k * (q[0] - mid) - q[1]) if p else p
            if len(p) < 3:
                continue
            w = 0
            if corner is not None and kind == WALL and layer < BOARDS and aux != 255:
                w = 1 + round((corner + self.h.uv0) / .025)
            if kind == WALL and layer == RENDER and aux == 255:
                w = max(1, round((self.plinth + 12) * 100))  # (its uneven upper edge is the shader's)
            if silled and kind == WALL and layer < BOARDS and aux != 255 and len(p) == 4 and -1.5 < silled < 23:
                # Where the sill over it is, so that the shader can let the rain run off its two ends.
                kind, aux = SILLED, round((silled + 2) * 10)
                w = round(((u0 + u1) / 2 + self.h.uv0) / .025) + 4096 * round((u1 - u0) / .2)
            self.h.m.poly(cls, [self.at(*q) for q in p], [(q[0] + self.h.uv0, q[1]) for q in p], kind, layer, rgb, aux=aux, w=w,
                          ground=[q[1] - self.soil(q[0]) for q in p], shelter=[self.shelter(*q) for q in p])

    def build(self, bays):
        """The wall with its openings. bays: (u, half the column's width, [(y, opening)...]) from left to right."""
        lo = self.h.low if self.first == 0 else self.first
        hi = self.top if self.gable is None else self.gable[2]
        u = 0.
        for c, half, items in bays:
            self.plain(u, c - half, lo, hi)
            y = lo
            for y0, o in sorted(items, key=lambda i: i[0]):
                m = o.margin
                b, e = y0 - m, y0 + o.H + m
                if b - y > .5 and o.kind == WINDOW:
                    s = max(y, b - 1.4)
                    self.sheet(c - half, c + half, y, s)
                    w = o.W / 2 + .07
                    self.sheet(c - half, c - w, s, b); self.sheet(c - w, c + w, s, b, silled=b); self.sheet(c + w, c + half, s, b)
                else:
                    self.sheet(c - half, c + half, y, b)
                w = o.W / 2 + m
                self.sheet(c - half, c - w, b, e); self.sheet(c + w, c + half, b, e)
                o.build(self, c, y0)
                y = e
            self.sheet(c - half, c + half, y, hi)
            u = c + half
        self.plain(u, self.L, lo, hi)


def clip(p, f):
    """A convex polygon's part where f >= 0."""
    out = []
    for a, b in zip(p, p[1:] + p[:1]):
        fa, fb = f(a), f(b)
        if fa >= 0:
            out.append(a)
        if (fa >= 0) != (fb >= 0):
            k = fa / (fa - fb)
            out.append((a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k))
    return out


class Opening:
    """A window, door or garage: one face flush in the wall, which the shader sets back into it."""

    def __init__(self, st, W, H, kind=WINDOW, leaves=None, seed=0, rgb=None, frame=None, arch=False, bars=None, depth=None, surround=None, shutters=None, sill=True, trough=False, margin=None):
        self.st, self.kind, self.seed = st, kind, seed
        self.W, self.H = round(W / .05) * .05, round(H / .05) * .05
        self.leaves = leaves or st.leaves
        self.surround = st.surround if surround is None else surround
        self.margin = margin if margin is not None else (.02 if self.surround == 0 else .13 if self.surround == 1 else .10)
        self.rgb = st.trim if rgb is None else rgb
        self.frame = st.frame if frame is None else frame
        self.arch, self.bars, self.depth = arch, st.bars if bars is None else bars, st.depth if depth is None else depth
        self.shutters, self.sill, self.trough = shutters, sill, trough

    def build(self, face, c, y):
        m, W, H, k = face.h.m, self.W, self.H, self.margin
        p = [(-W / 2 - k, -k), (W / 2 + k, -k), (W / 2 + k, H + k), (-W / 2 - k, H + k)]
        w = round(W / .05) + 64 * round(H / .05) + 4096 * self.depth + 16384 * self.bars
        aux = self.surround + 4 * self.arch + 8 * self.frame + 32 * (self.leaves - 1) + 128 * (face.h.layer_at(face, y + H / 2) >= BOARDS)
        m.quad(SHELL, [face.at(c + q[0], y + q[1]) for q in p], p, self.kind, self.st.layer, self.rgb, aux=aux, w=w, seed=self.seed,
               ground=[y + q[1] - face.soil(c + q[0]) for q in p], shelter=[face.shelter(c + q[0], y + q[1]) for q in p])
        if self.kind != WINDOW:
            return
        st = self.st
        at = lambda u, v, out: face.at(c + u, y + v, out)
        if self.sill:
            wood = self.surround == 2 or face.h.layer_at(face, y) >= BOARDS
            m.piece(BOX, at(-W / 2 - k - .03, -k - .03, .035), at(W / 2 + k + .03, -k - .03, .035), UP, .05, .16, BEAM if wood else MASS, JOINERY if wood else 0,
                    st.trim if wood else GRANITE * 1.3)
        if self.surround in (2, 3):         # a casing that stands off the wall
            kind, layer = (BEAM, JOINERY) if self.surround == 2 else (MASS, 0)
            t = .03 if self.surround == 2 else .025
            for s in (-1, 1):
                m.piece(BOX, at(s * (W / 2 + k / 2), -k, t / 2), at(s * (W / 2 + k / 2), H + k, t / 2), face.t, k, t, kind, layer, st.trim)
            m.piece(BOX, at(-W / 2 - k - .02, H + k / 2 + .01, t / 2 + .005), at(W / 2 + k + .02, H + k / 2 + .01, t / 2 + .005), UP, k + .02, t + .01, kind, layer, st.trim)
        if self.shutters is not None:
            leaf = W / 2 - .01
            for s in (-1, 1):
                shut = self.shutters == "closed" or self.shutters == ("left" if s < 0 else "right")
                u0 = (-leaf if s < 0 else 0.) if shut else (s * (W / 2 + k + .015) - (leaf if s < 0 else 0))
                shutter(face, c + u0, y - .02, leaf, H + .04, .045 if not shut else .01, st, seed=self.seed)
        if self.trough:
            m.piece(TROUGH, at(-W / 2 - .02, .02 - k, .17), at(W / 2 + .02, .02 - k, .17), face.n, .19, .17, LEAF, 0, CLAY, aux=st.flower, seed=self.seed)
            m.quad(COARSE, [at(u, v, .26) for u, v in ((-W / 2, 0), (W / 2, 0), (W / 2 + .05, .36), (-W / 2 - .05, .36))], [(0, 0), (W, 0), (W, .36), (0, .36)],
                   LEAF, 1, np.array([.05, .09, .03]), aux=st.flower, seed=self.seed)


def shutter(face, u, y, w, h, out, st, seed=0):
    """A leaf hung on its hinges: a slab whose boards or louvres the shader cuts."""
    m = face.h.m
    pack_ = round(w / .02) + 128 * round(h / .02)
    look = (1 if st.louvred else 0) + 4 * (seed % 3)
    uv = [(0, 0), (w, 0), (w, h), (0, h)]
    kw = dict(ground=face.soil(u) * 0 + 2, shelter=face.shelter(u + w / 2, y + h / 2), seed=seed)
    m.quad(COARSE, [face.at(u + a, y + b, out + .012) for a, b in uv], uv, SHUTTER, JOINERY, st.shutters, aux=look, w=pack_, **kw)
    m.piece(SLAB, face.at(u, y, out), face.at(u, y + h, out), face.t, w, .036, SHUTTER, JOINERY, st.shutters, aux=look, seed=seed)


# ------------------------------------------------------------------ the house

class House:
    """One building: works out its wings, then its walls, roofs and all that hangs on them."""

    def __init__(self, seed, ring, tags, area, zg, low, heights, neighbours, clear, near):
        self.rng = np.random.default_rng(seed)
        self.m = Model(seed, near)
        self.ringE, self.tags, self.area = ring, tags, area
        self.o = ring.mean(0)                       # east, north
        self.zg, self.low = zg, low - zg
        self.dtm, self.dsm = heights
        self.others, self.clear, self.detail = neighbours, clear, near < FINE_M
        self.uv0 = float(self.rng.uniform(0, 25))
        # (How worn it is follows from its number, so that the shader knows it even where a face has no room to say.)
        self.st = Style(self.rng, tags, area, zg, int(20 + (seed & 127) * 73 % 128 * 1.84))
        self.wings, self.sign, self.towered = [], None, False

    # Places.
    def local(self, p):
        p = np.asarray(p, float) - self.o
        return np.stack([p[..., 0], -p[..., 1]], -1)

    def world(self, p):
        p = np.asarray(p, float)
        return np.stack([self.o[0] + p[..., 0], self.o[1] - p[..., -1]], -1)

    def ground(self, p):
        w = self.world(p)
        return R.sample(self.dtm, w[..., 0], w[..., 1]) - self.zg

    def blocked(self, p, own=None, others=True):
        """Which points (local) lie in another building or another wing of this one, as high as `y`."""
        w = self.world(np.atleast_2d(p))
        hit = np.zeros(len(w), bool)
        for ring in self.others if others else ():
            hit |= inside(ring, w)
        for roof in self.wings:
            if roof is not own:
                a, b = roof.rect.at(w)
                hit |= (np.abs(a) < roof.rect.la + .02) & (np.abs(b) < roof.rect.lb + .02) & (np.atleast_2d(p)[:, 1] < roof.eave + .3)
        return hit

    # Materials by height.
    def bands(self, face):
        out = [face.plinth]
        if self.st.upper and self.split:
            out.append(self.split)
        if self.st.gable and face.gable:
            out.append(face.top)
        return out

    def made_of(self, face, y):
        st = self.st
        if self.wood:
            return (WALL, st.boards, st.timber, st.age) if y > face.plinth else (STONE, 0, GRANITE * 1.2, 0)
        if y < face.plinth and st.base:
            return st.base
        if st.upper and self.split and y > self.split or st.gable and face.gable and y > face.top:
            return WALL, st.boards, st.timber, st.age
        return WALL, st.layer, st.wall, st.age

    def layer_at(self, face, y):
        k = self.made_of(face, y)
        return k[1] if k[0] == WALL else 0

    def build(self):
        st, rng = self.st, self.rng
        rects = wings(self.ringE, self.area)
        place = self.tags.get("building") in ("church", "chapel") or self.tags.get("amenity") == "place_of_worship"
        flat = self.tags.get("roof:shape") == "flat" or self.tags.get("building") in ("industrial", "roof", "greenhouse")
        top = self.height()
        self.paint = Paint(self.photo, self.ringE, rng, flat, st.shed, self.zg)
        self.wood = st.shed and rng.random() < (.75 if st.barn or self.area < 30 else .45)
        soil = self.ground(self.local(self.ringE))
        self.foot = float(rng.uniform(.25, .6) if not self.wood else rng.uniform(.4, 2.4) if st.barn else .2)
        self.plinth, self.cellar = float(max(soil.max(), 0)) + self.foot, 1.2 < np.ptp(soil) < 4.5 and rng.random() < .25
        self.split = None
        if self.tags.get("man_made") == "tower":
            return tower(self, smallest_rect(self.ringE), top)
        if place:
            return church(self, rects[0] if rects else smallest_rect(self.ringE), top)
        if rects is None:
            return self.outline(top)
        self.raise_wings(rects, flat, top)
        for k, roof in enumerate(self.wings):
            self.floors(roof)
            self.walls(k, roof)
        for k, roof in enumerate(self.wings):
            self.cover(k, roof)

    def height(self):
        """The roof's height over the ground, off the surface model, the tags or what is usual."""
        c = self.ringE.mean(0)
        p = np.concatenate([self.ringE * a + c * (1 - a) for a in (0., .4, .75)])
        h = float(np.percentile(R.sample(self.dsm, p[:, 0], p[:, 1]), 90)) - self.zg
        lv = self.tags.get("building:levels", "")
        said = float(lv) * 2.9 + 2.2 if lv.replace(".", "").isdigit() else None
        if self.st.pass_:
            # (The hotels on the pass were being rebuilt, or not there yet, when the survey was flown.)
            tall = {"Hotel Passo Stelvio": 16.5, "Hotel Pirovano Quarto": 14.5, "Hotel Genziana": 11.}.get(self.tags.get("name"))
            return tall or said or max(h if h < 16 else 0, 12.5 if self.area > 450 else 7. if self.area > 100 else 3.6)
        if not 1.8 < h < 34:
            h = said or (3.2 if self.area < 45 else 7.)
        # (A small one as tall as a tower has a tree or the house next door in its cells.)
        return min(h, 1.1 * math.sqrt(self.area) + 1.4) if self.area < 45 and self.tags.get("man_made") != "tower" else h

    def raise_wings(self, rects, flat, top):
        """A roof on each rectangle; the lesser wings run into the first."""
        st = self.st
        for k, r in enumerate(rects):
            fit = None if st.pass_ else fit_roof(r, self.dsm, self.zg)
            if fit is None:
                p = 0. if flat else self.rng.uniform(.38, .52)
                fit = Roof(r, "flat" if flat else "gable", max(top - p * r.lb, 2.3 if st.shed else 2.8), p)
            if flat:
                fit = Roof(r, "flat", fit.ridge, 0.)
            elif fit.form == "flat" and k == 0 and not (st.shed or st.shop) and r.lb < 9 and self.rng.random() < .85:
                # (A low roof looks flat at 2.5 m a cell, and a flat one hardly stands the snow here.)
                fit = Roof(r, "gable" if self.rng.random() < .7 else "hip", max(fit.eave - .2 * r.lb, 2.6), .36)
            if k == 0:
                first = fit
                if fit.form != "flat":
                    fit.pitch = min(fit.pitch, (fit.ridge - 2.3) / fit.rect.lb)
                    fit.eave = max(fit.eave, 2.3)
            elif first.form != "flat" and fit.form != "flat":
                # One roofer, one pitch; ridges and eaves that nearly agree do agree.
                ridge = fit.ridge
                fit = Roof(fit.rect, "gable", ridge - first.pitch * fit.rect.lb, first.pitch)
                if abs(fit.eave - first.eave) < 1.3:
                    fit.eave = first.eave
                fit.eave = max(fit.eave, 2.2)
                if r.area < 45 and fit.ridge < first.eave + 1:
                    self.lean(fit, first)
            fit.first = first
            self.wings.append(fit)
        # Runs a gabled wing on under the roof it meets, as far as the other's ridge.
        for k, w in enumerate(self.wings[1:], 1):
            for s in (-1, 1):
                end = w.rect.c + w.rect.t * s * (w.rect.la + .6)
                for v in self.wings[:k]:
                    a, b = v.rect.at(end)
                    if abs(a) < v.rect.la and abs(b) < v.rect.lb and w.form == "gable" and v.form != "flat" and abs(w.rect.t @ v.rect.t) < .5:
                        more = abs(b) + .6
                        w.rect = Rect(w.rect.c + w.rect.t * s * more / 2, w.rect.t, w.rect.la + more / 2, w.rect.lb)
                        break

    def lean(self, fit, first):
        """A small annexe under a single slope that falls away from the house."""
        r = fit.rect
        best = min(((np.abs(first.rect.at(r.c + d * l)[0]) / first.rect.la + np.abs(first.rect.at(r.c + d * l)[1]) / first.rect.lb), i)
                   for i, (d, l) in enumerate(((r.t, r.la), (-r.t, r.la), (r.q, r.lb), (-r.q, r.lb))))[1]
        # Its ridge side is the one against the house: q points up the slope.
        t, la, lb = [(-r.q, r.lb, r.la), (r.q, r.lb, r.la), (r.t, r.la, r.lb), (-r.t, r.la, r.lb)][best]
        fit.rect, fit.form, fit.pitch = Rect(r.c, t, la, lb), "lean", .30
        fit.eave = max(min(fit.ridge, first.eave - .1) - 2 * lb * .30, 2.1)

    def floors(self, roof):
        st = self.st
        tall = 2.72 if not st.hotel else 2.85
        room = roof.eave - .05
        roof.n = max(1, int(round(room / tall)))
        roof.tall = room / roof.n if roof.n > 1 or room > 2.5 else 2.5
        roof.tall = min(max(roof.tall, 2.35), 3.6)
        if self.cellar and roof is self.wings[0]:       # (up to a floor, so that no window stands in both)
            self.plinth = round((self.plinth - self.foot) / roof.tall) * roof.tall - .06
        if roof is self.wings[0] and st.upper and roof.n >= 2:
            self.split = roof.tall * (roof.n - 1) + .02
        elif roof is self.wings[0]:
            st.upper = False

    def walls(self, k, roof):
        """The four walls of a wing, but for what an earlier wing has already."""
        r = roof.rect
        t, q = np.array([r.t[0], -r.t[1]]), np.array([r.q[0], -r.q[1]])
        c = self.local(r.c)
        sides = [(t, r.la, r.lb, True), (-t, r.la, r.lb, True), (q, r.lb, r.la, False), (-q, r.lb, r.la, False)]
        faces, shared = [], []
        for n, d, half, end in sides:
            a = c + n * d - np.array([n[1], -n[0]]) * half
            top, gable, first = roof.eave, None, 0.
            if end and roof.form == "gable":
                gable = (half, roof.pitch, roof.ridge)
            elif roof.form == "lean":
                if not end and n @ q > 0:
                    top = roof.ridge
                elif end:
                    s = 1 if np.array([n[1], -n[0]]) @ q > 0 else -1       # rising to the right, or to the left
                    gable = (2 * half + 0. if s > 0 else 0., roof.pitch, roof.ridge)
            f = Face(self, a, n, 2 * half, top, gable, first)
            f.roofed, f.end = roof, end
            # Along its foot, half a metre out: is anything there already?
            u = np.linspace(.15, 2 * half - .15, max(4, int(half * 2 / .5)))
            out = np.array([f.at(v, .5, .12) for v in u])
            f.shut = self.blocked(out, own=roof)
            f.u = u
            if f.shut.all() and (gable is None or not any(w.eave + .3 < roof.ridge for w in self.wings if w is not roof)):
                if all(w.eave >= top - .4 for w in self.wings if w is not roof):
                    # (The house next door may be the lower one: without this wall one would look in over its roof.)
                    if not self.blocked(out, own=roof, others=False).all():
                        shared.append(f)
                    continue
            faces.append(f)
        self.balconies(roof, faces)
        door = self.front(faces) if k == 0 else None
        for f in faces:
            f.build(self.bays(f, roof, door is f))
        for f in shared:
            f.build([])
        for f in faces:
            f.door = f is door
        if self.sign is not None and k == 0:
            self.name(door or min(faces, key=lambda f: f.shut.mean()), roof)
        if self.detail and k == 0:
            self.round_the_house(faces, door)

    def front(self, faces):
        """The wall with the front door: the one that looks to the road, if any does."""
        best = None
        for f in faces:
            mid = f.at(f.L / 2, 0)
            if f.shut[len(f.shut) // 3:len(f.shut) * 2 // 3 + 1].any() or f.L < 3:
                continue
            out = [float(self.clear(*self.world(mid + f.n * d))[0]) for d in (1., 5.)]
            step = abs(float(f.soil(f.L / 2)))
            score = (out[1] - out[0]) * .25 + step * 2 + (0 if f.end else .4) + self.rng.uniform(0, .5)
            if step < 1.3 and (best is None or score < best[0]):
                best = (score, f)
        return best and best[1]

    def name(self, f, roof):
        """An inn's name in letters on its wall: over the ground floor's windows, or in the gable where a balcony runs there."""
        n, words = self.sign
        H = .52
        W = min(f.L * .8, len(words) * H * .74)
        y = (1 if not f.door or roof.n < 3 else 2) * roof.tall - .28
        if f.door and roof.n < 3 or any(b[2] < y + 1.6 for b in f.balcony) or roof.n < 2:
            y = f.top - .15 if f.gable and f.roof(f.L / 2 - W / 2) - f.top > H + .4 else f.top - H - .35
        c = f.L / 2
        dark = self.layer_at(f, y) < BOARDS
        for cls in (COARSE, FINE):
            self.m.quad(cls, [f.at(c + u * W / 2, y + v * H, .03) for u, v in ((-1, 0), (1, 0), (1, 1), (-1, 1))], [(0, 0), (1, 0), (1, 1), (0, 1)], SIGN, 0,
                        lin("3a2a20") if dark else lin("d8cdb4"), aux=n, shelter=9)

    def free(self, f, u, y, out=.3):
        """Whether nothing stands before a point of a wall."""
        return not self.blocked(np.array([f.at(u - .5, y, out), f.at(u + .5, y, out)]), own=f.roofed).any()

    def bays(self, f, roof, front):
        st, rng, out = self.st, self.rng, []
        L = f.L
        if L < 1.7:
            return out
        n = max(1, int((L - .7) / st.pitch))
        if self.st.shed:
            return self.shed_bays(f, roof, front)
        width = min(L / n, 9)
        low = min(int(math.floor(min(f.gy.min(), 0) / roof.tall)), 0)
        top = roof.n + (1 if f.gable and roof.ridge - roof.eave > 2.3 else 0)
        mid = n // 2 if n % 2 else (n // 2 - int(rng.integers(2)))
        for i in range(n):
            c = L * (i + .5) / n
            odd = rng.random()
            items = []
            for k in range(low, top):
                y = k * roof.tall
                soil = float(f.soil(c))
                W, H, sill, shut, kw = st.W, st.H, .92, "open", {}
                if roof.tall < 2.6:
                    H, sill = min(H, 1.2), .85
                if n == 1 and L < 3.0 or odd < .08:
                    W, H, sill, kw = .6, min(.85, H), 1.25, dict(leaves=1, bars=0)
                    shut = None
                elif odd > .93 and k == 0 and not st.old:
                    continue
                if k < 0:       # the cellar, where the ground falls away
                    H, sill, shut = min(H, .9), 1.1, None
                on = [b for b in f.balcony if b[0] < c < b[1] and abs(b[2] - y) < .3]
                if on:
                    if (i - mid) % 2 == 0 or n < 3:
                        sill, H, shut, kw = .06, 2.1, None if st.modern else shut, dict(bars=3 if st.bars else 0)
                if k == roof.n:     # under the gable
                    if abs(c - L / 2) > (0.6 if n % 2 else width * .8):
                        continue
                    W = min(W, 1.1)
                if st.pass_ and k == 0 and self.area > 200 and not front:
                    W, H, sill, shut = min(width - .7, 1.9), 1.6, .85, None
                if front and k == 0 and i == mid:
                    if self.door(f, c, items):
                        continue
                o = self.window(W, H, shut, k, **kw)
                yy = y + sill
                lim = min(f.roof(c - o.W / 2 - .15), f.roof(c + o.W / 2 + .15)) - .22
                if yy + o.H > lim or yy < soil + .3 or not self.free(f, c, yy + .6):
                    continue
                items.append((yy, o))
            half = min(max([o.W / 2 + o.margin for _, o in items], default=st.W / 2) + .02, width / 2)
            items = [(y, o) for y, o in items if o.W / 2 + o.margin <= half + .03]
            out.append((c, half, items))
        return out

    def window(self, W, H, shut, k, **kw):
        st, rng = self.st, self.rng
        shutters = None
        if st.shutters is not None and shut and W + .3 < st.pitch * .62:
            v = rng.random()
            shutters = "closed" if v < .07 else "left" if v < .09 else "right" if v < .11 else "open"
        leaves = kw.pop("leaves", None) or (3 if W > 1.7 else 2 if W > .98 else st.leaves)
        return Opening(st, W, H, leaves=leaves, seed=int(rng.integers(128)), shutters=shutters, arch=st.arched and H < 1.5,
                       trough=k >= 0 and H < 1.6 and shut is not None and shutters != "closed" and rng.random() < st.flowers * (1. if k > 0 else .6), **kw)

    def door(self, f, c, items):
        """The front door with its steps, frame and roof."""
        st, m, rng = self.st, self.m, self.rng
        soil = float(f.soil(c))
        rise = -soil
        if rise > 1.5 or rise < -.5:
            return False
        n = int(max(rise, 0) / .17 + .6)
        if float(self.clear(*self.world(f.at(c, 0, .55 + .29 * n)))[0]) < .3:
            return False                            # (its steps would stand in the road)
        base = max(0., soil + .04)
        wide = st.hotel and f.L > 9
        W, H = (1.8, 2.25) if wide else (1.05, 2.15)
        rgb = pick(rng, SHUTTERS) * 1.3 if rng.random() < .75 else WHITE * .9
        o = Opening(st, W, H, kind=DOOR, leaves=2 if wide else 1, seed=int(rng.integers(128)), rgb=rgb, bars=int(rng.integers(4)), depth=2, surround=0 if st.modern else 3, sill=False, margin=.12)
        items.append((base + .02 + o.margin, o))
        for i in range(n):
            d = .55 + .29 * (n - i)
            y1 = base - .17 * i
            m.box(FINE, f.at(c, y1 - .4, d / 2), f.t * (W / 2 + .35), UP * .4, f.n * (d / 2), MASS, 0, GRANITE * 1.35, skip="yz", ground=.4)
        if n > 2:
            for s in (-1, 1):
                a, b = f.at(c + s * (W / 2 + .3), base + .95, .1), f.at(c + s * (W / 2 + .3), base + .95 - .17 * n, .55 + .29 * n)
                m.piece(BAR, a, b, f.t, .022, .022, METAL, 0, IRON)
                for p in (a, b):
                    m.piece(BAR, p - UP * .95, p, f.t, .018, .018, METAL, 0, IRON)
        # A little roof on two struts.
        if not any(b[0] < c < b[1] for b in f.balcony) and roof_free(f, base + 2.5) and rng.random() < .75:
            w, d, yy = W / 2 + .45, 1.05, base + H + .75
            a = [f.at(c - w, yy - .38, d), f.at(c + w, yy - .38, d), f.at(c + w, yy, 0), f.at(c - w, yy, 0)]
            m.flat(SHELL, a, self.paint.kind, self.paint.layer, self.paint.rgb, shelter=9)
            under = [p - UP * .1 for p in a[::-1]]
            m.flat(SHELL, under, SOFFIT, JOINERY, st.timber, shelter=1.)
            for i, j in ((0, 1), (1, 2), (3, 0)):
                m.flat(SHELL, [a[i] - UP * .1, a[j] - UP * .1, a[j], a[i]], BEAM, JOINERY, st.timber)
            for s in (-1, 1):
                m.piece(BOX, f.at(c + s * (w - .12), yy - .95, .04), f.at(c + s * (w - .12), yy - .42, d - .18), f.t, .09, .10, BEAM, JOINERY, st.timber)
        m.piece(BOX, f.at(c + W / 2 + .32, base + 1.75, .08), f.at(c + W / 2 + .32, base + 1.98, .08), f.t, .12, .12, PANEL, 0, np.array([.75, .72, .62]), aux=2)
        return True

    def shed_bays(self, f, roof, front):
        st, rng, L = self.st, self.rng, f.L
        out = []
        kind = self.tags.get("building")
        if front and L > 2.6:
            W, H = (min(2.5, L - .5), min(2.2, roof.eave - .35)) if kind != "hut" and self.area > 14 else (.95, min(1.95, roof.eave - .3))
            soil = float(f.soil(L / 2))
            if H > 1.6 and roof.eave - soil > H + .2:
                n = max(1, int(L / 3.0)) if kind == "garages" or L > 8 and not st.barn else 1
                for i in range(n):
                    c = L * (i + .5) / n
                    o = Opening(st, W, H, kind=GARAGE, seed=int(rng.integers(128)), rgb=(st.timber * 1.2 if self.wood or rng.random() < .5 else WHITE * rng.uniform(.5, .95)), bars=int(rng.integers(3)), depth=1,
                                surround=0, sill=False, margin=.02)
                    out.append((c, W / 2 + .04, [(max(soil, 0) + .06, o)]))
                return out
        if st.barn and L > 5 and not self.wood:         # stalls below: small windows, a door or a cart's way in among them
            n = int(L / 3.1)
            for i in range(n):
                c, v = L * (i + .5) / n, rng.random()
                soil = float(f.soil(c))
                if abs(soil) > .6 or v > .85 or not self.free(f, c, 1.5):
                    continue
                kind, W, H, y = (WINDOW, .85, .65, 1.35) if v < .55 else (DOOR, 1.0, 2.0, max(soil, 0) + .08) if v < .72 else (GARAGE, 2.3, 2.25, max(soil, 0) + .06)
                if y + H > min(roof.eave, self.split or 99) - .2:
                    continue
                o = Opening(st, W, H, kind=kind, leaves=1, bars=0 if kind != WINDOW else 1, seed=int(rng.integers(128)), depth=2, surround=0, rgb=st.wall if kind == WINDOW else st.timber * 1.2, sill=kind == WINDOW, margin=.02)
                out.append((c, W / 2 + .05, [(y, o)]))
            return out
        if L > 3 and rng.random() < .7:
            o = Opening(st, .8, .7, leaves=1, bars=0, seed=int(rng.integers(128)), depth=0 if self.wood else 1, surround=2 if self.wood else 0)
            y = min(1.45, roof.eave - 1.05)
            if y > f.soil(L / 2) + .5 and self.free(f, L / 2, y):
                out.append((L / 2, .55, [(y, o)]))
        return out

    # Balconies.
    def balconies(self, roof, faces):
        st, rng = self.st, self.rng
        for f in faces:
            f.balcony = []
        if not st.balcony or roof.n < 2 or roof.form in ("flat", "lean") and not st.modern:
            return
        order = sorted(faces, key=lambda f: -(f.n @ TO_SUN + (.5 if f.end else 0) + rng.uniform(0, .4)))
        for f in order[:1 + (rng.random() < (.35 if not st.hotel else .8))]:
            if f.L < 4.4 or f.shut.mean() > .3:
                continue
            free = np.array([self.free(f, u, 3.2, 1.3) for u in f.u])
            if free.mean() < .6:
                continue
            u0, u1 = f.u[free][0], f.u[free][-1]
            if not free[(f.u >= u0) & (f.u <= u1)].all():
                continue
            u0, u1 = max(u0, .35), min(u1, f.L - .35)
            if not st.hotel and rng.random() < .35 and f.L > 8:
                w = f.L * rng.uniform(.45, .7)
                u0, u1 = max(u0, f.L / 2 - w / 2), min(u1, f.L / 2 + w / 2)
            d = rng.uniform(1.0, 1.35)
            c = [float(self.clear(*self.world(f.at(u, 0, d)))[0]) for u in np.linspace(u0, u1, 5)]
            for q in range(1, roof.n + (1 if f.gable and roof.ridge - roof.eave > 2.4 and rng.random() < .7 else 0)):
                y = q * roof.tall
                a, b = u0, u1
                if q == roof.n:
                    w = (roof.ridge - y - 2.3) / roof.pitch
                    if w < 1.2:
                        continue
                    a, b = max(a, f.L / 2 - w - .4), min(b, f.L / 2 + w + .4)
                if min(c) < .6 and y < 4.4 or y < float(f.soil((a + b) / 2)) + 2.2 or f.roof(a) < y + 1.1:
                    continue
                f.balcony.append((a, b, y))
                f.covers.append((a, b, y - .2))
                self.hang(f, a, b, y, d, roof)

    def hang(self, f, a, b, y, d, roof):
        """One balcony: floor, joists, railing, flowers."""
        st, m, rng = self.st, self.m, self.rng
        mid, half = (a + b) / 2, (b - a) / 2
        stone = st.modern
        kind, layer, rgb = (MASS, 0, CONCRETE) if stone else (BEAM, JOINERY, st.timber)
        sh = max(f.roof(mid) - y, 0)
        m.box(SHELL, f.at(mid, y - .10, d / 2), f.t * half, UP * (.10 if stone else .05), f.n * (d / 2), kind, layer, rgb, skip="z", shelter=min(sh, 3), ground=6)
        top = y + 1.0
        # Seen from afar the railing is one face a side.
        sides = [((a, d), (b, d)), ((a, 0), (a, d)), ((b, d), (b, 0))]
        for (u0, d0), (u1, d1) in sides:
            L = math.hypot(u1 - u0, d1 - d0)
            p = [f.at(u0, y + .02, d0), f.at(u1, y + .02, d1), f.at(u1, top, d1), f.at(u0, top, d0)]
            m.quad(COARSE, p, [(0, 0), (L, 0), (L, top - y), (0, top - y)], RAIL, JOINERY, st.railing, aux=st.rail, shelter=min(sh, 4))
            if not self.detail:
                continue
            e0, e1 = np.array(f.at(u0, 0, d0)), np.array(f.at(u1, 0, d1))
            t = (e1 - e0) / L
            side = np.cross(UP, t)
            rail = lambda yy, w, h, inset=0.: m.piece(BOX, e0 + UP * yy, e1 + UP * yy, side, w, h, kind_rail, layer_rail, st.railing)
            kind_rail, layer_rail = BEAM, JOINERY
            rail(top, .11, .05); rail(y + .09, .05, .08)
            if st.rail != 3:
                rail(top - .10, .05, .07)
            step = {0: .125, 1: .105, 2: .135, 3: .21}[st.rail]
            if st.rail == 3:            # three or four boards along
                for q in range(4):
                    m.piece(BOX, e0 + UP * (y + .22 + .2 * q), e1 + UP * (y + .22 + .2 * q), UP, .15, .025, BEAM, JOINERY, st.railing, seed=q * 17 + m.seed)
            else:
                n = max(int(L / step), 1)
                g = L / n
                while n > 0:
                    k = min(n, 250)
                    s = e0 + t * (g * (n - k) + g / 2)
                    form, w, h = [(SAWN, step - .022, .024), (BOX, .036, .036), (TURNED if L < 14 else SAWN, .052 if L < 14 else step - .03, .052 if L < 14 else .024)][st.rail]
                    m.piece(form, s + UP * (y + .12), s + UP * (top - .08), t, w, h, BEAM, JOINERY, st.railing, count=k, step=t * g * (k - 1), ends=False)
                    n -= k
        if not self.detail:
            return
        posts = max(2, int(2 * half / 3.4) + 1)
        for u in np.linspace(a + .05, b - .05, posts):
            m.piece(BOX, f.at(u, y - .12, d - .02), f.at(u, top + .02, d - .02), f.t, .10, .10, BEAM, JOINERY, st.railing)
            if not stone:       # the joists that carry it, their heads cut back
                m.piece(BOX, f.at(u, y - .24, 0), f.at(u, y - .24, d - .06), f.t, .13, .18, BEAM, JOINERY, st.timber, shade=.6)
        over = f.roof(a) if f.gable is None else None
        if not stone and over and over - top > .4 and over - y < 3.2 and rng.random() < .6:
            for u in np.linspace(a + .05, b - .05, posts):
                m.piece(BOX, f.at(u, top, d - .02), f.at(u, over - .05 - roof.pitch * d, d - .02), f.t, .10, .10, BEAM, JOINERY, st.timber, shade=.8)
        if st.flowers:
            n = int((b - a - .3) / 1.05)
            for q in range(n):
                if rng.random() < .35 + .65 * st.flowers:
                    c = a + .15 + (q + .5) * (b - a - .3) / n
                    m.piece(TROUGH, f.at(c - .48, top - .13, d + .13), f.at(c + .48, top - .13, d + .13), f.n, .19, .17, LEAF, 0, CLAY, aux=st.flower, seed=int(rng.integers(128)))
                    m.quad(COARSE, [f.at(c + p, v, d + .22) for p, v in ((-.5, top - .16), (.5, top - .16), (.54, top + .24), (-.54, top + .24))], [(0, 0), (1, 0), (1, .4), (0, .4)],
                           LEAF, 1, np.array([.05, .09, .03]), aux=st.flower)

    # Roofs.
    def cover(self, k, roof):
        st, m, rng, r = self.st, self.m, self.rng, roof.rect
        if roof.form == "flat":
            return self.slab(r.ring(), roof.eave) if st.shed or st.shop or r.lb < 5 else self.crown(r.ring(), roof.eave)
        t3, q3 = np.array([r.t[0], 0, -r.t[1]]), np.array([r.q[0], 0, -r.q[1]])
        c = np.array([*self.local(r.c), 0])[[0, 2, 1]]
        th = st.thick if not st.shed else .14
        P = lambda a, b, y: c + t3 * a + q3 * b + UP * y

        def reach(d, want):
            """How far the roof may stand out: not into the house next door, nor over the road."""
            w, best = want, .12
            for x in np.arange(.2, want + .3, .2):
                pts = np.array([d(a, x) for a in np.linspace(-.85, .85, 7)])
                e = self.world(pts)
                hit = np.zeros(len(pts), bool)
                for ring in self.others:
                    hit |= inside(ring, e)
                low = np.asarray(self.clear(e[:, 0], e[:, 1])[0]) < .35
                if hit.any() or low.any() and roof.eave < 4.8:
                    break
                best = x
            return min(best, w)
        eaves, verge = (st.eaves, st.verge) if not st.shed else (.40, .35)
        if k > 0 and roof.rect.area < 40:
            eaves, verge = min(eaves, .5), min(verge, .4)
        e1 = reach(lambda a, x: P(a * r.la, r.lb + x, 0), eaves); e0 = reach(lambda a, x: P(a * r.la, -r.lb - x, 0), eaves)
        g1 = reach(lambda a, x: P(r.la + x, a * r.lb, 0), verge); g0 = reach(lambda a, x: P(-r.la - x, a * r.lb, 0), verge)
        p, H = roof.pitch, roof.ridge
        look = dict(shelter=25.)
        paint = self.paint

        def side(s, over, a0, a1, b_top, y_top):
            """One slope: s the side it falls to; from the eave up to b_top."""
            b0 = r.lb + over
            y0 = roof.eave - over * p
            q = [P(a0, s * b0, y0), P(a1, s * b0, y0), P(a1, s * b_top, y_top), P(a0, s * b_top, y_top)]
            if s < 0:
                q = [q[1], q[0], q[3], q[2]]
            return q
        out = []
        if roof.form == "lean":
            # Up the slope is +q: the eave at -lb.
            q = [P(r.la + g1, -r.lb - e0, roof.eave - e0 * p), P(-r.la - g0, -r.lb - e0, roof.eave - e0 * p), P(-r.la - g0, r.lb + .05, H + .05 * p), P(r.la + g1, r.lb + .05, H + .05 * p)]
            q = q if np.cross(q[1] - q[0], q[2] - q[0])[1] > 0 else [q[1], q[0], q[3], q[2]]
            out.append((q, -1, e0))
        elif roof.form == "hip":
            m_ = max(r.la - r.lb, 0)
            for s, over in ((1, e1), (-1, e0)):
                a0, a1, b0, y0 = -r.la - g0, r.la + g1, s * (r.lb + over), roof.eave - over * p
                q = [P(a0, b0, y0), P(a1, b0, y0), P(m_, 0, H), P(-m_, 0, H)]
                q = q if np.cross(q[1] - q[0], q[2] - q[0])[1] > 0 else [q[1], q[0], q[3], q[2]]
                out.append((q, s, over))
            for s, over in ((1, g1), (-1, g0)):
                y0 = roof.eave - min(over, e0) * p
                q = [P(s * (r.la + over), -r.lb - e0, roof.eave - e0 * p), P(s * (r.la + over), r.lb + e1, roof.eave - e1 * p), P(s * m_, 0, H), P(s * m_, 0, H)]
                q = q if np.cross(q[1] - q[0], q[2] - q[0])[1] > 0 else [q[1], q[0], q[3], q[2]]
                out.append((q, 0, over))
        else:
            for s, over in ((1, e1), (-1, e0)):
                q = side(s, over, -r.la - g0, r.la + g1, 0., H)
                q = q if np.cross(q[1] - q[0], q[2] - q[0])[1] > 0 else [q[1], q[0], q[3], q[2]]
                out.append((q, s, over))
        lift = UP * th
        for q, s, over in out:
            along = q[1] - q[0]
            q = [np.asarray(v) for v in q]
            m.flat(SHELL, [v + lift for v in q], paint.kind, paint.layer, paint.rgb, along=along, uv0=(self.uv0, 0), aux=st.age, seed=int(rng.integers(128)), **look)
            m.flat(SHELL, q[::-1], SOFFIT, PLANKS if not st.shed else BOARDS, st.timber * 1.15, along=np.cross(along, np.cross(q[1] - q[0], q[2] - q[0])), shelter=.4)
            edges = [(0, 1)] + ([(1, 2), (3, 0)] if roof.form != "hip" else []) + ([(2, 3)] if roof.form == "lean" else [])
            for i, j in edges:
                m.flat(SHELL, [q[i] - UP * .02, q[j] - UP * .02, q[j] + lift, q[i] + lift], BEAM, JOINERY, st.verge_board, shelter=2.)
            if st.pass_ or self.zg > 2300:
                self.snow(q, lift)
        if self.detail:
            self.carpentry(roof, P, th, e0, e1, g0, g1)
        self.on_top(k, roof, P, th)

    def snow(self, q, lift):
        """A winter's depth of it on a roof, slumped round over the eave."""
        d = self.rng.uniform(.28, .5)
        n = np.cross(q[1] - q[0], q[2] - q[0]); n = n / np.linalg.norm(n)
        down = (q[0] + q[1] - q[2] - q[3]); down[1] = 0; down = down / max(np.linalg.norm(down), 1e-6)
        a = [q[0] + lift, q[1] + lift]
        # How far out over the eave, and how high, from its underside to its top.
        lines = [[p + down * o + UP * h for p in a] for o, h in ((.0, .02), (.12, .45 * d), (.06, .8 * d), (-.22, d))]
        lines.append([q[3] + lift + UP * d, q[2] + lift + UP * d])
        for (p0, p1), (p2, p3) in zip(lines, lines[1:]):
            self.m.flat(SHELL, [p0, p1, p3, p2], SNOW, 0, np.array([.80, .84, .89]))
        for i, j in ((0, 3), (1, 2)):
            e = [lines[k][i] for k in range(4)] + [lines[4][0 if i == 0 else 1]]
            foot = q[j] + lift
            self.m.flat(SHELL, [foot, *e[::-1]] if i == 0 else [*e, foot], SNOW, 0, np.array([.80, .84, .89]))

    def carpentry(self, roof, P, th, e0, e1, g0, g1):
        """Rafters, purlins, gutters and pipes, ridge tiles, snow guards: what one sees standing under the eaves."""
        st, m, rng, r, p = self.st, self.m, self.rng, roof.rect, roof.pitch
        if roof.form in ("gable", "hip"):
            for s, over in ((1, e1), (-1, e0)):
                if over < .3:
                    continue
                n = max(2, int(2 * r.la / .86) + 1)
                a0, a1 = -r.la + .06, r.la - .06
                y = lambda b: roof.eave - (b - r.lb) * p - .075
                b1 = r.lb + over - .10
                m.piece(BOX, P(a0, s * (r.lb - .12), y(r.lb - .12)), P(a0, s * b1, y(b1)), P(1, 0, 0) - P(0, 0, 0), .10, .14, BEAM, JOINERY, st.timber * 1.1,
                        count=n, step=P(a1, 0, 0) - P(a0, 0, 0), shade=.55)
        if roof.form == "gable":
            for s, over in ((1, g1), (-1, g0)):
                if over < .3:
                    continue
                at = [0, 1, -1] + ([.5, -.5] if r.lb > 3.6 else [])
                for q in at:
                    b = q * (r.lb - .1)
                    y = roof.ridge - abs(b) * p - .20 - (.05 if q == 0 else 0)
                    m.piece(BOX, P(s * (r.la - .1), b, y), P(s * (r.la + over - .12), b, y), P(0, 1, 0) - P(0, 0, 0), .15, .20, BEAM, JOINERY, st.timber * 1.1, shade=.6)
                # The verge board, a hand deeper than the roof is thick.
                for b in (1, -1):
                    over_e = e1 if b > 0 else e0
                    lo = P(s * (r.la + over + .015), b * (r.lb + over_e + .02), roof.eave - over_e * p - .02 + th / 2 - .04)
                    hi = P(s * (r.la + over + .015), 0, roof.ridge + th / 2 - .02)
                    m.piece(BOX, lo, hi, np.cross(hi - lo, P(1, 0, 0) - P(0, 0, 0)), th + .10, .03, BEAM, JOINERY, st.verge_board)
            m.piece(BAR, P(-r.la - g0, 0, roof.ridge + th), P(r.la + g1, 0, roof.ridge + th), P(0, 1, 0) - P(0, 0, 0), .11, .11, self.paint.kind, self.paint.layer, self.paint.rgb * .9)
        if st.shed and self.area < 60:
            return
        lowest = lambda a, b: float(self.ground(P(a, b, 0)))
        for s, over in ((1, e1), (-1, e0)) if roof.form != "lean" else ((-1, e0),):
            y = roof.eave - over * p + th * .62
            b = s * (r.lb + over + .075)
            m.piece(GUTTER, P(-r.la - g0 + .05, b, y), P(r.la + g1 - .05, b, y), P(0, s, 0) - P(0, 0, 0), .075, .075, METAL, 0, st.metal)
            for a in (-1, 1):
                if a < 0 and r.la < 5 or rng.random() < .15:
                    continue
                u, w = a * (r.la - .16), s * (r.lb + .07)
                if self.blocked(P(u, w + s * .2, 1.), own=roof).any():
                    continue
                y1 = roof.eave - .45
                foot = min(lowest(u, w), y1 - 1)
                for q0, q1 in ((P(u, b, y - .06), P(u, b, y - .16)), (P(u, b, y - .16), P(u, w, y1)), (P(u, w, y1), P(u, w, foot - .1))):
                    m.piece(BAR, q0, q1, P(1, 0, 0) - P(0, 0, 0), .043, .043, METAL, 0, st.metal, ends=False)
            if self.zg > 1100 or rng.random() < .4:         # snow guards
                bb, aa = s * (r.lb - .35), r.la - (.1 if roof.form != "hip" else .55)
                yy = roof.eave + .35 * p + th
                for q in (.10, .19):
                    m.piece(BAR, P(-aa, bb, yy + q), P(aa, bb, yy + q), P(0, 1, 0) - P(0, 0, 0), .014, .014, METAL, 0, IRON * 2, ends=False)
                n = max(2, int(2 * r.la / 1.1))
                m.piece(BOX, P(.1 - aa, bb, yy - .03), P(.1 - aa, bb, yy + .22), P(0, 1, 0) - P(0, 0, 0), .03, .012, METAL, 0, IRON * 2, count=n, step=P(aa - .1, 0, 0) - P(.1 - aa, 0, 0), ends=False)

    def on_top(self, k, roof, P, th):
        """Chimneys, dormers, skylights, panels."""
        st, m, rng, r, p = self.st, self.m, self.rng, roof.rect, roof.pitch
        if st.shed or roof.form == "lean" or st.church:
            return
        X, Z = P(1, 0, 0) - P(0, 0, 0), P(0, 1, 0) - P(0, 0, 0)
        if np.cross(X, UP) @ Z < 0:
            X = -X
        # (Of a hipped roof only the part between its ends.)
        flat_a = r.la * .75 if roof.form != "hip" else max(r.la - r.lb * .8, .3)
        for q in range(1 + (r.la > 7) + (r.la > 14) if k == 0 else int(rng.random() < .3)):
            a, b = rng.uniform(-flat_a, flat_a), rng.choice([-1, 1]) * r.lb * rng.uniform(.12, .4)
            roofy = roof.ridge - abs(b) * p + th
            w, d = (rng.uniform(.26, .34), rng.uniform(.26, .5))
            y1 = min(roof.ridge + th + rng.uniform(.35, .8), roofy + rng.uniform(1.5, 2.1))
            rgb = st.wall * .95 if rng.random() < .75 else lin("8a5a45")
            m.box(SHELL, P(a, b, (roofy - .5 + y1) / 2), X * w, UP * ((y1 - roofy + .5) / 2), Z * d, WALL, st.layer, rgb, skip="yY", aux=min(st.age + 60, 255), shelter=3)
            m.box(SHELL, P(a, b, y1 + .02), X * (w + .07), UP * .05, Z * (d + .07), MASS, 0, CONCRETE * .9)
            if self.detail:
                m.box(FINE, P(a, b, roofy + .06), X * (w + .03), UP * (.14 + p * d), Z * (d + .03), METAL, 0, st.metal, skip="yY")
                for i in (-1, 1):
                    for j in (-1, 1):
                        m.piece(BOX, P(a, b, y1 + .06) + X * (w - .05) * i + Z * (d - .05) * j, P(a, b, y1 + .30) + X * (w - .05) * i + Z * (d - .05) * j, X, .10, .10, WALL, st.layer, rgb, ends=False)
                m.box(FINE, P(a, b, y1 + .34), X * (w + .10), UP * .045, Z * (d + .10), MASS, 0, CONCRETE * .8, ground=9)
        if k == 0 and (st.hotel or rng.random() < .25) and roof.ridge - .40 > roof.ridge - r.lb * .74 * p + th + 2.35:
            wide = r.la - .6 if roof.form != "hip" else r.la - r.lb * .75
            n = max(1, int(2 * wide / 5))
            for s in (-1, 1):
                for i in range(n):
                    self.dormer(roof, P, X, Z, th, (i + .5) / n * 2 * wide - wide, s)
            return
        for s in (-1, 1):
            a0, y = rng.uniform(-.65, .65) * flat_a, lambda b: roof.ridge - b * p + th + .06
            v = rng.random()
            if v < .20 and r.lb > 3:                # solar panels, 1.7 x 1 m each
                n, rows = int(rng.integers(3, 7)), int(rng.integers(1, 3))
                w = min(n * 1.02 / 2, r.la * .8)
                b1 = r.lb * rng.uniform(.25, .4)
                b0 = min(b1 + rows * 1.68 / math.hypot(1, p), r.lb - .3)
                a0 = np.clip(a0, min(w - flat_a, 0), max(flat_a - w, 0))
                kind, rgb, aux = PANEL, np.array([.012, .016, .032]), 0
            elif v < .5 and r.lb > 3:
                w, b1 = .39, r.lb * rng.uniform(.4, .55)
                b0 = b1 + 1.1
                kind, rgb, aux = PANEL, np.array([.02, .022, .025]), 1
            else:
                continue
            q = [P(a0 - w, s * b0, y(b0)), P(a0 + w, s * b0, y(b0)), P(a0 + w, s * b1, y(b1)), P(a0 - w, s * b1, y(b1))]
            q = q if np.cross(q[1] - q[0], q[2] - q[0])[1] > 0 else [q[1], q[0], q[3], q[2]]
            m.flat(SHELL, q, kind, 0, rgb, aux=aux)

    def dormer(self, roof, P, X, Z, th, a, s):
        """A little gabled house on the slope, with one window."""
        st, m, r, p = self.st, self.m, roof.rect, roof.pitch
        b0 = r.lb * .74
        w, h = .95, 1.75
        y0 = roof.ridge - b0 * p + th
        t = X * (1 if np.cross(X, UP) @ (Z * s) > 0 else -1)
        n = Z * s
        A = lambda u, y, d: P(a, 0, 0) + n * (b0 + d) + t * u + UP * y
        o = Opening(st, 1.0, 1.15, seed=int(self.rng.integers(128)), surround=0, sill=False)
        k = o.margin
        q = [(-.5 - k, -k), (.5 + k, -k), (.5 + k, 1.15 + k), (-.5 - k, 1.15 + k)]
        aux = 8 * st.frame + 32 + 128
        m.quad(SHELL, [A(u, y0 + .3 + v, 0) for u, v in q], q, WINDOW, st.layer, st.timber, aux=aux, w=20 + 64 * 23 + 4096 * 1 + 16384 * st.bars, shelter=1., seed=o.seed)
        rgb, lay = st.timber, st.boards
        uvq = lambda pts: [(u + 2, v) for u, v in pts]
        for u0, u1, v0, v1 in ((-w, w, -.3, .3 - k), (-w, -.5 - k, .3 - k, h), (.5 + k, w, .3 - k, h), (-.5 - k, .5 + k, 1.45 + k, h)):
            pts = [(u0, v0), (u1, v0), (u1, v1), (u0, v1)]
            m.quad(SHELL, [A(u, y0 + v, 0) for u, v in pts], uvq(pts), WALL, lay, rgb, aux=st.age, shelter=.8)
        pts = [(-w, h), (w, h), (0, h + w * .6)]
        m.poly(SHELL, [A(u, y0 + v, 0) for u, v in pts], uvq(pts), WALL, lay, rgb, aux=st.age, shelter=.4)
        back = (h + .1) / p
        for e in (-1, 1):
            c = [A(e * w, y0 - .3, 0), A(e * w, y0 + h, 0), A(e * w, y0 + h, -back)]
            c = c if np.cross(c[1] - c[0], c[2] - c[0]) @ (t * e) > 0 else c[::-1]
            m.flat(SHELL, c, WALL, lay, rgb, shelter=.8)
            back2 = (h + w * .6 + .1) / p
            q = [A(e * (w + .3), y0 + h - .18, .35), A(e * (w + .3), y0 + h - .18, -back), A(0, y0 + h + w * .6, -back2), A(0, y0 + h + w * .6, .35)]
            q = q if np.cross(q[1] - q[0], q[2] - q[0])[1] > 0 else q[::-1]
            m.flat(SHELL, [v + UP * .10 for v in q], self.paint.kind, self.paint.layer, self.paint.rgb, along=n)
            m.flat(SHELL, q[::-1], SOFFIT, PLANKS, st.timber, shelter=.4)
            f = [A(e * (w + .3), y0 + h - .18, .35), A(0, y0 + h + w * .6, .35)]
            f = [f[0], f[1], f[1] + UP * .12, f[0] + UP * .12]
            f = f if np.cross(f[1] - f[0], f[2] - f[0]) @ n > 0 else f[::-1]
            m.flat(SHELL, f, BEAM, JOINERY, st.verge_board)

    def crown(self, ring, y):
        """A roof that slopes in from every wall of an outline to a flat top."""
        st, m = self.st, self.m
        p, out = outward(self.local(ring))
        d = min(3.6, smallest_rect(ring).lb * .45)
        edge = np.roll(p, -1, 0) - p
        while d > 1 and (((np.roll(p - out * d, -1, 0) - (p - out * d)) * edge).sum(1) < 0).any():
            d -= .3                                 # (no further in than its shortest wall allows)
        k, th, over, snow = .55, .24, .45, self.zg > 2300
        at = lambda v, h: np.array([v[0], h, v[1]])
        lift, white = (.42 if snow else 0.), np.array([.80, .84, .89])
        rows = [(p + out * over, y - over * k), (p - out * d, y + d * k)]
        for i in range(len(p)):
            j = (i + 1) % len(p)
            if np.hypot(*edge[i]) < .05:
                continue
            q = [at(rows[0][0][i], rows[0][1]), at(rows[0][0][j], rows[0][1]), at(rows[1][0][j], rows[1][1]), at(rows[1][0][i], rows[1][1])]
            up = UP * (th + lift)
            m.flat(SHELL, [v + up for v in q], SNOW if snow else self.paint.kind, 0 if snow else self.paint.layer, white if snow else self.paint.rgb, uv0=(i * 3.1, 0), aux=st.age)
            m.flat(SHELL, q[::-1], SOFFIT, PLANKS, st.timber, shelter=.4)
            m.flat(SHELL, [q[0], q[1], q[1] + UP * th, q[0] + UP * th], BEAM, JOINERY, st.verge_board, shelter=2)
            if snow:
                m.flat(SHELL, [q[0] + UP * th, q[1] + UP * th, q[1] + up, q[0] + up], SNOW, 0, white)
        for tri in ears(rows[1][0]):
            v = [at(rows[1][0][i], rows[1][1] + th + lift) for i in tri]
            v = v if np.cross(v[1] - v[0], v[2] - v[0])[1] > 0 else v[::-1]
            m.flat(SHELL, v, SNOW if snow else METAL, 0, white if snow else self.paint.rgb * .9, along=(1, 0, 0), aux=1)

    def slab(self, ring, y):
        """A flat roof over an outline: a rim, gravel inside it."""
        st, m = self.st, self.m
        p, out = outward(self.local(ring))
        th, over = .30, (.35 if not self.others else .12)
        c = p.mean(0)
        q = p + out * over
        at = lambda v, h: np.array([v[0], h, v[1]])
        rim = CONCRETE * .9 if not st.shed else st.timber
        snow = self.zg > 2300
        for k in range(len(q)):
            i, j = q[k], q[(k + 1) % len(q)]
            if np.hypot(*(j - i)) < .05:
                continue
            hi = y + th + (.38 if snow else 0)
            m.flat(SHELL, [at(i, y), at(j, y), at(j, y + th), at(i, y + th)], MASS, 0, rim, shelter=9)
            if snow:
                m.flat(SHELL, [at(i, y + th), at(j, y + th), at(j * .985 + c * .015, hi), at(i * .985 + c * .015, hi)], SNOW, 0, np.array([.80, .84, .89]))
        for tri in ears(q):
            v = [q[i] for i in tri]
            top = [at(u, y + th) if not snow else at(u * .985 + c * .015, y + th + .38) for u in v]
            if np.cross(top[1] - top[0], top[2] - top[0])[1] < 0:
                top = top[::-1]
            m.flat(SHELL, top, SNOW if snow else GRAVEL, 0, np.array([.80, .84, .89]) if snow else self.paint.rgb if self.paint.known else CONCRETE, along=(1, 0, 0))
            m.flat(SHELL, [t_ * np.array([1, 0, 1]) + UP * y for t_ in top[::-1]], MASS, 0, CONCRETE, shelter=.3)

    def outline(self, top):
        """A building that is no rectangle nor made of any: its walls as mapped, under a flat or a pointed roof."""
        st, m = self.st, self.m
        p = self.local(self.ringE)
        r = smallest_rect(self.ringE)
        round_ = len(p) >= 6 and r.lb / r.la > .7 and self.area < 260
        eave = max(top - (r.lb * .55 if round_ else .3), 2.4)
        roof = Roof(r, "flat", eave, 0.)
        roof.first = roof
        self.wings = [roof]
        self.floors(roof)
        faces = []
        for k in range(len(p)):
            # (The ring runs counter-clockwise seen from above; its walls are seen from outside, so from the next corner to this.)
            a, b = p[(k + 1) % len(p)], p[k]
            L = float(np.hypot(*(b - a)))
            if L < .1:
                continue
            t = (b - a) / L
            n = np.array([-t[1], t[0]])
            f = Face(self, a, n, L, eave)
            # u runs along (n.z, -n.x): turn the wall round if that is the other way.
            if f.t @ np.array([t[0], 0, t[1]]) < 0:
                f = Face(self, b, n, L, eave)
            if inside(p, (np.array([(a + b) / 2 + n * .2])))[0]:
                f = Face(self, a if f.a[0] == b[0] and f.a[2] == b[1] else b, -n, L, eave)
            f.roofed, f.end = roof, False
            f.u = np.linspace(.15, max(L - .15, .16), max(4, int(L / .5)))
            f.shut = self.blocked(np.array([f.at(v, .5, .12) for v in f.u]), own=roof)
            f.balcony = []
            faces.append(f)
        door = self.front(faces)
        for f in faces:
            f.build(self.bays(f, roof, f is door))
        for f in faces:
            f.door = f is door
        if self.sign is not None:
            self.name(door or max(faces, key=lambda f: f.L), roof)
        if st.shop:
            self.awnings(faces)
        if not round_:
            return self.crown(self.ringE, eave) if not st.shop and not st.shed and r.lb > 3.5 else self.slab(self.ringE, eave)
        c = p.mean(0)
        tip = np.array([c[0], top + .5, c[1]])
        out = [c + (v - c) * (1 + .6 / max(np.hypot(*(v - c)), .1)) for v in p]
        for k in range(len(p)):
            a, b = (np.array([v[0], eave - .2, v[1]]) for v in (out[k], out[(k + 1) % len(p)]))
            q = [a, b, tip] if np.cross(b - a, tip - a)[1] > 0 else [b, a, tip]
            m.flat(SHELL, [v + UP * .2 for v in q], self.paint.kind, self.paint.layer, self.paint.rgb, aux=st.age)
            m.flat(SHELL, q[::-1], SOFFIT, PLANKS, st.timber, shelter=.4)
            m.flat(SHELL, [q[0], q[1], q[1] + UP * .2, q[0] + UP * .2], BEAM, JOINERY, st.verge_board)

    def awnings(self, faces):
        """The souvenir shops' blinds, over the pavement."""
        colours = [lin(h) for h in ("9c2f28", "2f4f78", "b9a26a", "355c43", "a8a399")]
        for f in faces:
            if f.L < 3 or f.shut.any():
                continue
            n = max(1, int(f.L / 3.6))
            for i in range(n):
                if self.rng.random() < .25 or abs(f.soil(f.L * (i + .5) / n)) > .7:
                    continue
                c, w = f.L * (i + .5) / n, f.L / n / 2 - .12
                rgb = colours[self.rng.integers(5)]
                q = [f.at(c - w, 2.25, 1.35), f.at(c + w, 2.25, 1.35), f.at(c + w, 2.85, .03), f.at(c - w, 2.85, .03)]
                self.m.flat(SHELL, q, CLOTH, 0, rgb, shelter=9)
                self.m.flat(SHELL, q[::-1], CLOTH, 0, rgb * .8, shelter=.5)
                self.m.flat(SHELL, [q[0] - UP * .22, q[1] - UP * .22, q[1], q[0]], CLOTH, 0, rgb, aux=1)

    def round_the_house(self, faces, door):
        """What stands against the walls: firewood, a bench, a dish."""
        st, m, rng = self.st, self.m, self.rng
        if st.shed or st.pass_:
            return
        for f in faces:
            if f.shut.any() or f is door and rng.random() < .5 or f.L < 5:
                continue
            v = rng.random()
            u = f.L * rng.uniform(.2, .3) if rng.random() < .5 else f.L * rng.uniform(.7, .8)
            out = float(self.clear(*self.world(f.at(u, 0, 1.2)))[0])
            if out < .8:
                continue
            y = float(f.soil(u))
            if v < .22 and not st.modern and y < .3:            # a winter's firewood, under a board
                w, h = rng.uniform(.9, 1.6), rng.uniform(.9, 1.5)
                m.box(FINE, f.at(u, y + h / 2 - .1, .22), f.t * w, UP * (h / 2 + .1), f.n * .2, LOGS, 0, lin("8d7350"), skip="yz")
                m.box(FINE, f.at(u, y + h + .05, .27), f.t * (w + .1), UP * .02, f.n * .29, BEAM, JOINERY, GREYED[1], skip="z")
            elif v < .42 and y < .4:                            # a bench
                rgb = st.timber * 1.8
                for a, b, o, s, h in ((.45, .45, .30, .36, .04), (.80, .80, .06, .04, .18)):
                    m.piece(BOX, f.at(u - .8, y + a, o), f.at(u + .8, y + b, o), f.n, s, h, BEAM, JOINERY, rgb)
                for s in (-.65, .65):
                    m.piece(BOX, f.at(u + s, y - .1, .30), f.at(u + s, y + .43, .30), f.n, .30, .06, BEAM, JOINERY, rgb)
        f = faces[int(rng.integers(len(faces)))] if faces else None
        if f is not None and f.top > 4 and rng.random() < .3 and not f.shut.any():
            u = f.L - .5 if rng.random() < .5 else .5
            p = f.at(u, f.top - 1.2, .0)
            m.piece(BAR, p, p + f.n * .35, UP, .02, .02, METAL, 0, IRON * 3)
            d = np.array([-.35, .55, .75])              # to the satellites, in the south
            m.piece(BAR, p + f.n * .35, p + f.n * .35 + d / np.linalg.norm(d) * .05, np.cross(d, UP), .38, .38, MASS, 0, np.array([.42, .41, .39]))


def roof_free(f, y):
    return f.roof(f.L / 2) > y + .3


def outward(p):
    """An outline's corners, counter-clockwise from above, and the way each moves when all its walls move out a metre."""
    if np.sum(p[:, 0] * np.roll(p[:, 1], -1) - np.roll(p[:, 0], -1) * p[:, 1]) > 0:
        p = p[::-1]                                 # (z points south)
    e = np.roll(p, -1, 0) - p
    n = np.c_[-e[:, 1], e[:, 0]] / np.maximum(np.hypot(*e.T), 1e-6)[:, None]
    m = n + np.roll(n, 1, 0)
    return p, m / np.maximum((m ** 2).sum(1) / 2, .4)[:, None]


def ears(p):
    """Triangles of a simple polygon."""
    idx = list(range(len(p)))
    area = np.sum(p[:, 0] * np.roll(p[:, 1], -1) - np.roll(p[:, 0], -1) * p[:, 1])
    s = 1 if area > 0 else -1
    X = lambda a, b, c: (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
    out = []
    while len(idx) > 3:
        for k in range(len(idx)):
            i, j, l = idx[k - 1], idx[k], idx[(k + 1) % len(idx)]
            if s * X(p[i], p[j], p[l]) <= 1e-9:
                continue
            if any(all(s * X(p[u], p[v], p[w]) >= 0 for u, v in ((i, j), (j, l), (l, i))) for w in idx if w not in (i, j, l)):
                continue
            out.append((i, j, l)); idx.pop(k)
            break
        else:
            break
    if len(idx) >= 3:
        out += [(idx[0], idx[k], idx[k + 1]) for k in range(1, len(idx) - 1)]
    return out


# ------------------------------------------------------------------ churches

def whitewash(h: House):
    """What churches and their towers are like here: limewashed, stone round the openings, quoins painted on."""
    st = h.st
    st.wall, st.layer, st.base, st.upper, st.gable = lin("e6e1d5"), PLASTER, (WALL, RENDER, lin("e6e1d5"), 255), False, False
    st.shutters, st.balcony, st.flowers, st.surround, st.arched, st.modern = None, False, 0., 3, True, False
    st.trim, st.frame, st.shed, st.church, st.quoins = GRANITE * 1.3, 1, False, True, h.rng.random() < .6
    h.wood, h.foot, h.cellar = False, .4, False


def tower(h: House, r: Rect, top):
    """A bell tower that stands by its church."""
    whitewash(h)
    w = (r.la + r.lb) / 2
    roof = Roof(r, "flat", top, 0.)
    roof.first, roof.n, roof.tall = roof, 1, top
    h.wings = [roof]
    c, t = h.local(r.c), np.array([r.t[0], 0, -r.t[1]])
    belfry(h, np.array([c[0], 0, c[1]]), t, np.cross(t, UP), 0, max(top, 12.), w, h.low, lin("5e554c"), clock=True)


def church(h: House, r: Rect, top):
    """A Tyrolean village church: white walls, a steep shingled roof, narrow arched windows; a tower with a pointed spire, or on a
    chapel a turret astride the ridge."""
    st, rng = h.st, h.rng
    r = r.long()
    small = h.area < 150
    # The door is at the end nearer the road, the choir at the other, in the last of the outline's length.
    out = [float(h.clear(*(r.c + r.t * s * (r.la + 3)))[0]) for s in (1, -1)]
    face_to = 1 if out[0] < out[1] else -1
    choir = r.lb * .62
    r = Rect(r.c + r.t * face_to * choir / 2, r.t, r.la - choir / 2, r.lb)
    whitewash(h)
    h.wood = False
    pitch = 1.15 if not small else 1.0
    eave = max(top - pitch * r.lb, 3.6 if small else 6.) if not small else max(3.4, r.lb * 1.1)
    roof = Roof(r, "gable", eave, pitch)
    roof.first = roof
    roof.n, roof.tall = 1, eave
    h.wings = [roof]
    st.eaves, st.verge, st.thick = .35, .25, .16
    spire = lin("5e554c") if rng.random() < .5 else lin("6b3d31")
    h.paint.kind, h.paint.layer = ROOF, SHINGLE
    if not h.paint.known:
        h.paint.rgb = spire
    t, q = np.array([r.t[0], -r.t[1]]), np.array([r.q[0], -r.q[1]])
    c = h.local(r.c)
    for n, d, half, end in ((t, r.la, r.lb, True), (-t, r.la, r.lb, True), (q, r.lb, r.la, False), (-q, r.lb, r.la, False)):
        a = c + n * d - np.array([n[1], -n[0]]) * half
        f = Face(h, a, n, 2 * half, eave, (half, pitch, roof.ridge) if end else None)
        f.roofed, f.end, f.balcony = roof, end, []
        bays = []
        W, H = (.75, 1.6) if small else (1.05, 3.0)
        y = eave * .38
        if end and (n @ t > 0) == (face_to > 0):
            door = Opening(st, 1.3 if small else 1.8, 2.3 if small else 2.9, kind=DOOR, leaves=2, seed=5, rgb=lin("4a2f1e"), bars=2, depth=3, surround=3, margin=.18, arch=True, sill=False)
            items = [(max(float(f.soil(half)), 0) + .2, door)]
            if roof.ridge - eave > 2:
                rose = Opening(st, .8, .9 if small else 1.5, leaves=1, bars=1, depth=3, arch=True, seed=9)
                items.append((max(eave + .1, 3.4), rose))
            bays = [(half, 1.1 if small else 1.35, items)]
        elif not end:
            k = max(1, int(2 * half / (3.2 if small else 4.2)))
            bays = [(2 * half * (i + .5) / k, W / 2 + .2, [(y, Opening(st, W, H, leaves=1, bars=1, depth=3, arch=True, seed=int(rng.integers(128))))]) for i in range(k)]
        f.build(bays)
    apse(h, c - t * face_to * r.la, -t * face_to, choir, r.lb * .74, eave, pitch, roof)
    h.cover(0, roof)
    x3, z3 = np.array([t[0], 0, t[1]]), np.array([q[0], 0, q[1]])
    if np.cross(x3, UP) @ z3 < 0:
        z3 = -z3
    C = np.array([c[0], 0, c[1]])
    if h.towered:
        pass                                    # (its tower is a building of its own)
    elif small:
        belfry(h, C + x3 * face_to * (r.la - 1.1), x3, z3, roof.ridge - .3, 1.5, .62, roof.ridge - 1., spire, clock=False)
    else:
        w = min(max(r.lb * .5, 1.9), 2.8)
        side = 1 if h.clear(*(r.c + r.q * (r.lb + 3)))[0] > h.clear(*(r.c - r.q * (r.lb + 3)))[0] else -1
        at = C - x3 * face_to * (r.la - w * 1.2) + np.array([q[0], 0, q[1]]) * side * (r.lb + w * .7)
        belfry(h, at, x3, z3, 0, roof.ridge + 6.5, w, h.low, spire, clock=True)


def apse(h, at, n, deep, half, eave, pitch, roof):
    """The choir's three-sided end: `at` the middle of the nave's far wall, `n` the way it looks."""
    m, st = h.m, h.st
    side = np.array([n[1], -n[0]])
    p = [at - side * half, at - side * half * .52 + n * deep, at + side * half * .52 + n * deep, at + side * half]
    tip, e = eave + half * pitch, .3
    for a, b in zip(p, p[1:]):
        L = float(np.hypot(*(b - a)))
        t = (b - a) / L
        q = np.array([-t[1], t[0]]) if np.array([-t[1], t[0]]) @ ((a + b) / 2 - at) > 0 else np.array([t[1], -t[0]])
        f = Face(h, a if np.array([q[1], -q[0]]) @ t > 0 else b, q, L, eave)
        f.roofed, f.end, f.balcony = roof, False, []
        o = Opening(st, .8, min(2.4, eave * .45), leaves=1, bars=1, depth=3, arch=True, seed=int(h.rng.integers(128)))
        f.build([(L / 2, .65, [(eave * .40, o)])] if L > 1.6 else [])
        lo = [np.array([v[0], eave - e * pitch, v[1]]) + np.array([q[0], 0, q[1]]) * e for v in (a, b)]
        top = np.array([at[0], tip, at[1]])
        tri = [lo[0], lo[1], top] if np.cross(lo[1] - lo[0], top - lo[0])[1] > 0 else [lo[1], lo[0], top]
        m.flat(SHELL, [v + UP * st.thick for v in tri], h.paint.kind, h.paint.layer, h.paint.rgb, aux=st.age)
        m.flat(SHELL, tri[::-1], SOFFIT, PLANKS, st.timber, shelter=.4)
        m.flat(SHELL, [tri[0], tri[1], tri[1] + UP * st.thick, tri[0] + UP * st.thick], BEAM, JOINERY, st.verge_board)


def belfry(h, at, X, Z, y, tall, w, low, spire, clock):
    """A square tower: bell openings on all four sides under a pointed roof."""
    m, st = h.m, h.st
    top = y + tall
    for n in (X, -X, Z, -Z):
        f = Face(h, (at + n * w)[[0, 2]] - np.array([n[2], -n[0]]) * w, n[[0, 2]], 2 * w, top)
        f.roofed, f.end, f.balcony = h.wings[0], False, []
        f.first = low
        big = w > 1
        o = Opening(st, min(1.2, w * .9) if big else .55, 2.0 if big else .8, leaves=2 if big else 1, bars=2, depth=3, arch=True, seed=77, sill=big)
        items = [(top - (2.9 if big else 1.05), o)]
        if big:
            items += [(top - 9.5, Opening(st, .4, .9, leaves=1, bars=0, depth=3, arch=True, seed=3, sill=False))] if tall > 12 else []
        f.build([(w, o.W / 2 + .2, items)])
        if clock:
            c = f.at(w, top - 4.1, .03)
            k = min(w * .62, 1.0)
            uv = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
            m.quad(SHELL, [c + f.t * u * k + UP * v * k for u, v in uv], uv, CLOCK, 0, st.wall, shelter=4)
        if big:
            m.piece(BOX, f.at(-.06, top - .06, .06), f.at(2 * w + .06, top - .06, .06), UP, .22, .14, MASS, 0, GRANITE * 1.4)
    e = w + (.22 if w > 1 else .14)
    rows = [(e, top - .02), (e * .55, top + w * 1.0), (.03, top + w * (4.6 if w > 1 else 3.6))]
    for (w0, y0), (w1, y1) in zip(rows, rows[1:]):
        for n in (X, -X, Z, -Z):
            u = np.cross(UP, n)
            p = [at + n * w0 - u * w0 + UP * y0, at + n * w0 + u * w0 + UP * y0, at + n * w1 + u * w1 + UP * y1, at + n * w1 - u * w1 + UP * y1]
            m.flat(SHELL, p, ROOF, SHINGLE, spire, aux=st.age, shelter=25)
    b = [at + X * a + Z * c + UP * (top - .02) for a, c in ((e, e), (e, -e), (-e, -e), (-e, e))]
    b = b if np.cross(b[1] - b[0], b[2] - b[0])[1] < 0 else b[::-1]
    m.flat(SHELL, b, SOFFIT, PLANKS, st.timber, shelter=.2)
    tip = at + UP * rows[-1][1]
    m.piece(BAR, tip - UP * .1, tip + UP * 1.1, X, .035, .035, METAL, 0, IRON)
    m.piece(BOX, tip + UP * .75 - Z * .28, tip + UP * .75 + Z * .28, UP, .05, .05, METAL, 0, IRON)


# The sun's side, for balconies (AlpsWeather.toSun lies south-east).
TO_SUN = np.array([.45, 0., .9])


# ------------------------------------------------------------------ the step

def step_buildings(log):
    """buildings.bin: houses by tile. scenery.json: footprints and heights, for the camera."""
    import stelvio_scenery as S
    clr, heights, photo = B.Clearance(B.route()), (B.lidar(), B.lidar("DigitalElevationModel-2.5m")), R.Photo()
    House.photo = photo
    prints = S.footprints()
    mids = np.array([ring.mean(0) for ring, _, _ in prints])
    size = np.array([np.hypot(*(ring - m).T).max() for (ring, _, _), m in zip(prints, mids)])
    tiles, listed, names, count, sums = {}, [], [], 0, np.zeros(4, int)
    nears = [float(clr(ring[:, 0], ring[:, 1])[0].min()) for ring, _, _ in prints]
    drawn = [0.3 <= near <= REACH_M and area >= 8 and tags.get("building") != "roof" for near, (_, tags, area) in zip(nears, prints)]
    for q, (ring, tags, area) in enumerate(prints):
        near = nears[q]
        if not drawn[q]:
            continue
        g = R.sample(heights[0], ring[:, 0], ring[:, 1])
        zg, low = float(np.percentile(g, 70)), float(g.min()) - 0.6
        d = np.hypot(*(mids - mids[q]).T) - size
        # (Only what stands there in the app hides a wall.)
        others = [prints[k][0] for k in np.flatnonzero(d < size[q] + 3) if k != q and drawn[k]]
        h = House(7 * q + 3, ring, tags, area, zg, low, heights, others, clr, near)
        if near < SIGN_M and tags.get("tourism") in ("hotel", "guest_house") and "name" in tags and len(names) < 32:
            words = tags["name"].split(" - ")[0]
            h.sign = len(names), words
            names.append(words)
        h.towered = any(prints[k][1].get("man_made") == "tower" for k in np.flatnonzero(d < size[q] + 3))
        h.build()
        faces, pieces = pack(h.m)
        counts = [len(f) for f in h.m.faces]
        i, j = int(h.o[0] // T), int(h.o[1] // T)
        x, z = h.o[0] - i * T, (j + 1) * T - h.o[1]
        cell = min(int(x // CELL), 3) + 4 * min(int(z // CELL), 3)
        tiles.setdefault((i, j), []).append((struct.pack("<fffBBHHHH", x, zg, z, cell, 0, *counts, len(pieces)), faces, pieces))
        count += 1
        sums += [*counts, len(pieces)]
        if near < 80:
            tall = max((w.ridge for w in h.wings), default=h.height())
            listed.append(dict(ring=[[round(e - ORIGIN[0], 2), round(n - ORIGIN[1], 2)] for e, n in ring],
                               heightM=round(float(tall), 1), groundElevM=round(zg, 2), kind="house", roofShape="gabled"))
    head, blobs, off = [], [], 0
    for (i, j), hs in sorted(tiles.items()):
        faces, pieces = np.concatenate([h[1] for h in hs]), np.concatenate([h[2] for h in hs])
        b = B.deflate(b"".join(h[0] for h in hs) + planes(faces) + planes(pieces))
        squares = sum(1 << c for c in {h[0][12] for h in hs})
        head.append(struct.pack("<hhHIIIII", i - OI, j - OJ, squares, len(hs), len(faces), len(pieces), off, len(b)))
        blobs.append(b); off += len(b)
    (B.OUT / "buildings.bin").write_bytes(b"CJAB" + struct.pack("<III", 2, len(head), len(names))
                                          + b"".join(bytes([len(n.encode())]) + n.encode() for n in names) + b"".join(head) + b"".join(blobs))
    (B.OUT / "scenery.json").write_text(json.dumps(dict(schemaVersion=1, buildings=listed), separators=(",", ":")))
    log(f"[buildings] {count} in {len(head)} tiles; faces: {sums[0]} always, {sums[1]} from afar, {sums[2]} close by, and {sums[3]} pieces; "
        f"{off // 1000} KB; {len(listed)} near the road")
