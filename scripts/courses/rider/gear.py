"""What he wears that is hard: helmet, glasses, shoes. Built in the frame of the bone each moves with, then set in the riding pose.

python gear.py <build dir>   writes gear.npz (parts for export.py) and gear_color/normal/rough .jpg
The sheet: the helmet from above (distance from the crown true) top left, the lens top right, a shoe's upper unrolled below.
"""
import sys, time
import numpy as np
from scipy.interpolate import PchipInterpolator
from bake import Canvas, step, noise, fbm, srgb, linear, hexc, save
from posing import Rider, unit
from kit import Body, BONES
from paint import Text, monogram, warm, lerp, band, NAVY, INK, CYAN, WHITE, W2, W3
from cloth import clip, vnormals
from export import skeleton


class Mesh:
    def __init__(self): self.x, self.n, self.uv, self.T, self.k = [], [], [], [], 0
    def add(self, x, T, uv=None, n=None):
        x = np.asarray(x, float); self.x.append(x); self.n.append(vnormals(x, T) if n is None else n); self.uv.append(np.zeros((len(x), 2)) if uv is None else uv); self.T.append(np.asarray(T) + self.k); self.k += len(x); return self
    def tube(self, path, a, b=None, around=8, side=None, caps=True):
        """A round or flat cord: half widths `a` along `side`, `b` across."""
        P = np.asarray(path, float); m = len(P); b = a if b is None else b; t = np.gradient(P, axis=0); t /= np.linalg.norm(t, axis=1, keepdims=True); s = np.broadcast_to(np.asarray([1.0, 0, 0] if side is None else side, float), P.shape); s = s - (s * t).sum(1, keepdims=True) * t; s /= np.linalg.norm(s, axis=1, keepdims=True); u = np.cross(t, s)
        th = np.arange(around) * 2 * np.pi / around; a, b = np.broadcast_to(a, m), np.broadcast_to(b, m); X = (P[:, None] + a[:, None, None] * np.cos(th)[None, :, None] * s[:, None] + b[:, None, None] * np.sin(th)[None, :, None] * u[:, None]).reshape(-1, 3)
        i, j = np.meshgrid(np.arange(m - 1), np.arange(around), indexing="ij"); p, q = i * around + j, i * around + (j + 1) % around; T = np.concatenate([np.stack([p, q, q + around], 2).reshape(-1, 3), np.stack([p, q + around, p + around], 2).reshape(-1, 3)])
        if caps:
            o = len(X); X = np.r_[X, P[:1], P[-1:]]; r = np.arange(around); T = np.r_[T, np.stack([np.full(around, o), (r + 1) % around, r], 1), np.stack([np.full(around, o + 1), (m - 1) * around + r, (m - 1) * around + (r + 1) % around], 1)]
        c = P.mean(0); return self.add(X, out(X, T, None if not caps else 0))
    def done(self): return [np.concatenate(a) for a in (self.x, self.n, self.uv, self.T)]


def out(X, T, closed=None):
    """Triangles wound so that a closed skin faces outwards."""
    v = (X[T[:, 0]] * np.cross(X[T[:, 1]], X[T[:, 2]])).sum(); return T if v >= 0 else T[:, ::-1]
def grid(nu, nv, wrap=False):
    i, j = np.meshgrid(np.arange(nu - 1), np.arange(nv if wrap else nv - 1), indexing="ij"); k = (j + 1) % nv; a, b, c, d = i * nv + j, i * nv + k, (i + 1) * nv + k, (i + 1) * nv + j
    return np.concatenate([np.stack([a, b, c], 2).reshape(-1, 3), np.stack([a, c, d], 2).reshape(-1, 3)])
def spline(P, n):
    P = np.asarray(P, float); s = np.r_[0, np.cumsum(np.linalg.norm(np.diff(P, axis=0), axis=1))]; from scipy.interpolate import CubicSpline; return CubicSpline(s, P)(np.linspace(0, s[-1], n))


# --- Helmet, in the head bone's frame (origin at the top of the neck, -z where he looks).
C = np.array([0, 0.070, -0.008]); DISC = 2.30                                    # radians from the crown to the disc's rim
VENTS = [(0, -61, 5.0, 23), (17, -59, 4.8, 21), (33, -55, 4.4, 17), (8.5, -10, 4.0, 19), (25, -8, 4.0, 19), (41, -9, 3.8, 14), (0, 32, 4.4, 15), (16.5, 35, 4.3, 18), (33, 33, 4.2, 16), (9, 77, 4.8, 15), (25, 74, 4.6, 14), (55, -28, 3.6, 13), (52, 20, 3.4, 13)]
def radius(d):
    k = np.stack([np.full(len(d), 0.103), np.full(len(d), 0.114), np.where(d[:, 2] < 0, 0.133, 0.146)], 1); e = 2.25; return (np.abs(d / k) ** e).sum(1) ** (-1 / e)
def vents(d):
    """Degrees outside the nearest vent (negative inside). Rows run front to back and draw together at both ends."""
    b = np.degrees(np.arctan2(d[:, 2], d[:, 1])); a = np.degrees(np.arcsin(np.clip(d[:, 0], -1, 1))); w = a / (1 - 0.16 * np.clip(abs(b) / 90, 0, 1.2) ** 2); f = np.full(len(d), 99.0)
    for a0, b0, ha, hb in VENTS:
        for s in ((1, -1) if a0 else (1,)):
            t = np.clip((b - b0) / hb, -1, 1); h = ha * (1 - 0.22 * t * t); q = np.stack([abs(w - s * a0) - h + 3.4, abs(b - b0) - hb + 3.4], 1); f = np.minimum(f, np.linalg.norm(np.maximum(q, 0), axis=1) + np.minimum(q.max(1), 0) - 3.4)
    return f
def rim(x):
    """Metres above the helmet's lower edge."""
    az = np.degrees(np.arctan2(abs(x[:, 0]), -x[:, 2])); y = PchipInterpolator([0, 30, 60, 90, 115, 145, 180], [0.080, 0.079, 0.070, 0.050, 0.030, 0.006, 0.000])(az); return x[:, 1] - y


def helmet(n=172):
    g = np.linspace(-DISC, DISC, n); V, U = np.meshgrid(g, g, indexing="ij"); u, v = U.ravel(), V.ravel(); ph = np.hypot(u, v); s = np.sinc(ph / np.pi); d = np.stack([u * s, np.cos(ph), v * s], 1); T = grid(n, n)[:, ::-1]
    f = vents(d); lip = np.clip(1 - f / 3.6, 0, 1); a = np.degrees(np.arcsin(np.clip(d[:, 0], -1, 1))); b = np.degrees(np.arctan2(d[:, 2], d[:, 1]))
    r = radius(d) - 0.0055 * lip ** 2 + 0.0030 * np.exp(-((f - 7) / 4.0) ** 2) + 0.004 * step(30, 85, b) * step(26, 8, abs(a)); x = C + d * r[:, None]; e = rim(x); r -= 0.006 * np.clip(1 - e / 0.010, 0, 1) ** 2; x = C + d * r[:, None]
    field = np.minimum(f / 300, rim(x)); N = vnormals(x, T); N[(N * d).sum(1) < 0] *= -1; ok = ph < DISC - 0.02; field = np.where(ok, field, -1.0); T, (x, d, N, u, v) = clip(T, field, [x, d, N, u[:, None], v[:, None]]); T = T if (np.cross(x[T[:, 1]] - x[T[:, 0]], x[T[:, 2]] - x[T[:, 0]]) * d[T[:, 0]]).sum() > 0 else T[:, ::-1]
    shell = Mesh().add(x, T, np.concatenate([u, -v], 1) / DISC / 2 + 0.5, N / np.linalg.norm(N, axis=1, keepdims=True))
    # The thickness of the foam, inwards from every edge.
    e = np.concatenate([T[:, [0, 1]], T[:, [1, 2]], T[:, [2, 0]]]); k = np.sort(e, 1); _, i, c = np.unique(k, axis=0, return_index=True, return_counts=True); E = e[i[c == 1]]; p, q = E[:, 0], E[:, 1]; inside = Mesh(); depth = [0.0, 0.004, 0.024]; L = [x[p] - d[p] * h - N[p] * 0 for h in depth]; R = [x[q] - d[q] * h for h in depth]
    for j in range(2): X = np.stack([L[j], R[j], R[j + 1], L[j + 1]], 1).reshape(-1, 3); o = np.arange(len(E))[:, None] * 4; F = np.concatenate([o + [0, 3, 2], o + [0, 2, 1]]); nn = np.cross(X[1::4] - X[::4], X[3::4] - X[::4]); nn = -nn / np.maximum(np.linalg.norm(nn, axis=1, keepdims=True), 1e-9); inside.add(X, F, n=np.repeat(nn, 4, 0))
    # A dark liner behind the vents.
    m = 48; g = np.linspace(-2.05, 2.05, m); V, U = np.meshgrid(g, g, indexing="ij"); ph = np.hypot(U, V).ravel(); s = np.sinc(ph / np.pi); dd = np.stack([U.ravel() * s, np.cos(ph), V.ravel() * s], 1); X = C + dd * (radius(dd) - 0.019)[:, None]; F = grid(m, m)[:, ::-1]; F, (X, dd) = clip(F, rim(X) - 0.004, [X, dd])
    F = F if (np.cross(X[F[:, 1]] - X[F[:, 0]], X[F[:, 2]] - X[F[:, 0]]) * dd[F[:, 0]]).sum() > 0 else F[:, ::-1]; inside.add(X, F)
    return shell, inside


class Skin:
    def __init__(self, r):
        from scipy.spatial import cKDTree
        b = Body(r, 1); m = (b.W[:, 3] + b.W[:, 2]) > 0.5; self.x = b.rest[m] - r.J["head"]; self.n = b.rn[m]; self.t = cKDTree(self.x)
    def over(self, p, gap):
        """Points moved out to lie `gap` off his face, and which way is out there."""
        p = np.asarray(p, float); d, i = self.t.query(p, k=12); w = 1 / (d + 1e-3); w /= w.sum(1, keepdims=True); n = unit_rows((self.n[i] * w[..., None]).sum(1)); s = ((p - (self.x[i] * w[..., None]).sum(1)) * n).sum(1); return p + n * np.maximum(gap - s, 0)[:, None], n
def unit_rows(a): return a / np.maximum(np.linalg.norm(a, axis=1, keepdims=True), 1e-9)


def straps(m, skin):
    for s in (1, -1):
        j = np.array([s * 0.074, -0.014, -0.012])
        for path in ([[s * 0.082, 0.066, -0.058], [s * 0.079, 0.030, -0.036], j], [[s * 0.084, 0.034, 0.040], [s * 0.080, 0.006, 0.014], j], [j, [s * 0.066, -0.052, -0.030], [s * 0.040, -0.088, -0.046], [0, -0.098, -0.052]]):
            p = spline(path, 26); w = np.linspace(0, 1, 26); q, n = skin.over(p, 0.0022)
            for _ in range(6): q[1:-1] = (q[:-2] + 2 * q[1:-1] + q[2:]) / 4
            t = np.gradient(q, axis=0); m.tube(q, 0.0068, 0.0009, 8, np.cross(t, n))
        m.tube([j + [s * 0.003, 0.007, 0], j + [s * 0.004, -0.008, -0.002]], 0.0085, 0.0022, 8, [0, 0, 1])                       # the slider under the ear
    # The cradle and its dial at the back of his head.
    p = np.array([[s, 0, 0] for s in np.linspace(-1, 1, 30)]); a = p[:, 0] * 1.15; q = np.stack([0.086 * np.sin(a), 0.012 + 0.024 * (1 - np.cos(a)) * 1.6, 0.095 * np.cos(a) - 0.002], 1); q, n = skin.over(q, 0.006); m.tube(q, 0.010, 0.0022, 8, [0, 1, 0]); c = q[15]; m.tube([c + [0, 0, 0.001], c + [0, 0, 0.011]], 0.0125, 0.0125, 20)
    return m


def glasses(skin):
    lens, frame = Mesh(), Mesh(); axis = np.array([0, 0, -0.022]); nu, nv = 57, 15; psi = np.radians(74) * np.linspace(-1, 1, nu); f = skin.x
    # How far his face reaches out from the axis, all round and at each height: the lens stands clear of all of it.
    az = np.arctan2(f[:, 0], -(f[:, 2] - axis[2])); rr = np.hypot(f[:, 0], f[:, 2] - axis[2]); top = lambda s: 0.077 - 0.010 * (abs(s) / 1.29) ** 2; low = lambda s: 0.010 + 0.004 * (abs(s) / 1.29) + 0.030 * np.exp(-(s / 0.20) ** 2) + 0.018 * step(0.95, 1.29, abs(s))
    base = np.array([rr[(abs(az - p) < 0.10) & (f[:, 1] > (low(p) + 0.002 if abs(p) > 0.3 else 0.030)) & (f[:, 1] < 0.080) & (abs(f[:, 0]) < 0.079)].max(initial=0.060) for p in psi]); wide = np.maximum(base + 0.007, 0.099 - 0.010 * (psi / 1.29) ** 2); wide = np.maximum(wide, wide[::-1])
    for _ in range(40): wide[1:-1] = np.maximum((wide[:-2] + wide[2:] + 2 * wide[1:-1]) / 4, base[1:-1] + 0.0055)
    def at(i, v): y = low(psi[i]) + (top(psi[i]) - low(psi[i])) * v; r = wide[i] + 0.10 * (y - 0.045) + 0.0025 * (1 - ((v - 0.5) * 2) ** 2); return np.array([axis[0] + r * np.sin(psi[i]), y, axis[2] - r * np.cos(psi[i])])
    X = np.array([[at(i, v) for v in np.linspace(0, 1, nv)] for i in range(nu)]).reshape(-1, 3); T = grid(nu, nv); c = X.mean(0) * [1, 1, 0]; T = T if (np.cross(X[T[:, 1]] - X[T[:, 0]], X[T[:, 2]] - X[T[:, 0]]) * (X[T[:, 0]] - c)).sum() > 0 else T[:, ::-1]
    uv = np.stack([np.repeat(np.linspace(0, 1, nu), nv), np.tile(np.linspace(0, 1, nv), nu)], 1); lens.add(X, T, uv); X2 = X * [0.985, 1, 1] + [0, 0, 0.0016]; frame.add(X2, T[:, ::-1])
    brow = np.array([at(i, 1.0) for i in range(nu)]); frame.tube(brow + [0, 0.0012, 0.0004], 0.0034, 0.0021, 8, [0, 1, 0]); lowr = np.array([at(i, 0.0) for i in range(nu)]); frame.tube(lowr, 0.0011, 0.0012, 6, [0, 1, 0])
    for s, i in ((1, nu - 1), (-1, 0)):
        a = at(i, 0.78); p = spline([a, [s * 0.083, a[1] - 0.004, -0.030], [s * 0.081, 0.050, 0.004], [s * 0.078, 0.034, 0.030]], 22); p[4:], _ = skin.over(p[4:], 0.0035); frame.tube(p, np.linspace(0.0056, 0.0030, 22), 0.0018, 8, [0, 1, 0])
    return lens, frame


# --- Shoe (right), in the foot bone's frame (origin at the ankle, -z towards the toes, the pedal's axle at (0, -.093, -.140)).
ROWS = np.array([  # z, inner side, outer side, bottom, top, ridge
    [.0700, -.0004, .0004, -.0555, -.0545, 0], [.0660, -.017, .019, -.074, -.026, 0], [.0560, -.0275, .029, -.0795, -.004, 0], [.0360, -.0360, .038, -.0815, .010, 0], [.0100, -.0375, .044, -.0815, .006, -.002], [-.0200, -.0380, .048, -.0815, .010, -.003],
    [-.0450, -.0365, .051, -.0815, .020, -.004], [-.0650, -.0380, .055, -.0815, .010, -.004], [-.0900, -.0410, .060, -.0815, -.0035, -.006], [-.1200, -.0450, .0635, -.0815, -.0175, -.010], [-.1500, -.0460, .0620, -.0812, -.0285, -.014], [-.1800, -.0420, .0550, -.0805, -.0370, -.014], [-.2030, -.0330, .0410, -.0790, -.0430, -.010], [-.2170, -.0200, .0240, -.0760, -.0500, -.005], [-.2240, -.0003, .0003, -.0650, -.0640, 0]])
def collar(z): return np.interp(z, [-0.060, -0.045, -0.015, 0.020, 0.045, 0.062], [0.013, 0.009, -0.006, -0.006, 0.000, 0.004])
class Shoe:
    def __init__(self):
        s = np.r_[0, np.cumsum(np.linalg.norm(np.diff(ROWS[:, [0, 2, 4]], axis=0), axis=1))]; self.s = s / s[-1]; self.f = [PchipInterpolator(self.s, ROWS[:, k]) for k in range(6)]
    def at(self, t, th):
        """t: heel 0 to toe 1; th: 0 outer side, pi / 2 top, -pi / 2 sole."""
        z, a, b, lo, hi, ridge = (f(t) for f in self.f); c, s = np.cos(th), np.sin(th); e = np.where(s >= 0, 2.0 / (2.15 + 2.6 * step(-0.062, -0.030, z) * step(0.064, 0.048, z)), 2.0 / 5.0); cx, w = (a + b) / 2, (b - a) / 2; mid = lo + (hi - lo) * 0.34; X = np.sign(c) * abs(c) ** e; Y = np.sign(s) * abs(s) ** e
        x = cx + w * X + ridge * np.clip(Y, 0, 1) ** 1.5 * (1 - abs(X)); y = np.where(s >= 0, mid + (hi - mid) * Y, mid + (mid - lo) * Y); return np.stack([x, y, z + 0 * x], -1)
def shoe(nu=88, nv=56):
    S = Shoe(); t = np.linspace(0, 1, nu); t = t + 0.035 * np.sin(2 * np.pi * t) * -1; th = np.linspace(-np.pi / 2, 1.5 * np.pi, nv + 1); X = np.array([S.at(np.full(nv + 1, q), th) for q in t]).reshape(-1, 3); T = grid(nu, nv + 1); T = out(X, T)
    n = vnormals(X, T).reshape(nu, nv + 1, 3); n[:, 0] = n[:, -1] = n[:, 0] + n[:, -1]; n /= np.maximum(np.linalg.norm(n, axis=2, keepdims=True), 1e-9); uv = np.stack([np.repeat(np.linspace(0, 1, nu), nv + 1), np.tile(np.linspace(0, 1, nv + 1), nu)], 1); T, (X, uv, N, tt, hh) = clip(T, np.where(X[:, 2] > -0.052, collar(X[:, 2]) - X[:, 1], 1.0), [X, uv, n.reshape(-1, 3), np.repeat(t, nv + 1)[:, None], np.tile(th, nu)[:, None]]); up = Mesh().add(X, T, uv, N); up.t, up.th = tt[:, 0], hh[:, 0]; trim = Mesh()
    def on(t, th, lift): e = 1e-3; p = S.at(np.array([t]), np.array([th]))[0]; a, b = S.at(np.array([t + e]), np.array([th]))[0] - p, S.at(np.array([t]), np.array([th + e]))[0] - p; k = np.cross(a, b); k = k / np.linalg.norm(k); k = k if k @ (p - [0.005, -0.05, p[2]]) > 0 else -k; return p + k * lift, k
    find = lambda z: float(np.interp(-z, -ROWS[:, 0], S.s))
    for z in (-0.066, -0.112):                                                    # two dials, their laces zigzagging over the tongue
        q = find(z); p, k = on(q, 0.92, 0.0); a = np.cross(k, [0, 0, 1.0]); a /= np.linalg.norm(a); th2 = np.arange(28) * 2 * np.pi / 28
        for r0, h0, r1, h1 in ((0.0138, 0.0, 0.0128, 0.0030), (0.0108, 0.0030, 0.0104, 0.0078), (0.0104, 0.0078, 0.0088, 0.0088)):
            b = np.cross(k, a); g = (1 + 0.035 * np.cos(th2 * 14)) if r0 == 0.0108 else 1.0; ring = lambda r, h: p + k * h + (r * g * np.cos(th2))[:, None] * a + (r * g * np.sin(th2))[:, None] * b; R0, R1 = ring(r0, h0), ring(r1, h1); i = np.arange(28); j = (i + 1) % 28; X = np.r_[R0, R1, [p + k * h1]]; trim.add(X, np.concatenate([np.stack([i, j, j + 28], 1), np.stack([i, j + 28, i + 28], 1), np.stack([i + 28, j + 28, np.full(28, 56)], 1)]))
        for dz, wz in ((0.013, 0.006), (-0.013, -0.006)):
            path = [on(find(z + dz * w + wz * np.sin(w * np.pi) * 0), 0.98 + (2.35 - 0.98) * w, 0.0016)[0] for w in np.linspace(0.02, 1, 18)]; trim.tube(path, 0.0010, 0.0010, 6, [0, 0, 1]); e, k2 = on(find(z + dz), 2.35, 0.0010); trim.tube([e + [0, 0, 0.005], e - [0, 0, 0.005]], 0.0036, 0.0018, 8, k2)
    # The opening round his ankle, its padded edge lying on the upper.
    loop = []
    for sd, zs in ((1, np.linspace(0.0605, -0.050, 22)), (-1, np.linspace(-0.050, 0.0605, 22))):
        for z in zs:
            a = np.linspace(0.02, np.pi / 2, 200); a = a if sd > 0 else np.pi - a; p = S.at(np.full(200, find(z)), a); loop.append(p[np.argmin(abs(p[:, 1] - collar(z)))])
    c = np.array(loop); c = np.r_[c, c[:1]]
    for _ in range(5): c[1:-1] = (c[:-2] + 2 * c[1:-1] + c[2:]) / 4; c[0] = c[-1] = (c[-2] + 2 * c[0] + c[1]) / 4
    t2 = np.gradient(c, axis=0); c = (c - c.mean(0)) * [1.05, 1, 1.03] + c.mean(0) + [0, 0.0025, 0]; trim.tube(c, 0.0062, 0.0042, 10, np.cross(t2, c - c.mean(0) + [0, 0.0, 0]), caps=False)
    # The cleat, a heel pad.
    trim.tube([[0, -0.0855, -0.106], [0, -0.0855, -0.112], [0, -0.0855, -0.168], [0, -0.0855, -0.174]], [0.018, 0.029, 0.027, 0.014], 0.0050, 12); trim.tube([[0, -0.0835, 0.050], [0, -0.0835, 0.020]], 0.021, 0.0040, 10)
    return up, trim


def paint(d, S, shell, up):
    from PIL import Image
    H = [[0.0, 0.38], 0.62]                                                      # the disc: its corner and size on the sheet
    parts = {"helmet": dict(uv=shell[2][shell[3]] * H[1] + H[0], T=shell[3]), "shoe": dict(uv=(up[2] * [0.98, 0.35] + [0.01, 0.01])[up[3]], T=up[3])}; c = Canvas(S, 1.0, parts); i = c.at["helmet"]; x, y, z = c.on("helmet", shell[0]).T; p = np.stack([x, y, z], 1); q = unit_rows(p - C); f = vents(q); e = rim(p)
    rgb = np.repeat((WHITE * 0.97)[None], len(i), 0); az = np.degrees(np.arctan2(q[:, 0], -q[:, 2])); low = 0.022 + 0.018 * step(100, 170, abs(az)); w = band(e, 0.013, low, 0.0006); rgb = lerp(rgb, warm(1 - (e - 0.013) / (low - 0.013) * 0.95), w * step(58, 62, abs(az))); rgb = lerp(rgb, CYAN, band(e, low + 0.0025, low + 0.0045, 0.0005) * step(58, 62, abs(az)))
    rgb = lerp(rgb, INK * 0.8, 1 - step(0.0125, 0.0135, e)); b = np.degrees(np.arctan2(q[:, 2], q[:, 1])); a = np.degrees(np.arcsin(q[:, 0])); rgb = lerp(rgb, INK * 0.8, step(2.6, 1.9, f))
    side = abs(q[:, 0]) > 0.6; u = np.where(x > 0, -(z + 0.010), z + 0.010); t = Text("CYCLEJAMES", 0.0085, track=0.10, slant=0.12); rgb = lerp(rgb, NAVY, np.where(side, t(u, e - low - 0.0125), 0)); fr = q[:, 2] < -0.5; rgb = lerp(rgb, NAVY, np.where(fr, monogram(-x, y - 0.0935, 0.20, 0.0062), 0)); rear = q[:, 2] > 0.6; rgb = lerp(rgb, NAVY, np.where(rear, monogram(x, e - low - 0.013, 0.24, 0.0062), 0))
    c.rgb[i] = rgb * (1 + 0.02 * fbm(p * 60, 2, 5))[:, None]; c.rough[i] = 0.30; c.h[i] = 0.00001 * noise(p * 900, 3)
    # The shoe: white upper, laser-cut holes, a carbon sole.
    i = c.at["shoe"]; X = c.on("shoe", up[0]); t, th = c.on("shoe", up_t), c.on("shoe", up_th); y = X[:, 1]; z = X[:, 2]; rgb = np.repeat((WHITE * 0.95)[None], len(i), 0); sole = step(-0.0705, -0.0715, y); outer = np.cos(th) > 0
    heel = step(0.026, 0.030, z + 0.25 * (y + 0.05)); rgb = lerp(rgb, NAVY * 0.9, heel); st = z + 0.55 * (y + 0.045); rgb = lerp(rgb, warm((st + 0.018) / 0.030 * 0.9 + 0.05), band(st, -0.018, 0.012) * (np.sin(th) < 0.93) * (y < 0.0)); rgb = lerp(rgb, CYAN, band(st, 0.0155, 0.0190) * (y < 0.0))
    tong = step(0.36, 0.33, abs(th - np.pi / 2 - 0.13)) * step(-0.150, -0.135, z) * step(0.0, -0.02, z); rgb = lerp(rgb, NAVY * 0.55, tong); u, v = t * 0.33, th * 0.045; hole = Kit_hexes(u, v, 0.0052); toe = step(-0.120, -0.135, z) * step(0.25, 0.45, np.sin(th)) * (1 - tong); rgb *= (1 - 0.75 * toe * (1 - step(0.15, 0.55, hole)))[:, None]; h = -0.0004 * toe * (1 - hole) + 0.0008 * tong * -1
    edge = abs(abs(th - np.pi / 2 - 0.13) - 0.40); m = (z < -0.02) & (z > -0.150); h += 0.0005 * np.exp(-(edge / 0.03) ** 2) * m; rgb = lerp(rgb, linear(np.array([0.035, 0.036, 0.040])) * 0 + 0.012, sole); tw = (np.floor(u / 0.003) + np.floor((X[:, 0]) / 0.003)) % 2; rgb *= (1 + 0.5 * sole * tw)[:, None]; cr = np.exp(-((z + 0.150 + 0.15 * abs(X[:, 0])) / 0.002) ** 2) + np.exp(-((z + 0.166 + 0.2 * abs(X[:, 0])) / 0.002) ** 2); h -= 0.0003 * cr * (np.sin(th) > 0.5)
    c.rgb[i] = rgb * (1 + 0.03 * fbm(X * 50, 2, 6))[:, None]; c.h[i] = h; c.rough[i] = 0.34 + 0.20 * tong; c.fill(); r = c.rgb.reshape(S, S, 3); rr = c.rough.reshape(S, S)
    n = c.normal(); c.px = 0.33 / S; n = c.normal()
    # The lens: amber at the top, red, then violet low down.
    x0 = int(0.66 * S); y1 = int(0.60 * S); v = np.linspace(0, 1, y1)[:, None]; u = np.linspace(-1, 1, S - x0)[None]; k = np.clip(v * 1.1 + 0.10 * u * u - 0.05, 0, 1); stops = linear(np.array([[1.0, .70, .20], [1.0, .42, .10], [.88, .16, .16], [.42, .12, .42]])); r[:y1, x0:] = np.stack([np.interp(k, [0, .35, .7, 1], stops[:, a]) for a in range(3)], 2); n[:y1, x0:] = [0, 0, 1]
    save(d + "/gear_color.jpg", srgb(r), 92); save(d + "/gear_normal.jpg", n * 0.5 + 0.5, 90); save(d + "/gear_rough.jpg", rr, 85); return H


def Kit_hexes(u, v, a):
    from paint import Kit
    return Kit.hexes(u, v, a)


if __name__ == "__main__":
    t0 = time.time(); d = sys.argv[1]; r = Rider(); B, m = skeleton(r); skin = Skin(r); out_ = {}
    shell, inside = helmet(); straps(inside, skin); lens, frame_ = glasses(skin); up, trim = shoe(); up_t, up_th = up.t, up.th; shell, up = shell.done(), up.done(); H = paint(d, 1024, shell, up)
    def put(name, material, group, pieces):
        X, N, U, F, W, o = [], [], [], [], [], 0
        for (x, n, uv, T), bone, mirror in pieces:
            k = np.array([-1.0, 1, 1]) if mirror else np.ones(3); x, n = x * k, n * k; T = T[:, ::-1] if mirror else T; M = B[bone]; w = np.zeros((len(x), len(BONES))); w[:, BONES.index(bone)] = 1; X.append(x @ M[:3, :3].T + M[:3, 3]); N.append(n @ M[:3, :3].T); U.append(uv); F.append(T + o); W.append(w); o += len(x)
        out_.update({f"{name}.{a}": np.concatenate(v) for a, v in dict(x=X, n=N, uv=U, T=F, W=W).items()}); out_[name + ".material"], out_[name + ".group"] = material, group; print(name, o, "points", len(out_[name + ".T"]), "faces")
    s = lambda g, k, o: (g[0], g[1], g[2] * k + o, g[3]); l = lens.done(); fr, ins, tr = frame_.done(), inside.done(), trim.done()
    put("helmet", "gear", "head", [(s(shell, H[1], H[0]), "head", False)]); put("headtrim", "trim", "head", [(ins, "head", False), (fr, "head", False)]); put("lens", "lens", "head", [(s(l, np.array([0.30, 0.55]), np.array([0.68, 0.425])), "head", False)])
    put("shoes", "gear", "body", [(s(up, np.array([0.98, 0.35]), 0.01), "footR", False), (s(up, np.array([0.98, 0.35]), 0.01), "footL", True)]); put("shoetrim", "trim", "body", [(tr, "footR", False), (tr, "footL", True)])
    np.savez(d + "/gear.npz", **out_); print("%.1f s" % (time.time() - t0))
