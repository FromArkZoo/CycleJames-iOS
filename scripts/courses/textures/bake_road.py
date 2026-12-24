"""The alpine road's tarmac, made from photo-scanned surfaces (all CC0: see scans.json).

    python3 -I scripts/courses/textures/fetch_scans.py asphalt_02 Asphalt015 snow_05
    uv run --with numpy --with pillow --with scipy python -I scripts/courses/textures/bake_road.py [grain] [cracks] [marks] [snow] [--look DIR]

What goes into the app, all `*.astcz` (cards.py, `sheet`) with their smaller copies made here. Apple's encoder takes no care of
red, green and blue where alpha is low, so alpha is laid out never to be, or seldom:

- cj_road_worn, cj_road_new: 3 m of old tarmac, its pale stones worn bare, and of a newer coat, tiling: R, G = normal,
  B = the square root of a quarter of its brightness over the mean's (so a half is the mean, and a stone may be four times as
  bright), A = a half and half its height. The smaller copies keep more of the stones' contrast than an average would.
- cj_road_cracks, cj_road_marks, cj_road_snow: 32 m of road seen from above, 6.4 m wide, tiling along it. Rows run up the road.
  cracks: R how open the long cracks are, G light and dark along the road about a half, B where stones have come out,
          A 1 less the bitumen poured over the cracks where a stretch has been sealed: a half at its edge, 0 for 5 cm inside it
  marks:  R the cracks across the road and the crazed spots, G stains about a half, B patches: a half at their edge, 1 for
          12 cm inside them, A 1 less rubber
  snow:   R, G and B alike how deep it lies before the weather has its say, A 1 less half of how trodden it is
"""
from __future__ import annotations

import struct
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter, gaussian_filter1d, map_coordinates
from scipy.spatial import cKDTree

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from bake_scans import LUM, OUT, Scan, deflate, level, quilt, share  # noqa: E402

WIDE, LONG = 6.4, 32.                       # metres of road in a strip
W, H = 1024, 4096
PX, PY = WIDE / W, LONG / H
X = (np.arange(W) + .5) * PX - WIDE / 2     # metres right of the middle
S = (np.arange(H) + .5) * PY                # metres up the road
LOOK = None


# ---------------------------------------------------------------- files

def astc(rgba):
    """ASTC 4 x 4 blocks, by macOS's own encoder (as cards.py; that one needs the plants' libraries)."""
    with tempfile.TemporaryDirectory() as t:
        p, q = Path(t) / "a.png", Path(t) / "a.astc"
        Image.fromarray(rgba[::-1]).save(p, compress_level=1)      # ImageIO writes the rows bottom first
        subprocess.run(["sips", "-s", "format", "astc", str(p), "--out", str(q)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        b, (h, w) = q.read_bytes(), rgba.shape[:2]
        assert b[4] == 4 and b[5] == 4 and len(b) - 16 == ((w + 3) // 4) * ((h + 3) // 4) * 16
        return b[16:]


def save(name, levels):
    """Each level h x w x 4, 0-1, the largest first."""
    levels = [np.round(np.clip(l, 0, 1) * 255).astype(np.uint8) for l in levels]
    if LOOK:
        LOOK.mkdir(parents=True, exist_ok=True)
        for k, c in enumerate("rgba"):
            Image.fromarray(levels[0][..., k]).save(LOOK / f"{name}_{c}.png", compress_level=1)
    with ThreadPoolExecutor(2) as ex:
        z = deflate(b"".join(ex.map(astc, levels)))
    h, w = levels[0].shape[:2]
    (OUT / f"{name}.astcz").write_bytes(b"CJAZ" + struct.pack("<III", w, h, len(levels)) + z)
    q = levels[0] / 255
    print(f"{name}: {w} x {h}, {len(z) / 1e6:.2f} MB, mean {q.mean((0, 1)).round(2)}, std {q.std((0, 1)).round(3)}", flush=True)


def half(a):
    h, w = a.shape[:2]
    return a.reshape(h // 2, 2, w // 2, 2, -1).mean((1, 3))


def smaller(a):
    out = [a]
    while min(out[-1].shape[:2]) > 4:
        out.append(half(out[-1]))
    return out


def calm(levels, lead, others):
    """A block of 4 x 4 points has one line of colours to choose from: where channel `lead` has something to say, `others` keep still."""
    for a in levels:
        h, w = a.shape[0] // 4, a.shape[1] // 4
        b = a[:h * 4, :w * 4].reshape(h, 4, w, 4, 4)
        busy = np.ptp(b[..., lead], axis=(1, 3)) > .04
        for c in others:
            m = b[..., c].mean((1, 3))
            b[..., c] = np.where(busy[:, None, :, None], m[:, None, :, None], b[..., c])
        a[:h * 4, :w * 4] = b.reshape(h * 4, w * 4, 4)
    return levels


# ---------------------------------------------------------------- the stones

def grain(name, colour, normal, height, contrast, relief):
    """A surface whose smaller copies stay lively: a camera sharpens, and an average would leave plain grey at ten metres."""
    # Stones, and nothing broader: hollows a hand wide, seen at a slant, would make felt of it.
    l = share(colour, even=1., reach=.012) @ LUM
    normal = normal - .8 * gaussian_filter(normal, (9, 9, 0), mode="wrap")
    height = height - .7 * gaussian_filter(height, 14, mode="wrap")
    l = np.maximum(l, .02) ** contrast
    l /= l.mean()
    a = [np.concatenate([normal * relief, l[..., None], level(height, 30, .16)[..., None]], -1)]
    while min(a[-1].shape[:2]) > 4:
        a.append(half(a[-1]))
    out = []
    for k, x in enumerate(a):
        keep = min(1 + .13 * k, 1.5)
        b = np.sqrt(np.clip(1 + (x[..., 2] - 1) * keep, .02, 4) / 4)
        out.append(np.stack([x[..., 0] + .5, x[..., 1] + .5, b, .5 + .5 * x[..., 3]], -1))
    save(name, out)


def bake_grain():
    n = 2048
    s = Scan("asphalt_02", n)
    # Its cracks are the strips' work: here the pieces between them are laid together.
    dark = np.clip((.80 - gaussian_filter(s.colour @ LUM / np.median(s.colour @ LUM), 2, mode="wrap")) / .3, 0, 1)
    dark = gaussian_filter(np.where(gaussian_filter(dark, 5, mode="wrap") > .22, 1., 0.), 5, mode="wrap")
    l = np.log(np.maximum(share(s.colour, even=.9, reach=.03) @ LUM, .02))
    look = np.stack([gaussian_filter(l, 1.2, mode="wrap"), level(s.height, 30, .16) * 2], -1).astype(np.float32)
    look -= look.mean((0, 1))
    colour, normal, height = quilt([s.colour, s.normal, s.height[..., None]], look, n, n, 5, 5, 96, 4, avoid=dark.astype(np.float32) * 60)
    grain("cj_road_worn", colour, normal, height[..., 0], 1.05, 1.)
    s = Scan("Asphalt015", n)
    # Its stones still wear their bitumen: it is their shape one sees, not their colour.
    grain("cj_road_new", s.colour, s.normal, s.height, .8, 1.1)


# ---------------------------------------------------------------- the strips

def fbm(shape, cells, seed, octaves=5, gain=.55):
    """Noise that meets itself at the edges, about 0, its spread 1. cells: how many of its largest lie down and across."""
    r = np.random.default_rng(seed)
    out = np.zeros(shape, np.float32)

    def between(g, n):
        """g, once round, at n places: along its first axis."""
        c = len(g)
        at = (np.arange(n) + .5) / n * c - .5
        i = np.floor(at).astype(int)
        t = (at - i).astype(np.float32)
        t = (t * t * (3 - 2 * t))[:, None]
        return g[i % c] * (1 - t) + g[(i + 1) % c] * t

    for o in range(octaves):
        cy, cx = max(round(cells[0] * 2 ** o), 1), max(round(cells[1] * 2 ** o), 1)
        if cy > shape[0] // 2 or cx > shape[1] // 2:
            break
        g = r.standard_normal((cy, cx)).astype(np.float32)
        out += gain ** o * between(between(g, shape[0]).T, shape[1]).T
    return (out - out.mean()) / out.std()


def soft(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def ragged(n, step, seed, scales):
    """A line that wanders in short straight pieces, as cracks do: `scales` = (metres long, metres to the side)."""
    r = np.random.default_rng(seed)
    out = np.zeros(n)
    for long, side in scales:
        k = max(round(n * step / long), 1)
        at = np.sort((np.arange(k) + r.uniform(-.4, .4, k)) / k * n)
        v = r.standard_normal(k) * side
        out += np.interp(np.arange(n), np.concatenate([[at[-1] - n], at, [at[0] + n]]), np.concatenate([[v[-1]], v, [v[0]]]))
    return out


class RealCrack:
    """The long crack in asphalt_02, 3 m of it, pulled straight: how open it is so far along it and so far beside it."""

    def __init__(self):
        n = 2048
        s = Scan("asphalt_02", n)
        self.px = s.metres / n
        l = s.colour @ LUM
        m = np.clip((.74 - gaussian_filter(l / np.median(l), 1.6, mode="wrap")) / .42, 0, 1)[:, :720]
        # Its way down the picture: from row to row the darkest column near the last one.
        d = gaussian_filter(m, (18, 14))
        at = np.zeros(n)
        c = float(np.argmax(d[:40].mean(0)))
        x = np.arange(720)
        for _ in range(2):                  # (twice, so that it ends where it began)
            for y in range(n):
                w = d[y] * np.exp(-((x - c) / 26) ** 2) + 1e-6
                c = .9 * c + .1 * float((w * x).sum() / w.sum())
                at[y] = c
        at = gaussian_filter1d(at, 40, mode="wrap")
        self.wide = 110                     # pixels each side: 16 cm
        o = np.arange(-self.wide, self.wide + 1)
        self.open = map_coordinates(m, [np.repeat(np.arange(n)[:, None], o.size, 1), at[:, None] + o], order=1, mode="nearest")
        self.open *= soft(self.wide, self.wide * .6, np.abs(o))[None]
        # (The strip's points lie four or five of the scan's apart, more where the crack is drawn smaller: what is finer than
        # that would come out in bars.)
        self.soft = [np.minimum(gaussian_filter(self.open, (2.6, q), mode=("wrap", "constant")) * k, 1) for q, k in ((2.2, 1.2), (4.4, 1.45), (8.8, 2.0))]

    def lay(self, along, beside, fat):
        """How open it is `along` metres down it and `beside` metres from it, drawn `fat` times as wide as it is."""
        at = [(along / self.px) % self.open.shape[0], beside / fat / self.px + self.wide]
        k = np.clip(-np.log2(np.maximum(fat, .1)), 0, 1.999)
        out = np.zeros(at[1].shape, np.float32)
        for q in range(3):
            w = np.clip(1 - np.abs(k - q), 0, 1)
            out += w * map_coordinates(self.soft[q], at, order=1, mode="constant")
        return out


def long_crack(real, x0, seed, wander, fat, spans=None):
    """A crack up the road about x0. Returns how open it is, and how far each point lies from its line."""
    at = x0 + ragged(H, PY, seed, wander)
    r = np.random.default_rng(seed + 1)
    beside = X[None] - at[:, None]
    s = S[:, None] + r.uniform(0, 3) + .002 * beside
    k = np.ones(H)
    if spans is not None:
        k = np.max([soft(a, a + .8, S) * soft(b, b - .8, S) for a, b in spans], 0)
    near = np.abs(beside) < .16 * fat
    out = np.zeros((H, W), np.float32)
    yy = np.broadcast_to(s, beside.shape)
    # (Turned round every other length, so that its own three metres do not show.)
    f = fat * (.42 + .72 * soft(-.8, 1.3, ragged(H, PY, seed + 2, [(2.7, .7), (.9, .4)])))
    out[near] = real.lay(np.where((yy // 9) % 2 > 0, -yy, yy)[near], beside[near], np.broadcast_to(f[:, None], beside.shape)[near])
    thin = k[:, None] * 1.25 - .25
    return np.clip(out + np.minimum(thin - 1, 0), 0, 1), np.where(k[:, None] > .3, np.abs(beside), 9.)


def cross_crack(real, s0, a, b, seed, fat, lean):
    """The same across the road, from x = a to b."""
    at = s0 + ragged(W, PX, seed, [(1.7, .10), (.5, .035), (.14, .014), (.05, .006)]) + X * lean
    r = np.random.default_rng(seed)
    beside = (S[:, None] - at[None] + LONG / 2) % LONG - LONG / 2
    k = soft(a, a + .5, X) * soft(b, b - .5, X)
    near = np.abs(beside) < .16 * fat
    out = np.zeros((H, W), np.float32)
    xx = np.broadcast_to(X[None] + r.uniform(0, 3), beside.shape)
    f = fat * (.55 + .45 * np.clip(.5 + ragged(W, PX, seed + 7, [(.8, .5)]), 0, 1))
    out[near] = real.lay(xx[near], beside[near], np.broadcast_to(f[None], beside.shape)[near])
    return np.clip(out + np.minimum(k * 1.25 - 1.25, 0)[None], 0, 1), np.where(k[None] > .3, np.abs(beside), 9.)


def hair(seed, x0, wander, breaks):
    """A crack a few millimetres wide, that comes and goes."""
    at = x0 + ragged(H, PY, seed, wander)
    on = soft(breaks, breaks + .6, gaussian_filter1d(np.random.default_rng(seed).standard_normal(H), 70, mode="wrap") * 15)
    d = np.abs(X[None] - at[:, None])
    return np.clip(1.15 - d / .0068, 0, 1) * on[:, None] * .8


def crazed(seed, size, where):
    """Cells of broken crust: how near a point lies to the line between two of them, metres. Looked up only `where` it is."""
    r = np.random.default_rng(seed)
    n = int(WIDE * LONG / size ** 2)
    p = r.uniform((0, -WIDE / 2), (LONG, WIDE / 2), (n, 2))
    p = np.concatenate([p, p + (LONG, 0), p - (LONG, 0)])
    y, x = np.nonzero(where)
    q = np.stack([S[y] + .022 * fbm((H, W), (LONG / .4, WIDE / .4), seed + 1, 4)[y, x], X[x] + .022 * fbm((H, W), (LONG / .4, WIDE / .4), seed + 2, 4)[y, x]], -1)
    d, i = cKDTree(p).query(q, k=2, workers=2)
    out = np.full((H, W), 9., np.float32)
    # (And not every one of those lines has opened: each pair of cells has a mind of its own.)
    a, b = i.min(1) % n, i.max(1) % n
    shut = np.sin(a * 12.9898 + b * 78.233) * 43758.5453 % 1 > .62
    out[y, x] = np.where(shut, 9., (d[:, 1] ** 2 - d[:, 0] ** 2) / (2 * np.linalg.norm(p[i[:, 0]] - p[i[:, 1]], axis=1)))
    return out


def bake_cracks():
    real = RealCrack()
    walk = [(6., .10), (1.6, .05), (.45, .022), (.13, .010)]
    # The joint of the two lanes, never quite in the middle; one in a wheel's track; one that follows the edge, where the road settles.
    parts = [long_crack(real, .16, 11, walk, .62, [(-1, 13.), (17.5, 33)]),
             long_crack(real, 2.52, 21, [(5., .16), (1.3, .07), (.4, .025), (.12, .010)], .50, [(3., 11.5), (20.5, 30.)]),
             long_crack(real, -2.35, 31, [(7., .20), (1.5, .08), (.4, .025), (.12, .010)], .46, [(8.5, 19.)]),
             long_crack(real, -1.05, 41, walk, .36, [(24., 31.)])]
    open_ = np.max([p[0] for p in parts], 0)
    for seed, x0, br in ((51, .30, .2), (52, 2.35, .1), (53, -2.6, .3), (54, 1.5, .8), (55, -.75, .8), (56, -1.9, .7)):
        open_ = np.maximum(open_, hair(seed, x0, [(4., .10), (1., .05), (.3, .02), (.08, .008)], br))
    # Light and dark run with the traffic and the water.
    tone = .55 * fbm((H, W), (1.3, 9), 61, 5) + .35 * fbm((H, W), (5, 30), 62, 4) + .25 * fbm((H, W), (LONG / 1.6, WIDE / 1.6), 63, 4)
    # Stones gone: round the cracks first, then here and there in handfuls.
    spots = fbm((H, W), (LONG / .10, WIDE / .10), 64, 3)
    where = fbm((H, W), (LONG / 2.4, WIDE / 2.4), 65, 3)
    round_ = gaussian_filter(open_, (6, 7), mode=("wrap", "nearest"))
    lost = soft(1.75, 2.6, spots + .55 * where + 2.6 * np.minimum(round_ * 2.2, 1) - .5)
    # Poured bitumen follows the crack in a wavering band.
    by = np.min([p[1] for p in parts], 0)
    band = .036 + .010 * fbm((H, W), (LONG / .5, WIDE / .5), 66, 4) + .010 * fbm((H, W), (LONG / 3, 2), 67, 2)
    seal = .5 + (np.maximum(band, .012) - by) / .10
    save("cj_road_cracks", calm(smaller(np.stack([open_, .5 + tone * .11, lost, 1 - np.clip(seal, 0, 1)], -1).astype(np.float32)), 0, (1, 2, 3)))


def patch(x0, x1, s0, s1, seed):
    """Metres inside a patch's edge, cut by hand and never quite square."""
    a = x0 + ragged(H, PY, seed, [(1.2, .018), (.3, .006)])[:, None]
    b = x1 + ragged(H, PY, seed + 1, [(1.2, .018), (.3, .006)])[:, None]
    lean = np.random.default_rng(seed).uniform(-.03, .03)
    c = s0 + ragged(W, PX, seed + 2, [(1.1, .018), (.3, .006)])[None] + X[None] * lean
    d = s1 + ragged(W, PX, seed + 3, [(1.1, .018), (.3, .006)])[None] + X[None] * lean
    q = np.maximum(np.maximum(a - X[None], X[None] - b), np.maximum(c - S[:, None], S[:, None] - d))
    return -q


def bake_marks():
    real = RealCrack()
    parts = [cross_crack(real, s0, a, b, seed, fat, lean) for s0, a, b, seed, fat, lean in (
        (2.2, -4., .6, 71, .45, .03), (6.9, .9, 4., 72, .5, -.05), (12.4, -4., 4., 73, .55, .02), (17.8, -1.2, 2.1, 74, .38, .10),
        (21.3, 1.4, 4., 75, .55, -.03), (26.6, -4., -.3, 76, .5, .06), (30.2, -.4, 4., 77, .42, -.08))]
    open_ = np.max([p[0] for p in parts], 0)
    # Crazed crust, in the outer wheel's track where the ground gives.
    where = fbm((H, W), (LONG / 5, WIDE / 3.4), 83, 3) - .5 * ((np.abs(np.abs(X) - 2.2) - .1) / .5)[None] ** 2
    where += .35 * fbm((H, W), (LONG / .9, WIDE / .9), 84, 3)
    q = np.minimum(crazed(81, .30, where > .8), crazed(82, .15, where > 1.2) * 1.3)
    open_ = np.maximum(open_, np.clip(1.25 - q / .0075, 0, 1) * soft(.85, 1.5, where) * .9)
    # Patches: a trench across one lane, mended edges, a square or two.
    inside = np.max([patch(.35, 4.5, 9.0, 10.1, 91), patch(1.9, 4.5, 14.6, 18.2, 95), patch(-4.5, -1.7, 21.9, 24.1, 99),
                     patch(-1.95, -.85, 4.0, 5.3, 103), patch(-4.5, -2.35, 28.0, 31.2, 107)], 0)
    tone = .8 * fbm((H, W), (LONG / 2.2, WIDE / 2.2), 111, 5, .6) + .3 * fbm((H, W), (LONG / .5, WIDE / .5), 112, 3)
    # Oil: drops down the middle of each lane, a few of them spilt.
    r = np.random.default_rng(113)
    drops = np.zeros((H, W), np.float32)
    for _ in range(420):
        x0, s0, k = r.choice([-1.6, 1.6]) + r.normal(0, .28), r.uniform(0, LONG), r.uniform(.006, .02) * (1 + 3.5 * (r.random() < .06))
        i, j = int(s0 / PY), int((x0 + WIDE / 2) / PX)
        ii, jj = np.arange(i - 24, i + 25), np.arange(j - 28, j + 29)
        jj = jj[(jj >= 0) & (jj < W)]
        e = np.hypot((ii * PY - s0)[:, None], (jj * PX - WIDE / 2 - x0)[None])
        at = np.ix_(ii % H, jj)
        drops[at] = np.maximum(drops[at], soft(k * 1.5, k * .6, e) * r.uniform(.3, 1.))
    # Rubber: each wheel's own line, drifting, with the tread's ribs in it.
    rubber = np.zeros((H, W), np.float32)
    for k in range(16):
        x0 = r.choice([-2.35, -.85, .85, 2.35]) + r.normal(0, .22)
        at = x0 + ragged(H, PY, 200 + k, [(16, .16), (7., .05)])
        at = gaussian_filter1d(at, 90, mode="wrap")
        d = np.abs(X[None] - at[:, None])
        a, b = r.uniform(0, LONG), r.uniform(5, 13)
        t = ((S - a) % LONG) / b
        on = np.where(t < 1, soft(0, .15, t) * soft(1, .6, t), 0) * r.uniform(.35, 1)
        rib = .72 + .28 * np.cos(d / .034 * 2 * np.pi)
        rubber = np.maximum(rubber, soft(.092, .070, d) * rib * on[:, None])
    rubber *= .75 + .25 * fbm((H, W), (LONG / .8, WIDE / .1), 121, 3)
    save("cj_road_marks", calm(smaller(np.stack([open_, .5 + tone * .09 - .30 * drops, np.clip(.5 + inside / .24, 0, 1), 1 - np.clip(rubber, 0, 1)], -1).astype(np.float32)), 0, (1, 2, 3)))


def bake_snow():
    """What the ploughs and the cars leave: wheels' tracks worn down to the road, slush thrown up beside them in lumps, wind
    tongues from the sides, the odd print of a tyre."""
    k = Scan("snow_05", 1024)
    clod = np.clip(share(k.colour, even=.5) @ LUM, 0, 2)
    # Between its two rows of treads lies snow with holes trodden in it; the treads themselves, at a car tyre's size.
    n = 1024
    snow = np.tile(clod[:, int(n * .26):int(n * .74)], (1, 1))
    tread = clod[:, int(n * .01):int(n * .25)]
    def lay(a, high, wide, sy=0., sx=0.):
        """A piece of picture laid over the strip, `high` x `wide` metres, there and back so that its edges meet."""
        y = ((S + sy) / high * a.shape[0]) % a.shape[0]
        t = ((X + WIDE / 2 + sx) / wide) % 2
        x = np.where(t < 1, t, 2 - t) * (a.shape[1] - 1)
        return map_coordinates(a, np.meshgrid(y, x, indexing="ij"), order=1, mode="grid-wrap")
    lumps = .6 * lay(snow, 2.0, 1.0) + .4 * lay(snow[::-1], 32 / 13, 1.23, .7, .3)
    lumps = (lumps - lumps.mean()) / lumps.std()
    fine = fbm((H, W), (LONG / .22, WIDE / .22), 131, 4)
    big = fbm((H, W), (LONG / 3.2, WIDE / 1.1), 132, 4)
    tongue = fbm((H, W), (LONG / 7., WIDE / 1.7), 133, 4)
    way = [gaussian_filter1d(c + ragged(H, PY, 140 + q, [(12, .13), (5, .06)]), 60, mode="wrap") for q, c in enumerate((-2.32, -.88, .88, 2.32))]
    worn = np.max([np.exp(-(np.abs(X[None] - w[:, None]) / .31) ** 3) for w in way], 0)
    ridge = np.max([np.exp(-((np.abs(X[None] - w[:, None]) - .44) / .13) ** 2) for w in way], 0)
    middle = np.exp(-(X / .62) ** 2)[None]
    side = soft(2.45, 3.2, np.abs(X))[None]
    deep = .44 + .34 * middle + .52 * side + .24 * ridge * (.6 + .4 * np.clip(big, -1, 1)) - .60 * worn + .13 * tongue + .09 * big
    # A few prints of a tyre where someone strayed onto the snow.
    prints = np.zeros((H, W), np.float32)
    for q, (c, a, b) in enumerate(((.05, 3., 11.), (-2.95, 15., 24.), (2.98, 22., 31.))):
        at = gaussian_filter1d(c + ragged(H, PY, 150 + q, [(8, .12)]), 80, mode="wrap")
        t = (X[None] - at[:, None]) / .21 * .5 + .5
        ink = map_coordinates(tread, [np.broadcast_to((S / 1.143 * n) % n, (W, H)).T, np.clip(t, 0, 1) * (tread.shape[1] - 1)], order=1, mode="grid-wrap")
        on = (t > 0) & (t < 1)
        prints = np.maximum(prints, np.where(on, soft(1.0, .5, ink), 0) * (soft(a, a + 1.2, S) * soft(b, b - 1.2, S))[:, None])
    h = deep + .055 * lumps * (.4 + .6 * soft(.2, .6, deep)) + .035 * fine - .12 * prints
    trod = np.clip(.5 + .12 * lumps + .06 * fine - .4 * prints - .35 * ridge * .5, 0, 1)
    h = np.clip(gaussian_filter(h, .5, mode=("wrap", "nearest")), 0, 1)
    save("cj_road_snow", smaller(np.stack([h, h, h, 1 - .5 * trod], -1).astype(np.float32)))


JOBS = {"grain": bake_grain, "cracks": bake_cracks, "marks": bake_marks, "snow": bake_snow}

if __name__ == "__main__":
    args = sys.argv[1:]
    if "--look" in args:
        k = args.index("--look")
        LOOK = Path(args[k + 1])
        del args[k:k + 2]
    for w in args or list(JOBS):
        t0 = time.time()
        JOBS[w]()
        print(f"-- {w} {time.time() - t0:.0f} s", flush=True)
