"""Trees, buildings, the wider aerial photo and course.json for the Stelvio (steps of stelvio_build.py)."""
from __future__ import annotations

import json
import math
import struct
from datetime import date

import numpy as np

import stelvio_build as B
import stelvio_route as R

T, OI, OJ, ORIGIN = B.T, B.OI, B.OJ, B.ORIGIN
SPRUCE, LARCH, AROLLA, BROADLEAF, MUGO = range(5)


# ------------------------------------------------------------------ trees

def footprints():
    """Mapped building outlines as (ring e/n, tags), outer rings only."""
    if "rings" in B._store:
        return B._store["rings"]
    from pyproj import Transformer
    tr = Transformer.from_crs(4326, 25832, always_xy=True)
    out = []
    for el in json.loads((B.CACHE / "osm_context.json").read_text())["elements"]:
        t = el.get("tags", {})
        if "building" not in t or t["building"] in ("no", "ruins"):
            continue
        geoms = [el["geometry"]] if el["type"] == "way" and "geometry" in el else \
            [m["geometry"] for m in el.get("members", []) if m.get("role") == "outer" and "geometry" in m]
        for g in geoms:
            if len(g) < 4:
                continue
            e, n = tr.transform([p["lon"] for p in g], [p["lat"] for p in g])
            ring = np.c_[e, n]
            if np.hypot(*(ring[0] - ring[-1])) < 0.1:
                ring = ring[:-1]
            if len(ring) >= 3:
                a = 0.5 * np.sum(ring[:, 0] * np.roll(ring[:, 1], -1) - np.roll(ring[:, 0], -1) * ring[:, 1])
                out.append((ring if a > 0 else ring[::-1], t, abs(a)))
    B._store["rings"] = out
    return out


def step_trees(log):
    from PIL import Image, ImageDraw
    from scipy.ndimage import gaussian_filter, maximum_filter
    r = B.route()
    dtm, dsm = B.lidar(), B.lidar("DigitalElevationModel-2.5m")
    chm = np.clip(np.nan_to_num(dsm - dtm), 0, 45)
    # Roofs out of the canopy.
    H, W = chm.shape
    m = Image.new("L", (W, H))
    d = ImageDraw.Draw(m)
    for ring, _, _ in footprints():
        d.polygon([((e - R.FGRID[0]) / 2.5, (R.FGRID[3] - n) / 2.5) for e, n in ring], fill=1)
    chm[maximum_filter(np.asarray(m), 3) > 0] = 0
    photo, clr = R.Photo(), B.Clearance(r)
    rng = np.random.default_rng(48)
    peak = (chm == maximum_filter(chm, 3)) & (chm > 2.4)
    scrub = (gaussian_filter(chm, 0.8) > 0.7) & (chm <= 2.4) & (chm > 0.5)
    head, blobs, off, tally = [], [], 0, np.zeros(5, int)
    for i, j, dist in B.tile_list():
        c0, r0 = int((i * T - R.FGRID[0]) // 2.5), int((R.FGRID[3] - (j + 1) * T) // 2.5)
        w = slice(max(r0, 0), r0 + 129), slice(max(c0, 0), c0 + 129)
        rr, cc = np.nonzero(peak[w])
        h = chm[w][rr, cc]
        # Mugo pine and alder scrub: a sample of the low cover, as bushes.
        sr, sc = np.nonzero(scrub[w] & (rng.random(scrub[w].shape) < 0.45))
        rr, cc = np.r_[rr, sr], np.r_[cc, sc]
        h = np.r_[h, np.clip(chm[w][sr, sc] * 1.5, 0.9, 2.4)]
        e = R.FGRID[0] + (cc + w[1].start + 0.5 + rng.uniform(-0.42, 0.42, len(cc))) * 2.5
        n = R.FGRID[3] - (rr + w[0].start + 0.5 + rng.uniform(-0.42, 0.42, len(rr))) * 2.5
        c, _, _ = clr(e, n)
        ok = (c > 2.6 + 0.1 * h) & (e >= i * T) & (e < (i + 1) * T) & (n >= j * T) & (n < (j + 1) * T)
        e, n, h, c = e[ok], n[ok], h[ok], c[ok]
        if not len(e):
            continue
        z = R.sample(dtm, e, n)
        rgb = np.nanmean([photo.rgb(e + a, n + b) for a, b in ((0, 0), (1, 0), (-1, 0), (0, 1), (0, -1))], 0) / 255
        rgb = np.nan_to_num(rgb, nan=0.3)
        lum = rgb.mean(1)
        yellow = (rgb[:, 0] - rgb[:, 2]) / np.maximum(lum, 0.05)      # larch and leaves run warmer than spruce
        u = rng.random(len(e))
        pale = yellow + 0.6 * (lum - 0.33) + rng.normal(0, 0.05, len(e))
        larch = B.smooth(1250, 2050, z) * 0.55 + 0.1
        cut = np.quantile(pale, 0.5) if len(pale) > 40 else 0.3
        sp = np.full(len(e), SPRUCE)
        sp[(pale > max(cut, 0.22)) & (u < larch * 1.7)] = LARCH
        leafy = (pale > max(cut, 0.25)) & (z < 1350) & (u < 0.75 * (1 - B.smooth(1050, 1400, z)) + 0.1)
        sp[leafy] = BROADLEAF
        sp[(sp == SPRUCE) & (z > 1900) & (u < B.smooth(1900, 2080, z))] = AROLLA
        sp[(z > 2150) & (h > 2.4)] = np.where(u[(z > 2150) & (h > 2.4)] < 0.5, LARCH, AROLLA)
        low = h <= 2.4
        sp[low] = np.where(z[low] > 1500, MUGO, BROADLEAF)
        # Above the last trees the difference of the two models is rock, not wood.
        green = (rgb[:, 1] > rgb[:, 0] * 0.99) & (rgb[:, 1] > rgb[:, 2] * 0.98)
        keep = (z < 2230) | ((z < 2420) & low & green)
        keep &= green | (z < 2000)
        h = np.minimum(h, np.interp(z, [900, 1500, 1900, 2200, 2400], [34, 32, 22, 11, 3]))
        e, n, z, h, sp = e[keep], n[keep], z[keep], h[keep], sp[keep]
        k = np.argsort(np.floor((e - i * T) / 40) + 8 * np.floor(((j + 1) * T - n) / 40), kind="stable")
        rec = np.zeros(len(k), dtype=[("x", "<u2"), ("z", "<u2"), ("y", "<u2"), ("h", "u1"), ("k", "u1")])
        rec["x"] = np.round((e[k] - i * T) * 200); rec["z"] = np.round(((j + 1) * T - n[k]) * 200)
        base = math.floor(z.min() - 1) if len(z) else 0
        rec["y"] = np.round((z[k] - base) * 100)
        rec["h"] = np.clip(np.round(h[k] * 6), 1, 255); rec["k"] = sp[k] + 8 * rng.integers(0, 32, len(k))
        b = B.deflate(rec.tobytes())
        head.append(struct.pack("<hhfIII", i - OI, j - OJ, base, len(k), off, len(b)))
        blobs.append(b); off += len(b)
        tally += np.bincount(sp, minlength=5)
    (B.OUT / "trees.bin").write_bytes(b"CJAF" + struct.pack("<II", 1, len(head)) + b"".join(head) + b"".join(blobs))
    log(f"[trees] {tally.sum()} (spruce, larch, Arolla, broadleaf, low scrub {tally.tolist()}), {off // 1000} KB")


# ------------------------------------------------------------------ buildings

MAT = dict(plaster=0, wood=1, tile=2, stone=3, metal=4, glass=5, concrete=6, paint=7)


class Mesh:
    """Triangles with a normal, a metric uv, a colour and a material."""

    def __init__(self):
        self.v, self.i, self.n = [], [], 0

    def poly(self, p, col, mat, uv=None, nrm=None):
        p = np.asarray(p, float)
        if nrm is None:
            nrm = np.cross(p[1] - p[0], p[2] - p[0])
            if np.linalg.norm(nrm) < 1e-9 and len(p) > 3:
                nrm = np.cross(p[2] - p[0], p[3] - p[0])
            nrm = nrm / max(np.linalg.norm(nrm), 1e-9)
        if uv is None:
            t = p[1] - p[0]
            t = t / max(np.linalg.norm(t), 1e-9)
            b = np.cross(nrm, t)
            uv = np.c_[(p - p[0]) @ t, (p - p[0]) @ b]
        for q, w in zip(p, uv):
            self.v.append((*q, *nrm, *w, *col, mat))
        self.i += [(self.n, self.n + k, self.n + k + 1) for k in range(1, len(p) - 1)]
        self.n += len(p)

    def box(self, c, ax, ay, az, col, mat, bottom=False):
        """Centre and three half-axis vectors (right-handed)."""
        c, ax, ay, az = (np.asarray(q, float) for q in (c, ax, ay, az))
        for u, v, w in ((ay, az, ax), (az, ay, -ax), (az, ax, ay), (ax, az, -ay), (ax, ay, az), (ay, ax, -az)):
            if not bottom and w[1] < -0.5 * np.linalg.norm(w):
                continue
            self.poly([c + w - u - v, c + w + u - v, c + w + u + v, c + w - u + v], col, mat)


def srgb(h):
    c = np.array([int(h[k:k + 2], 16) for k in (0, 2, 4)]) / 255
    return tuple(np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4))


PLASTER = [srgb(h) for h in ("f1ece0", "efe6d2", "f4f1ea", "ecdcc0", "e9d9b8", "f0e2cf", "e3dccf", "ead1b2")]
TIMBER = [srgb(h) for h in ("6b4a30", "5a3d28", "7a5a3c", "4b3524", "8a6a4a")]
ROOF = [srgb(h) for h in ("6d5a50", "7b4f3f", "5c5550", "70665e", "84594a", "58504c")]
SHUTTER = [srgb(h) for h in ("3f5b3a", "5a3d28", "6b2f25", "4b3524", "37536b")]
STONE = srgb("8c857a")
GLASS = srgb("1c242b")
WHITE = srgb("eceae4")


def rect_of(ring):
    """Smallest rectangle round a ring: centre, long axis, half length, half width, fill share."""
    from scipy.spatial import ConvexHull
    h = ring[ConvexHull(ring).vertices]
    best = None
    for k in range(len(h)):
        t = h[(k + 1) % len(h)] - h[k]
        t = t / np.hypot(*t)
        q = np.array([-t[1], t[0]])
        a, b = h @ t, h @ q
        area = (a.max() - a.min()) * (b.max() - b.min())
        if best is None or area < best[0]:
            best = (area, t, q, (a.max() + a.min()) / 2, (b.max() + b.min()) / 2, (a.max() - a.min()) / 2, (b.max() - b.min()) / 2)
    area, t, q, ca, cb, la, lb = best
    if lb > la:
        t, q, ca, cb, la, lb = q, -t, cb, -ca, lb, la
    return ca * t + cb * q, t, la, lb, area


def house(m, ring, tags, area, zg, zlo, height, detail, seed, alt):
    """One building in local metres (x east, y up, z south), from its footprint and its height off the LiDAR."""
    rng = np.random.default_rng(seed)
    c, t, la, lb, ra = rect_of(ring)
    kind = tags.get("building")
    big = area > 260
    shed = kind in ("garage", "garages", "shed", "farm_auxiliary", "barn", "hut", "roof", "carport", "greenhouse", "cabin") or area < 45
    chapel = kind in ("church", "chapel") or tags.get("amenity") == "place_of_worship"
    flat = tags.get("roof:shape") == "flat" or kind in ("industrial", "roof") or lb > 13
    wall = PLASTER[rng.integers(len(PLASTER))] if not shed else TIMBER[rng.integers(len(TIMBER))]
    roofc = ROOF[rng.integers(len(ROOF))]
    timber = TIMBER[rng.integers(4)]
    shut = SHUTTER[rng.integers(len(SHUTTER))]
    P = lambda a, b, y: np.array([c[0] + t[0] * a - t[1] * b - ORIGIN[0], y, -(c[1] + t[1] * a + t[0] * b - ORIGIN[1])])
    pitch = 0.0 if flat else (0.95 if chapel else rng.uniform(0.40, 0.52))
    rise = lb * pitch
    top = zg + max(height, 2.4 if shed else 3.4)
    eave = max(top - rise, zg + (2.2 if shed else 2.7))
    ridge = eave + rise
    fits = area / ra > 0.78 or flat is False and area / ra > 0.6
    smat = MAT["wood"] if shed else MAT["plaster"]
    if not fits or flat:
        # The mapped outline straight up, with a low parapet or a shallow roof slab.
        r3 = np.c_[ring[:, 0] - ORIGIN[0], -(ring[:, 1] - ORIGIN[1])]
        for k in range(len(r3)):
            a, b = r3[k], r3[(k + 1) % len(r3)]
            m.poly([(a[0], zlo, a[1]), (b[0], zlo, b[1]), (b[0], top, b[1]), (a[0], top, a[1])], wall, smat)
        try:
            from scipy.spatial import Delaunay
            from PIL import Image, ImageDraw
            lo = r3.min(0) - 1
            im = Image.new("L", tuple(int(v) + 3 for v in (r3.max(0) - lo) * 4))
            ImageDraw.Draw(im).polygon([tuple(v) for v in (r3 - lo) * 4], fill=1)
            im = np.asarray(im)
            for tri in Delaunay(r3).simplices:
                g = (r3[tri].mean(0) - lo) * 4
                if im[int(g[1]), int(g[0])]:
                    q = [(r3[k][0], top, r3[k][1]) for k in tri]
                    if np.cross(np.subtract(q[1], q[0]), np.subtract(q[2], q[0]))[1] < 0:
                        q = q[::-1]
                    m.poly(q, roofc if not flat else srgb("8d8b86"), MAT["concrete"] if flat else MAT["tile"])
        except Exception:
            pass
        if not detail:
            return
        faces = [(r3[k], r3[(k + 1) % len(r3)]) for k in range(len(r3))]
    else:
        # Four walls (gables up to the ridge), and a roof that overhangs them.
        A = [(-la, -lb), (la, -lb), (la, lb), (-la, lb)]
        top_storey = not shed and not chapel and rng.random() < 0.55 and height > 5
        split = eave - 2.4 if top_storey else None
        for k in range(4):
            a, b = A[k], A[(k + 1) % 4]
            gable = k in (1, 3)
            y1 = split if split else eave
            m.poly([P(*a, zlo), P(*b, zlo), P(*b, y1), P(*a, y1)], wall, smat)
            if split:
                m.poly([P(*a, y1), P(*b, y1), P(*b, eave), P(*a, eave)], timber, MAT["wood"])
            if gable:
                m.poly([P(*a, eave), P(*b, eave), P(a[0], 0, ridge)], timber if split or rng.random() < 0.6 else wall,
                       MAT["wood"] if split else smat)
            if detail and not shed:
                e1, e2 = P(*a, zg), P(*b, zg)
                d = (e2 - e1) / max(np.linalg.norm(e2 - e1), 1e-6)
                nn = np.array([-d[2], 0, d[0]]) * 0.04
                m.poly([P(*a, zlo) + nn, P(*b, zlo) + nn, P(*b, zg + 0.7) + nn, P(*a, zg + 0.7) + nn], STONE, MAT["stone"])
        oh, og = (0.45, 0.5) if shed else (1.0, 1.2)
        th = 0.16 if shed else 0.24
        for sd in (-1, 1):
            y0 = eave - oh * pitch
            q = [P(-sd * (la + og), sd * (lb + oh), y0), P(sd * (la + og), sd * (lb + oh), y0), P(sd * (la + og), 0, ridge),
                 P(-sd * (la + og), 0, ridge)]
            up = np.array([0, th, 0])
            if np.cross(q[1] - q[0], q[2] - q[0])[1] < 0:
                q = q[::-1]; flip = True
            else:
                flip = False
            m.poly([v + up for v in q], roofc, MAT["tile"] if not shed or rng.random() < 0.6 else MAT["wood"])
            m.poly(q[::-1], timber, MAT["wood"])
            for k in range(4):
                a, b = q[k], q[(k + 1) % 4]
                m.poly([a, b, b + up, a + up], timber, MAT["wood"])
        faces = None if shed or chapel else [(P(*A[k], 0)[[0, 2]], P(*A[(k + 1) % 4], 0)[[0, 2]]) for k in range(4)]
        if chapel and area > 60:
            w = min(lb * 0.42, 2.6)
            b0 = P(la + w * 0.9, 0, 0)
            ax, az = np.array([t[0], 0, -t[1]]) * w, np.array([-t[1], 0, -t[0]]) * w
            h2 = (ridge - zlo) * 1.55
            m.box([b0[0], zlo + h2 / 2, b0[2]], ax, [0, h2 / 2, 0], -az, WHITE, MAT["plaster"])
            tip = np.array([b0[0], zlo + h2 + w * 5, b0[2]])
            cs = [b0 + sx * ax * 1.12 + sz * az * 1.12 for sx, sz in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
            for k in range(4):
                a, b = cs[k].copy(), cs[(k + 1) % 4].copy()
                a[1] = b[1] = zlo + h2
                tri = [a, b, tip]
                if np.dot(np.cross(b - a, tip - a), (a + b) / 2 - [b0[0], zlo + h2, b0[2]]) < 0:
                    tri = [b, a, tip]
                m.poly(tri, srgb("5d3a2c"), MAT["tile"])
        if detail and not shed:
            # A chimney or two.
            for q in range(1 + (la > 7)):
                a, b = rng.uniform(-la * 0.6, la * 0.6), rng.choice([-1, 1]) * lb * 0.3
                p = P(a, b, ridge + 0.2)
                m.box(p, np.array([t[0], 0, -t[1]]) * 0.35, [0, 0.95, 0], np.array([t[1], 0, t[0]]) * 0.35, WHITE, MAT["plaster"])
    if not detail or shed or faces is None:
        return
    # Windows with frames, shutters and sills, floor by floor; balconies along the long sides.
    floors = max(1, int((eave - zg) / 2.75))
    for a, b in faces:
        L = float(np.hypot(*(b - a)))
        if L < 3.2:
            continue
        d = np.array([(b - a)[0], 0, (b - a)[1]]) / L
        nn = np.array([-d[2], 0, d[0]])
        if fits and np.dot(nn[[0, 2]], (a + b) / 2 - np.array([c[0] - ORIGIN[0], -(c[1] - ORIGIN[1])])) < 0:
            nn = -nn
        elif not fits:
            nn = np.array([-d[2], 0, d[0]])
        count = max(1, int(L / 3.1))
        balcony = big and rng.random() < 0.7 or rng.random() < 0.3
        for f in range(floors):
            y = zg + 1.0 + f * 2.75
            if y + 1.5 > eave + 0.2:
                break
            for w in range(count):
                x = (w + 0.5) / count * L
                o = np.array([a[0], 0, a[1]]) + d * x
                door = f == 0 and w == count // 2 and rng.random() < 0.6
                hw, h0, h1 = (0.55, zg + 0.05, zg + 2.15) if door else (0.52, y, y + 1.3)
                q = lambda s, yy, out: o + d * s + nn * out + np.array([0, yy, 0])
                turn = lambda pts: pts if np.dot(np.cross(pts[1] - pts[0], pts[2] - pts[0]), nn) > 0 else pts[::-1]
                m.poly(turn([q(-hw - .1, h0 - .1, .03), q(hw + .1, h0 - .1, .03), q(hw + .1, h1 + .1, .03), q(-hw - .1, h1 + .1, .03)]),
                       timber if door else WHITE, MAT["wood"] if door else MAT["paint"])
                if door:
                    continue
                for s0, s1 in ((-hw, -.03), (.03, hw)):
                    m.poly(turn([q(s0, h0, .045), q(s1, h0, .045), q(s1, h1, .045), q(s0, h1, .045)]), GLASS, MAT["glass"])
                if rng.random() < 0.9:
                    for s in (-1, 1):
                        m.poly(turn([q(s * (hw + .12), h0 - .05, .07), q(s * (hw + .62), h0 - .05, .07),
                                     q(s * (hw + .62), h1 + .05, .07), q(s * (hw + .12), h1 + .05, .07)]), shut, MAT["wood"])
                if alt < 1700 and f > 0 and rng.random() < 0.6:       # geraniums
                    col = [srgb("b3202a"), srgb("c8354f"), srgb("d8506a")][rng.integers(3)]
                    m.box(o + nn * .2 + np.array([0, h0 + .02, 0]), d * .5, [0, .13, 0], nn * .13, col, MAT["paint"])
            if balcony and f > 0 and L > 5:
                y0 = zg + f * 2.75
                mid = np.array([a[0], 0, a[1]]) + d * L / 2
                m.box(mid + nn * .6 + [0, y0, 0], d * (L / 2 - .3), [0, .07, 0], nn * .6, timber, MAT["wood"], bottom=True)
                m.box(mid + nn * 1.17 + [0, y0 + .55, 0], d * (L / 2 - .3), [0, .46, 0], nn * .03, timber, MAT["wood"], bottom=True)


def step_buildings(log):
    """buildings.bin: finished meshes by tile. scenery.json: footprints and heights, for the camera."""
    from scipy.ndimage import maximum_filter
    r, clr, dtm, dsm = B.route(), B.Clearance(B.route()), B.lidar(), B.lidar("DigitalElevationModel-2.5m")
    meshes, listed, count = {}, [], 0
    for q, (ring, tags, area) in enumerate(footprints()):
        cen = ring.mean(0)
        c, k, _ = clr(ring[:, 0], ring[:, 1])
        near = float(c.min())
        if near > 900 or near < 0.3 or area < 8:
            continue
        # Some of it lies under the road's gallery, or is a bridge's own roof.
        g = R.sample(dtm, ring[:, 0], ring[:, 1])
        pts = np.concatenate([ring * a + cen * (1 - a) for a in (0.0, 0.4, 0.75)])
        tops = R.sample(dsm, pts[:, 0], pts[:, 1])
        zg, zlo = float(np.percentile(g, 70)), float(g.min()) - 0.6
        h = float(np.percentile(tops, 90)) - zg
        if not 1.5 < h < 40:
            h = 3.2 if area < 45 else 6.5
        i, j = int(cen[0] // T), int(cen[1] // T)
        m = meshes.setdefault((i, j), Mesh())
        house(m, ring, tags, area, zg, zlo, h, near < 170, 7 * q + 3, zg)
        count += 1
        if near < 80:
            listed.append(dict(ring=[[round(e - ORIGIN[0], 2), round(n - ORIGIN[1], 2)] for e, n in ring],
                               heightM=round(h, 1), groundElevM=round(zg, 2), kind="house", roofShape="gabled"))
    head, blobs, off, tris = [], [], 0, 0
    for (i, j), m in sorted(meshes.items()):
        v, f = np.array(m.v, np.float64), np.array(m.i, np.uint32)
        o = np.array([i * T - ORIGIN[0], math.floor(v[:, 1].min()), -((j + 1) * T - ORIGIN[1])])
        out = np.zeros(len(v), dtype=[("p", "<f4", 3), ("n", "<f4", 3), ("uv", "<f4", 2), ("c", "u1", 4)])
        out["p"] = v[:, :3] - o; out["n"] = v[:, 3:6]; out["uv"] = v[:, 6:8]
        out["c"][:, :3] = np.round(np.clip(v[:, 8:11], 0, 1) ** 0.5 * 255); out["c"][:, 3] = v[:, 11]
        raw = np.frombuffer(out.tobytes(), "u1").reshape(-1, 36).T.tobytes() + f.astype("<u4").tobytes()
        b = B.deflate(raw)
        head.append(struct.pack("<hhfIIII", i - OI, j - OJ, o[1], len(v), len(f), off, len(b)))
        blobs.append(b); off += len(b); tris += len(f)
    (B.OUT / "buildings.bin").write_bytes(b"CJAB" + struct.pack("<II", 1, len(head)) + b"".join(head) + b"".join(blobs))
    (B.OUT / "scenery.json").write_text(json.dumps(dict(schemaVersion=1, buildings=listed), separators=(",", ":")))
    log(f"[buildings] {count} in {len(head)} tiles, {tris} triangles, {off // 1000} KB; {len(listed)} near the road")


# ------------------------------------------------------------------ the wider photo

def astc(img: np.ndarray, path):
    """RGB image -> ASTC 4x4 with a full mip chain: 'CJAM', u32 w, h, levels, then the levels' blocks."""
    import subprocess
    import tempfile
    from pathlib import Path
    from PIL import Image
    im = Image.fromarray(img)
    data, levels = b"", 0
    tmp = Path(tempfile.mkdtemp())
    w, h = im.size
    while min(im.size) >= 4:
        # ImageIO writes the rows bottom first.
        im.transpose(Image.FLIP_TOP_BOTTOM).save(tmp / "a.png", compress_level=1)
        subprocess.run(["sips", "-s", "format", "astc", str(tmp / "a.png"), "--out", str(tmp / "a.astc")], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        b = (tmp / "a.astc").read_bytes()
        assert b[4] == 4 and b[5] == 4 and len(b) - 16 == ((im.size[0] + 3) // 4) * ((im.size[1] + 3) // 4) * 16
        data += b[16:]; levels += 1
        im = im.resize((max(im.size[0] // 2, 1), max(im.size[1] // 2, 1)), Image.BOX)
    path.write_bytes(b"CJAM" + struct.pack("<III", w, h, levels) + data)
    return len(data)


def step_wide(log):
    """photo_mid (FINE box) and photo_far (MID box), with colours made up from the land where the survey stops."""
    import re
    from PIL import Image
    from scipy.ndimage import distance_transform_edt, gaussian_filter
    Image.MAX_IMAGE_PIXELS = None
    files = sorted(B.CACHE.glob("ortho_Aerial-2023-RGB_*_2.5.jpg"))
    heads = json.loads((B.CACHE / "rasters.json").read_text())
    done = {}
    for name, box, px in (("mid", B.FINE10, (4096, 3724)), ("far", B.MIDBOX, (2048, 2252))):
        w, s, e, n = box
        out = np.zeros((px[1], px[0], 3), np.float32); have = np.zeros(px[::-1], bool)
        mx, my = (e - w) / px[0], (n - s) / px[1]
        for f in files:
            x0, y0, x1, y1 = (float(v) for v in re.findall(r"_(\d+(?:\.\d+)?)", f.stem)[-5:-1])
            if x1 <= w or x0 >= e or y1 <= s or y0 >= n:
                continue
            c0, c1 = round((x0 - w) / mx), round((x1 - w) / mx)
            r0, r1 = round((n - y1) / my), round((n - y0) / my)
            a = np.asarray(Image.open(f).convert("RGB").resize((c1 - c0, r1 - r0), Image.BOX))
            cs, rs = slice(max(c0, 0), min(c1, px[0])), slice(max(r0, 0), min(r1, px[1]))
            a = a[rs.start - r0:rs.stop - r0, cs.start - c0:cs.stop - c0]
            ok = (a.max(-1) > 3) & (a.min(-1) < 253)
            out[rs, cs][ok] = a[ok] / 255.0; have[rs, cs] |= ok
        have &= gaussian_filter(have.astype(np.float32), 2) > 0.9
        X, Y = np.meshgrid(w + (np.arange(px[0]) + 0.5) * mx, n - (np.arange(px[1]) + 0.5) * my)
        # Beyond the survey: meadow, forest, scree and snow by height and slope, matched to the photo's own tones.
        z = np.empty(X.shape, np.float32)
        cop = B.copernicus()
        for k in range(0, len(X), 256):
            z[k:k + 256] = cop(X[k:k + 256], Y[k:k + 256])
        gy, gx = np.gradient(gaussian_filter(z, 2), my, mx)
        slope = np.hypot(gx, gy)
        rng = np.random.default_rng(3)
        noise = sum(gaussian_filter(rng.standard_normal(X.shape).astype(np.float32), g) * g for g in (1.2, 4, 14)) * 1.6
        meadow, wood, scree, snow = (np.array(c, np.float32) for c in
                                     ((.40, .43, .27), (.17, .22, .14), (.50, .48, .44), (.90, .92, .95)))
        zz = z + noise * 60
        a = meadow + (wood - meadow) * (B.smooth(.25, .4, slope + noise * .05) * (1 - B.smooth(2050, 2250, zz)))[..., None]
        a = a + (scree - a) * np.maximum(B.smooth(2250, 2650, zz), B.smooth(.9, 1.3, slope))[..., None]
        a = a + (snow - a) * (B.smooth(2950, 3250, zz) * (1 - B.smooth(1.0, 1.6, slope)))[..., None]
        a = np.clip(a * (1 + .10 * noise[..., None]), 0, 1)
        d = distance_transform_edt(have)
        k = np.clip(d / 12, 0, 1)[..., None]
        img = B.grade_photo(out * k + a * (1 - k))
        size = astc(np.round(img * 255).astype(np.uint8), B.OUT / f"photo_{name}.astcm")
        done[name] = dict(file=f"photo_{name}.astcm", originEast=w - ORIGIN[0], originNorth=n - ORIGIN[1], widthM=e - w, heightM=n - s,
                          pixelsWide=px[0], pixelsHigh=px[1])
        log(f"[wide] {name}: {px[0]} x {px[1]}, survey {have.mean() * 100:.0f} %, {size / 1e6:.1f} MB")
    heads["photos"] = done
    (B.CACHE / "rasters.json").write_text(json.dumps(heads))


# ------------------------------------------------------------------ course.json

def onward():
    """The road past the end of the ride, a point a metre: drawn, never ridden (`stelvio_route.solve` leaves it in the cache)."""
    o = np.load(B.CACHE / "onward.npz")
    return dict(east=[round(float(v) - B.ORIGIN[0], 2) for v in o["e"]], north=[round(float(v) - B.ORIGIN[1], 2) for v in o["n"]],
                elev=[round(float(v), 2) for v in o["z"]], widthM=[round(float(v), 1) for v in o["w"]])


def step_course(log):
    from pyproj import Transformer
    r = B.route()
    heads = json.loads((B.CACHE / "rasters.json").read_text())
    lon, lat = Transformer.from_crs(25832, 4326, always_xy=True).transform(*ORIGIN)
    f = lambda a, d: [round(float(v), d) for v in a]
    s0, s1 = r.climb
    a, b = int(round(s0)), int(round(s1))
    z = r.z
    span = lambda k: float(np.max(z[a + k:b + 1] - z[a:b + 1 - k])) / k * 100
    per = []
    for q in range(a, b, 100):
        t = min(q + 100, b)
        per.append(dict(fromS=float(q), toS=float(t), avgGradePct=round(float(z[t] - z[q]) / (t - q) * 100, 1)))
    turn = {int(num): s for num, s, _ in r.hairpins}
    marks = [(s0, "climbStart", "Prato allo Stelvio"), (s0 + 1073, "landmark", "Messner museum, Prato"), (s0 + 5920, "village", "Gomagoi"),
             (s0 + 9070, "village", "Trafoi"), (turn[48], "hairpin", "Hairpin 48"), (turn[40], "hairpin", "Hairpin 40"),
             (s0 + 14235, "landmark", "Weisser Knott"), (turn[30], "hairpin", "Hairpin 30"),
             (s0 + 17728, "landmark", "Franzenshöhe"), (turn[20], "hairpin", "Hairpin 20"), (turn[10], "hairpin", "Hairpin 10"),
             (turn[1], "hairpin", "Hairpin 1"), (s1, "summit", "Passo dello Stelvio")]
    today = date.today().isoformat()
    alps = dict(tileM=T, corridor="corridor.bin", tiles="tiles.bin", trees="trees.bin", buildings="buildings.bin", photoDir="photo",
                photoGutterPx=8, photoMid=heads["photos"]["mid"], photoFar=heads["photos"]["far"], sky="sky.u8",
                hairpins=[dict(number=int(num), s=float(s), side=1 if sg > 0 else -1, elevM=round(float(z[int(s)]), 1))
                          for num, s, sg in r.hairpins])
    alps["onward"] = onward()
    course = dict(
        schemaVersion=1, id="stelvio", name="Passo dello Stelvio", region="Prato allo Stelvio, South Tyrol",
        origin=dict(crs="EPSG:25832", projected=[float(v) for v in ORIGIN], wgs84=[round(lat, 7), round(lon, 7)]),
        attribution=[
            "© OpenStreetMap contributors (ODbL)",
            "Autonome Provinz Bozen – Südtirol / Provincia autonoma di Bolzano – Alto Adige: Orthofoto 2023, CC BY 4.0. "
            "Changed: shadows and colours adjusted, the road painted out, resampled",
            "Autonome Provinz Bozen – Südtirol / Provincia autonoma di Bolzano – Alto Adige: digital terrain and surface "
            "models 2.5 m, CC0",
            "Produced using Copernicus WorldDEM-30 © DLR e.V. 2010–2014 and © Airbus Defence and Space GmbH 2014–2018, provided under "
            "Copernicus by the European Union and ESA; all rights reserved"],
        sources=[
            dict(name="OpenStreetMap (Overpass API)", url="https://www.openstreetmap.org/copyright", retrieved=today,
                 notes="SS38 dello Stelvio, buildings, landmarks"),
            dict(name="Provincia autonoma di Bolzano: DTM / DSM 2.5 m", url="https://geonetwork1.civis.bz.it/", retrieved=today,
                 notes="WCS, EPSG:25832. Road heights and gradients come from the terrain model"),
            dict(name="Provincia autonoma di Bolzano: Orthofoto 2023", url="https://geonetwork1.civis.bz.it/", retrieved=today,
                 notes="WMS Aerial-2023-RGB. Road line and width come from it"),
            dict(name="Copernicus DEM GLO-30", url="https://dataspace.copernicus.eu/", retrieved=today,
                 notes="The land beyond the province and the skyline")],
        climb=dict(startS=float(s0), endS=float(s1)),
        stats=dict(totalLengthM=float(r.s[-1]), climbLengthM=float(s1 - s0), climbGainM=round(float(z[b] - z[a]), 1),
                   climbAvgGradePct=round(float(z[b] - z[a]) / (s1 - s0) * 100, 3), climbMaxGradePct10m=round(span(10), 1),
                   climbMaxGradePct25m=round(span(25), 1), climbMaxGradePct50m=round(span(50), 1),
                   startElevationM=round(float(z[a]), 1), summitElevationM=round(float(z[b]), 1), per100m=per),
        route=dict(spacingM=1.0, s=f(r.s, 0), east=f(r.e - ORIGIN[0], 2), north=f(r.n - ORIGIN[1], 2), elev=f(z, 3), gradePct=f(r.grade, 2),
                   widthM=f(r.width, 2), surface=[0] * len(r.s)),
        surfaces=["asphalt"], surfaceCrr=dict(asphalt=0.004),
        landmarks=[dict(s=float(s), kind=k, name=t) for s, k, t in sorted(marks)],
        terrain=dict(near=heads["near"], far=heads["far"], horizon=heads["horizon"]), scenery="scenery.json", alps=alps)
    p = B.OUT / "course.json"
    p.write_text(json.dumps(course, ensure_ascii=False, separators=(",", ":")))
    st = course["stats"]
    log(f"[course] {p.stat().st_size // 1000} KB; {st['climbLengthM'] / 1000:.1f} km, +{st['climbGainM']} m, {st['climbAvgGradePct']} %, "
        f"max {st['climbMaxGradePct50m']} % over 50 m; {st['startElevationM']} -> {st['summitElevationM']} m")


STEPS = {"trees": step_trees, "buildings": step_buildings, "wide": step_wide, "course": step_course}
