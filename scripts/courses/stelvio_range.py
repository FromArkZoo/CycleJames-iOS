"""The mountains seen from the Stelvio road: their shape, colour, snow and light, for `alps.range` (steps of stelvio_build.py).

Everything beyond a few hundred metres of the road is looked at and never ridden, always from the same line, under a sun that
stands still. So what can be seen of it is worked out first, and it is baked once, finely: a mesh with its points where the
land bends, and pictures at up to 2.5 m a point of its colour, the way it faces, its snow, and the sun and sky that reach it.
Nothing else of it is stored, and no shadow map has to be drawn for it.

    range     the four steps below, in turn
    rangeland heights, photo                     -> .cache/stelvio/range/*.npy
    rangelook what is seen from where            -> need.npy
    rangeskin colour, facing, light, snow        -> range/*.npy
    rangepack the mesh and the pictures          -> range.bin, range_*.tex
"""
from __future__ import annotations

import json
import math
import re
import struct
import time

import numpy as np

import stelvio_build as B
import stelvio_route as R

ORIGIN = B.ORIGIN
# Whole squares of 1280 m (`AlpsGround.Square` level 1): 17 across from i = -7, 16 down from j = 7.
I0, J1, COLS, ROWS, SQUARE = -7, 7, 17, 16, 1280
W, N = ORIGIN[0] + I0 * SQUARE, ORIGIN[1] + (J1 + 1) * SQUARE
CELL = 2.5
# Heights stand at whole multiples of 2.5 m, the photo's points between them.
NC, NR = int(COLS * SQUARE / CELL), int(ROWS * SQUARE / CELL)
SOUTH = (610000, 5145000, 625000, 5152500)      # the Ortler: beyond the road's own box, fetched apart
D = B.CACHE / "range"


def keep(name, a):
    D.mkdir(exist_ok=True)
    np.save(D / f"{name}.npy", a)


def load(name, mode="r"):
    return np.load(D / f"{name}.npy", mmap_mode=mode)


def bands(n, step=512):
    for a in range(0, n, step):
        yield slice(a, min(a + step, n))


# ------------------------------------------------------------------ the land

def survey(kind, box):
    """The province's 2.5 m grid over a box, holes left empty: its points at whole multiples of 2.5 m from the box's west
    and south edges."""
    import tifffile
    w, s, e, n = box
    g = np.full((int((n - s) / CELL), int((e - w) / CELL)), np.nan, np.float32)
    for f in B.CACHE.glob(f"{kind}_*.tif"):
        if "_x" in f.stem:
            continue
        x0, y0, x1, y1 = map(int, re.findall(r"_(\d+)", f.stem)[-4:])
        r, c = int((n - y1) / CELL), int((x0 - w) / CELL)
        if x0 < w or x1 > e or y0 < s or y1 > n:
            continue
        a = tifffile.imread(f).astype(np.float32)
        a[a < -1000] = np.nan
        h, k = int((y1 - y0) / CELL), int((x1 - x0) / CELL)
        g[r:r + h, c:c + k] = a[:h, :k]
    return g


def step_rangeland(log):
    """land.npy: heights with the woods' roof on them; roof.npy the roof's own height over the ground, dm; crown.npy each
    tree's; photo.npy."""
    from PIL import Image, ImageDraw
    from scipy.ndimage import distance_transform_edt, gaussian_filter, map_coordinates, maximum_filter
    import tifffile
    from stelvio_scenery import footprints
    # Heights: the 2.5 m model where there is one, else the 10 m surface model, else Copernicus, each feathered into the next.
    fine = np.full((NR + 1, NC + 1), np.nan, np.float32)
    crown, roof = np.zeros((NR + 1, NC + 1), np.uint8), np.zeros((NR + 1, NC + 1), np.uint8)
    for box in (R.FINE, SOUTH):
        g = survey("DigitalTerrainModel-2.5m", box)
        r, c = int((N - box[3]) / CELL), int((box[0] - W) / CELL)
        rows, cols = min(len(g), NR + 1 - r), min(g.shape[1], NC + 1 - c)
        fine[r:r + rows, c:c + cols] = g[:rows, :cols]
        if box is R.FINE:
            t = survey("DigitalElevationModel-2.5m", box) - g
            t[~np.isfinite(t)] = 0
            # Above the last trees the difference of the two models is rock, not wood; and scrub is part of the slope.
            t = np.where((t > 3) & (g < 2250), np.minimum(t, 25), 0).astype(np.float32)
            im = Image.new("L", (t.shape[1], t.shape[0]))
            d = ImageDraw.Draw(im)
            for ring, _, _ in footprints():
                d.polygon([((e - R.FGRID[0]) / CELL, (R.FGRID[3] - n) / CELL) for e, n in ring], fill=1)
            t[maximum_filter(np.asarray(im), 3) > 0] = 0
            crown[r:r + rows, c:c + cols] = np.round(t[:rows, :cols] * 10)
            # The roof of a wood, not every tree of it: lit one by one at 2.5 m a point they were lumps, and the hillside mottled.
            # The trees are the shader's.
            t = gaussian_filter(t, 12 / CELL)
            roof[r:r + rows, c:c + cols] = np.round(t[:rows, :cols] * 10)
            fine[r:r + rows, c:c + cols] += t[:rows, :cols]
    x = W + np.arange(NC + 1) * CELL
    cop = B.copernicus()
    wide = np.full(((NR + 1) // 4 + 2, (NC + 1) // 4 + 2), np.nan, np.float32)      # 10 m, points at W + 10 c + 5, N - 10 r - 5
    for f in B.CACHE.glob("DigitalElevationModel-2.5m_*_x0.25.tif"):
        x0, y0, x1, y1 = map(int, re.findall(r"_(\d+)", f.stem.replace("_x0.25", ""))[-4:])
        a = tifffile.imread(f).astype(np.float32)
        a[a < -1000] = np.nan
        r, c = (N - y1) // 10, (x0 - W) // 10
        r0, c0 = max(r, 0), max(c, 0)
        r1, c1 = min(r + a.shape[0], len(wide)), min(c + a.shape[1], wide.shape[1])
        if r1 > r0 and c1 > c0:
            wide[r0:r1, c0:c1] = a[r0 - r:r1 - r, c0 - c:c1 - c]
    out = np.empty((NR + 1, NC + 1), np.float32)
    wide[wide < 600] = np.nan
    hole = ~np.isfinite(wide)
    X, Y = np.meshgrid(W + 5 + np.arange(wide.shape[1]) * 10.0, N - 5 - np.arange(len(wide)) * 10.0)
    far, near = distance_transform_edt(hole, return_indices=True)
    base = cop(X, Y).astype(np.float32)
    gap = np.where(hole, wide[tuple(near)] - base[tuple(near)], 0) * np.exp(-far * 10 / 150)
    wide = np.where(hole, base + gap, wide).astype(np.float32)
    for b in bands(NR + 1):
        rr = (np.arange(b.start, b.stop) * CELL - 5) / 10
        yy, xx = np.meshgrid(rr, (np.arange(NC + 1) * CELL - 5) / 10, indexing="ij")
        out[b] = map_coordinates(wide, [yy, xx], order=1, mode="nearest")
    hole = ~np.isfinite(fine)
    # The two meet over 60 m: the fine model's own difference from the other is carried out over the seam and fades.
    small = hole[::4, ::4]
    d2, idx = distance_transform_edt(small, return_indices=True)
    diff = np.nan_to_num(fine[::4, ::4] - out[::4, ::4])
    carry = diff[tuple(idx)] * np.exp(-d2 * 10 / 60)
    carry = np.where(small, carry, 0).astype(np.float32)
    for b in bands(NR + 1):
        q = np.repeat(np.repeat(carry[b.start // 4:(b.stop - 1) // 4 + 1], 4, 0), 4, 1)[b.start % 4:][:b.stop - b.start, :NC + 1]
        out[b] = np.where(hole[b], out[b] + q, np.nan_to_num(fine[b]))
    keep("land", out); keep("crown", crown); keep("roof", roof)
    log(f"[rangeland] {out.min():.0f}-{out.max():.0f} m, 2.5 m survey over {1 - hole.mean():.0%}")
    del fine
    hole = far > 0
    # The photo: 2.5 m a point over all, a metre a point over the Ortler, its points between the heights'.
    im = np.zeros((NR, NC, 3), np.uint8)
    beyond = np.repeat(np.repeat(hole, 4, 0), 4, 1)[:NR, :NC]
    for pat, mpp in (("*_2.5.jpg", 2.5), ("*_1.0.jpg", 1.0)):
        for f in sorted(B.CACHE.glob("ortho_Aerial-2023-RGB_" + pat)):
            x0, y0, x1, y1 = (int(v) for v in f.stem.split("_")[2:6])
            c, r, w, h = int((x0 - W) / CELL), int((N - y1) / CELL), int((x1 - x0) / CELL), int((y1 - y0) / CELL)
            if c >= NC or r >= NR or c + w <= 0 or r + h <= 0:
                continue
            a = Image.open(f).convert("RGB")
            if mpp < 2:
                a = a.resize((w, h), Image.BOX)
            a = np.asarray(a)[max(-r, 0):, max(-c, 0):]
            t = im[max(r, 0):r + h, max(c, 0):c + w]
            a = a[:t.shape[0], :t.shape[1]]
            # (Past the province the picture is white; so is new snow within it.)
            ok = (a.min(-1) < 253) | ~beyond[max(r, 0):r + h, max(c, 0):c + w][:t.shape[0], :t.shape[1]]
            t[ok] = a[ok]
    keep("photo", im)
    log(f"[rangeland] photo over {(im.max(-1) > 0).mean():.0%}")


# ------------------------------------------------------------------ what is seen

PIXEL = 0.00064         # a point of the picture, radians: 44 degrees over a phone's 1206 lines
OWN = 700.0             # nearer than this the road's own tiles are drawn (`AlpsStreamer.pick`), at every quality
SEEN = 20               # metres a cell of the maps below


def air_length(alt):
    """`AlpsWeather.airLength`."""
    return math.exp(math.log(24000) + (math.log(900) - math.log(24000)) * float(B.smooth(1720, 2560, alt)))


def step_rangelook(log):
    """need.npy: how large a point of the picture is on the ground there, metres, from the nearest place on the road that sees
    it (haze counting as distance); infinite where none does. worth.npy: how much of the riders' view it fills, all told."""
    r = B.route()
    k = 4
    h = load("land")[::k, ::k].astype(np.float32)
    cell = CELL * k
    rows, cols = NR // int(SEEN / CELL), NC // int(SEEN / CELL)
    need, worth = np.full((rows, cols), np.inf, np.float32), np.zeros((rows, cols), np.float32)
    own = np.zeros((rows, cols), bool)
    q = int(B.T / SEEN)
    for i, j, _ in B.tile_list():
        a, b = int((N - (j + 1) * B.T) / SEEN), int((i * B.T - W) / SEEN)
        own[a:a + q, b:b + q] = True
    az = np.arange(0, 2 * math.pi, 2 * math.pi / 4096)
    d = [60.0]
    while d[-1] < 24000:
        d.append(d[-1] + max(cell, d[-1] * 0.004))
    d = np.array(d)
    sin, cos = np.sin(az)[:, None], np.cos(az)[:, None]
    for s in range(0, len(r.s), 100):
        air = air_length(r.z[s])
        dd = d[d < min(24000, 3.2 * air)]
        x, y = r.e[s] + sin * dd, r.n[s] + cos * dd
        c, a = (x - W) / cell, (N - y) / cell
        off = (c < 0) | (a < 0) | (c > h.shape[1] - 2) | (a > h.shape[0] - 2)
        c, a = np.clip(c, 0, h.shape[1] - 2), np.clip(a, 0, h.shape[0] - 2)
        ci, ai = c.astype(int), a.astype(int)
        fx, fy = (c - ci).astype(np.float32), (a - ai).astype(np.float32)
        v = (h[ai, ci] * (1 - fx) + h[ai, ci + 1] * fx) * (1 - fy) + (h[ai + 1, ci] * (1 - fx) + h[ai + 1, ci + 1] * fx) * fy
        up = np.where(off, -9, (v - r.z[s] - 5.0) / dd)          # (an eye a little higher than any that rides)
        top = np.maximum.accumulate(up, 1)
        before = np.concatenate([np.full((len(az), 1), -9.0), top[:, :-1]], 1)
        gain = np.clip(up, -0.8, 1.2) - np.clip(before, -0.8, 1.2)
        seen = (gain > 0) & (dd > 60)
        i, j = np.nonzero(seen)
        rr, cc = (a[i, j] * cell / SEEN).astype(int), (c[i, j] * cell / SEEN).astype(int)
        rr, cc = np.minimum(rr, rows - 1), np.minimum(cc, cols - 1)
        far = dd[j]
        ok = ~own[rr, cc] | (far > OWN)
        rr, cc, far, i, j = rr[ok], cc[ok], far[ok], i[ok], j[ok]
        clear = np.exp(-far / air)
        # A rider looks up the road more than back down it.
        ahead = math.atan2(r.e[min(s + 40, len(r.e) - 1)] - r.e[s], r.n[min(s + 40, len(r.n) - 1)] - r.n[s])
        w = 0.35 + 0.65 * np.clip(np.cos(az[i] - ahead) * 1.4, 0, 1)
        np.add.at(worth, (rr, cc), gain[i, j] * clear * w)
        np.minimum.at(need, (rr, cc), (far * PIXEL / (0.15 + 0.85 * clear)).astype(np.float32))
    keep("need", need); keep("worth", worth)
    see = np.isfinite(need)
    log(f"[rangelook] {see.sum() * SEEN ** 2 / 1e6:.0f} km2 seen; a point of the picture there: "
        f"{np.percentile(need[see], [5, 25, 50, 75, 95]).round(1)} m")


# ------------------------------------------------------------------ light

def moved(a, dr, dc):
    """a[r + dr, c + dc], bilinear, its edges held."""
    r0, c0 = math.floor(dr), math.floor(dc)
    fr, fc = dr - r0, dc - c0
    n, m = a.shape
    rr = [np.clip(np.arange(n) + r0 + k, 0, n - 1) for k in (0, 1)]
    cc = [np.clip(np.arange(m) + c0 + k, 0, m - 1) for k in (0, 1)]
    out = 0
    for kr, wr in ((0, 1 - fr), (1, fr)):
        q = a[rr[kr]]
        for kc, wc in ((0, 1 - fc), (1, fc)):
            if wr * wc > 0:
                out = out + q[:, cc[kc]] * np.float32(wr * wc)
    return out


def over_sun(h, cell, az, el, reach=3200.0):
    """How far a place stands above (below: negative) the shadow that the land towards the sun throws there, metres. Each
    round looks twice as far as the one before, from what that found."""
    t, dc, dr = math.tan(math.radians(el)), math.sin(math.radians(az)), -math.cos(math.radians(az))
    k = 1.4
    top = moved(h, dr * k, dc * k) - np.float32(k * cell * t)
    while k * cell < reach:
        top = np.maximum(top, moved(top, dr * k, dc * k) - np.float32(k * cell * t))
        k *= 2
    return h - top


def sky_seen(h, cell):
    """The share of the sky's light that reaches a place past the land round it (0-1), half of it measured from the slope
    it lies on: a gully in a face is dark even though all of the face looks out over the valley."""
    gy, gx = np.gradient(h, cell)
    out = np.zeros_like(h)
    for a in np.arange(16) / 16 * 2 * math.pi:
        dr, dc = -math.cos(a), math.sin(a)
        t = np.zeros_like(h)
        for q in (1.5, 3, 5, 9, 16, 28, 50, 90, 160):
            t = np.maximum(t, (moved(h, round(dr * q), round(dc * q)) - h) / (cell * math.hypot(round(dr * q), round(dc * q))))
        own = np.maximum(gx * dc + gy * dr, 0)
        out += 0.5 / (1 + t * t) + 0.5 / (1 + np.maximum(t - own, 0) ** 2)
    return out / 16


def step_rangelight(log):
    """sun.npy, sky.npy (0-255, 2.5 and 5 m): the sun's and the sky's light at every place, for the sun of `AlpsWeather`."""
    h = load("land")
    # (At the middle of four heights, as the photo's points are.)
    sun = np.zeros((NR, NC), np.uint8)
    m, step = 1300, 2048
    for r in range(0, NR, step):
        for c in range(0, NC, step):
            r0, c0 = max(r - m, 0), max(c - m, 0)
            q = np.array(h[r0:min(r + step + m, NR) + 1, c0:min(c + step + m, NC) + 1], np.float32)
            q = (q[1:, 1:] + q[:-1, 1:] + q[1:, :-1] + q[:-1, :-1]) / 4
            v = over_sun(q, CELL, 125, 47)[r - r0:r - r0 + step, c - c0:c - c0 + step]
            sun[r:r + step, c:c + step][:v.shape[0], :v.shape[1]] = np.round(np.clip(0.5 + v / 3.0, 0, 1) * 255)
    keep("sun", sun)
    sky = np.zeros((NR // 2, NC // 2), np.uint8)
    m, step = 170, 2048
    for r in range(0, NR // 2, step):
        for c in range(0, NC // 2, step):
            r0, c0 = max(r - m, 0), max(c - m, 0)
            q = np.array(h[r0 * 2:min(r + step + m, NR // 2) * 2 + 1, c0 * 2:min(c + step + m, NC // 2) * 2 + 1], np.float32)
            q = q[1::2, 1::2]
            v = sky_seen(q, CELL * 2)[r - r0:r - r0 + step, c - c0:c - c0 + step]
            sky[r:r + step, c:c + step][:v.shape[0], :v.shape[1]] = np.round(np.clip(v, 0, 1) * 255)
    keep("sky", sky)
    log(f"[rangelight] in the sun {sun.mean() / 255:.0%}, sky seen {np.percentile(sky, [5, 50, 95]) / 255}")


# ------------------------------------------------------------------ snow

def noise(period, seed, r, c, cell, octaves=3):
    """Rolling noise about 0, deviation about 1, `period` metres its largest wave, at rows and columns of a grid of `cell`."""
    from scipy.ndimage import map_coordinates
    rng, out, total = np.random.default_rng(seed), 0, 0
    for k in range(octaves):
        g = rng.standard_normal((256, 256)).astype(np.float32)
        f = cell / (period / 2 ** k) * 2
        yy, xx = np.meshgrid((r * f + 11.3 * k) % 256, (c * f + 5.7 * k) % 256, indexing="ij")
        w = 0.55 ** k
        out = out + w * map_coordinates(g, [yy, xx], order=2, mode="grid-wrap", prefilter=False)
        total += w * w * 0.35
    return (out / math.sqrt(total)).astype(np.float32)


def wide_view(a, n):
    """A grid n times as fine, bilinear: the middles of its cells between those of `a`."""
    from scipy.ndimage import zoom
    return zoom(a, n, order=1, mode="nearest", grid_mode=True)


def runoff(h, cell, rounds=260):
    """How many cells' avalanches and meltwater pass each place, spread over its lower neighbours by how steep the way is."""
    n, m = h.shape
    ways, total = [], 0
    pad = np.pad(h, 1, mode="edge")
    for dr in (-1, 0, 1):
        for dc in (-1, 0, 1):
            if dr or dc:
                w = np.maximum(h - pad[1 + dr:1 + dr + n, 1 + dc:1 + dc + m], 0) / (cell * math.hypot(dr, dc))
                w = w ** 4
                ways.append((dr, dc, w)); total = total + w
    ways = [(dr, dc, (w / np.maximum(total, 1e-9)).astype(np.float32)) for dr, dc, w in ways]
    a = np.ones_like(h)
    for _ in range(rounds):
        b = np.zeros((n + 2, m + 2), np.float32) + 0
        for dr, dc, w in ways:
            b[1 + dr:1 + dr + n, 1 + dc:1 + dc + m] += a * w
        a = 1 + b[1:-1, 1:-1]
    return a


def ice_map():
    """Mapped glaciers on the 10 m grid, 0-1."""
    from PIL import Image, ImageDraw
    from pyproj import Transformer
    tr = Transformer.from_crs(4326, 25832, always_xy=True)
    im = Image.new("L", (NC // 4, NR // 4))
    d = ImageDraw.Draw(im)
    for hole in (False, True):
        for el in json.loads((B.CACHE / "osm_context.json").read_text())["elements"]:
            if el.get("tags", {}).get("natural") != "glacier":
                continue
            rings = [el["geometry"]] if "geometry" in el and not hole else \
                [m["geometry"] for m in el.get("members", []) if (m.get("role") == "inner") == hole and "geometry" in m]
            for g in rings:
                if len(g) > 3:
                    e, n = tr.transform([p["lon"] for p in g], [p["lat"] for p in g])
                    d.polygon([((x - W) / 10, (N - y) / 10) for x, y in zip(e, n)], fill=0 if hole else 255)
    return np.asarray(im, np.float32) / 255


def step_rangesnow(log):
    """snow.npy: how readily snow lies, 0-255, its edge at 128. `AlpsShaders.alSnow` says how much there is at a height; this
    says where: on ledges and in gullies before ribs and faces, in tongues below the couloirs, everywhere on the glaciers but
    where they break."""
    from scipy.ndimage import gaussian_filter
    land, roof = load("land"), load("roof")
    # At 10 m: where things run to, where the land is hollow, and how steep it is as a whole.
    h = np.array(land[2:-1:4, 2:-1:4], np.float32) - np.array(roof[2:-1:4, 2:-1:4], np.float32) * 0.1
    gy, gx = np.gradient(gaussian_filter(h, 2.5), 10.0)
    broad = 1 / np.sqrt(1 + gx * gx + gy * gy)
    hollow = np.clip((gaussian_filter(h, 3.5) - gaussian_filter(h, 1)) / 5, -1, 1)
    basin = np.clip((gaussian_filter(h, 11) - gaussian_filter(h, 3.5)) / 14, -1, 1)
    run = np.log10(runoff(h, 10.0))
    tongue = gaussian_filter(B.smooth(1.5, 2.7, run), 0.7) * B.smooth(0.62, 0.80, broad)
    ice = gaussian_filter(ice_map(), 1.2)
    # The sun wears it down on the slopes that face it, and the wind (from the north-west) carries it over the crests.
    sunny = np.clip((-gx * 0.57 + gy * 0.40) * -1, -1, 1)
    lee = np.clip(gx * 0.7 - gy * 0.7, -1, 1) * -1
    del gx, gy
    out = np.zeros((NR, NC), np.uint8)
    for b in bands(NR, 512):
        q = slice(b.start // 4, b.stop // 4)
        a = slice(max(q.start - 2, 0), min(q.stop + 2, len(h)))
        up = lambda g: wide_view(g[a], 4)[(q.start - a.start) * 4:][:b.stop - b.start]
        t = np.array(land[b.start:b.stop + 1], np.float32) - np.array(roof[b.start:b.stop + 1], np.float32) * 0.1
        gx = (t[:-1, 1:] + t[1:, 1:] - t[:-1, :-1] - t[1:, :-1]) / (2 * CELL)
        gz = (t[1:, :-1] + t[1:, 1:] - t[:-1, :-1] - t[:-1, 1:]) / (2 * CELL)
        fine = 1 / np.sqrt(1 + gx * gx + gz * gz)
        alt = (t[1:, 1:] + t[:-1, :-1]) / 2
        r, c = np.arange(b.start, b.stop) + 0.5, np.arange(NC) + 0.5
        n1, n2 = noise(260, 5, r, c, CELL), noise(38, 6, r, c, CELL, 4)
        tg, gl = up(tongue), up(ice)
        amount = B.smooth(1930, 2560, alt + n1 * 55 + 330 * tg + 160 * up(sunny) * -1 * 0.5)
        lies = 0.72 * B.smooth(0.44, 0.80, fine) + 0.28 * B.smooth(0.52, 0.84, up(broad))
        lies = lies + 0.20 * up(hollow) + 0.16 * up(basin) + 0.05 * up(lee) + 0.075 * n2 + 0.16 * tg
        # (Firn is a metre and more deep: only its breaks and seracs show.)
        lies = np.maximum(lies, gl * (0.55 + 0.75 * B.smooth(0.50, 0.72, fine)) + 0.05 * n2)
        need = np.interp(amount, [0, 0.03, 0.10, 0.25, 0.55, 1.0], [1.6, 1.22, 1.05, 0.88, 0.58, 0.40])
        out[b] = np.round(np.clip(0.5 + (lies - need) * 0.75, 0, 1) * 255)
    keep("snow", out)
    keep("ice", np.round(ice * 255).astype(np.uint8))
    high = np.array(land[1:-1:8, 1:-1:8])
    s = out[::8, ::8][:len(high), :high.shape[1]] > 128
    log("[rangesnow] cover by height: " + ", ".join(f"{z} m {s[(high > z) & (high < z + 200)].mean():.0%}" for z in range(1800, 3600, 200)))


# ------------------------------------------------------------------ colour

LUM = np.array([0.2126, 0.7152, 0.0722], np.float32)


def linear(a):
    a = np.asarray(a, np.float32) / 255
    return np.where(a <= 0.04045, a / 12.92, ((a + 0.055) / 1.055) ** 2.4).astype(np.float32)


def unshaded(p, sun, wood):
    """The photo with its shadows opened: what lies in one is brought, colour by colour, to the brightness and spread of the
    same kind of ground beside it in the sun. (Its sun stood within a few degrees of the ride's, by luck: where that fails the
    app has shade too.) Where it is dark and blue there is shade, whatever the land's model says; edges must be the photo's own."""
    l = p @ LUM
    blue = (p[..., 2] + 0.004) / (p[..., 0] + 0.004)
    shade = B.smooth(1.12, 1.7, blue) * B.smooth(0.22, 0.07, l)
    shade = np.clip(shade + (1 - sun) * 0.6 * B.smooth(0.14, 0.05, l), 0, 1)[..., None]
    rock = (np.array([-4.02, -3.73, -3.03]), np.array([-1.18, -1.15, -1.24]), 0.62)
    tree = (np.array([-4.20, -3.77, -3.65]), np.array([-3.00, -2.69, -3.10]), 0.85)
    logp = np.log(p + 0.002)
    out = 0
    for (dark, lit, keep_), w in ((rock, 1 - wood), (tree, wood)):
        out = out + ((logp - dark) * keep_ + lit) * w[..., None]
    return np.exp(logp * (1 - shade) + out * shade).astype(np.float32), shade[..., 0]


def step_rangecolour(log):
    """colour.npy: the ground's own colour, linear, a square root's 0-255: no light in it, no snow on it."""
    from scipy.ndimage import gaussian_filter
    land, crown, photo, sun = load("land"), load("crown"), load("photo"), load("sun")
    out = np.zeros((NR, NC, 3), np.uint8)
    # Beyond the survey: what lies at such a height and slope within it.
    z = np.array(land[4:-1:8, 4:-1:8], np.float32)
    gy, gx = np.gradient(z, 20.0)
    up = 1 / np.sqrt(1 + gx * gx + gy * gy)
    p = linear(photo[4::8, 4::8])[:len(z), :z.shape[1]]
    ok = (p.max(-1) > 0.01) & (np.array(sun[4::8, 4::8])[:len(z), :z.shape[1]] > 200)
    table = np.zeros((16, 6, 3), np.float32)
    zi, ui = np.clip((z - 800) // 200, 0, 15).astype(int), np.clip((up - 0.4) * 10, 0, 5).astype(int)
    for a in range(16):
        for b in range(6):
            k = ok & (zi == a) & (ui == b)
            table[a, b] = np.median(p[k], 0) if k.sum() > 30 else (0.2, 0.2, 0.17)
    for b in bands(NR, 512):
        lo, hi = max(b.start - 16, 0), min(b.stop + 16, NR)
        t = np.array(land[lo:hi + 1], np.float32)
        cr = np.array(crown[lo:hi + 1], np.float32)
        gx = (t[:-1, 1:] + t[1:, 1:] - t[:-1, :-1] - t[1:, :-1]) / (2 * CELL)
        gz = (t[1:, :-1] + t[1:, 1:] - t[:-1, :-1] - t[:-1, 1:]) / (2 * CELL)
        ln = np.sqrt(1 + gx * gx + gz * gz)
        up, alt = 1 / ln, t[1:, 1:]
        wood = B.smooth(6, 16, gaussian_filter(cr[1:, 1:], 1.5))
        p = linear(photo[lo:hi])
        r, c = np.arange(lo, hi) + 0.5, np.arange(NC) + 0.5
        n1 = noise(60, 9, r, c, CELL, 4)
        none = p.max(-1) < 0.004
        if none.any():
            wz, wu = np.clip((alt + n1 * 60 - 800) // 200, 0, 15).astype(int), np.clip((up - 0.4) * 10 + n1 * 0.4, 0, 5).astype(int)
            p = np.where(gaussian_filter(none.astype(np.float32), 2)[..., None] > 0.03, table[wz, wu] * np.exp(n1 * 0.18)[..., None], p)
        v = np.array(sun[lo:hi], np.float32) / 255
        # (Dark and in the sun, below the bare rock: that is scrub, not shade.)
        p, shade = unshaded(p, v, np.maximum(wood, B.smooth(2500, 2250, alt) * v))
        # Its own light and shade on the slopes, softened: the app's sun does that.
        facing = np.clip((-gx * 0.559 + 0.731 + gz * 0.391) / ln, 0, 1)
        light = 0.22 + 0.78 * facing / 0.731
        p = p / np.clip(light, 0.45, 1.5)[..., None] ** (0.65 * (1 - shade) * (1 - 0.6 * wood))[..., None]
        l = p @ LUM
        plant = np.maximum(B.smooth(0.20, 0.42, 1 - p[..., 2] / np.maximum((p[..., 0] + p[..., 1]) / 2, 1e-3)) * B.smooth(2950, 2700, alt), wood)
        # The picture was brightened for print. Turf sends back a tenth of the light, dolomite a third.
        k = 0.66 + (0.42 - 0.66) * plant
        dst = l * k
        # A wood is dark all over: its crowns' own light and shade are the shader's.
        dst = dst + (0.027 * (np.maximum(l, 1e-3) / 0.07) ** 0.35 - dst) * wood
        dst = np.where(dst > 0.30, 0.30 + (dst - 0.30) * 0.45, dst)
        # Above the trees turf, heath and scrub run into one another, olive and brown.
        heath = plant * (1 - wood) * B.smooth(1850, 2100, alt)
        dst = dst + (0.062 * (np.maximum(dst, 1e-3) / 0.062) ** 0.65 - dst) * heath
        hue = p / np.maximum(l, 1e-4)[..., None]
        turf = np.array([0.88, 1.0, 0.44], np.float32) / 0.934
        turf = turf + (np.array([1.08, 0.98, 0.56], np.float32) / 0.971 - turf) * heath[..., None]
        stone = np.array([1.03, 1.0, 0.93], np.float32) / 1.0013
        pine = np.array([0.62, 1.0, 0.46], np.float32) / 0.880
        ice = B.smooth(1.12, 1.35, p[..., 2] / np.maximum(p[..., 0], 1e-3)) * B.smooth(0.18, 0.35, l)
        hue = hue + (turf - hue) * (0.55 * plant)[..., None] + (stone - hue) * (0.65 * (1 - plant) * (1 - ice))[..., None]
        hue = hue + (pine - hue) * (0.6 * wood)[..., None]
        q = np.clip(hue * dst[..., None], 0, 1)
        out[b] = np.round(np.sqrt(q[b.start - lo:b.stop - lo]) * 255)
    keep("colour", out)
    log(f"[rangecolour] mean {(out[::16, ::16].astype(np.float32) / 255).mean((0, 1)).round(2)}")


# ------------------------------------------------------------------ shape

STEP = 5.0                      # the mesh's finest spacing
SIDE = int(SQUARE / STEP)       # 256 steps a square
FAR_FROM, NEAR_FROM = 1536.0, 450.0         # the coarser mesh is for squares beyond this (`AlpsGround.select`), the finer from here


def bends(h, slack):
    """Which points of a grid the mesh needs, so that it nowhere lies further from the land than `slack` (metres, per point).
    Right-angled triangles halved again and again: a point may only be there if the two that its halving leans on are, so the
    worst of what hangs on it counts for it too, and no triangle ends in the middle of another's edge."""
    err = np.zeros(h.shape, np.float32)
    s = 2
    while s <= SIDE:
        m = s // 2
        down, over = err[m::s, ::s], err[::s, m::s]         # the middles of the squares' sides
        np.maximum(down, np.abs(h[m::s, ::s] - (h[0:-1:s, ::s] + h[s::s, ::s]) / 2) / slack[m::s, ::s], out=down)
        np.maximum(over, np.abs(h[::s, m::s] - (h[::s, 0:-1:s] + h[::s, s::s]) / 2) / slack[::s, m::s], out=over)
        if s > 2:
            small = np.pad(err[m // 2::m, m // 2::m], 1)       # the middles of the squares half as large
            for part, r0, c0 in ((down, 1, 0), (over, 0, 1)):
                r, c = np.ix_(np.arange(r0, r0 + 2 * part.shape[0], 2), np.arange(c0, c0 + 2 * part.shape[1], 2))
                for a in (small[r, c], small[r, c + 1], small[r + 1, c], small[r + 1, c + 1]):
                    np.maximum(part, a, out=part)
        mid = err[m::s, m::s]
        i, j = np.indices(mid.shape)
        one, two = h[0:-1:s, 0:-1:s] + h[s::s, s::s], h[0:-1:s, s::s] + h[s::s, 0:-1:s]
        np.maximum(mid, np.abs(h[m::s, m::s] - np.where((i + j) % 2 == 0, one, two) / 2) / slack[m::s, m::s], out=mid)
        for a in (down[:, :-1], down[:, 1:], over[:-1], over[1:]):
            np.maximum(mid, a, out=mid)
        # (No triangle reaches over the edge of a picture, 640 m, nor over that of one of the road's tiles, 320.)
        if s >= SIDE // 2:
            for a in (down, over, mid):
                a[:] = 1e9
        s *= 2
    out = err > 1
    out[::SIDE // 4, ::SIDE // 4] = True
    return out


def shape():
    """The mesh's points: 0 none, 1 near by only, 2 in both, and the heights they stand at."""
    from scipy.ndimage import minimum_filter
    h = np.array(load("land")[::2, ::2], np.float32)
    gy, gx = np.gradient(h[::4, ::4], STEP * 4)
    lean = 1 / np.sqrt(1 + gx * gx + gy * gy)
    need = minimum_filter(load("need"), 3)
    out = np.zeros(h.shape, np.uint8)
    for level, floor, points in ((2, FAR_FROM * PIXEL, 1.25), (1, NEAR_FROM * PIXEL, 2.0)):
        slack = np.minimum(np.maximum(need, floor) * points, 25.0)
        slack = np.pad(slack, ((0, 1), (0, 1)), mode="edge") / lean
        slack = np.repeat(np.repeat(slack, 4, 0), 4, 1)[:h.shape[0], :h.shape[1]]
        out[bends(h, slack) & (out == 0)] = level
    return out, h


# ------------------------------------------------------------------ pictures

PX, RIM = 256, 8                # points across a picture's own ground, and of its neighbours' round it
LAYERS = 175                    # pictures in all


def choose(log):
    """The pictures: (row, column, size) in units of 640 m from the north-west corner, size 1, 2 or 4 (2.5, 5 or 10 m a point),
    and which one each 640 m has. The places that fill most of the view get the fine ones, as far as `LAYERS` go."""
    import heapq
    need, worth = load("need"), load("worth")
    q = int(640 / SEEN)
    rows, cols = ROWS * 2, COLS * 2
    see = np.isfinite(need).reshape(rows, q, cols, q).any((1, 3))
    def gain(r, c, size):
        n, w = need[r * q:(r + size) * q, c * q:(c + size) * q], worth[r * q:(r + size) * q, c * q:(c + size) * q]
        return float((w * np.log2(np.clip(size * 2.5 / np.maximum(n, 0.01), 1, 2))).sum())
    def cells(r, c, size):
        return see[r:r + size, c:c + size]
    have = {(r, c, 4) for r in range(0, rows, 4) for c in range(0, cols, 4) if cells(r, c, 4).any()}
    heap = [(-gain(*k) / 3, k) for k in have]
    heapq.heapify(heap)
    while heap and len(have) < LAYERS - 3:
        g, (r, c, size) = heapq.heappop(heap)
        if size == 1 or g == 0:
            continue
        half = size // 2
        parts = [(r + a, c + b, half) for a in (0, half) for b in (0, half) if r + a < rows and c + b < cols and cells(r + a, c + b, half).any()]
        have |= set(parts)
        # (What cannot be seen of it keeps the coarse one, if there is such a part.)
        if all(cells(r + a, c + b, half).any() for a in (0, half) for b in (0, half) if r + a < rows and c + b < cols):
            have.discard((r, c, size))
        for k in parts:
            heapq.heappush(heap, (-gain(*k) / 3, k))
    layers = sorted(have)
    which = np.full((rows, cols), -1, int)
    for size in (4, 2, 1):
        for k, (r, c, s) in enumerate(layers):
            if s == size:
                which[r:r + s, c:c + s] = np.where(cells(r, c, s) | (which[r:r + s, c:c + s] < 0), k, which[r:r + s, c:c + s])
    log(f"[rangepack] {len(layers)} pictures: {[sum(s == n for *_, s in layers) for n in (1, 2, 4)]} at 2.5, 5 and 10 m a point")
    return layers, which


def picture(a, r, c, size, level, cell=CELL):
    """The mean of a map over each point of a picture's mip `level`, its rim included."""
    k = int(size * 2 ** level * CELL / cell)
    n, rim = PX >> level, RIM >> level
    y0, x0 = int(r * 640 / cell) - rim * k, int(c * 640 / cell) - rim * k
    w = (n + 2 * rim) * k
    yy, xx = np.clip(np.arange(y0, y0 + w), 0, a.shape[0] - 1), np.clip(np.arange(x0, x0 + w), 0, a.shape[1] - 1)
    b = np.asarray(a[yy[0]:yy[-1] + 1, xx[0]:xx[-1] + 1])[np.ix_(yy - yy[0], xx - xx[0])].astype(np.float32)
    return b.reshape(n + 2 * rim, k, n + 2 * rim, k, -1).mean((1, 3))


def halved(a):
    """The next mip, down to a few points, where the rim has shrunk to nothing."""
    n = len(a) // 2 * 2
    return a[:n, :n].reshape(n // 2, 2, n // 2, 2, -1).mean((1, 3))


def eac():
    """`eac.c`, compiled into the cache."""
    import ctypes
    import subprocess
    from pathlib import Path
    src, lib = Path(__file__).with_name("eac.c"), D / "eac.dylib"
    if not lib.exists() or lib.stat().st_mtime < src.stat().st_mtime:
        subprocess.run(["xcrun", "clang", "-O3", "-shared", "-o", str(lib), str(src)], check=True)
    f = ctypes.CDLL(str(lib)).eac_rg
    f.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_void_p]
    def encode(a):
        a = np.ascontiguousarray(np.round(np.clip(a, 0, 1) * 2047).astype(np.uint16))
        out = np.empty(((a.shape[0] + 3) // 4) * ((a.shape[1] + 3) // 4) * 16, np.uint8)
        f(a.ctypes.data, a.shape[1], a.shape[0], out.ctypes.data)
        return out.tobytes()
    return encode


def astc_many(pictures):
    """Square RGBA pictures of one size as ASTC 4 x 4 blocks: laid side by side in one sheet for the system's encoder, then
    dealt out again. (Its error is weighed by alpha, so alpha is high where the colour matters.)"""
    import subprocess
    import tempfile
    from pathlib import Path
    from PIL import Image
    n = pictures[0].shape[0]
    b = (n + 3) // 4
    across = 16
    down = -(-len(pictures) // across)
    sheet = np.zeros((down * b * 4, across * b * 4, 4), np.uint8)
    hold = np.minimum(np.arange(b * 4), n - 1)
    for k, p in enumerate(pictures):
        y, x = k // across * b * 4, k % across * b * 4
        sheet[y:y + b * 4, x:x + b * 4] = p[np.ix_(hold, hold)]
    with tempfile.TemporaryDirectory() as t:
        png, out = Path(t) / "a.png", Path(t) / "a.astc"
        # ImageIO writes the rows bottom first.
        Image.fromarray(sheet[::-1]).save(png, compress_level=1)
        subprocess.run(["sips", "-s", "format", "astc", str(png), "--out", str(out)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        d = out.read_bytes()
    assert d[4] == 4 and d[5] == 4 and len(d) - 16 == down * b * across * b * 16
    a = np.frombuffer(d, np.uint8, offset=16).reshape(down * b, across * b, 16)
    return [a[k // across * b:(k // across + 1) * b, k % across * b:(k % across + 1) * b].tobytes() for k in range(len(pictures))]


def write_pictures(name, kind, levels):
    """`CJAY`: u32 kind (0 ASTC 4 x 4 sRGB, 1 EAC RG11), points a side, layers, levels; then the layers of each level in turn."""
    side = levels[0][0]
    body = b"".join(b"".join(l[1]) for l in levels)
    (B.OUT / name).write_bytes(b"CJAY" + struct.pack("<IIII", kind, side, len(levels[0][1]), len(levels)) + body)
    return len(body)


def step_rangecover(log):
    """cover.bin, for the ground near the road, on terrain_near's grid: the same snow, and how much of it is under trees."""
    from scipy.ndimage import gaussian_filter
    w, _, _, n = B.FINE10
    a, b = slice(int((N - n) / CELL), int((N - B.FINE10[1]) / CELL)), slice(int((w - W) / CELL), int((B.FINE10[2] - W) / CELL))
    ten = lambda m: m.reshape(m.shape[0] // 4, 4, m.shape[1] // 4, 4).mean((1, 3))
    snow = ten(np.array(load("snow")[a, b], np.float32))
    trees = gaussian_filter(ten((np.array(load("crown")[:-1, :-1][a, b]) > 30).astype(np.float32)), 0.6) * 255
    # (In few steps, and only where the road's own tiles lie: a fifth of the size.)
    keep_ = np.zeros(snow.shape, bool)
    for i, j, _ in B.tile_list():
        x, y = round((i * B.T - w) / 10), round((n - (j + 1) * B.T) / 10)
        keep_[max(y - 2, 0):y + 34, max(x - 2, 0):x + 34] = True
    planes = (np.round(np.stack([snow / 6, trees / 15])) * [[[6]], [[15]]] * keep_).clip(0, 255).astype(np.uint8)
    size = (B.OUT / "cover.bin").write_bytes(b"CJAV" + struct.pack("<I", 1) + B.deflate(planes.tobytes()))
    log(f"[rangecover] {planes.shape[2]} x {planes.shape[1]}, trees over {trees.mean() / 255:.0%}, {size // 1000} KB")


def step_rangepack(log):
    layers, which = choose(log)
    # Shape.
    point, h = shape()
    head, blobs, off, count = [], [], 0, [0, 0]
    for r in range(ROWS):
        for c in range(COLS):
            w = which[r * 2:r * 2 + 2, c * 2:c * 2 + 2]
            see = np.isfinite(load("need")[r * 64:r * 64 + 64, c * 64:c * 64 + 64]).any()
            if not see:
                continue
            a = slice(r * SIDE, r * SIDE + SIDE + 1), slice(c * SIDE, c * SIDE + SIDE + 1)
            p, z = point[a], h[a]
            k = p > 0
            base = math.floor(z[k].min())
            v = np.round((z[k] - base) * 20).astype(np.int64)
            assert v.max() < 65536
            d = np.diff(v, prepend=0)
            d = ((d << 1) ^ (d >> 63)).astype(np.uint32)
            b = B.deflate(p.tobytes() + (d & 255).astype("u1").tobytes() + (d >> 8 & 255).astype("u1").tobytes() + (d >> 16).astype("u1").tobytes())
            head.append(struct.pack("<hhfIII4H", c + I0, J1 - r, base, len(v), off, len(b), *(int(x) if x >= 0 else 0 for x in w.ravel())))
            blobs.append(b); off += len(b)
            count[0] += int((p == 2).sum()); count[1] += len(v)
    table = b"".join(struct.pack("<hhH", c + I0 * 2, J1 * 2 + 1 - r - (s - 1), s) for r, c, s in layers)
    (B.OUT / "range.bin").write_bytes(b"CJAR" + struct.pack("<III", 1, len(head), len(layers)) + b"".join(head) + table + b"".join(blobs))
    log(f"[rangepack] {len(head)} squares, {count[0]} points from afar and {count[1]} near by, {(B.OUT / 'range.bin').stat().st_size // 1000} KB")
    # Pictures: the ground's colour with (in alpha, 0.2 to 1: the encoder drops the colour where it is 0) how bare of snow it is; the way it faces; and at half the size, sun and sky.
    encode = eac()
    land, colour, snow, sun, sky = load("land"), load("colour"), load("snow"), load("sun"), load("sky")
    look, lie, light = [], [], []
    for k, (r, c, size) in enumerate(layers):
        look.append(np.concatenate([picture_sq(colour, r, c, size), 1 - picture(snow, r, c, size, 0) / 255 * 0.8], -1))
        lie.append(facing(land, r, c, size))
        light.append(np.concatenate([picture(sun, r, c, size, 1), picture(sky, r, c, size, 1, CELL * 2)], -1) / 255)
    sizes = {}
    for name, kind, maps, levels in (("range_look.tex", 0, look, 6), ("range_lie.tex", 1, lie, 6), ("range_light.tex", 1, light, 5)):
        out = []
        for l in range(levels):
            if l:
                maps = [halved(m) for m in maps]
            if kind == 0:
                f = lambda m: np.concatenate([np.where(m[..., :3] <= 0.0031308, m[..., :3] * 12.92, 1.055 * np.maximum(m[..., :3], 0) ** (1 / 2.4) - 0.055), m[..., 3:]], -1)
                data = astc_many([np.round(np.clip(f(m), 0, 1) * 255).astype(np.uint8) for m in maps])
            else:
                data = [encode(m * 0.5 + 0.5 if name == "range_lie.tex" else m) for m in maps]
            out.append((maps[0].shape[0], data))
        sizes[name] = write_pictures(name, kind, out)
    log("[rangepack] " + ", ".join(f"{n} {v / 1e6:.1f} MB" for n, v in sizes.items()))


def picture_sq(a, r, c, size):
    """`picture` of a map kept as square roots, back in the light's own measure."""
    k, n = size, PX + 2 * RIM
    y0, x0 = r * 256 - RIM * k, c * 256 - RIM * k
    yy, xx = np.clip(np.arange(y0, y0 + n * k), 0, a.shape[0] - 1), np.clip(np.arange(x0, x0 + n * k), 0, a.shape[1] - 1)
    b = (np.asarray(a[yy[0]:yy[-1] + 1, xx[0]:xx[-1] + 1])[np.ix_(yy - yy[0], xx - xx[0])].astype(np.float32) / 255) ** 2
    return b.reshape(n, k, n, k, 3).mean((1, 3))


def facing(land, r, c, size):
    """East and south parts of the ground's normal at each point of a picture, woods' roof and all."""
    k, n = size, PX + 2 * RIM
    y0, x0 = r * 256 - RIM * k, c * 256 - RIM * k
    yy, xx = np.clip(np.arange(y0, y0 + n * k + 1), 0, land.shape[0] - 1), np.clip(np.arange(x0, x0 + n * k + 1), 0, land.shape[1] - 1)
    h = np.asarray(land[yy[0]:yy[-1] + 1, xx[0]:xx[-1] + 1])[np.ix_(yy - yy[0], xx - xx[0])].astype(np.float32)
    gx = (h[:-1, 1:] + h[1:, 1:] - h[:-1, :-1] - h[1:, :-1]) / (2 * CELL)
    gz = (h[1:, :-1] + h[1:, 1:] - h[:-1, :-1] - h[:-1, 1:]) / (2 * CELL)
    ln = np.sqrt(1 + gx * gx + gz * gz)
    v = np.stack([-gx / ln, -gz / ln], -1)
    return v.reshape(n, k, n, k, 2).mean((1, 3))


STEPS = {"rangeland": step_rangeland, "rangelook": step_rangelook, "rangelight": step_rangelight, "rangesnow": step_rangesnow,
         "rangecolour": step_rangecolour, "rangecover": step_rangecover, "rangepack": step_rangepack}
