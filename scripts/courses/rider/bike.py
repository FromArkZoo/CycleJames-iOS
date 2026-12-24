"""The parts of his bike that are moulded, wrapped or printed: frame and fork, bar, tape, hoods, levers, stem, saddle, bottle, computer.
(RiderBike.swift makes what is turned or cut: wheels, gears, brakes, axles.)

python bike.py <build dir>   writes bike.npz (parts for export.py), bike_color/normal/rough .jpg and tyre_color.jpg
Points are in the bike's frame, as in RiderBike.swift: x right, y up from the road, -z forward; `f` metres forward of the bottom bracket.
Tubes that are one moulding are drawn onto the smooth union of them all, so their joints have the soft fillets of a carbon frame.
"""
import sys, time
import numpy as np
from scipy.interpolate import CubicSpline, PchipInterpolator
from bake import Canvas, sky, step, noise, fbm, srgb, linear, hexc, save
from paint import Text, monogram, warm, lerp, band, NAVY, MIDNIGHT, INK, CYAN, WHITE
from cloth import vnormals

SIDE = 1.2                                                                     # metres the sheet stands for
def P(f, u, x=0.0): return np.array([x, u, 0.0965 - f])
def seat(l, x=0.0): return P(-0.2840 * l, 0.263 + 0.9588 * l, x)
def steerer(l): return P(0.390 - 0.2924 * l, 0.828 + 0.9563 * l)
def rows(a): return a / np.maximum(np.linalg.norm(a, axis=-1, keepdims=True), 1e-9)
def ramp(*v): v = np.asarray(v, float); return lambda t: np.interp(t, np.linspace(0, 1, len(v)), v)


class Tube:
    """A swept superellipse: half widths a(t) along `side`, b(t) across it."""
    def __init__(self, pts, a, b, e=2.0, side=(1, 0, 0), n=121):
        pts = np.asarray(pts, float); s = np.r_[0, np.cumsum(np.linalg.norm(np.diff(pts, axis=0), axis=1))]; q = np.linspace(0, 1, n); c = CubicSpline(s, pts) if len(pts) > 2 else None
        self.o = c(q * s[-1]) if c else pts[0] + (pts[1] - pts[0]) * q[:, None]; self.L = np.linalg.norm(np.diff(self.o, axis=0), axis=1).sum(); self.t = rows(np.gradient(self.o, axis=0)); x = np.broadcast_to(np.asarray(side, float), self.o.shape)
        self.x = rows(x - (x * self.t).sum(1, keepdims=True) * self.t); self.y = np.cross(self.t, self.x); self.q, self.e = q, e; self.a, self.b = (g(q) if callable(g) else np.full(n, float(g)) for g in (a, b))
    def mesh(self, nu, nv, where=None):
        """Grid of points nu x (nv + 1), and for each t and the angle round it."""
        t = np.linspace(0, 1, nu) if where is None else where; th = np.linspace(0, 2 * np.pi, nv + 1); k = lambda A: np.stack([np.interp(t, self.q, A[:, i]) for i in range(3)], 1); c, s = np.cos(th), np.sin(th); X, Y = np.sign(c) * abs(c) ** (2 / self.e), np.sign(s) * abs(s) ** (2 / self.e)
        return k(self.o)[:, None] + (np.interp(t, self.q, self.a)[:, None] * X)[..., None] * k(self.x)[:, None] + (np.interp(t, self.q, self.b)[:, None] * Y)[..., None] * k(self.y)[:, None], np.repeat(t, nv + 1), np.tile(th, nu)
    def far(self, p):
        """Metres from its surface, near enough close by; negative inside."""
        m = len(self.o); c = self.o[::4]; i = np.argmin(((p[:, None] - c[None]) ** 2).sum(2), 1) * 4.0; step_ = self.L / (m - 1)
        def at(A, i): j = np.minimum(i.astype(int), m - 2); h = i - j; return A[j] * (1 - h)[:, None] + A[j + 1] * h[:, None] if A.ndim > 1 else A[j] * (1 - h) + A[j + 1] * h
        for _ in range(6): i = np.clip(i + np.clip(((p - at(self.o, i)) * at(self.t, i)).sum(1) / step_, -6, 6) * .85, 0, m - 1)     # to where the curve runs square to the way there
        v = p - at(self.o, i); X, Y, Z = (v * at(self.x, i)).sum(1), (v * at(self.y, i)).sum(1), (v * at(self.t, i)).sum(1); Z = np.where((i <= 0) | (i >= m - 1), Z, 0); a, b = at(self.a, i), at(self.b, i)
        rho = (abs(X / a) ** self.e + abs(Y / b) ** self.e) ** (1 / self.e); R = np.hypot(X, Y); D = np.where(rho > 1e-3, R * (1 - 1 / np.maximum(rho, 1e-3)), -np.minimum(a, b)); return np.where(abs(Z) > 1e-6, np.hypot(np.maximum(D, 0), Z), D)


def union(tubes, p, k):
    d = tubes[0].far(p)
    for t in tubes[1:]: e = t.far(p); h = np.clip(0.5 + 0.5 * (e - d) / k, 0, 1); d = e * (1 - h) + d * h - k * h * (1 - h)
    return d
def slope(tubes, p, k, e=2e-4): return np.stack([union(tubes, p + e * a, k) - union(tubes, p - e * a, k) for a in np.eye(3)], 1) / (2 * e)


def quads(nu, nv): i, j = np.meshgrid(np.arange(nu - 1), np.arange(nv), indexing="ij"); a, b, c, d = i * (nv + 1) + j, i * (nv + 1) + j + 1, (i + 1) * (nv + 1) + j + 1, (i + 1) * (nv + 1) + j; return np.concatenate([np.stack([a, b, c], 2).reshape(-1, 3), np.stack([a, c, d], 2).reshape(-1, 3)])
def facing(X, N, T): n = np.cross(X[T[:, 1]] - X[T[:, 0]], X[T[:, 2]] - X[T[:, 0]]); f = (n * (N[T[:, 0]] + N[T[:, 1]] + N[T[:, 2]])).sum(1); return np.where((f >= 0)[:, None], T, T[:, ::-1])


class Sheet:
    """Places on the sheet, in metres: asked for by name, then laid out in rows, the tallest first."""
    def __init__(self): self.at = {}
    def put(self, name, w, h): self.at[name] = (0, 0, w, h)
    def lay(self):
        x, y, row = 0.006, 0.006, 0.0
        for k in sorted(self.at, key=lambda k: -self.at[k][3]):
            w, h = self.at[k][2:]
            if x + w > SIDE - 0.006: x, y, row = 0.006, y + row + 0.010, 0.0
            self.at[k] = (x, y, w, h); x += w + 0.010; row = max(row, h)
        assert y + row < SIDE, "the sheet is full: %.2f m" % (y + row); return y + row
    def uv(self, name, u, v): x, y, w, h = self.at[name]; return np.stack([(x + u * w) / SIDE, (y + v * h) / SIDE], 1)


class Bike:
    def __init__(self): self.sheet, self.parts = Sheet(), {}
    def add(self, name, material, X, N, T, u=None, v=None, strip=None, **more):
        """`u`, `v`: 0-1 across its place on the sheet, `strip`."""
        self.parts[name] = dict(material=material, x=X, n=rows(N), T=facing(X, N, T), place=None if u is None else (strip or name, u, v), **more)
    def lay(self):
        used = self.sheet.lay()
        for p in self.parts.values(): p["uv"] = self.sheet.uv(*p["place"]) if p["place"] else np.zeros((len(p["x"]), 2))
        return used
    def mirror(self, name, other):
        p = self.parts[name]; k = np.array([-1.0, 1, 1]); self.parts[other] = dict(p, x=p["x"] * k, n=p["n"] * k, T=p["T"][:, ::-1], twin=name)
    def moulding(self, names, tubes, k, material, res, strips=True, group=None):
        """Every tube's skin, drawn onto the union of them all; what lies deep inside another is left out."""
        for name, t, (nu, nv) in zip(names, tubes, res):
            if name[-1] == "L" and name[:-1] + "R" in self.parts: self.mirror(name[:-1] + "R", name); continue
            X, q, th = t.mesh(nu, nv); X = X.reshape(-1, 3); others = [o for o in tubes if o is not t]; deep = np.min([o.far(X) for o in others], 0) if others else np.ones(len(X)); T = quads(nu, nv); T = T[(deep[T] > -0.0105).any(1)]
            use = np.unique(T); m = np.full(len(X), -1); m[use] = np.arange(len(use)); X, q, th, T = X[use], q[use], th[use], m[T]
            # Only what lies near another tube moves; the rest is on its own skin, whose slope is the union's.
            by = [o for o in tubes if o.far(X[::3]).min() < 0.05]; near = np.min([o.far(X) for o in by if o is not t], 0) < 0.035 if len(by) > 1 else np.zeros(len(X), bool); Y = X[near]
            for _ in range(7 if near.any() else 0): d = union(by, Y, k); g = slope(by, Y, k); Y = Y - g * (np.clip(d, -0.006, 0.006) / np.maximum((g * g).sum(1), 0.2))[:, None]
            X[near] = Y; N = slope([t], X, k)
            if near.any(): N[near] = slope(by, Y, k); lost = np.zeros(len(X), bool); lost[near] = abs(union(by, Y, k)) > 0.0006; T = T[~lost[T].any(1)]      # (what never came to the surface)
            girth = 2 * np.pi * np.sqrt((t.a.mean() ** 2 + t.b.mean() ** 2) / 2)
            if strips and name not in self.sheet.at: self.sheet.put(name, t.L, girth)
            self.add(name, material, X, N, T, *((q, th / (2 * np.pi)) if strips else ()), t=q, th=th)
    def tube(self, name, material, t, nu, nv, strip=None, where=None, caps=True):
        X, q, th = t.mesh(nu, nv, where); G = X; X = X.reshape(-1, 3); T = quads(nu, nv); N = grid_normals(G)
        if strip and strip not in self.sheet.at: self.sheet.put(strip, t.L, 2 * np.pi * np.sqrt((t.a.mean() ** 2 + t.b.mean() ** 2) / 2))
        if caps:
            for i, s in ((0, -1), (nu - 1, 1)): c = G[i].mean(0); n = s * t.t[0 if i == 0 else -1]; o = len(X); X = np.r_[X, G[i], [c]]; N = np.r_[N, np.repeat(n[None], nv + 2, 0)]; T = np.r_[T, np.stack([o + np.arange(nv), o + np.arange(1, nv + 1), np.full(nv, o + nv + 1)], 1)]; q = np.r_[q, np.full(nv + 2, q[i * (nv + 1)])]; th = np.r_[th, np.linspace(0, 2 * np.pi, nv + 1), 0]
        self.add(name, material, X, N, T, *((q, th / (2 * np.pi)) if strip else ()), strip=strip, t=q, th=th)


def grid_normals(G):
    """Of a closed grid (its last column is its first), outwards."""
    du = np.gradient(G, axis=0); w = np.concatenate([G[:, -2:-1], G, G[:, 1:2]], 1); dv = (w[:, 2:] - w[:, :-2]) / 2; n = np.cross(du, dv); l = np.linalg.norm(n, axis=2); c = G[:, :-1].mean(1, keepdims=True); mid = slice(len(G) // 4, max(3 * len(G) // 4, len(G) // 4 + 1)); s = np.sign(((G - c) * n)[mid].sum())
    n = n * s; bad = l < 1e-9 * 1.0; ends = rows(np.stack([G[0].mean(0) - G[1].mean(0), G[-1].mean(0) - G[-2].mean(0)])); n[0][bad[0]] = ends[0]; n[-1][bad[-1]] = ends[1]; return rows(n).reshape(-1, 3)


# --- What it is made of.
def frame(b):
    head = Tube([P(0.3862, 0.841), P(0.4425, 0.656)], ramp(.0220, .0205, .0225, .0268), ramp(.0245, .0265, .0300, .0320), 2.2); top = Tube([P(-0.152, 0.772), P(0.12, 0.793), P(0.392, 0.810)], ramp(.0185, .0200, .0225), ramp(.0150, .0165, .0215), 2.5)
    down = Tube([P(0.008, 0.280), P(0.437, 0.690)], ramp(.0310, .0290, .0265, .0250), ramp(.0265, .0285, .0290, .0300), 2.7); post = Tube([seat(0.0), seat(0.545)], ramp(.0250, .0200, .0175), ramp(.0280, .0240, .0205), 2.3); shell = Tube([P(0, .263, -.043), P(0, .263, .043)], .0240, .0240, side=(0, 1, 0))
    T, names, res = [head, top, down, post, shell], ["head", "top", "down", "post", "shell"], [(44, 36), (64, 32), (70, 40), (64, 32), (18, 32)]
    for s, q in ((1, "R"), (-1, "L")):
        T += [Tube([P(-.392, .350, s * .0640), P(-.262, .530, s * .0550), P(-.128, .702, s * .0150)], ramp(.0072, .0080, .0098), ramp(.0100, .0110, .0135), 2.3), Tube([P(-.394, .334, s * .0640), P(-.210, .300, s * .0675), P(-.026, .262, s * .0350)], ramp(.0092, .0105, .0150), ramp(.0125, .0165, .0225), 2.5), Tube([P(-.407, .318, s * .0655), P(-.390, .362, s * .0645)], .0060, .0165, 3)]; names += ["sstay" + q, "cstay" + q, "drop" + q]; res += [(56, 22), (56, 26), (14, 20)]
    b.moulding(names, T, 0.020, "paint", res); crown = Tube([P(.443, .667, -.024), P(.443, .667, .024)], .0170, .0265, 2.2, side=(0, 1, 0)); F = [crown]; names, res = ["crown"], [(26, 32)]
    for s, q in ((1, "R"), (-1, "L")): F.append(Tube([P(.4420, .6700, s * .0100), P(.4440, .6640, s * .0310), P(.4560, .6350, s * .0455), P(.518, .505, s * .0530), P(.5915, .322, s * .0575)], ramp(.0135, .0130, .0112, .0100, .0088, .0080), ramp(.0250, .0245, .0215, .0185, .0155, .0130), 2.3)); names.append("blade" + q); res.append((84, 30))
    b.moulding(names, F, 0.014, "paint", res); b.tubes = dict(down=down, top=top, head=head)


def cockpit(b):
    # Stem and the bar's middle are one moulding.
    stem = [Tube([steerer(0.021), steerer(0.064)], .0205, .0215, 2.4), Tube([steerer(0.043), P(.486, .891)], .0170, ramp(.0190, .0175), 3.0), Tube([P(.486, .8915, -.026), P(.486, .8915, .026)], .0205, .0200, 2.6, side=(0, 1, 0)), Tube([P(.485, .892, -.112), P(.485, .892, .112)], ramp(.0130, .0135, .0159, .0159, .0135, .0130), ramp(.0130, .0135, .0159, .0159, .0135, .0130), side=(0, 1, 0))]
    b.moulding(["collar", "stem", "clamp", "bar"], stem, 0.009, "carbon", [(20, 32), (26, 32), (20, 32), (50, 24)], strips=False); up = rows(steerer(1) - steerer(0))
    b.sheet.put("cap", .05, .05); r = np.array([0, .0125, .0150, .0156, .0152]); h = np.array([.0032, .0030, .0022, .0010, -.004]); th = np.linspace(0, 2 * np.pi, 33); s = np.array([1.0, 0, 0]); w = np.cross(s, up); c = steerer(0.064); G = c + (h[:, None, None] * up) + r[:, None, None] * (np.cos(th)[None, :, None] * s + np.sin(th)[None, :, None] * w)
    N = grid_normals(G[::-1])[::-1] * 0 + up; n = rows(np.array([0, .15, .6, 1.4, 6])[:, None, None] * (np.cos(th)[None, :, None] * s + np.sin(th)[None, :, None] * w) + up).reshape(-1, 3); q = (G - c).reshape(-1, 3); b.add("cap", "paint", G.reshape(-1, 3), n, quads(5, 32), 0.5 + q @ s / .036, 0.5 - q @ w / .036)
    for x in (-.0150, .0150):                                                    # the faceplate's bolts
        for y in (-.0125, .0125): a = P(.5040, .8905 + y, x); b.tube(f"bolt{x}{y}", "carbon", Tube([a, a + [0, 0, -.0045]], .0032, .0032), 2, 10)
    path = [P(.485, .892, .094), P(.486, .892, .150), P(.490, .892, .188), P(.506, .890, .205), P(.530, .886, .212), P(.552, .874, .214), P(.566, .848, .216), P(.562, .806, .218), P(.544, .779, .219), P(.512, .768, .220), P(.452, .770, .221)]
    b.tube("tapeR", "soft", Tube(path, ramp(.0140, *[.0151] * 24), ramp(.0140, *[.0151] * 24), side=(-.3, 1, .6), n=160), 120, 24, strip="tape"); b.mirror("tapeR", "tapeL"); b.sheet.put("plug", .04, .04); e = Tube([P(.4530, .770, .221), P(.4490, .7701, .2211), P(.4462, .7701, .2211)], ramp(.0156, .0150, .0110), ramp(.0156, .0150, .0110)); X, q, h = e.mesh(5, 24); b.tube("plugR", "paint", e, 6, 24, strip="plug"); b.mirror("plugR", "plugL")
    # Hoods: as his hands hold them behind the knob, which rises ahead of his thumbs and leans in.
    H = np.array([[.5120, .0140, .8905, .0150], [.5200, .0151, .8925, .0165], [.5450, .0154, .8970, .0172], [.5700, .0159, .9000, .0176], [.5950, .0162, .9040, .0196], [.6120, .0158, .9085, .0240], [.6280, .0148, .9150, .0272], [.6410, .0132, .9205, .0262], [.6510, .0101, .9240, .0206], [.6565, .0060, .9253, .0128], [.6590, .0004, .9256, .0008]]); s = np.r_[0, np.cumsum(np.hypot(np.diff(H[:, 0]), np.diff(H[:, 1] + H[:, 3])))]; f = [PchipInterpolator(s, H[:, i]) for i in range(4)]
    nu, nv = 60, 36; q = np.linspace(0, s[-1], nu); th = np.linspace(0, 2 * np.pi, nv + 1); F, a, c, h = (g(q) for g in f); C, S = np.cos(th), np.sin(th); e = 2 / 2.5; X, Y = np.sign(C) * abs(C) ** e, np.sign(S) * abs(S) ** e; x = .212 - .0055 * step(.600, .650, F)[:, None] + a[:, None] * X * (1 - .10 * Y); y = c[:, None] + h[:, None] * Y
    G = np.stack([x, y, 0.0965 - F[:, None] + 0 * x], 2); b.sheet.put("hood", .150, .125); T, V = np.repeat(q / s[-1], nv + 1), np.tile(th / (2 * np.pi), nu); b.add("hoodR", "soft", G.reshape(-1, 3), grid_normals(G), quads(nu, nv), T, V, strip="hood"); b.mirror("hoodR", "hoodL")
    # The lever: a pivot block under the hood, a carbon blade that flares, the shift buttons behind it.
    b.tube("pivotR", "carbon", Tube([P(.590, .889, .2110), P(.624, .892, .2100)], ramp(.0125, .0118), ramp(.0110, .0120), 3), 6, 24); b.mirror("pivotR", "pivotL")
    blade = Tube([P(.624, .902, .2095), P(.6345, .880, .2105), P(.6330, .846, .2135), P(.6200, .806, .2175), P(.6010, .774, .2210), P(.5850, .758, .2230)], ramp(.0085, .0105, .0112, .0112, .0106, .0086, .0050), ramp(.0065, .0052, .0040, .0036, .0034, .0030, .0022), 2.6); b.tube("leverR", "carbon", blade, 34, 18); b.mirror("leverR", "leverL")
    for i, (u0, u1) in enumerate(((.866, .838), (.834, .806))): b.tube(f"button{i}R", "soft", Tube([P(.6215 - i * .009, u0, .2150 + i * .002), P(.6145 - i * .010, u1, .2170 + i * .002)], .0085, .0030, 3), 8, 14); b.mirror(f"button{i}R", f"button{i}L")
    # The computer on its arm ahead of the bar, tipped towards him.
    c = P(.5480, .9165); t = rows(P(1, 0.17) - P(0, 0)); arm = Tube([P(.490, .880), P(.520, .886), P(.546, .9065)], .0085, .0032, 3); b.tube("arm", "carbon", arm, 14, 12); body = Tube([c - t * .0425, c + t * .0425], lambda q: .0252 * (1 - abs(2 * q - 1) ** 9 * .16), lambda q: .0078 * (1 - abs(2 * q - 1) ** 7 * .30), 4.5); X, q, th = body.mesh(26, 40); N = grid_normals(X); X = X.reshape(-1, 3); T = quads(26, 40); o = len(X)
    for i in (0, 25): X = np.r_[X, X[i * 41:i * 41 + 41], [X[i * 41:i * 41 + 40].mean(0)]]; N = np.r_[N, np.repeat((t if i else -t)[None], 42, 0)]; T = np.r_[T, np.stack([o + np.arange(40), o + np.arange(1, 41), np.full(40, o + 41)], 1)]; o += 42
    b.sheet.put("computer", .132, .200); d = X - c; up = np.cross([1.0, 0, 0], t); up = up if up[1] > 0 else -up; top = (N[T] @ up).min(1) > .25; F = facing(X, N, T); b.add("computer", "paint", X, N, F[top], .5 + d[:, 0] / .056, .5 + d @ t / .092, local=np.stack([d[:, 0], d @ t, N @ up], 1)); b.add("computerback", "carbon", X, N, F[~top])


def saddle(b):
    """Short in the nose, a channel down the middle, its skirt turned down at the sides."""
    w = np.array([.0560, .0580, .0640, .0800, .1100, .1500, .1900, .2250, .2600, .2900, .3120, .3260, .3340, .3370]); a = np.array([.0010, .0095, .0160, .0205, .0225, .0270, .0400, .0560, .0690, .0715, .0675, .0540, .0330, .0010]); s = np.r_[0, np.cumsum(np.hypot(np.diff(w), np.diff(a)))]; nu, m = 74, 33; q = np.linspace(0, s[-1], nu); W, A = PchipInterpolator(s, w)(q), PchipInterpolator(s, a)(q); top = seat(0.750)[1]
    k = np.linspace(-1, 1, m); line = top + np.maximum(0, W - .21) * .075 - np.maximum(0, .21 - W) * .035; end = np.minimum(1, np.minimum(W - .056, .337 - W) / .014); line = line - .012 * (1 - np.sqrt(np.clip(end, 0, 1) * (2 - np.clip(end, 0, 1)))); skirt = PchipInterpolator([.056, .10, .18, .26, .337], [.012, .017, .022, .024, .014])(W)
    X = A[:, None] * np.sign(k) * (1 - (1 - abs(k)) ** 1.35); r = abs(X) / np.maximum(A, 1e-6)[:, None]; Y = line[:, None] - skirt[:, None] * r ** 4.2 - .0040 * r ** 2; ch = step(.080, .110, W) * step(.322, .285, W); width = .0075 + .0030 * step(.15, .28, W); Y = Y - (.0085 * ch)[:, None] * step(1.35, .55, abs(X) / width[:, None]); under = Y - .0045 - .0050 * (1 - r ** 3) * np.clip(end, 0, 1)[:, None]
    up = np.stack([X, Y, 0.0965 + W[:, None] + 0 * X], 2); dn = np.stack([X * .965, under, 0.0965 + W[:, None] + 0 * X], 2); G = np.concatenate([up, dn[:, ::-1], up[:, :1]], 1); nv = G.shape[1] - 1; flat = G.reshape(-1, 3); T = quads(nu, nv); T = facing(flat, grid_normals(G), T); N = vnormals(flat, T).reshape(G.shape); N[:, 0] = N[:, -1] = rows(N[:, 0] + N[:, -1])
    b.sheet.put("saddle", .290, .310); u = np.tile(np.r_[np.linspace(0, .62, m), np.linspace(.64, .98, m), 1.0], nu); b.add("saddle", "soft", flat, N.reshape(-1, 3), T, np.repeat(q / s[-1], nv + 1), u)


def bottle(b):
    d = rows(P(.437, .690) - P(.010, .282)); n = np.cross(d, [1.0, 0, 0]); n = n if n[1] > 0 else -n; mid = P(.010, .282) + d * .255 + n * .066; prof = np.array([[-.1050, .0004], [-.1050, .0300], [-.1035, .0335], [-.0980, .0360], [-.0300, .0362], [-.0250, .0342], [-.0180, .0335], [-.0060, .0335], [.0010, .0342], [.0060, .0362], [.0420, .0362], [.0500, .0350], [.0560, .0325], [.0566, .0338], [.0700, .0338], [.0712, .0325], [.0800, .0240], [.0850, .0150], [.0862, .0112], [.0980, .0108], [.0990, .0125], [.1040, .0122], [.1055, .0100], [.1056, .0004]])
    s = np.r_[0, np.cumsum(np.hypot(*np.diff(prof, axis=0).T))]; q = np.unique(np.r_[s, np.linspace(0, s[-1], 60)]); h, r = np.interp(q, s, prof[:, 0]), np.interp(q, s, prof[:, 1]); th = np.linspace(0, 2 * np.pi, 41); G = mid + h[:, None, None] * d + r[:, None, None] * (np.cos(th)[None, :, None] * np.array([1.0, 0, 0]) + np.sin(th)[None, :, None] * n); N = grid_normals(G); b.sheet.put("bottle", s[-1], .228)
    b.add("bottle", "soft", G.reshape(-1, 3), N, quads(len(q), 40), np.repeat(q / s[-1], 41), np.tile(th / (2 * np.pi), len(q)), h=np.repeat(h, 41), th=np.tile(th, len(q)))


# --- Paint.
def contours(p, k=9, w=0.05): v = fbm(p * 7.0, 3, 21) * k; e = abs(v - np.round(v)); return 1 - step(w, w * 2.2, e)
def paint(d, b, S):
    main = {k: p for k, p in b.parts.items() if p["uv"].any() and "twin" not in p}; V = np.concatenate([p["x"] for p in b.parts.values()]); o = np.cumsum([0] + [len(p["x"]) for p in b.parts.values()]); A = np.concatenate([p["T"] + q for p, q in zip(b.parts.values(), o)]); c = Canvas(S, SIDE, {k: dict(uv=(p["uv"] * [1, 1])[p["T"]], T=p["T"]) for k, p in main.items()}); base = MIDNIGHT * .35 + NAVY * .65
    for k, p in main.items():
        i = c.at[k]; X = c.on(k, p["x"]); ao = c.on(k, sky(V, A, p["x"], p["n"], rays=64, lift=0.002, far=0.10)); n = len(i); m = p["material"]
        if m == "paint" and k not in ("cap", "plugR", "computer"):
            t = c.on(k, p["t"]); rgb = np.repeat(base[None], n, 0); f = 0.0965 - X[:, 2]; y = X[:, 1]; x = X[:, 0]; right = np.where(x > 0, 1.0, -1.0); fade = None
            if k[:4] in ("ssta", "csta", "drop"): fade = step(-.235, -.385, f)
            elif k[:5] == "blade": fade = step(.500, .330, y)
            if k in ("down", "top", "post"): rgb = lerp(rgb, base * 2.1, contours(X) * .30)
            if k == "down":
                u = t * b.tubes[k].L; way = rows(b.tubes[k].o[-1:] - b.tubes[k].o[:1])[0]; up = np.cross([1.0, 0, 0], way); up = up if up[1] > 0 else -up; v = (X - b.tubes[k].o[0]) @ up; w = Text("CYCLEJAMES", .0300, track=.10, slant=.16); mid = .355; rgb = lerp(rgb, warm((u - .10) / .16) * .95, band(u, .075, .160, .0006)); rgb = lerp(rgb, CYAN, band(u, .1640, .1685, .0005)); rgb = lerp(rgb, WHITE * .95, w((u - mid) * right, v) * (abs(x) > .010))
            if k == "top": g = (f - .20) * right; rgb = lerp(rgb, WHITE * .9, Text("PASSO DELLO STELVIO  2758 m", .0085, track=.12)(g, y - (.793 + (f - .12) * .0625)) * (abs(x) > .009)); rgb = lerp(rgb, CYAN, band(f, .010, .0130, .0004)); rgb = lerp(rgb, warm((f + .03) / .04), band(f, -.030, .006, .0004))
            if k == "head": front = X[:, 2] < (0.0965 - np.interp(y, [.656, .841], [.4425, .3862])); mk = monogram(x * -1, y - .752, .36, .0062); rgb = lerp(rgb, WHITE, np.where(front & (abs(x) < .0165), mk, 0))
            if k == "post": rgb = lerp(rgb, INK * .5, step(.7815, .7820, y))
            if fade is not None: rgb = lerp(rgb, warm(fade * .95), step(0, .55, fade))
            if k == "crown": rgb = lerp(rgb, base, np.ones(n))
            c.rgb[i] = rgb * (1 + .05 * noise(X * 1400, 5) + .03 * noise(X * 500, 6))[:, None]; c.rough[i] = .30
        elif k == "tapeR":
            # Wound outwards from the middle, each turn over half of the one before.
            t, th = c.on(k, p["t"]), c.on(k, p["th"]); L = b.sheet.at["tape"][2]; q = (t * L - .010 * th / np.pi) / .0205; e = q - np.floor(q); h = .0011 * e - .0011 * step(.955, 1.0, e) - .00035 * np.exp(-((e - .03) / .03) ** 2); dots = np.cos(2 * np.pi * (t * L - .010 * th / np.pi) / .0032) * np.cos(th * .0151 * 2 * np.pi / .0032); hole = step(.55, .9, dots) * step(.10, .2, e) * step(.95, .85, e); rgb = np.repeat((np.array([1, 1, 1.06]) * .0135)[None], n, 0) * (1 - .55 * hole + .25 * noise(X * 300, 8))[:, None]; fin = step(.030, .029, t * L); rgb = lerp(rgb, np.array([.010, .010, .011]), fin); rgb = lerp(rgb, warm(np.full(n, .35)), band(t * L, .029, .0315, .0003)); c.rgb[i] = rgb; c.h[i] = (h - .00025 * hole) * (1 - fin); c.rough[i] = .74 - .30 * fin
        elif k == "hoodR":
            t, th = c.on(k, p["t"] if "t" in p else p["uv"][:, 0] * 0), 0; f = 0.0965 - X[:, 2]; side = abs(c.on(k, p["n"])[:, 0]); r = np.cos(2 * np.pi * (f + X[:, 1]) / .0030) * np.cos(2 * np.pi * (f - X[:, 1]) / .0030); z = step(.45, .75, side) * step(.535, .545, f) * step(.632, .620, f); c.rgb[i] = np.repeat((np.array([1, 1, 1.05]) * .0120)[None], n, 0) * (1 + .15 * noise(X * 260, 9))[:, None]; c.h[i] = .00028 * z * r - .0007 * np.exp(-((f - .5235) / .0007) ** 2); c.rough[i] = .66 + .06 * z
        elif k == "saddle":
            f = -(X[:, 2] - 0.0965); up = c.on(k, p["n"])[:, 1]; w = -f; edge = abs(X[:, 0]); rgb = np.repeat((np.array([1, 1, 1.05]) * .0110)[None], n, 0); h = .00006 * fbm(X * 900, 2, 4); perf = step(.6, .92, np.cos(2 * np.pi * X[:, 0] / .0055) * np.cos(2 * np.pi * w / .0055)) * step(.235, .245, w) * step(.312, .300, w) * step(.050, .044, edge) * step(.016, .020, edge) * (up > .5); rgb = rgb * (1 - .7 * perf)[:, None]; h = h - .0004 * perf; st = abs(edge - .021 - .6 * np.maximum(w - .17, 0)) * (up > .3) * 1.0 + (up <= .3) * 1.0
            h = h - .0005 * np.exp(-(st / .0009) ** 2) * step(.095, .105, w); word = Text("CYCLEJAMES", .0075, track=.12)(X[:, 0], -(w - .3215)) * 0; c.rgb[i] = rgb * (1 + .12 * noise(X * 220, 3))[:, None]; c.h[i] = h; c.rough[i] = np.where(up > -.3, .52, .35)
            back = (w > .322) & (up > -.6); rgb = c.rgb[i]; c.rgb[i] = np.where(back[:, None], lerp(rgb, WHITE * .8, monogram(X[:, 0], X[:, 1] - (seat(.75)[1] - .010), .16, .007)), rgb)
        elif k == "bottle":
            h, th = c.on(k, p["h"]), c.on(k, p["th"]); cap = h > .0563; rgb = np.repeat((np.array([.80, .83, .86]) * .92)[None], n, 0); lvl = step(.031, .029, h); rgb = rgb * (1 - .16 * lvl)[:, None]; rgb = lerp(rgb, warm((h + .098) / .045), band(h, -.098, -.056, .0005)); rgb = lerp(rgb, NAVY, band(h, -.0535, -.0510, .0004)); g = .0362 * (th - np.pi / 2)
            for q0 in (0.0, np.pi): w = (np.mod(th - q0 + np.pi, 2 * np.pi) - np.pi) * .0362; side = 1 if q0 == 0 else -1; rgb = lerp(rgb, NAVY, monogram((h - .024) * side, w * side, .42, .0062)); rgb = lerp(rgb, WHITE, Text("CYCLEJAMES", .0105, track=.08, slant=.1)((h + .077) * side, w * side) * 0)
            rgb = np.where(cap[:, None], np.where((h > .0975)[:, None], warm(np.full(n, .5)), np.array([.012, .012, .014])), rgb); c.rgb[i] = rgb; c.rough[i] = np.where(cap, .45, .36); c.h[i] = np.where(cap & (h < .070), .0006 * np.cos(th * 40), 0)
        elif k == "computer":
            x, y, up = c.on(k, p["local"]).T; rgb = np.repeat((np.array([1, 1, 1.08]) * .0085)[None], n, 0); lit = (abs(x) < .0212) & (y > -.0300) & (y < .0360) & (up > .5); prof = -.024 + .030 * step(-.021, .021, x) + .004 * np.sin(x * 260) + .002 * np.sin(x * 610); scr = np.repeat((np.array([.045, .055, .075]))[None], n, 0); scr = lerp(scr, warm((x + .021) / .042) * .85, (y < prof).astype(float)); scr = lerp(scr, WHITE * .8, np.exp(-((y - prof) / .0006) ** 2)); scr = lerp(scr, CYAN, step(.0021, .0017, np.hypot(x - .004, y - np.interp(.004, np.sort(x), prof[np.argsort(x)]))))
            for yy, ww in ((.0295, .013), (.0225, .017), (.0155, .010)): scr = lerp(scr, WHITE * .75, ((abs(y - yy) < .0014) & (x > -.0185) & (x < -.0185 + ww)).astype(float)); scr = lerp(scr, WHITE * .75, ((abs(y - yy) < .0014) & (x > .0030) & (x < .0030 + ww)).astype(float))
            rgb = np.where(lit[:, None], scr, rgb); mk = monogram(x, y + .0360, .11, .0075) * (up > .5); c.rgb[i] = lerp(rgb, WHITE * .5, mk); c.rough[i] = np.where(lit, .16, .42)
        elif k == "cap": x = X[:, 0]; w = np.cross([1.0, 0, 0], rows(steerer(1) - steerer(0))); y = (X - steerer(.064)) @ w; r = np.hypot(x, y); rgb = np.repeat((INK * .5)[None], n, 0); rgb = lerp(rgb, warm((x + .015) / .03), band(r, .0122, .0138, .0003)); c.rgb[i] = lerp(rgb, WHITE * .9, monogram(x, -y * np.sign(w[2] + 1e-9) if w[2] > 0 else y, .20, .0075)); c.rough[i] = .32
        elif k == "plugR": c.rgb[i] = warm(np.full(n, .45)); c.rough[i] = .35
        c.rgb[i] *= (.42 + .58 * np.clip(ao * 1.05, 0, 1))[:, None]
    c.fill(); save(d + "/bike_color.jpg", srgb(c.rgb.reshape(S, S, 3)), 91); save(d + "/bike_normal.jpg", c.normal() * .5 + .5, 88); save(d + "/bike_rough.jpg", c.rough.reshape(S, S), 84)


def hoops(d, W=1024, H=256):
    """A quarter of a wheel's way round, read from the left (s 1) and from the right (-1): the tyre above (v once about its section, .25 the tread), the rim below."""
    from PIL import Image
    L = 2 * np.pi * .335 / 4; u, v = np.meshgrid((np.arange(W) + .5) / W * L, (np.arange(H) + .5) / H, indexing="xy"); u, v = u.ravel(), v.ravel(); q = 2 * np.pi * np.stack([np.cos(2 * np.pi * u / L), np.sin(2 * np.pi * u / L)], 1); p = np.c_[q * 6, v * 30]; e = abs(v - .25); tan = linear(hexc("a9794b")); m = (v - .25) * .088
    weave = np.cos(2 * np.pi * (u + m) / .0016) * .5 + np.cos(2 * np.pi * (u - m) / .0016) * .5; rgb = np.repeat(tan[None], len(u), 0) * (1 + .10 * weave + .10 * noise(p * [1, 1, 1], 2))[:, None]; tread = step(.118, .112, e); file = np.cos(2 * np.pi * (u + abs(m) * 1.2) / (L / 180)) * step(.045, .060, e); worn = .020 + .012 * step(.05, .0, e) + .004 * noise(p * 5, 4); rgb = lerp(rgb, np.array([.0125, .0125, .013]), step(.385, .40, e)); rgb = np.where(tread[:, None] > .5, worn[:, None] * (1 - .30 * step(.2, .8, file))[:, None] * np.array([1, .99, .97]), rgb)
    for s, c in ((1, .435), (-1, .065)): rgb = lerp(rgb, np.array([.014, .013, .012]), Text("CYCLEJAMES  GRIMPEUR", .0062, track=.10)((u - L * .30) * s, (c - v) * .088 * s) * .9); rgb = lerp(rgb, np.array([.014, .013, .012]), Text("28-622  TUBELESS READY", .0032, track=.10)((u - L * .72) * s, (c - v) * .088 * s) * .8)
    r = np.repeat((np.array([1, 1, 1.06]) * .0085)[None], len(u), 0) * (1 + .12 * noise(np.c_[q * 20, v * 40], 7))[:, None]
    for s, c in ((1, .645), (-1, .170)): r = lerp(r, np.array([.16, .16, .17]), Text("CJ 45", .0150, track=.10, slant=.14)((u - L * .5) * s, (v - c) * .130 * s) * .85)
    save(d + "/tyre_color.jpg", srgb(np.concatenate([rgb.reshape(H, W, 3), r.reshape(H, W, 3)])), 90)


if __name__ == "__main__":
    t0 = time.time(); d = sys.argv[1]; b = Bike(); frame(b); cockpit(b); saddle(b); bottle(b); used = b.lay(); print("sculpted %.1f s, sheet used to %.2f of %.2f m" % (time.time() - t0, used, SIDE)); paint(d, b, 2048); hoops(d); out = {}
    for m in ("paint", "soft", "carbon"):
        X, N, U, F, o = [], [], [], [], 0
        for p in b.parts.values():
            if p["material"] == m: X.append(p["x"]); N.append(p["n"]); U.append(p["uv"]); F.append(p["T"] + o); o += len(p["x"])
        out.update({f"{m}.{a}": np.concatenate(v) for a, v in dict(x=X, n=N, uv=U, T=F).items()}); print(m, o, "points", len(out[m + ".T"]), "faces", "bad" if not all(np.isfinite(v).all() for v in out.values()) else "")
    np.savez(d + "/bike.npz", **out); print("%.1f s" % (time.time() - t0))
