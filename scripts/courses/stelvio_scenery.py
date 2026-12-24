"""Trees, the wider aerial photo and course.json for the Stelvio (steps of stelvio_build.py)."""
from __future__ import annotations

import json
import math
import struct
from datetime import date

import numpy as np

import stelvio_build as B
import stelvio_route as R
from stelvio_houses import step_buildings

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
    """photo_far (MID box), with colours made up from the land where the survey stops."""
    import re
    from PIL import Image
    from scipy.ndimage import distance_transform_edt, gaussian_filter
    Image.MAX_IMAGE_PIXELS = None
    files = sorted(B.CACHE.glob("ortho_Aerial-2023-RGB_*_2.5.jpg"))
    heads = json.loads((B.CACHE / "rasters.json").read_text())
    done = {}
    for name, box, px in (("far", B.MIDBOX, (2048, 2252)),):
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

def unridden(name):
    """The road past the end of the ride (`onward`) or before its start (`before`), a point a metre: drawn, never ridden
    (`stelvio_route.solve` leaves it in the cache)."""
    o = dict(np.load(B.CACHE / f"{name}.npz"))
    # Between houses no wider than they leave it: the ridden road was measured clear of them, this was not.
    for ring, _, _ in footprints():
        if np.hypot(*(ring.mean(0) - (o["e"].mean(), o["n"].mean()))) > 400:
            continue
        a, b = ring, np.roll(ring, -1, 0)
        d = np.stack([o["e"], o["n"]], 1)[:, None] - a
        t = np.clip((d * (b - a)).sum(2) / np.maximum(((b - a) ** 2).sum(1), 1e-9), 0, 1)
        gap = np.hypot(*np.moveaxis(d - (b - a) * t[..., None], 2, 0)).min(1)
        o["w"] = np.minimum(o["w"], np.maximum(2 * gap - 1.2, 4.5))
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
                photoGutterPx=8, photoFar=heads["photos"]["far"], sky="sky.u8", cover="cover.bin",
                range=dict(file="range.bin", look="range_look.tex", lie="range_lie.tex", light="range_light.tex"),
                hairpins=[dict(number=int(num), s=float(s), side=1 if sg > 0 else -1, elevM=round(float(z[int(s)]), 1))
                          for num, s, sg in r.hairpins])
    alps["before"], alps["onward"] = unridden("before"), unridden("onward")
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
