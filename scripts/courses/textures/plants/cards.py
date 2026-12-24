# /// script
# requires-python = ">=3.10"
# dependencies = ["numpy", "scipy", "pillow", "OpenEXR"]
# ///
"""Makes the app's plants for the Stelvio out of render.py's photographs. Runs on a Mac (its `sips` writes the ASTC).

    uv run --script scripts/courses/textures/plants/cards.py

- cj_alps_plants.astcz, cj_alps_plants_data.astcz: every bough from three sides, the strips of meadow, bark
- cj_alps_far.astcz, cj_alps_far_data.astcz: every tree from VIEWS sides, side by side
- cj_alps_trees.bin: the trees' meshes near by and in the middle distance, a few flat cards for every bough of grow.py, where it is
  in the photographs of the whole tree; and where in the pictures everything lies (see `write`)

A picture has colour and coverage; its data (half the size): how the surface faces to the right and up in the picture, 0.5 none, and in
blue how open it is to the sky. The smaller copies keep the coverage: a tree gets no thinner with distance.
"""
import math
import struct
import subprocess
import sys
import tempfile
import zlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.ndimage import distance_transform_edt, gaussian_filter, gaussian_filter1d, map_coordinates

sys.path.insert(0, str(Path(__file__).resolve().parent))
import grow
from exr import shot
from frames import VIEWS
from tubes import tube

ROOT = Path(__file__).resolve().parents[4]
OUT = ROOT / "CycleJames" / "Resources" / "CourseTextures"
CACHE = ROOT / "scripts" / "courses" / ".cache"
CUT = .44                                           # the shader's: a point less covered than this is left out
BARKS = dict(spruceBark=("fir_tree_01/textures/fir_tree_01_bark_diff_2k.jpg", (.150, .118, .092)), larchBark=("pine_bark/colour.jpg", (.175, .122, .090)),
             leafBark=("tree_small_02/textures/tree_small_02_branch_diff_2k.jpg", (.200, .175, .145)))


# The scans' colours turned to those of a mountain forest in July (linear). A spruce wood is dark and rather blue.
TONE = dict(spruce=(.50, .60, .67), larch=(.62, .62, .74), arolla=(.72, .86, 1.0), mugo=(.72, .86, .86), ash=(.66, .70, .60), oval=(.84, .73, .60), slim=(.77, .76, .60),
            hazel=(.75, .64, .52), alder=(.50, .52, .45), tuft_grass2=(.50, .72, .58), tuft_grass=(.70, .86, .72), tuft_flowers=(.80, .88, .85), tuft_sedge=(.62, .66, .60), tuft_heath=(.42, .50, .44),
            tuft_fern=(1.05, 1.0, 1.1), tuft_herbs=(.95, .95, 1.0))


def toned(name, c):
    return c * np.array(next(v for k, v in TONE.items() if name.startswith(k)), np.float32)


def deflate(b):
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return c.compress(b) + c.flush()


# ---------------------------------------------------------------- pictures

class Sprite:
    """Colour (linear), coverage, facing (right, up), openness; and the frame it shows, in metres."""

    def __init__(self, c, a, n, s, frame, margin=2, crop=True):
        self.frame = frame; h, w = a.shape; box = (0, 0, w, h)
        if crop:
            ys, xs = np.nonzero(a > .04)
            box = (max(xs.min() - margin, 0), max(ys.min() - margin, 0), min(xs.max() + 1 + margin, w), min(ys.max() + 1 + margin, h))
        x0, y0, x1, y1 = box; self.box = box; self.full = (w, h); k = np.s_[y0:y1, x0:x1]
        self.c, self.a, self.n, self.s = c[k].copy(), a[k].copy(), n[k].copy(), s[k].copy()

    def place(self, u, v):
        """The point of the bough at u, v (0-1 across and down the kept part), in its frame's plane."""
        f = self.frame; x0, y0, x1, y1 = self.box; w, h = self.full
        x = ((x0 + (x1 - x0) * u) / w - .5) * f["w"]; y = (.5 - (y0 + (y1 - y0) * v) / h) * f["h"]
        return np.array(f["centre"]) + np.array(f["right"]) * x + np.array(f["up"]) * y


def smaller(k, c, a, n, s):
    """The same picture at `k` of its size, every point weighed by its coverage."""
    size = (max(round(a.shape[1] * k), 4), max(round(a.shape[0] * k), 4))
    f = lambda x: np.asarray(Image.fromarray(x.astype(np.float32), mode="F").resize(size, Image.BOX if k <= .5 else Image.HAMMING))
    A = f(a); w = np.maximum(A, 1e-3)
    each = lambda x: np.stack([f(x[..., j] * a) / w for j in range(3)], -1)
    return each(c), A, each(n), f(s * a) / w


def facing(n, a, f, soft):
    """Which way it faces in the picture, needles and leaves taken together over `soft` points."""
    v = np.stack([n @ np.array(f[k]) for k in ("right", "up", "back")], -1); v[..., 2] = np.abs(v[..., 2]) + .15
    w = gaussian_filter(a, soft) + 1e-3
    v = np.stack([gaussian_filter(v[..., k] * a, soft) / w for k in range(3)], -1)
    return (v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-4))[..., :2]


def rounded(v, a, by):
    """`facing` of a whole tree, turned outwards by where in its crown a point is: one side in the sun, the other in the shade."""
    x = np.arange(a.shape[1]) - (a.shape[1] - 1) / 2
    wide = gaussian_filter1d(np.maximum((np.abs(x) * (a > .4)).max(1), 2.), a.shape[0] / 30)[:, None]
    side = np.clip(x / wide, -1, 1)
    z = np.sqrt(np.maximum(1 - (v ** 2).sum(-1), .02)) * .8 + .35 * np.sqrt(1 - side ** 2)
    n = np.stack([v[..., 0] * .8 + by * side, v[..., 1] * .8 + .12, z], -1)
    return (n / np.linalg.norm(n, axis=-1, keepdims=True))[..., :2]


def open_sky(s, a, gamma, top=88):
    """0-1, the most open part 1."""
    r = np.percentile(s[a > .6], top)
    return np.clip(np.maximum(s, 0) / max(r, 1e-3), 0, 1) ** gamma


def bough_sprites():
    out = {}
    for b in grow.BOUGHS:
        for v in ("top", "side", "front"):
            c, a, n, s, f = shot(f"{b}_{v}")
            if v == "front" or b.startswith(("ash", "oval")):           # seen less, or with larger leaves
                c, a, n, s = smaller(.72 if v == "front" else .84, c, a, n, s)
            out[f"{b}_{v}"] = Sprite(toned(b, c), a, facing(n, a, f, 1.4), open_sky(s, a, .95), f)
    for t in grow.TUFTS:
        c, a, n, s, f = shot(f"{t}_side"); a = a.copy()
        w = a.shape[1]; x = np.arange(w); a *= np.clip(np.minimum(x, w - 1 - x) / 10, 0, 1)      # nothing cut off at the ends
        c = toned(f"tuft_{t}", c); out[f"tuft_{t}"] = Sprite(c, a, facing(n, a, f, 1.5), open_sky(s, a, .80), f)
        # Its foot stays on the picture's lower edge.
        p = out[f"tuft_{t}"]; h = a.shape[0]; y1 = p.box[3]
        if y1 < h:
            p = Sprite(c, a, facing(n, a, f, 1.5), open_sky(s, a, .80), f, crop=False); out[f"tuft_{t}"] = p
    for b, (file, tone) in BARKS.items():
        im = Image.open(CACHE / "scans" / file).convert("RGB"); w, h = im.size
        if b == "leafBark":
            im = im.crop((int(w * .55), int(h * .05), int(w * .80), int(h * .30)))
        c = (np.asarray(im.resize((256, 256), Image.LANCZOS), np.float32) / 255) ** 2.2
        l = c.mean(-1); c = c / (gaussian_filter(l, 40, mode="wrap") / l.mean())[..., None]
        if b == "leafBark":                          # made to meet itself round the trunk
            k = np.clip(np.abs(np.arange(256) - 127.5) / 127.5 * 2 - 1, 0, 1)[None, :, None] * .5; c = c * (1 - k) + c[:, ::-1] * k
        c = (c.mean(-1, keepdims=True) * .55 + c * .45); c = c / c.mean((0, 1)) * np.array(tone)
        g = gaussian_filter(c.mean(-1), 1.2, mode="wrap") / c.mean() * 2.2; n = np.stack([-(np.roll(g, -1, 1) - np.roll(g, 1, 1)), np.roll(g, -1, 0) - np.roll(g, 1, 0)], -1)
        out[b] = Sprite(np.clip(c, 0, 1).astype(np.float32), np.ones((256, 256), np.float32), np.clip(n, -.8, .8), np.clip(.5 + .5 * g / g.max(), 0, 1), None, crop=False)
    return out


def tree_sprites(names):
    out = {}
    for n in names:
        views = [(*smaller(.96, *x[:4]), x[4]) for x in (shot(f"{n}_{v}") for v in range(VIEWS))]
        s_all = np.concatenate([v[3][v[1] > .6] for v in views]); r = np.percentile(s_all, 92); parts = []
        for c, a, nn, s, f in views:
            a = a.copy(); a[:, :2] = 0; a[:, -2:] = 0; a[:1] = 0
            parts.append((toned(n, c), a, rounded(facing(nn, a, f, 1.2), a, .85), np.clip(np.maximum(s, 0) / r, 0, 1) ** .75))
        w = min(p[1].shape[1] for p in parts); h = min(p[1].shape[0] for p in parts)
        out[n] = Sprite(*[np.concatenate([p[k][:h, :w] for p in parts], 1) for k in range(4)], views[0][4], crop=False); out[n].cell = w
    return out


def pack(sprites, width, pad=8):
    """Shelves, the tallest first, each piece into the first shelf it fits. {name: (x, y)}, height."""
    at, shelves, y = {}, [], 0
    for n in sorted(sprites, key=lambda n: (-sprites[n].a.shape[0], -sprites[n].a.shape[1])):
        h, w = sprites[n].a.shape; w2, h2 = (w + pad + 7) // 8 * 8, (h + pad + 7) // 8 * 8
        assert w <= width, n
        for s in shelves:
            if s[1] + w <= width and h2 <= s[2]:
                at[n] = (s[1], s[0]); s[1] += w2; break
        else:
            at[n] = (0, y); shelves.append([y, w2, h2]); y += h2
    return at, y


def spread(rgb, a, least=.10):
    """The colour carried out past the edge."""
    if (a >= least).all():
        return rgb
    _, i = distance_transform_edt(a < least, return_indices=True)
    return rgb[i[0], i[1]]


def astc(rgba):
    with tempfile.TemporaryDirectory() as t:
        p = Path(t) / "a.png"; q = Path(t) / "a.astc"
        Image.fromarray(rgba[::-1]).save(p, compress_level=1)                                  # ImageIO writes the rows bottom first
        subprocess.run(["sips", "-s", "format", "astc", str(p), "--out", str(q)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        b = q.read_bytes(); h, w = rgba.shape[:2]
        assert b[4] == 4 and b[5] == 4 and len(b) - 16 == ((w + 3) // 4) * ((h + 3) // 4) * 16
        return b[16:]


def half(x):
    h, w = x.shape[:2]
    return x.reshape(h // 2, 2, w // 2, 2, *x.shape[2:]).mean((1, 3))


def sheet(name, sprites, width, height, levels=6):
    at, used = pack(sprites, width); print(f"{name}: {len(sprites)} pictures, {used} of {height} rows", flush=True)
    assert used <= height, f"{name} needs {used} rows"
    C = np.zeros((height, width, 3), np.float32); A = np.zeros((height, width), np.float32); D = np.zeros((height, width, 3), np.float32); D[..., :2] = .5
    for n, (x, y) in at.items():
        s = sprites[n]; h, w = s.a.shape; k = np.s_[y:y + h, x:x + w]
        C[k] = s.c; A[k] = s.a; D[k][..., :2] = s.n * .5 + .5; D[k][..., 2] = s.s
        if s.frame is None:                                                                    # bark goes round: its edge runs on
            for q in range(6):
                C[y:y + h, min(x + w + q, width - 1)] = s.c[:, q]; A[y:y + h, min(x + w + q, width - 1)] = 1; D[y:y + h, min(x + w + q, width - 1), 2] = s.s[:, q]; D[y:y + h, min(x + w + q, width - 1), :2] = s.n[:, q] * .5 + .5
    cover = {n: float((sprites[n].a > CUT).mean()) for n in at}
    colour, data = [], []
    P, W = C * A[..., None], A.copy(); Q = D * A[..., None]
    for l in range(levels):
        if l:
            P, W, Q = half(P), half(W), half(Q)
        k = np.maximum(W, 1e-4)[..., None]; a = W.copy()
        if l:                                                                                  # as much of each picture stays as there was
            for n, (x, y) in at.items():
                h, w = sprites[n].a.shape; r = np.s_[y >> l:max((y + h) >> l, (y >> l) + 1), x >> l:max((x + w) >> l, (x >> l) + 1)]; v = W[r]
                if cover[n] < .985 and v.size > 8:
                    t = np.quantile(v, 1 - cover[n]); a[r] = np.clip(v * min(CUT / max(t, 1e-3), 8), 0, 1)
        rgb = spread(P / k, W) ** (1 / 2.2)
        colour.append(np.round(np.clip(np.concatenate([rgb, a[..., None]], -1), 0, 1) * 255).astype(np.uint8))
        if l:
            d = spread(Q / k, W); data.append(np.round(np.clip(np.concatenate([d, np.ones_like(d[..., :1])], -1), 0, 1) * 255).astype(np.uint8))
    Image.fromarray(colour[0]).save(CACHE / "plants" / f"{name}.png", compress_level=1); Image.fromarray(data[0][..., :3]).save(CACHE / "plants" / f"{name}_data.png", compress_level=1)
    with ThreadPoolExecutor(4) as ex:
        for file, ls in ((name, colour), (name + "_data", data)):
            b = deflate(b"".join(ex.map(astc, ls)))
            (OUT / f"{file}.astcz").write_bytes(b"CJAZ" + struct.pack("<III", ls[0].shape[1], ls[0].shape[0], len(ls)) + b); print(f"{file}.astcz: {len(b) // 1000} KB", flush=True)
    return {n: (x / width, y / height, (x + sprites[n].a.shape[1]) / width, (y + sprites[n].a.shape[0]) / height) for n, (x, y) in at.items()}


# ---------------------------------------------------------------- meshes

class Mesh:
    def __init__(self):
        self.p, self.uv, self.t, self.n, self.sway, self.count = [], [], [], [], [], 0

    def add(self, p, uv, t, n, sway):
        self.p.append(np.asarray(p, float)); self.uv.append(np.asarray(uv, float)); self.t.append(np.asarray(t, int) + self.count); self.n.append(np.asarray(n, float)); self.sway.append(np.broadcast_to(sway, len(p)).astype(float))
        self.count += len(p)

    def done(self):
        return tuple(np.concatenate(x) for x in (self.p, self.uv, self.t, self.n, self.sway))


points = {}


def cloud(b):
    if b not in points:
        d = np.load(CACHE / "plants" / "meshes" / f"{b}.npz"); p = d["p"]; r = np.random.default_rng(5)
        # Evenly over the surface, not over the mesh's corners.
        f = d["f"]; A = np.linalg.norm(np.cross(p[f[:, 1]] - p[f[:, 0]], p[f[:, 2]] - p[f[:, 0]]), axis=1); k = r.choice(len(f), 12000, p=A / A.sum())
        points[b] = p[f[k]].mean(1)
    return points[b]


def bough_cards(b, S, rect, fine):
    """A bough as cards in its own frame: from above, following how it sags; from the side; near by from the front too."""
    m = Mesh(); q = cloud(b); L = grow.BOUGH_LENGTH[b]

    def grid(sp, nu, nv, lift=None, plane=None):
        s = S[sp]; r = rect[sp]; ps, uv = [], []
        for j in range(nv + 1):
            for i in range(nu + 1):
                u, v = i / nu, j / nv; p = s.place(u, v)
                if lift:
                    w = np.exp(-((q[:, 0] - p[0]) ** 2 + (q[:, 2] - p[2]) ** 2) / (2 * (.11 * L) ** 2)) + 1e-9; p[1] = (q[:, 1] * w).sum() / w.sum()
                if plane:
                    p[plane[0]] = plane[1]
                ps.append(p); uv.append((r[0] + (r[2] - r[0]) * u, r[1] + (r[3] - r[1]) * v))
        t = [x for j in range(nv) for i in range(nu) for a in [j * (nu + 1) + i] for x in ((a, a + nu + 1, a + 1), (a + 1, a + nu + 1, a + nu + 2))]
        ps = np.array(ps); m.add(ps, uv, t, np.zeros((len(ps), 3)), np.clip(ps[:, 0] / L, 0, 1))
    leafy = b.startswith(("ash", "oval", "mugo"))
    grid(f"{b}_top", *((2, 2) if fine and not leafy else (2, 1)), lift=True)
    grid(f"{b}_side", 1, 1, plane=(2, float(np.median(q[:, 2]))))
    if fine or leafy:
        grid(f"{b}_front", 1, 1, plane=(0, float(np.quantile(q[:, 0], .55))))
    return m.done()


RAYS = np.array([(math.cos(a) * math.cos(e), math.sin(e), math.sin(a) * math.cos(e)) for e, k in ((-.25, 5), (.15, 8), (.6, 7), (1.05, 5), (1.5, 1)) for a in np.arange(k) / k * grow.TAU + e])
RAY_W = np.array([.45] * 5 + [1.] * 8 + [1.] * 7 + [1.] * 5 + [1.])


def shade(t):
    """How open to the sky each place in the crown is: needles counted in boxes, looked through every way."""
    H = t["height"]; c = H / 26 if t["species"] < 3 else max(H, t["half"] * 2) / 22; P, W = [], []
    r = np.random.default_rng(9)
    for b, M in t["boughs"]:
        q = cloud(b)[r.integers(0, 12000, 90)]; s = np.cbrt(np.linalg.det(M[:3, :3])); P.append(q @ M[:3, :3].T + M[:3, 3]); W.append(np.full(90, (s * grow.BOUGH_LENGTH[b]) ** 2 / 90))
    P, W = np.concatenate(P), np.concatenate(W); lo = P.min(0) - 2 * c; n = np.ceil((P.max(0) + 2 * c - lo) / c).astype(int)
    D = np.zeros(n); np.add.at(D, tuple(((P - lo) / c).astype(int).T), W / c ** 3); D = gaussian_filter(D, .7)

    def f(p):
        out = np.zeros(len(p))
        for d, w in zip(RAYS, RAY_W):
            k = np.zeros(len(p))
            for j in range(12):
                x = (p + d * c * (.6 + j) - lo) / c - .5; k += map_coordinates(D, x.T, order=1, mode="constant")
            out += w * np.exp(-k * c * .42)
        return out / RAY_W.sum()
    return f


def tree_mesh(t, S, rect, fine, shades):
    H = t["height"]; m = Mesh(); r = np.random.default_rng(17); leafy = t["species"] >= 3; low = t["species"] in (grow.MUGO, grow.BUSH)
    bark = rect[t["bark"]]
    for k, (P, R) in enumerate(t["wood"]):
        P, R = np.asarray(P, float), np.asarray(R, float)
        if low and not fine or k and not fine:
            continue
        along = np.r_[0, np.cumsum(np.linalg.norm(np.diff(P, axis=0), axis=1))]
        if k == 0 and not low:                          # rings about as far apart as the trunk is round, fewer higher up
            z, at = [0.], 0.
            while at < along[-1]:
                at += max(R[0] * 5.5, .4) * (1 + 3 * at / along[-1]) * (1 if fine else 5); z.append(min(at, along[-1]))
            z = np.array(z)
        else:
            z = np.linspace(0, along[-1], 4 if fine else 2)
        P2 = np.stack([np.interp(z, along, P[:, j]) for j in range(3)], 1); R2 = np.interp(z, along, R); sides = (8 if k == 0 else 4) if fine else 4
        p, n, _, f = tube(P2, R2, sides); j = np.arange(len(p)); u, v = (j % (sides + 1)) / sides, (j // (sides + 1)) % 2
        m.add(p, np.stack([bark[0] + (bark[2] - bark[0]) * u, bark[1] + (bark[3] - bark[1]) * (.01 + .98 * v)], 1), f, n * 4, 0)
    trunk = m.count; P0 = np.asarray(t["wood"][0][0]); c = np.array([0, H * (.55 if not low else .1), 0])
    boughs = t["boughs"]
    for k, (b, M) in enumerate(boughs):
        s = 1.
        if not fine:                                    # fewer of them, each fuller
            if k % 5 in (1, 3):
                continue
            s = 1.30
        key = (b, fine)
        if key not in tree_mesh.cards:
            tree_mesh.cards[key] = bough_cards(b, S, rect, fine)
        p, uv, f, _, sw = tree_mesh.cards[key]; q = p * np.array([1.04 if s > 1 else 1, s, s]); q = q @ M[:3, :3].T + M[:3, 3]
        if leafy:
            n = (q - c) / np.array([t["half"], H * .5, t["half"]]); n = n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), .3) * .8 + np.array([0, .35, 0])
        else:
            a = np.stack([np.interp(q[:, 1], P0[:, 1], P0[:, j]) for j in (0, 2)], 1); o = q[:, [0, 2]] - a; o = o / np.maximum(np.linalg.norm(o, axis=1, keepdims=True), .25)
            n = np.stack([o[:, 0] * .85, np.full(len(o), .55), o[:, 1] * .85], 1)
        q[:, 1] = np.maximum(q[:, 1], -.02 * H)
        m.add(q, uv, f, n, sw * min(np.linalg.norm(M[:3, 0]) * grow.BOUGH_LENGTH[b] / (.14 * H), 1))
    p, uv, f, n, sw = m.done(); ao = shades(p)
    # The deepest shade to the most open, over the leaves.
    a, b = np.quantile(ao[trunk:], (.02, .97)); low = .34 if leafy else .20; ao = np.clip(low + (1 - low) * (np.clip((ao - a) / (b - a), 0, 1)) ** .75, 0, 1); ao[:trunk] = np.minimum(ao[:trunk] * 1.05, .9)
    return p / H, uv, f, n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-6), ao, sw


tree_mesh.cards = {}


def trim(s):
    """The smallest shape of six corners that holds the crown in every view: as wide as the picture somewhere, narrower at the foot and at
    the top. (Half widths at the foot and the top in shares of the picture's; how high up it is widest.) Nothing is drawn beside a spire."""
    h = s.a.shape[0]; v = s.a[:, :s.cell * VIEWS].reshape(h, VIEWS, s.cell).max(1) > .40
    x = np.abs(np.arange(s.cell) - (s.cell - 1) / 2) / (s.cell / 2); w = np.minimum((x * v).max(1) + 2 / s.cell, 1); up = 1 - (np.arange(h) + .5) / h; best = (9, 1., 1., .5)
    for m in np.linspace(.06, .94, 45):
        a, b = up < m - .01, up > m + .01; k = up[a] / m; q = (up[b] - m) / (1 - m)
        foot = float(np.clip(((w[a] - k) / (1 - k)).max(), .05, 1)); top = float(np.clip(((w[b] - (1 - q)) / q).max(), .05, 1))
        best = min(best, (m * (1 + foot) / 2 + (1 - m) * (1 + top) / 2, foot, top, m))
    return best


def write(trees, S, rect, far, F):
    """"CJTR", u32 kinds, u32 tufts; then all raw deflate. A kind: u32 species (103 a bush); f32 the heights it stands for, half its picture's
    width in heights; f32 u0, v0 of its first view, one view's width, v1; 3 x f32 the shape of the crown
    (`trim`); u32 vertices, triangles near by, and in the middle distance.
    A tuft: f32 u0, v0, u1, v1, width, height (m), its mean colour (linear). Then each kind's near and middle mesh: vertices of 18 bytes
    (3 x i16 position in heights / 16000, 3 x i8 normal, u8 openness, 2 x u16 place in the picture, u8 sway, 3 x 0), u16 indices."""
    head, body = b"", b""
    for t in trees:
        n = t["name"]; u0, v0, u1, v1 = far[n]; shades = shade(t); cw = (u1 - u0) / VIEWS
        ms = [tree_mesh(t, S, rect, fine, shades) for fine in (True, False)]
        cut = trim(F[n]); head += struct.pack("<I10f", t["species"], *t["range"], t["half"] / t["height"], u0, v0, cw, v1, *cut[1:])
        for p, uv, f, nr, ao, sw in ms:
            assert len(p) < 65536 and np.abs(p).max() < 2.04, (n, len(p), np.abs(p).max())
            head += struct.pack("<II", len(p), len(f)); v = np.zeros(len(p), np.dtype([("p", "<i2", 3), ("n", "i1", 3), ("o", "u1"), ("t", "<u2", 2), ("s", "u1"), ("z", "u1", 3)]))
            v["p"] = np.round(p * 16000); v["n"] = np.round(nr * 127); v["o"] = np.round(ao * 255); v["t"] = np.round(uv * 65535); v["s"] = np.round(np.clip(sw, 0, 1) * 255)
            body += v.tobytes() + f.astype("<u2").tobytes()
        print(f"{n}: {t['height']:.1f} m, half {t['half']:.1f} m, {len(t['boughs'])} boughs, {len(ms[0][2])} / {len(ms[1][2])} triangles, {100 * cut[0]:.0f} % of the picture drawn", flush=True)
    for name in grow.TUFTS:
        s = S[f"tuft_{name}"]; k = s.a > .6; x0, y0, x1, y1 = s.box
        head += struct.pack("<9f", *rect[f"tuft_{name}"], (x1 - x0) / s.full[0] * s.frame["w"], (y1 - y0) / s.full[1] * s.frame["h"], *(s.c[k] * (.62 + .38 * s.s[k])[:, None]).mean(0))
    b = deflate(head + body); (OUT / "cj_alps_trees.bin").write_bytes(b"CJTR" + struct.pack("<II", len(trees), len(grow.TUFTS)) + b); print(f"cj_alps_trees.bin: {len(b) // 1000} KB")


if __name__ == "__main__":
    trees = [grow.plan(n) for n in grow.TREES]
    S = bough_sprites(); F = tree_sprites(grow.TREES)
    if "meshes" in sys.argv:                            # the pictures as they were: their places come out the same
        width, height = 4096, 2048
        rect, far = ({n: (x / width, y / height, (x + s[n].a.shape[1]) / width, (y + s[n].a.shape[0]) / height) for n, (x, y) in pack(s, width)[0].items()} for s in (S, F))
    else:
        rect = sheet("cj_alps_plants", S, 4096, 2048); far = sheet("cj_alps_far", F, 4096, 2048)
    write(trees, S, rect, far, F)
