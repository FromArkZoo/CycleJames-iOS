# /// script
# requires-python = ">=3.10"
# dependencies = ["numpy", "pillow", "scipy"]
# ///
"""Procedural ground and plants for the alpine world (the Stelvio). No photos, no downloaded assets.

    uv run --script scripts/courses/textures/bake_alps.py [ground] [foliage] [trees]

- cj_alps_{grass,rock,gravel,snow}.rgbz: tiling detail, R, G = normal, B = brightness about 0.5, A = height
- cj_alps_foliage.png: 4 x 4 sprites of 512 px (see SPRITES), straight alpha, colour carried past the edges
- cj_alps_trees.bin: tree meshes of unit height, near and middle detail (see `save_trees`)
- cj_alps_impostor.png: 8 x 2 pictures of those trees for the distance
"""
from __future__ import annotations

import math
import struct
import sys
import time
import zlib
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw
from scipy.ndimage import distance_transform_edt, gaussian_filter

sys.path.insert(0, str(Path(__file__).resolve().parent))
from texlib import fbm  # noqa: E402

OUT = Path(__file__).resolve().parents[3] / "CycleJames" / "Resources" / "CourseTextures"
SPRITES = ["spruce", "spruce2", "larch", "arolla", "mugo", "leaves", "grass", "flowers",
           "sedge", "bark", "spruceTop", "fern", "leaves2", "heath", "", ""]
SPRUCE, LARCH, AROLLA, BROADLEAF, MUGO = range(5)


def deflate(b):
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return c.compress(b) + c.flush()


# ---------------------------------------------------------------- ground

def save_detail(name, h, lum, strength):
    """h 0-1 tiling height, lum about 0.5."""
    dx = (np.roll(h, -1, 1) - np.roll(h, 1, 1)) * strength
    dy = (np.roll(h, -1, 0) - np.roll(h, 1, 0)) * strength
    k = 1 / np.sqrt(1 + dx * dx + dy * dy)
    a = np.stack([-dx * k * 0.5 + 0.5, dy * k * 0.5 + 0.5, lum, h], -1)
    a = np.round(np.clip(a, 0, 1) * 255).astype(np.uint8)
    b = deflate(a.tobytes())
    (OUT / f"{name}.rgbz").write_bytes(struct.pack("<II", a.shape[1], a.shape[0]) + b)
    print(f"{name}: {len(b) / 1e6:.2f} MB, brightness {lum.mean():.3f} +- {lum.std():.3f}")


def stones(n, count, sizes, r, base=None):
    """Rounded-angular stones by a tiling power diagram: height and a value per stone."""
    from scipy.spatial import cKDTree
    pts = r.random((count, 2)) * n
    off = np.array([(a, b) for a in (-n, 0, n) for b in (-n, 0, n)])
    allp = np.concatenate([pts + o for o in off])
    tree = cKDTree(allp)
    y, x = np.mgrid[0:n, 0:n] + 0.5
    warp = 3.0
    wx = gaussian_filter(r.standard_normal((n, n)), 4, mode="wrap") * 4 * warp
    wy = gaussian_filter(r.standard_normal((n, n)), 4, mode="wrap") * 4 * warp
    d, k = tree.query(np.c_[(x + wx).ravel(), (y + wy).ravel()], k=2, workers=-1)
    edge = (d[:, 1] - d[:, 0]).reshape(n, n)
    ids = (k[:, 0] % count).reshape(n, n)
    val = r.random(count)[ids]
    tilt = r.normal(0, 1, (count, 2))[ids]
    cx, cy = pts[ids, 0], pts[ids, 1]
    lx = (x - cx + n / 2) % n - n / 2; ly = (y - cy + n / 2) % n - n / 2
    scale = math.sqrt(n * n / count)
    dome = np.clip(edge / (scale * 0.32), 0, 1) ** 0.55
    h = dome * (0.6 + 0.4 * val) + dome * (tilt[..., 0] * lx + tilt[..., 1] * ly) / scale * 0.22
    return h, val, dome


def bake_ground():
    r = np.random.default_rng(5)
    n = 1024
    # Grass, 2.4 m: thousands of blades laid over one another, each lit by how high it lies.
    s = 2
    im = Image.new("I;16", (n * s, n * s), 6000)
    col = Image.new("L", (n * s, n * s), 78)
    d, c = ImageDraw.Draw(im), ImageDraw.Draw(col)
    clump = fbm(n, n, 7, 4, np.random.default_rng(8))
    N = 52000
    for q in range(N):
        t = q / N
        x, y = r.random(2) * n * s
        L = r.uniform(16, 60) * s * (0.6 + 0.8 * clump[int(y / s) % n, int(x / s) % n])
        a = r.uniform(0, 2 * math.pi)
        bend = r.normal(0, 0.5)
        pts = [(x + math.cos(a + bend * u) * L * u, y + math.sin(a + bend * u) * L * u) for u in (0, .35, .7, 1)]
        hh = int(9000 + 46000 * t * (0.75 + 0.25 * r.random()))
        g = int(np.clip(70 + 120 * t + r.normal(0, 26), 20, 250))
        w = int(r.integers(2, 5))
        for ox in (-n * s, 0, n * s):
            for oy in (-n * s, 0, n * s):
                if -120 < x + ox < n * s + 120 and -120 < y + oy < n * s + 120:
                    p = [(u + ox, v + oy) for u, v in pts]
                    d.line(p, fill=hh, width=w); c.line(p, fill=g, width=w)
    h = np.asarray(im, np.float32).reshape(n, s, n, s).mean((1, 3)) / 65535
    lum = np.asarray(col, np.float32).reshape(n, s, n, s).mean((1, 3)) / 255
    lum = 0.5 + (lum - lum.mean()) * 1.05 + (clump - 0.5) * 0.18
    save_detail("cj_alps_grass", h, lum, 5.0)
    # Rock, 7 m: folded gneiss, jointed into slabs.
    y, x = np.mgrid[0:n, 0:n] / n
    w1, w2 = fbm(n, n, 4, 5, r), fbm(n, n, 5, 5, r)
    beds = np.sin(2 * math.pi * (y * 14 + x * 3 + (w1 - .5) * 5.0)) * .5 + .5
    fine = np.sin(2 * math.pi * (y * 53 + x * 11 + (w1 - .5) * 17 + (w2 - .5) * 4)) * .5 + .5
    hs, val, dome = stones(n, 150, None, r)
    hs2, val2, dome2 = stones(n, 1300, None, r)
    rough = fbm(n, n, 24, 5, r, gain=.62)
    h = .42 * hs + .16 * hs2 * dome + .16 * beds + .07 * fine + .30 * rough
    h = (h - h.min()) / (h.max() - h.min())
    lum = .5 + .20 * (rough - .5) + .16 * (val - .5) + .08 * (val2 - .5) + .10 * (beds - .5) - .26 * (1 - dome) ** 2 - .10 * (1 - dome2) ** 3
    save_detail("cj_alps_rock", h, lum - lum.mean() + .5, 13.0)
    # Gravel and scree, 3 m.
    h1, v1, d1 = stones(n, 900, None, r)
    h2, v2, d2 = stones(n, 7000, None, r)
    pick = np.clip((fbm(n, n, 9, 4, r) - .47) * 9, 0, 1)
    big = (v1 > .55) * np.clip(d1 * 1.4, 0, 1)
    h = np.maximum(h2 * .45, h1 * big * (.35 + .65 * pick))
    lum = .5 + np.where(h1 * big * (.35 + .65 * pick) > h2 * .45, (v1 - .75) * .7, (v2 - .5) * .42) - .22 * (1 - np.clip(h * 1.8, 0, 1))
    lum = gaussian_filter(lum, .6, mode="wrap") + .10 * (fbm(n, n, 60, 3, r) - .5)
    save_detail("cj_alps_gravel", np.clip(h, 0, 1), lum - lum.mean() + .5, 9.0)
    # Snow, 5 m: soft drifts, wind crust and grain; A is a sparkle's threshold.
    m = 512
    drift = fbm(m, m, 4, 4, r, gain=.45)
    yy, xx = np.mgrid[0:m, 0:m] / m
    crust = np.sin(2 * math.pi * (yy * 9 + xx * 2 + (fbm(m, m, 5, 4, r) - .5) * 5)) * .5 + .5
    h = .75 * drift + .10 * crust * fbm(m, m, 3, 3, r) + .05 * r.random((m, m))
    lum = .5 + .10 * (drift - .5) + .05 * (r.random((m, m)) - .5)
    dx = (np.roll(h, -1, 1) - np.roll(h, 1, 1)) * 7; dy = (np.roll(h, -1, 0) - np.roll(h, 1, 0)) * 7
    a = np.stack([-dx * .5 + .5, dy * .5 + .5, lum, r.random((m, m))], -1)
    a = np.round(np.clip(a, 0, 1) * 255).astype(np.uint8)
    (OUT / "cj_alps_snow.rgbz").write_bytes(struct.pack("<II", m, m) + deflate(a.tobytes()))


# ---------------------------------------------------------------- sprites

S = 512
SS = 4


class Pen:
    """Strokes on a 4x canvas, x to the right, y up, the unit square."""

    def __init__(self):
        self.im = Image.new("RGBA", (S * SS, S * SS), (0, 0, 0, 0))
        self.d = ImageDraw.Draw(self.im)

    def line(self, p, col, w):
        k = S * SS
        self.d.line([(x * k, (1 - y) * k) for x, y in p], fill=tuple(int(min(max(c, 0), 1) * 255) for c in col) + (255,),
                    width=max(1, int(w * k)), joint="curve")

    def blob(self, p, col):
        k = S * SS
        self.d.polygon([(x * k, (1 - y) * k) for x, y in p], fill=tuple(int(min(max(c, 0), 1) * 255) for c in col) + (255,))

    def image(self):
        a = np.asarray(self.im, np.float32) / 255
        a = a.reshape(S, SS, S, SS, 4)
        al = a[..., 3:].mean((1, 3))
        rgb = (a[..., :3] * a[..., 3:]).mean((1, 3)) / np.maximum(al, 1e-4)
        # The colour carried out past the edge, so mips and filtering don't darken it.
        _, idx = distance_transform_edt(al[..., 0] < .25, return_indices=True)
        rgb = rgb[idx[0], idx[1]]
        return np.concatenate([rgb, al], -1)


def needles(p, a, b, r, length, step, col, width, spread=(35, 75), forward=True, n=2):
    """Needles both sides of the twig a -> b."""
    a, b = np.array(a, float), np.array(b, float)
    L = np.hypot(*(b - a))
    t = (b - a) / max(L, 1e-9)
    for q in np.arange(0, L, step):
        o = a + t * q
        fade = .55 + .45 * min(1, (L - q) / (L * .3 + 1e-9))
        for sd in (-1, 1):
            for _ in range(n):
                ang = math.radians(r.uniform(*spread)) * sd
                v = np.array([t[0] * math.cos(ang) - t[1] * math.sin(ang), t[0] * math.sin(ang) + t[1] * math.cos(ang)])
                l = length * r.uniform(.7, 1.15) * fade
                k = r.uniform(.72, 1.22) * (1 + .25 * q / L)
                p.line([o, o + v * l], [c * k for c in col], width * r.uniform(.8, 1.3))


def conifer_branch(seed, col, tip, twigs, nl, step, width, droop, gap=0., nspread=(30, 65)):
    """A bough seen from above: its stem from the left edge to the right, side twigs in needles."""
    r = np.random.default_rng(seed)
    p = Pen()
    stem = [(x, .5 + .02 * math.sin(x * 5 + seed)) for x in np.linspace(0, .97, 14)]
    yat = lambda x: .5 + .02 * math.sin(x * 5 + seed)
    for layer in range(2):
        for q in range(twigs):
            x = .04 + .9 * (q + r.uniform(-.3, .3)) / twigs
            if r.random() < gap:
                continue
            sd = 1 if (q + layer) % 2 else -1
            reach = (.44 * (1 - x) ** .62 + .05) * r.uniform(.72, 1.05)
            ang = math.radians(r.uniform(42, 62))
            a = (x, yat(x))
            b = (min(x + math.cos(ang) * reach * .9, .99), a[1] + sd * math.sin(ang) * reach)
            m = ((a[0] + b[0]) / 2 + .01, (a[1] + b[1]) / 2 + sd * droop * reach)
            shade = .62 if layer == 0 else 1.
            c1 = [c * shade for c in col]; c2 = [c * shade for c in tip]
            p.line([a, m, b], [.16, .11, .07], .0035)
            needles(p, a, m, r, nl, step, c1, width, nspread)
            needles(p, m, b, r, nl, step, c2, width, nspread)
            for u in (.35, .62, .82):          # twigs off the twig
                o = (a[0] + (b[0] - a[0]) * u, a[1] + (b[1] - a[1]) * u)
                l2 = reach * .30 * (1.1 - u)
                an2 = math.atan2(b[1] - a[1], b[0] - a[0])
                for s2 in (-1, 1):
                    e = (o[0] + math.cos(an2 + s2 * .75) * l2, o[1] + math.sin(an2 + s2 * .75) * l2)
                    needles(p, o, e, r, nl * .9, step * 1.15, c2, width, nspread)
    p.line(stem, [.20, .14, .09], .009)
    needles(p, (.45, yat(.45)), (.985, yat(.985)), r, nl, step, tip, width, nspread)
    return p.image()


def tufts(seed, col, tip, count, nl, width, spread, per=26, stem=True):
    """Bunches of long needles at the twigs' ends (Arolla and dwarf pine)."""
    r = np.random.default_rng(seed)
    p = Pen()
    ends = []
    for q in range(count):
        x = r.uniform(.16, .92)
        y = .5 + r.uniform(-1, 1) * spread * (1.05 - .55 * x) * (.5 + .5 * x + .25)
        ends.append((r.uniform(0, 1), x, y))
    for _, x, y in ends:
        p.line([(max(x - .28, 0), .5 + (y - .5) * .35), (x, y)], [.24, .18, .13], .005)
    p.line([(0, .5), (.8, .5)], [.22, .17, .12], .011)
    for k, x, y in sorted(ends):
        base = math.atan2((y - .5) * 1.2, .35)
        for _ in range(per):
            a = base + r.normal(0, .8)
            l = nl * r.uniform(.7, 1.1)
            f = (.55 + .6 * k) * r.uniform(.8, 1.2)
            c = [u * (1 - k) + v * k for u, v in zip(col, tip)]
            p.line([(x, y), (x + math.cos(a) * l, y + math.sin(a) * l)], [u * f for u in c], width)
    return p.image()


def leaf_cluster(seed, col, tip, count, size):
    r = np.random.default_rng(seed)
    p = Pen()
    for _ in range(16):
        a = r.uniform(0, 2 * math.pi); q = r.uniform(.15, .4)
        p.line([(.5, .5), (.5 + math.cos(a) * q, .5 + math.sin(a) * q)], [.24, .19, .13], .005)
    for k in np.sort(r.random(count)):
        a = r.uniform(0, 2 * math.pi)
        q = .43 * math.sqrt(r.random()) * (1 + .1 * math.sin(a * 5 + seed))
        x, y = .5 + math.cos(a) * q, .5 + math.sin(a) * q
        l, w, t = size * r.uniform(.7, 1.2), size * r.uniform(.32, .5), r.uniform(0, 2 * math.pi)
        c = [(u * (1 - k) + v * k) * (.5 + .65 * k) * r.uniform(.8, 1.2) for u, v in zip(col, tip)]
        pts = []
        for u in np.linspace(0, 1, 7):
            pts.append((u, math.sin(math.pi * u ** .8) * w / l * .5))
        ring = pts + [(u, -v) for u, v in pts[::-1]]
        ct, st = math.cos(t), math.sin(t)
        p.blob([(x + (u * ct - v * st) * l, y + (u * st + v * ct) * l) for u, v in ring], c)
        p.line([(x, y), (x + ct * l * .9, y + st * l * .9)], [min(u * 1.25, 1) for u in c], .0016)
    return p.image()


def grass_tuft(seed, cols, count, h, flowers=None, heads=0.):
    r = np.random.default_rng(seed)
    p = Pen()
    fl = []
    for q in range(count):
        x = .5 + r.normal(0, .17); lean = r.normal(0, .17) + (x - .5) * .55
        hh = h * r.uniform(.45, 1.) * (1 - .8 * abs(x - .5))
        k = q / count
        c = np.array(cols[r.integers(len(cols))]) * (.45 + .7 * k) * r.uniform(.85, 1.15)
        pts = [(x + lean * u ** 1.8, .005 + hh * u) for u in np.linspace(0, 1, 7)]
        w = .0085 * r.uniform(.7, 1.3)
        for m in range(6):
            p.line(pts[m:m + 2], c * (.62 + .075 * m), w * (1 - m / 7))
        if r.random() < heads:
            p.line([pts[-1], (pts[-1][0] + lean * .1, pts[-1][1] + .06)], [.62, .55, .36], .012)
        if flowers and r.random() < .2:
            fl.append(pts[-1])
    for x, y in fl:
        col = flowers[r.integers(len(flowers))]
        R = r.uniform(.02, .032)
        n = 7
        for a in np.arange(n) / n * 2 * math.pi + r.random():
            p.blob([(x, y), (x + R * math.cos(a - .3), y + R * .8 * math.sin(a - .3)), (x + 1.2 * R * math.cos(a), y + R * .95 * math.sin(a)),
                    (x + R * math.cos(a + .3), y + R * .8 * math.sin(a + .3))], np.array(col) * r.uniform(.85, 1.1))
        p.blob([(x + .3 * R * math.cos(a), y + .3 * R * math.sin(a)) for a in np.arange(8) / 8 * 6.28], (.93, .74, .18))
    return p.image()


def bark(seed):
    r = np.random.default_rng(seed)
    f = fbm(S, S, 6, 5, r, aspect=4)
    ridge = np.abs(np.sin((np.mgrid[0:S, 0:S][1] / S * 11 + (f - .5) * 6) * math.pi)) ** .6
    g = fbm(S, S, 30, 4, r)
    k = (.35 + .55 * ridge) * (.7 + .6 * g)
    lichen = np.clip((fbm(S, S, 9, 4, r) - .58) * 7, 0, 1)[..., None]
    c = k[..., None] * np.array([.47, .37, .29]) * (1 - .5 * lichen) + lichen * .5 * np.array([.52, .56, .47]) * (.6 + .5 * g[..., None])
    return np.concatenate([np.clip(c, 0, 1), np.ones((S, S, 1))], -1).astype(np.float32)


def bake_foliage():
    G = dict(
        spruce=conifer_branch(3, (.105, .175, .085), (.20, .31, .13), 17, .032, .0052, .0027, -.10),
        spruce2=conifer_branch(9, (.095, .155, .08), (.165, .26, .115), 14, .034, .0055, .0028, -.16, gap=.16),
        larch=conifer_branch(5, (.27, .37, .13), (.44, .56, .21), 13, .026, .0070, .0025, -.12, gap=.10, nspread=(25, 85)),
        arolla=tufts(7, (.11, .18, .11), (.25, .36, .22), 95, .100, .0036, .44),
        mugo=tufts(8, (.11, .18, .07), (.26, .37, .14), 120, .085, .0040, .46),
        leaves=leaf_cluster(11, (.16, .26, .07), (.38, .53, .17), 300, .085),
        leaves2=leaf_cluster(12, (.20, .29, .10), (.47, .57, .24), 420, .058),
        grass=grass_tuft(21, [(.30, .43, .13), (.37, .49, .17), (.45, .52, .22)], 130, .95, heads=.10),
        flowers=grass_tuft(22, [(.29, .43, .14), (.36, .48, .17)], 100, .85,
                           flowers=[(.97, .96, .93), (.96, .80, .16), (.62, .40, .78), (.86, .36, .55)]),
        sedge=grass_tuft(23, [(.52, .49, .25), (.42, .45, .20), (.62, .56, .33)], 120, .72, heads=.05),
        heath=leaf_cluster(24, (.17, .20, .09), (.42, .33, .22), 520, .034),
        fern=conifer_branch(31, (.22, .36, .10), (.38, .52, .18), 22, .022, .0075, .0065, 0., nspread=(60, 80)),
        bark=bark(41))
    top = Pen()
    r = np.random.default_rng(51)
    for q in range(11):
        y = .05 + .085 * q
        for sd in (-1, 1):
            e = (.5 + sd * (.34 * (1 - q / 11) + .03), y - .02 + .05 * r.random())
            needles(top, (.5, y + .03), e, r, .028, .0052, (.15, .24, .105), .0028, (30, 65))
    needles(top, (.5, 0), (.5, .99), r, .035, .005, (.17, .27, .12), .003, (25, 55))
    G["spruceTop"] = top.image()
    atlas = np.zeros((4 * S, 4 * S, 4), np.float32)
    for k, name in enumerate(SPRITES):
        if name:
            a = G[name]
            if name != "bark":        # nothing on a cell's rim, or its neighbour's mips would show
                a[:3, :, 3] = 0; a[:, -3:, 3] = 0; a[-2:, :, 3] = 0 if name not in ("grass", "flowers", "sedge") else a[-2:, :, 3]
            atlas[k // 4 * S:(k // 4 + 1) * S, k % 4 * S:(k % 4 + 1) * S] = a
    im = np.round(np.clip(atlas, 0, 1) * 255).astype(np.uint8)
    Image.fromarray(im).save(OUT / "cj_alps_foliage.png", optimize=True)
    print("foliage", (OUT / "cj_alps_foliage.png").stat().st_size // 1000, "KB; cover",
          {n: round(float(G[n][..., 3].mean()), 2) for n in G})


# ---------------------------------------------------------------- trees

class Tree:
    """Triangles with position, normal, atlas uv and (occlusion, sway)."""

    def __init__(self):
        self.v, self.i = [], []

    def add(self, pts, nrm, uv, ao, sway, tris):
        b = len(self.v)
        for p, n, t, a, s in zip(pts, nrm, uv, ao, sway):
            n = np.asarray(n, float); n = n / max(np.linalg.norm(n), 1e-9)
            self.v.append((*p, *n, *t, a, s))
        self.i += [(b + x, b + y, b + z) for x, y, z in tris]


def cell(name, u, v):
    k = SPRITES.index(name)
    return ((k % 4 + .006 + .988 * u) / 4, (k // 4 + .006 + .988 * (1 - v)) / 4)


def trunk(t, h, r0, sides=6, rings=4, bend=(0, 0), top=.98):
    pts, nrm, uv, ao = [], [], [], []
    for q in range(rings + 1):
        y = h * top * q / rings
        rad = r0 * (1 - .93 * q / rings) * (1.35 if q == 0 else 1)
        for k in range(sides + 1):
            a = 2 * math.pi * k / sides
            pts.append((math.cos(a) * rad + bend[0] * (y / h) ** 2, y - (.02 if q == 0 else 0), math.sin(a) * rad + bend[1] * (y / h) ** 2))
            nrm.append((math.cos(a), .1, math.sin(a)))
            uv.append(cell("bark", k / sides, (q * .9) % 1.0 if q % 2 == 0 else .95)); ao.append(.55)
    f = []
    for q in range(rings):
        for k in range(sides):
            a, b = q * (sides + 1) + k, q * (sides + 1) + k + 1
            c, d = a + sides + 1, b + sides + 1
            f += [(a, c, b), (b, c, d)]
    t.add(pts, nrm, uv, ao, [0] * len(pts), f)


def bough(t, sprite, o, az, L, W, up, sag, vee, segs, ao0, flip):
    """A branch as a sagging, roof-shaped card: two halves falling away from its stem."""
    d = np.array([math.cos(az), 0, math.sin(az)]); s = np.array([-d[2], 0, d[0]])
    pts, nrm, uv, ao, sw = [], [], [], [], []
    for q in range(segs + 1):
        u = q / segs
        c = np.array(o) + d * L * u * math.cos(up) + np.array([0, L * (math.sin(up) * u - sag * u * u + .16 * sag * max(u - .6, 0) * 2.5), 0])
        for e in (-1, 0, 1):
            p = c + s * e * W * .5 + np.array([0, -abs(e) * W * .5 * vee, 0])
            pts.append(p)
            out = np.array([p[0], 0, p[2]]); out = out / max(np.linalg.norm(out), 1e-6)
            nrm.append(out * .75 + np.array([0, .75, 0]) + s * e * .35)
            uv.append(cell(sprite, u * .985 + .008, .5 + (e if not flip else -e) * .485))
            ao.append(ao0 + (1 - ao0) * (u ** .8) * (.86 + .14 * (1 - abs(e)))); sw.append(u)
    f = []
    for q in range(segs):
        for e in (0, 1):
            a, b, c, g = q * 3 + e, q * 3 + e + 1, q * 3 + e + 3, q * 3 + e + 4
            f += [(a, b, c), (b, g, c)]
    t.add(pts, nrm, uv, ao, sw, f)


def conifer(seed, sp, detail):
    """Unit height. detail 0 near, 1 middle."""
    r = np.random.default_rng(seed)
    t = Tree()
    trunk(t, 1., {SPRUCE: .013, LARCH: .015, AROLLA: .017}[sp], 6 if detail == 0 else 4, 4 if detail == 0 else 2)
    whorls, per, segs = {0: (17, 6, 2), 1: (8, 5, 1)}[detail]
    if sp == LARCH: whorls = int(whorls * .85)
    if sp == AROLLA: whorls, per = int(whorls * .95), per + 1
    base = {SPRUCE: .07, LARCH: .16, AROLLA: .12}[sp]
    wide = {SPRUCE: .150, LARCH: .165, AROLLA: .185}[sp] * r.uniform(.9, 1.12)
    total = whorls * per
    for q in range(total):
        # One bough at a time round the stem by the golden angle, bunched a little into whorls.
        f = np.clip((q + .5 + r.normal(0, per * .30)) / total, .004, .996)
        y = base + (.985 - base) * f ** .92
        k = (y - base) / (1 - base)
        shape = {SPRUCE: (1 - k) ** .82 * (.82 + .18 * min(k * 8, 1)), LARCH: (1 - k) ** .72 * (.7 + .3 * min(k * 5, 1)),
                 AROLLA: (1 - k ** 2.4) ** .8 * (.72 + .28 * min(k * 5, 1))}[sp]
        az = q * 2.39996 + r.normal(0, .25)
        L = (wide * shape + .016) * r.uniform(.68, 1.18)
        up = {SPRUCE: -.24 + .80 * k ** 1.5, LARCH: -.05 + .5 * k, AROLLA: .12 + .55 * k}[sp] + r.normal(0, .10)
        sag = {SPRUCE: .36, LARCH: .22, AROLLA: -.10}[sp] * (1 - .6 * k)
        W = L * {SPRUCE: .92, LARCH: .88, AROLLA: .98}[sp] * (1.0 if detail == 0 else 1.5)
        sprite = {SPRUCE: "spruce" if r.random() < .6 else "spruce2", LARCH: "larch", AROLLA: "arolla"}[sp]
        bough(t, sprite, (0, y, 0), az, L, W, up, sag, {SPRUCE: 1.05, LARCH: .95, AROLLA: .6}[sp] * r.uniform(.8, 1.2),
              segs, .34 + .2 * k, r.random() < .5)
    # The leader: two crossed cards.
    w, h0 = {SPRUCE: (.052, .86), LARCH: (.05, .87), AROLLA: (.07, .88)}[sp]
    name = {SPRUCE: "spruceTop", LARCH: "larch", AROLLA: "arolla"}[sp]
    for a in (0, math.pi / 2):
        d = np.array([math.cos(a), 0, math.sin(a)]) * w
        pts = [np.array([0, h0, 0]) - d, np.array([0, h0, 0]) + d, np.array([0, 1.005, 0]) + d, np.array([0, 1.005, 0]) - d]
        uv = [cell(name, 0, 0), cell(name, 1, 0), cell(name, 1, 1), cell(name, 0, 1)] if name == "spruceTop" else \
            [cell(name, 0, 0), cell(name, 0, 1), cell(name, 1, 1), cell(name, 1, 0)]
        t.add(pts, [p * [1, 0, 1] * 8 + [0, .8, 0] for p in pts], uv, [.6, .6, 1, 1], [0, 0, 1, 1], [(0, 1, 2), (0, 2, 3)])
    return t


def leafy(seed, detail, bush=False, sprite=("leaves", "leaves2"), wide=.30):
    r = np.random.default_rng(seed)
    t = Tree()
    n = {0: 110, 1: 26}[detail] if not bush else {0: 40, 1: 13}[detail]
    if not bush:
        trunk(t, .62, .024, 6 if detail == 0 else 4, 3)
        c, rad = np.array([0, .60, 0]), np.array([wide, .39, wide])
    else:
        c, rad = np.array([0, .42, 0]), np.array([wide, .50, wide])
    size = {0: .185, 1: .36}[detail] * (1.0 if not bush else 2.5 * (wide / .8) ** .5)
    for k in range(n):
        y = 1 - 2 * (k + .5) / n
        a = k * 2.39996 + r.normal(0, .2)
        q = math.sqrt(1 - y * y)
        v = np.array([math.cos(a) * q, y, math.sin(a) * q])
        rr = r.uniform(.62, .95)
        lump = 1 + .16 * math.sin(a * 3 + seed) * math.cos(y * 4 + seed)
        p = c + v * rad * rr * lump
        if bush: p[1] = max(p[1], .12)
        nrm = v * [1, 1, 1] + [0, .25, 0]; nrm = nrm / np.linalg.norm(nrm)
        # A card facing outwards, tipped at random.
        z = nrm + r.normal(0, .55, 3); z /= np.linalg.norm(z)
        x = np.cross([0, 1, 0], z); x /= max(np.linalg.norm(x), 1e-6); yv = np.cross(z, x)
        ro = r.uniform(0, 2 * math.pi)
        x, yv = x * math.cos(ro) + yv * math.sin(ro), yv * math.cos(ro) - x * math.sin(ro)
        w = size * r.uniform(.75, 1.2) * .5
        s = sprite[int(r.random() < .4) % len(sprite)]
        pts = [p + (x * i + yv * j) * w for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
        ao = [np.clip(.42 + .58 * np.linalg.norm((u - c) / rad) ** 1.5 * (.75 + .25 * (u[1] > c[1])), .3, 1) for u in pts]
        t.add(pts, [nrm * .8 + (u - c) / rad * .4 for u in pts], [cell(s, 0, 0), cell(s, 1, 0), cell(s, 1, 1), cell(s, 0, 1)],
              ao, [.8] * 4, [(0, 1, 2), (0, 2, 3)])
    return t


def picture(t, atlas, half, w=256, h=512, ss=2):
    """A tree from the side, orthographic: `half` its half width in heights."""
    W, H = w * ss, h * ss
    V = np.array(t.v)
    x = (V[:, 0] / half * .5 + .5) * W
    y = (1 - (V[:, 1] + .01) / 1.03) * H
    z = V[:, 2]
    col = np.zeros((H, W, 4), np.float32); zb = np.full((H, W), -1e9, np.float32)
    n = atlas.shape[0]
    for a, b, c in t.i:
        xs, ys = x[[a, b, c]], y[[a, b, c]]
        x0, x1 = max(int(xs.min()), 0), min(int(xs.max()) + 2, W)
        y0, y1 = max(int(ys.min()), 0), min(int(ys.max()) + 2, H)
        den = (ys[1] - ys[2]) * (xs[0] - xs[2]) + (xs[2] - xs[1]) * (ys[0] - ys[2])
        if x1 <= x0 or y1 <= y0 or abs(den) < 1e-6:
            continue
        gy, gx = np.mgrid[y0:y1, x0:x1] + .5
        l0 = ((ys[1] - ys[2]) * (gx - xs[2]) + (xs[2] - xs[1]) * (gy - ys[2])) / den
        l1 = ((ys[2] - ys[0]) * (gx - xs[2]) + (xs[0] - xs[2]) * (gy - ys[2])) / den
        l2 = 1 - l0 - l1
        m = (l0 >= 0) & (l1 >= 0) & (l2 >= 0)
        if not m.any():
            continue
        L = np.stack([l0[m], l1[m], l2[m]], -1)
        q = L @ V[[a, b, c]]
        tx = np.clip((q[:, 6] * n).astype(int), 0, n - 1); ty = np.clip((q[:, 7] * n).astype(int), 0, n - 1)
        s = atlas[ty, tx]
        yy, xx = np.nonzero(m)
        yy, xx = yy + y0, xx + x0
        ok = (s[:, 3] > .42) & (q[:, 2] > zb[yy, xx])
        shade = (.35 + .65 * q[:, 8])[:, None]
        zb[yy[ok], xx[ok]] = q[ok, 2]
        col[yy[ok], xx[ok], :3] = (s[ok, :3] ** 2.2 * shade[ok]); col[yy[ok], xx[ok], 3] = 1
    a = col.reshape(h, ss, w, ss, 4)
    al = a[..., 3].mean((1, 3))
    rgb = a[..., :3].sum((1, 3)) / np.maximum(a[..., 3].sum((1, 3)), 1)[..., None]
    _, idx = distance_transform_edt(al < .3, return_indices=True)
    return np.concatenate([np.clip(rgb[idx[0], idx[1]], 0, 1) ** (1 / 2.2), al[..., None]], -1)


FOREST = [(SPRUCE, 61, .20), (SPRUCE, 62, .20), (SPRUCE, 63, .20), (LARCH, 71, .22), (LARCH, 72, .22), (AROLLA, 81, .25), (AROLLA, 82, .25),
          (BROADLEAF, 91, .36), (BROADLEAF, 92, .36), (BROADLEAF, 93, .36), (MUGO, 95, .95), (MUGO, 96, .95), (BROADLEAF + 100, 97, .95)]


def make(sp, seed, detail):
    if sp == BROADLEAF: return leafy(seed, detail)
    if sp == MUGO: return leafy(seed, detail, True, ("mugo",), .85)
    if sp == BROADLEAF + 100: return leafy(seed, detail, True, ("leaves2", "leaves"), .75)
    return conifer(seed, sp, detail)


def bake_trees():
    """cj_alps_trees.bin: "CJAT", u32 count; per tree u32 species (103 a leafy bush), f32 half width of its picture, and for the
    near and middle meshes u32 vertices, u32 triangles; then their vertices (10 x f32: position, normal, uv, occlusion, sway)
    and u16 indices; all raw deflate after the count."""
    atlas = np.asarray(Image.open(OUT / "cj_alps_foliage.png"), np.float32) / 255
    head, body = b"", b""
    sheet = np.zeros((1024, 2048, 4), np.float32)
    for k, (sp, seed, half) in enumerate(FOREST):
        ts = [make(sp, seed, d) for d in (0, 1)]
        head += struct.pack("<If", sp, half)
        for t in ts:
            head += struct.pack("<II", len(t.v), len(t.i))
            body += np.array(t.v, "<f4").tobytes() + np.array(t.i, "<u2").tobytes()
        p = picture(ts[0], atlas, half)
        sheet[k // 8 * 512:(k // 8 + 1) * 512, k % 8 * 256:(k % 8 + 1) * 256] = p
        print(f"tree {k} species {sp}: {len(ts[0].i)} / {len(ts[1].i)} triangles, picture cover {p[..., 3].mean():.2f}")
    b = deflate(head + body)
    (OUT / "cj_alps_trees.bin").write_bytes(b"CJAT" + struct.pack("<II", len(FOREST), len(head)) + b)
    Image.fromarray(np.round(np.clip(sheet, 0, 1) * 255).astype(np.uint8)).save(OUT / "cj_alps_impostor.png", optimize=True)


if __name__ == "__main__":
    for w in sys.argv[1:] or ["ground", "foliage", "trees"]:
        t0 = time.time()
        {"ground": bake_ground, "foliage": bake_foliage, "trees": bake_trees}[w]()
        print(f"-- {w} {time.time() - t0:.0f} s", flush=True)
