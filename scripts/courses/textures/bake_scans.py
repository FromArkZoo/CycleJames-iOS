"""The alpine world's rock, walls, ground, snow and tarmac, made from photo-scanned surfaces (all CC0: see scans.json).

    python3 -I scripts/courses/textures/fetch_scans.py
    uv run --with numpy --with pillow --with scipy python -I scripts/courses/textures/bake_scans.py [wall] [ground] [slopes] [wood] [snow] [cliff] [road]

The scans' own files stay out of git, in scripts/courses/.cache/scans. What goes into the app:

- cj_alps_{grass,rock,gravel,snow}.rgbz, tiling: R, G = normal, B = brightness about 0.5, A = height
- cj_alps_outcrop.rgbz: the same of 50 m of hillside with rocks in it
- cj_alps_wood.rgbz: the same of 110 m of spruce wood, seen from across the valley
- cj_alps_{grass,meadow,rock,gravel,outcrop,floor}_colour.jpg: the same surfaces' colour, as a share of its own mean (a quarter is the mean),
  so that it can be laid over the colour the ground has there
- cj_alps_cliff.rgbz: 120 m of bedded rock wall; A = its ledges
- cj_alps_wall.rgbz, cj_alps_wall_colour.jpg: 6.4 x 3.2 m of masonry, quilted from a scan 2.5 m wide so that no stone
  is met again at every length of the scan; B = how much of the sky a point sees
- cj_alps_tar.rgbz: 2 m of worn tarmac by its grain, the same four; cj_alps_tar_wear.jpg: red the stains and patches of 4 m
  of road, green the tyre marks and cracks of 30 m, a half being the mean
"""
from __future__ import annotations

import json
import struct
import sys
import time
import zlib
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import breadth_first_order, maximum_flow

HERE = Path(__file__).resolve().parent
SCANS = HERE.parent / ".cache" / "scans"
OUT = HERE.parents[2] / "CycleJames" / "Resources" / "CourseTextures"
LIST = json.loads((HERE / "scans.json").read_text())
LUM = np.array([.2126, .7152, .0722], np.float32)


# ---------------------------------------------------------------- files

def linear(a):
    return np.where(a <= .04045, a / 12.92, ((a + .055) / 1.055) ** 2.4).astype(np.float32)


def srgb(a):
    a = np.clip(a, 0, 1)
    return np.where(a <= .0031308, a * 12.92, 1.055 * a ** (1 / 2.4) - .055)


def resize(a, w, h):
    """Each channel by area or Lanczos, wrapped round so that the tile still meets itself."""
    if a.ndim == 2:
        a = a[..., None]
    H, W = a.shape[:2]
    if (W, H) == (w, h):
        return a.astype(np.float32)
    p = 16
    b = np.pad(a, ((p, p), (p, p), (0, 0)), mode="wrap")
    out = [np.asarray(Image.fromarray(b[..., k].astype(np.float32), mode="F").resize(
        (w, h), Image.LANCZOS, box=(p, p, p + W, p + H))) for k in range(a.shape[2])]
    return np.stack(out, -1)


class Scan:
    """One surface: linear colour, normal (x right, y up, about 0), sky seen, height about 0."""

    def __init__(self, name, w, h=None):
        h = h or w
        d = SCANS / name
        if not d.exists():
            raise SystemExit(f"{name} is missing: run fetch_scans.py")
        zipped = next(d.glob("*_Color.jpg"), None)
        f = {k: d / f"{k}.jpg" for k in ("colour", "normal", "ao", "height")} if zipped is None else {
            k: Path(str(zipped).replace("_Color", s)) for k, s in
            (("colour", "_Color"), ("normal", "_NormalGL"), ("ao", "_AmbientOcclusion"), ("height", "_Displacement"))}
        load = lambda k, m: np.asarray(Image.open(f[k]).convert(m), np.float32) / 255
        self.colour = np.clip(resize(linear(load("colour", "RGB")), w, h), 0, None)
        self.normal = resize(load("normal", "RGB")[..., :2] - .5, w, h)
        self.normal -= self.normal.mean((0, 1))
        self.ao = resize(load("ao", "L"), w, h)[..., 0]
        self.height = resize(load("height", "L"), w, h)[..., 0]
        self.metres = LIST[name]["metres"]


def deflate(b):
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return c.compress(b) + c.flush()


def save_detail(name, normal, b, a):
    p = np.stack([normal[..., 0] + .5, normal[..., 1] + .5, b, a], -1)
    p = np.round(np.clip(p, 0, 1) * 255).astype(np.uint8)
    z = deflate(p.tobytes())
    (OUT / f"{name}.rgbz").write_bytes(struct.pack("<II", p.shape[1], p.shape[0]) + z)
    q = p / 255
    print(f"{name}: {len(z) / 1e6:.2f} MB, mean {q.mean((0, 1)).round(2)}, std {q.std((0, 1)).round(3)}")


def save_picture(name, a, quality=86):
    f = OUT / f"{name}.jpg"
    Image.fromarray(np.round(a * 255).astype(np.uint8)).save(f, quality=quality, subsampling=2, optimize=True)
    print(f"{name}: {f.stat().st_size / 1e6:.2f} MB")


# ---------------------------------------------------------------- what the scene needs of them

def share(colour, even=.7, reach=.22, grey=0.):
    """Colour over its own mean. `even`: how far the scan's broad light and dark is taken out, which would show as tiling.
    `grey`: how far its hue is."""
    lum = colour @ LUM
    wide = gaussian_filter(lum, reach * lum.shape[0], mode="wrap")
    c = colour / (wide[..., None] / wide.mean()) ** even
    l = (c @ LUM)[..., None]
    c = c + (l - c) * grey
    return c / c.mean((0, 1))


def level(h, reach, spread):
    """Height about 0.5, without its broad swell, `spread` its standard deviation."""
    h = h - gaussian_filter(h, reach, mode="wrap")
    return np.clip(.5 + h * spread / max(h.std(), 1e-6), 0, 1)


def quilt(layers, look, W, H, cols, rows, lap, seed, avoid=None):
    """A W x H tile from a smaller tiling scan: overlapping pieces of it, each the one that best continues what is there
    (`look`, h x w x k), joined along the line where the two differ least. `avoid`: per point, how unwelcome it is."""
    r = np.random.default_rng(seed)
    h, w = look.shape[:2]
    out = [np.zeros((H, W, l.shape[2]), np.float32) for l in layers]
    done = np.zeros((H, W), bool)
    seen = np.zeros((H, W, look.shape[2]), np.float32)
    used = np.zeros((h, w), np.float32)
    F = np.fft.rfft2
    lookF, look2F = F(look, axes=(0, 1)), F((look ** 2).sum(-1))
    match = lambda a, bF: np.fft.irfft2(np.conj(F(a, s=(h, w))) * bF, s=(h, w))
    for j in range(rows):
        for i in range(cols):
            x0, x1 = round(i * W / cols), round((i + 1) * W / cols) + lap
            y0, y1 = round(j * H / rows), round((j + 1) * H / rows) + lap
            iy, ix = np.ix_(np.arange(y0, y1) % H, np.arange(x0, x1) % W)
            known, have = done[iy, ix], seen[iy, ix]
            K = known.astype(np.float32)
            cost = np.zeros((h, w))
            if known.any():
                cost = match(K, look2F) + (have ** 2 * K[..., None]).sum()
                for k in range(look.shape[2]):
                    cost -= 2 * match(have[..., k] * K, lookF[..., k])
                cost = np.maximum(cost, 0) / K.sum()
                cost /= np.median(cost)
                # Going on with the very piece next door fits without a flaw, and brings the scan's own length back: no
                # better than the best of the rest.
                cost = np.maximum(cost, np.quantile(cost, .004))
            whole = np.ones(known.shape, np.float32) / known.size
            cost = cost + .5 * match(whole, F(used))
            if avoid is not None:
                cost = cost + match(whole, F(avoid))
            best = np.argpartition(cost.ravel(), 6)[:6]
            oy, ox = divmod(int(r.choice(best)), w)
            sy, sx = np.ix_((np.arange(y1 - y0) + oy) % h, (np.arange(x1 - x0) + ox) % w)
            used[sy, sx] += 1
            new = cut(known, ((have - look[sy, sx]) ** 2).sum(-1)) if known.any() else np.ones(known.shape, np.float32)
            for o, l in zip(out, layers):
                o[iy, ix] = o[iy, ix] * (1 - new[..., None]) + l[sy, sx] * new[..., None]
            seen[iy, ix] = have * (1 - new[..., None]) + look[sy, sx] * new[..., None]
            done[iy, ix] = True
    return out


def cut(known, differ):
    """Where the new piece takes over from what is there: 1 on its side of the cheapest line between them (found at half
    the size)."""
    full, whole = known.shape, known
    known, differ = known[::2, ::2], gaussian_filter(differ, 1)[::2, ::2]
    h, w = known.shape
    ids = np.arange(h * w).reshape(h, w)
    d = np.sqrt(differ)
    d = d / max(d.mean(), 1e-6)
    S, T, big = h * w, h * w + 1, 10 ** 7
    e = []
    for a, b, da, db in ((ids[:, :-1], ids[:, 1:], d[:, :-1], d[:, 1:]), (ids[:-1], ids[1:], d[:-1], d[1:])):
        c = ((da + db) * 100 + 2).astype(np.int32).ravel()
        e += [(a.ravel(), b.ravel(), c), (b.ravel(), a.ravel(), c)]
    rim = np.zeros((h, w), bool)
    rim[0] = rim[-1] = True
    rim[:, 0] = rim[:, -1] = True
    old = ids[rim & known]
    fresh = ~known
    if not fresh.any():
        fresh = np.zeros((h, w), bool)
        fresh[h * 2 // 5:h * 3 // 5, w * 2 // 5:w * 3 // 5] = True
    fresh = ids[fresh]
    e += [(np.full(old.size, S), old, np.full(old.size, big, np.int32)), (fresh, np.full(fresh.size, T), np.full(fresh.size, big, np.int32))]
    a, b, c = (np.concatenate(x) for x in zip(*e))
    g = coo_matrix((c, (a, b)), shape=(h * w + 2, h * w + 2)).tocsr()
    left = g - maximum_flow(g, S, T).flow
    left.data = np.maximum(left.data, 0)
    left.eliminate_zeros()
    kept = np.zeros(h * w + 2, bool)
    kept[breadth_first_order(left, S, return_predecessors=False)] = True
    new = (~kept[:-2]).reshape(h, w)
    new = np.repeat(np.repeat(new, 2, 0), 2, 1)[:full[0], :full[1]]
    soft = gaussian_filter(new.astype(np.float32), 1.6, mode="nearest")
    return np.where(whole, soft, 1.).astype(np.float32)


def stack(s):
    return [s.colour, s.normal, s.ao[..., None], s.height[..., None]]


def seams(s, reach):
    """What a join is judged by: brightness, hue and height."""
    c = share(s.colour)
    l = np.log(np.maximum(c @ LUM, .02))
    hue = gaussian_filter(c[..., 0] / np.maximum(c[..., 2], .05), 2, mode="wrap")
    k = np.stack([gaussian_filter(l, 1.5, mode="wrap"), hue * .5, level(s.height, reach, .25) * 1.5], -1)
    return (k - k.mean((0, 1))).astype(np.float32)


# ---------------------------------------------------------------- the textures

def bake_wall():
    """Slate and gneiss laid in courses, pale mortar between: 320 texels a metre."""
    n = round(LIST["castle_wall_slates"]["metres"] * 320)
    s = Scan("castle_wall_slates", n)
    # The one white block and the orange stones would be recognised wherever they came again: they are toned to the others.
    c = gaussian_filter(share(s.colour), (5, 5, 0), mode="wrap")
    odd = np.clip((c[..., 0] / np.maximum(c[..., 2], .05) - 1.28) * 5, 0, 1) * np.clip((c[..., 0] - .8) * 4, 0, 1)
    pale = np.clip((gaussian_filter(share(s.colour) @ LUM, 14, mode="wrap") - 1.65) * 4, 0, 1)
    odd, pale = (gaussian_filter(x, 3, mode="wrap")[..., None] for x in (odd, pale))
    l = (s.colour @ LUM)[..., None]
    s.colour = s.colour * (1 - odd) + l * np.array([1.07, 1., .85]) * .62 * odd
    s.colour *= 1 - .42 * pale
    avoid = gaussian_filter(np.maximum(odd, pale)[..., 0], 8, mode="wrap").astype(np.float32) * 8
    colour, normal, ao, height = quilt(stack(s), seams(s, 40), 2048, 1024, 8, 4, 130, 8, avoid=avoid)
    save_detail("cj_alps_wall", normal, ao[..., 0], level(height[..., 0], 60, .17))
    save_picture("cj_alps_wall_colour", srgb(share(colour, even=.6, grey=.15) * .25), 88)


def bake_ground():
    n = 1024
    # Turf, 2.4 m. (Its leaves are an oak's: none stand up here.)
    s = Scan("Ground037", round(n * 2.1 / 2.4))
    c = share(s.colour)
    odd = np.clip(gaussian_filter(c @ LUM, 3, mode="wrap") - 1.5, 0, 1) * 3 + np.clip(gaussian_filter(c[..., 0] - c[..., 1], 4, mode="wrap") - .12, 0, 1) * 4
    colour, normal, ao, height = quilt(stack(s), seams(s, 30), n, n, 4, 4, 64, 3, avoid=gaussian_filter(odd, 6, mode="wrap").astype(np.float32) * 10)
    surface("grass", colour, normal, ao[..., 0], height[..., 0], .10, .9, grey=.35)
    # Thin alpine turf with stones in it, 15 m, for the meadows from some way off: colour alone.
    s = Scan("aerial_grass_rock", n)
    save_picture("cj_alps_meadow_colour", srgb(share(s.colour, even=.35, grey=.5) * .25))
    # Jointed rock, 8 m.
    s = Scan("marble_cliff_06", n)
    surface("rock", s.colour, s.normal, s.ao, s.height, .14, .6, grey=.62)
    # Broken stone, 2 m.
    s = Scan("rocks_ground_01", n)
    surface("gravel", s.colour, s.normal, s.ao, s.height, .16, .8, grey=.25)


def surface(name, colour, normal, ao, height, spread, even, grey=0., gain=.25):
    c = share(colour, even=even, grey=grey)
    l = c @ LUM
    a = level(height, .06 * len(height), spread) * (.55 + .45 * ao / ao.mean())
    save_detail(f"cj_alps_{name}", normal, np.clip(.5 + (l - 1) * gain, 0, 1), a)
    save_picture(f"cj_alps_{name}_colour", srgb(c * .25))


def bake_slopes():
    # Rocks in moss, 50 m of a hillside from the air. A = height: high on the rocks.
    s = Scan("aerial_rocks_02", 1024)
    # (Its rocks are violet. These are grey.)
    l = (s.colour @ LUM)[..., None]
    moss = np.clip((s.colour[..., 1:2] / np.maximum(s.colour[..., 2:3], 1e-3) - 1.15) * 3, 0, 1)
    s.colour = l * np.array([1.04, 1., .92]) * (1 - moss) + s.colour * moss
    save_picture("cj_alps_outcrop_colour", srgb(np.clip(share(s.colour, even=.5, grey=.55) * .25, 0, 1)))
    s = Scan("aerial_rocks_02", 512)
    save_detail("cj_alps_outcrop", s.normal, np.clip(.5 + (share(s.colour, even=.6) @ LUM - 1) * .3, 0, 1), level(s.height, 60, .2))
    # A wood's floor, 2 m: twigs and litter, colour alone.
    s = Scan("forrest_ground_01", 1024)
    save_picture("cj_alps_floor_colour", srgb(np.clip(share(s.colour, even=.7, grey=.35) * .25, 0, 1)))


def bake_wood():
    """A mountainside of spruces seen from the side, 110 m, drawn: each stands before those above it. No scan has it. A = its
    share of the light that finds its way down between the crowns."""
    n, m = 512, 110.
    k, r = n / m, np.random.default_rng(12)
    x = np.arange(n) + .5
    normal, b = np.zeros((n, n, 2), np.float32), np.full((n, n), .2, np.float32)
    grain = gaussian_filter(r.standard_normal((n, n)).astype(np.float32), (.5, 1.1), mode="wrap")
    grain /= grain.std()
    # What stands lowest on the slope stands in front: how far below each point the tree seen there has its foot.
    front = np.full((n, n), -1, np.float32)
    for row in range(34):
        for col in range(24):
            foot = (row + 1 + r.uniform(-.5, .5)) / 34 * n
            mid = (col + r.uniform(-.45, .45) + .5 * (row % 2)) / 24 * n
            tall, tint = r.uniform(13, 25) * k, r.normal(1, .16)
            wide = tall * r.uniform(.115, .16)
            yy = np.arange(int(foot - tall), int(foot))
            t = (yy - (foot - tall)) / tall
            jag = 1 + .30 * np.sin(yy * 2 * np.pi / (1.25 * k) + r.uniform(0, 6)) * (t > .1)
            half = np.maximum(wide * np.maximum(t, 0) ** .8 * jag, .7)
            u = ((x[None] - mid + n / 2) % n - n / 2) / half[:, None]
            iy, below = yy % n, (foot - yy)[:, None]
            on = (np.abs(u) < 1) & (below > front[iy])
            light = tint * (1.25 - .95 * np.maximum(t, 0)[:, None] ** 1.2) * (1 - .25 * np.abs(u)) * (1 + .22 * grain[iy])
            front[iy] = np.where(on, below, front[iy])
            b[iy] = np.where(on, light, b[iy])
            normal[iy, :, 0] = np.where(on, u * .42, normal[iy, :, 0])
            normal[iy, :, 1] = np.where(on, .16 + .10 * np.cos(yy * 2 * np.pi / (1.25 * k))[:, None], normal[iy, :, 1])
    b = gaussian_filter(b, .5, mode="wrap")
    save_detail("cj_alps_wood", normal, np.clip(b / b.mean() * .5, 0, 1), np.clip(b / b.max(), 0, 1))


def bake_snow():
    """Wind-packed snow, 2.5 m. A is a sparkle's threshold, not a height."""
    n = 512
    s = Scan("Snow006", n)
    l = share(s.colour, even=.9, reach=.12) @ LUM
    save_detail("cj_alps_snow", s.normal * 1.7, .5 + (l - 1) * .5, np.random.default_rng(5).random((n, n)))


def bake_cliff():
    """The Ortler's dolomite, 120 m of wall seen from far off: a cliff of near-level beds as if 60 times its size, broken by a
    jointed one and a ragged one. A = how much of a ledge: where the snow lies on it."""
    n = 1024
    beds = Scan("cliff_side", n)
    joints, crags = Scan("marble_cliff_01", n // 2), Scan("marble_cliff_06", n // 2)
    twice = lambda a: np.tile(a, (2, 2) + (1,) * (a.ndim - 2))
    # (Turned about, so that the two halves do not show.)
    odd = lambda a: np.roll(twice(a), n // 5, 1)
    normal = beds.normal * 1.25 + twice(joints.normal) * .75 + odd(crags.normal) * .75
    l = (share(beds.colour, even=.55) @ LUM) ** .9 * (share(twice(joints.colour), even=.8) @ LUM) ** .55 * (share(odd(crags.colour), even=.8) @ LUM) ** .5
    l = l * (.45 + .55 * beds.ao / beds.ao.mean())
    ledge = gaussian_filter(normal[..., 1], (2.5, 6), mode="wrap")
    save_detail("cj_alps_cliff", normal * .9, np.clip(.5 + (l / l.mean() - 1) * .34, 0, 1), np.clip(.5 + ledge * .22 / ledge.std(), 0, 1))


def bake_road():
    s = Scan("Asphalt031", 1024)
    l = share(s.colour, even=.8, reach=.1) @ LUM
    save_detail("cj_alps_tar", s.normal, np.clip(.5 + (l - 1) * .5, 0, 1), level(s.height, 40, .13))
    near = share(Scan("asphalt_04", 1024).colour, even=.4) @ LUM
    far = share(Scan("aerial_asphalt_01", 1024).colour, even=.6) @ LUM
    # (Their grain is the first texture's work.)
    near, far = (gaussian_filter(x, .8, mode="wrap") for x in (near, far))
    f = OUT / "cj_alps_tar_wear.jpg"
    a = np.stack([near * .5, far * .5, np.full_like(near, .5)], -1)
    Image.fromarray(np.round(np.clip(a, 0, 1) * 255).astype(np.uint8)).save(f, quality=88, subsampling=0, optimize=True)
    print(f"cj_alps_tar_wear: {f.stat().st_size / 1e6:.2f} MB, std {near.std():.3f} {far.std():.3f}")


JOBS = {"wall": bake_wall, "ground": bake_ground, "slopes": bake_slopes, "wood": bake_wood, "snow": bake_snow, "cliff": bake_cliff, "road": bake_road}

if __name__ == "__main__":
    for w in sys.argv[1:] or list(JOBS):
        t0 = time.time()
        JOBS[w]()
        print(f"-- {w} {time.time() - t0:.0f} s", flush=True)
