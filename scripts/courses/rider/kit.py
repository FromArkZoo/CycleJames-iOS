"""Cuts the rider's kit from his own skin and settles it on him in the riding pose (cloth.c)."""
import numpy as np
from human import BODY
from posing import Rider, unit, tri_faces
import cloth
from cloth import subdivide, tris, clip, vnormals, settle, closest

# The app's bones, in the file's order (RiderSkeleton.swift reads the names).
BONES = ["pelvis", "chest", "neck", "head", "thighR", "thighL", "shankR", "shankL", "footR", "footL", "clavR", "clavL", "upperR", "upperL", "foreR", "foreL",
         "twistR", "twistL", "handR", "handL"] + [f"f{f}{j}{s}" for s in "RL" for f in range(1, 6) for j in range(1, 4)]
SHARE = {"root": {"pelvis": 1}, "spine05": {"pelvis": 1}, "spine04": {"pelvis": .72, "chest": .28}, "spine03": {"pelvis": .36, "chest": .64},
         "spine02": {"pelvis": .08, "chest": .92}, "spine01": {"chest": 1}, "neck01": {"chest": .45, "neck": .55}, "neck02": {"neck": 1}, "neck03": {"neck": .4, "head": .6}}


def app_weights(r):
    W = r.bone_weights(); out = np.zeros((len(W), len(BONES))); ix = {b: i for i, b in enumerate(BONES)}
    for k, b in enumerate(r.order):
        s = b[-1] if b[-2:] in (".R", ".L") else ""; c = b[:-2] if s else b
        if c in SHARE: t = SHARE[c]
        elif c == "breast": t = {"chest": 1}
        elif c == "pelvis": t = {"pelvis": 1}
        elif c in ("clavicle", "shoulder01"): t = {"clav" + s: 1}
        elif c == "upperarm01": t = {"upper" + s: 1}
        elif c == "upperarm02": t = {"upper" + s: 1}
        elif c == "lowerarm01": t = {"fore" + s: 1}
        elif c == "lowerarm02": t = {"twist" + s: 1}
        elif c == "wrist" or c.startswith("metacarpal"): t = {"hand" + s: 1}
        elif c.startswith("finger"): t = {f"f{c[6]}{c[8]}{s}": 1}
        elif c.startswith("upperleg"): t = {"thigh" + s: 1}
        elif c.startswith("lowerleg"): t = {"shank" + s: 1}
        elif c == "foot" or c.startswith("toe"): t = {"foot" + s: 1}
        else: t = {"head": 1}
        for q, w in t.items(): out[:, ix[q]] += w * W[:, k]
    return out


class Body:
    """The skin subdivided, standing (`rest`) and riding (`x`), with what the pattern needs to know at every point."""
    def __init__(self, rider=None, levels=2):
        r = self.r = rider or Rider()
        x = r.posed(); W = app_weights(r)
        quads = [(f, u) for f, u in zip(r.h.faces, r.h.fuv) if max(f) < BODY]
        Q = np.array([f for f, _ in quads]); at = [r.rest[:BODY], x, W[:BODY]]
        for _ in range(levels): Q, at = subdivide(Q, at)
        self.Q, self.rest, self.x, self.W = Q, *at
        self.T = tris(Q); self.n = vnormals(self.x, self.T); self.rn = vnormals(self.rest, self.T)
        self.fields()

    def fields(self):
        J, p = self.r.J, self.rest; g = lambda *b: self.W[:, [BONES.index(q) for q in b]].sum(1)
        self.side = np.where(p[:, 0] >= 0, 1, -1)
        self.armW = sum(g("upper" + s, "fore" + s, "twist" + s, "hand" + s) + sum(g(f"f{f}{j}{s}") for f in range(1, 6) for j in range(1, 4)) for s in "RL")
        def along(a, b):      # how far down the line a-b of the nearer side, metres from a
            A = np.where(self.side[:, None] > 0, J[a + ".R"], J[a + ".L"]); B = np.where(self.side[:, None] > 0, J[b + ".R"], J[b + ".L"])
            d = B - A; l = np.linalg.norm(d, axis=1, keepdims=True); return ((p - A) * d / l).sum(1), l[:, 0]
        self.upper, self.upperL = along("upperarm01", "lowerarm01"); self.fore, self.foreL = along("lowerarm01", "wrist")
        self.thigh, self.thighL = along("upperleg01", "lowerleg01"); self.shank, self.shankL = along("lowerleg01", "foot")
        self.legW = g("thighR", "thighL", "shankR", "shankL", "footR", "footL")
        self.handW = {s: sum(g(f"f{f}{j}{s}") for f in range(1, 6) for j in range(1, 4)) + g("hand" + s, "twist" + s) for s in "RL"}
        # Down each finger, in lengths of its first bone.
        self.fingerW = np.zeros(len(p)); self.finger = np.zeros(len(p))
        for s in "RL":
            for f in range(1, 6):
                a, b = J[f"finger{f}-1.{s}"], J[f"finger{f}-2.{s}"]; w = g(f"f{f}1{s}", f"f{f}2{s}", f"f{f}3{s}"); m = w > 0.5
                d = b - a; self.finger[m] = ((p[m] - a) @ d) / (d @ d); self.fingerW = np.maximum(self.fingerW, w)
                if f == 1: self.finger[m] -= 0.35

    def spanned(self, n=800):
        """The skin with its hollows filled a little, as stretched cloth crosses them: the cleft, the spine, the armpits."""
        import scipy.sparse as sp
        E = cloth.edges_of(self.T); m = len(self.x); A = sp.csr_matrix((np.ones(2 * len(E)), (np.r_[E[:, 0], E[:, 1]], np.r_[E[:, 1], E[:, 0]])), (m, m))
        A = sp.diags(1 / np.maximum(A.sum(1).A1, 1)) @ A; trunk = np.clip(1.4 - self.armW * 1.4, 0.15, 1)[:, None] * (self.legW + self.armW < 9)[:, None]
        def broad(x):                                # which way is out, taken over a hand's breadth
            q = vnormals(x, self.T)
            for _ in range(60): q = A @ q
            return q / np.maximum(np.linalg.norm(q, axis=1, keepdims=True), 1e-9)
        x = self.x.copy(); out = broad(x)
        for k in range(n):
            d = A @ x - x; x += d * ((d * out).sum(1, keepdims=True) > 0) * trunk
            if k % 60 == 59: out = broad(x)
        x = seat(self.rest, x, out); e = (ramp(0.075, 0.045, abs(self.rest[:, 0])) * (self.rest[:, 2] > 0.0) * ramp(0.80, 0.84, self.rest[:, 1]) * ramp(1.16, 1.12, self.rest[:, 1]))[:, None]
        for _ in range(60): x += 0.5 * e * (A @ x - x)
        b = object.__new__(Body); b.__dict__.update(self.__dict__); b.x = x; b.n = vnormals(x, self.T); return b

    def cut(self, field, gap):
        T, (rest, x, rn, n, W) = clip(self.T, field, [self.rest, self.x, self.rn, self.n, self.W])
        # Keep the pieces of any size: a stray island is not cloth.
        import scipy.sparse as sp; from scipy.sparse.csgraph import connected_components
        E = cloth.edges_of(T); _, c = connected_components(sp.csr_matrix((np.ones(len(E)), (E[:, 0], E[:, 1])), (len(x),) * 2), directed=False)
        ok = np.bincount(c) > 300; T = T[ok[c[T[:, 0]]]]; u, inv = np.unique(T, return_inverse=True)
        T = inv.reshape(T.shape); rest, x, rn, n, W = (a[u] for a in (rest, x, rn, n, W))
        return Garment(self, T, rest + rn * gap, x + n * gap, W)


def seat(rest, x, out):
    """Padded shorts cross the seat from one side to the other: at every height the cloth lies straight across (the hull of
    what is under it), over a pad that rounds it outwards. No hollow is left down the middle."""
    from scipy.interpolate import griddata, RegularGridInterpolator
    from scipy.ndimage import gaussian_filter
    half, ys, xs = 0.125, np.arange(0.800, 1.171, 0.005), np.linspace(-0.125, 0.125, 51); m = (abs(rest[:, 0]) < half + 0.02) & (rest[:, 2] > -0.005) & (rest[:, 1] > 0.78) & (rest[:, 1] < 1.19); i = np.nonzero(m)[0]
    c = abs(rest[i, 0]) < 0.03; o = np.stack([np.interp(ys, *binned(rest[i[c], 1], out[i[c], k])) for k in (1, 2)], 1); o = gaussian_filter(o, (6, 0), mode="nearest"); o /= np.linalg.norm(o, axis=1, keepdims=True)
    way = np.stack([np.interp(rest[i, 1], ys, o[:, k]) for k in (0, 1)], 1); h = x[i, 1] * way[:, 0] + x[i, 2] * way[:, 1]; Y, X = np.meshgrid(ys, xs, indexing="ij"); H = griddata(rest[i][:, [1, 0]], h, (Y, X), method="linear"); H = np.where(np.isnan(H), griddata(rest[i][:, [1, 0]], h, (Y, X), method="nearest"), H); top = H.copy()
    for r in range(len(ys)):                                     # the hull across, by its upper chain
        hull = []
        for k in range(len(xs)):
            while len(hull) > 1 and (H[r, hull[-1]] - H[r, hull[-2]]) * (k - hull[-2]) <= (H[r, k] - H[r, hull[-2]]) * (hull[-1] - hull[-2]): hull.pop()
            hull.append(k)
        top[r] = np.interp(xs, xs[hull], H[r, hull])
    # Where the cloth lies is told by height and breadth alone: the folds of skin below it are not asked.
    top = gaussian_filter(top, (2.0, 2.5), mode="nearest") + 0.0075 * np.clip(1 - (X / 0.092) ** 2, 0, 1) * ramp(1.14, 1.03, Y); u = rest[i][:, [1, 0]]
    w = ramp(half, 0.100, abs(u[:, 1])) * ramp(0.800, 0.835, u[:, 0]) * ramp(1.170, 1.12, u[:, 0]) * ramp(-0.005, 0.03, rest[i, 2]); T = RegularGridInterpolator((ys, xs), top, bounds_error=False, fill_value=None)(u); d = np.maximum(T - h, 0) * w; d = np.where(abs(u[:, 1]) < 0.045, (T - h) * w, d)
    x = x.copy(); x[i, 1] += d * way[:, 0]; x[i, 2] += d * way[:, 1]; return x
def binned(a, b, n=40):
    e = np.linspace(a.min(), a.max(), n + 1); k = np.clip(np.digitize(a, e) - 1, 0, n - 1); c = np.bincount(k, minlength=n); ok = c > 0; return ((e[1:] + e[:-1]) / 2)[ok], np.bincount(k, b, n)[ok] / c[ok]

class Garment:
    def __init__(self, body, T, rest, x, W): self.body, self.T, self.rest, self.x, self.W = body, T, rest, x, W / W.sum(1, keepdims=True)
    def rim(self):
        """Distance to the cut edge, metres (by the resting shape)."""
        from scipy.spatial import cKDTree
        e = np.sort(np.concatenate([self.T[:, [0, 1]], self.T[:, [1, 2]], self.T[:, [2, 0]]]), 1); u, c = np.unique(e, axis=0, return_counts=True)
        self.edge = np.unique(u[c == 1]); return cKDTree(self.rest[self.edge]).query(self.rest)[0]
    def settle(self, d, race=0.6, hem=0.007, smooth=3, **k):
        """`race`: how far the pattern is cut for the riding pose instead of for standing. `d`: distance to the hem."""
        home = self.x.copy(); E = cloth.edges_of(self.T); B = cloth.bends_of(self.T)
        import scipy.sparse as sp
        self.x = settle(self.x, self.T, self.rest, self.body.x, self.body.n, riding=home, race=race, home=home, **k)
        m = len(home); A = sp.csr_matrix((np.ones(2 * len(E)), (np.r_[E[:, 0], E[:, 1]], np.r_[E[:, 1], E[:, 0]])), (m, m)); A = sp.diags(1 / A.sum(1).A1) @ A
        for _ in range(smooth):                      # Taubin: takes out creases as narrow as a thread, keeps the folds
            for w in (0.5, -0.52): self.x = self.x + w * (A @ self.x - self.x)
        g = grip(d, hem)[:, None]; self.x = home * g + self.x * (1 - g); return self


def smoothed(g, a, n):
    import scipy.sparse as sp
    E = cloth.edges_of(g.T); m = len(a); A = sp.csr_matrix((np.ones(2 * len(E)), (np.r_[E[:, 0], E[:, 1]], np.r_[E[:, 1], E[:, 0]])), (m, m)); A = sp.diags(1 / A.sum(1).A1) @ A
    for _ in range(n): a = 0.5 * a + 0.5 * (A @ a)
    return a

def smooth_min(*a, k=0.006):
    m = a[0]
    for b in a[1:]: h = np.clip(0.5 + 0.5 * (b - m) / k, 0, 1); m = b * (1 - h) + m * h - k * h * (1 - h)
    return m
def ramp(a, b, x): t = np.clip((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t)


COLLAR = np.array([0, 1.556, -0.010]), unit(np.array([0, 0.93, -0.37]))      # the plane the collar ends at
SLEEVE = 0.150                      # jersey sleeve below the shoulder joint, metres
SHORTS = 0.095                      # shorts end this far above the knee
SOCK = 0.168                        # sock above the ankle

def jersey_field(b):
    p = b.rest
    arm = np.where(b.armW > 0.5, SLEEVE - b.upper, 1.0)
    # The hem dips behind, over the pockets; the collar stands at the root of the neck.
    back = ramp(-0.10, 0.10, p[:, 2]); hem = p[:, 1] - (1.030 - 0.042 * back)
    hem = np.where(b.armW > 0.5, 1.0, hem)
    nb, up = COLLAR; neck = np.where(b.armW > 0.2, 1.0, (nb - p) @ up)
    return np.minimum(np.minimum(arm, hem), neck)

def shorts_field(b):
    leg = np.where(b.legW > 0.5, b.thighL - SHORTS - b.thigh, 1.0); top = 1.085 - b.rest[:, 1]
    return np.minimum(leg, np.where(b.armW > 0.3, -1.0, top))

def level(g, x, rim, reach=0.030):
    """Evens out the top edge of each sock, which follows the triangles it was cut from; what is under it moves along, less and less."""
    x = x.copy(); near = rim < reach
    for s in (1, -1):
        leg = s * x[:, 0] > 0; mid = np.median(x[leg, 1]); top = leg & (x[:, 1] > mid); e = top & (rim < 1e-6); p = x[e]; c = p.mean(0); n = np.linalg.svd(p - c, full_matrices=False)[2][2]; n = n * np.sign(n[1]); u = np.cross(n, [0, 0, 1.0]); u /= np.linalg.norm(u); v = np.cross(n, u)
        f = lambda q: np.stack([np.ones(len(q)), *(g_(k * np.arctan2((q - c) @ v, (q - c) @ u)) for k in (1, 2) for g_ in (np.cos, np.sin))], 1); h = (p - c) @ n; fit = np.linalg.lstsq(f(p), h, rcond=None)[0]; off = f(p) @ fit - h
        from scipy.spatial import cKDTree
        i = np.nonzero(top & near)[0]; d, j = cKDTree(p).query(x[i], k=6); w = 1 / (d + 1e-4); w /= w.sum(1, keepdims=True); k = np.clip(1 - rim[i] / reach, 0, 1); x[i] += ((off[j] * w).sum(1) * k * k * (3 - 2 * k))[:, None] * n
    return x
def sock_field(b): return np.where(b.legW > 0.5, np.minimum(b.shank - (b.shankL - SOCK), 0.030 - (b.shank - b.shankL)), -1.0)

def mitt_field(b):
    h = b.handW["R"] + b.handW["L"]; cuff = b.fore - (b.foreL - 0.018); tip = np.where(b.fingerW > 0.5, (0.86 - b.finger) * 0.04, 1.0)
    return np.where(h > 0.5, np.minimum(cuff, tip), -1.0)


ARMS = [BONES.index(b + s) for b in ("upper", "fore", "twist", "hand") for s in "RL"]
POCKET = (0.142, 0.050, 0.160)        # rear pockets: half the width of the three, half of the middle one, depth below the elastic
def pocket(rest, W):
    """How far the pockets' load stands out, metres: his rolled jacket in the middle, food and a phone at the sides."""
    x, y, z = rest.T; hem = 0.988; back = ramp(0.02, 0.05, z) * (1 - np.clip(W[:, ARMS].sum(1) * 3, 0, 1)); up = y - hem
    def load(x0, half, lo, hi, h): return h * np.sqrt(np.clip(1 - ((x - x0) / half) ** 2, 0, 1)) ** 1.0 * ramp(lo - 0.02, lo + 0.035, up) * (1 - ramp(hi - 0.03, hi + 0.012, up))
    return back * (load(0.0, 0.052, 0.035, 0.165, 0.024) + load(0.095, 0.044, 0.030, 0.120, 0.011) + load(-0.095, 0.042, 0.030, 0.135, 0.013))

def panels(kind, rest, W, r):
    """Which piece of cloth each point belongs to (edges between pieces are seams), by the standing shape."""
    J = r.J; x, y, z = rest.T; s = np.where(x >= 0, 1, -1); arm = W[:, ARMS].sum(1)
    def about(a, b):      # angle about the limb a-b: 0 inside, pi / 2 in front, pi outside
        A = np.where(s[:, None] > 0, J[a + ".R"], J[a + ".L"]); B = np.where(s[:, None] > 0, J[b + ".R"], J[b + ".L"]); d = (B - A) / np.linalg.norm(B - A, axis=1, keepdims=True)
        q = rest - A; t = (q * d).sum(1); q = q - t[:, None] * d; f = np.array([0, 0, -1.0]) - (-d[:, 2:3]) * d; f /= np.linalg.norm(f, axis=1, keepdims=True); i = np.cross(d, f) * s[:, None]
        return np.arctan2((q * f).sum(1), (q * i).sum(1)), t
    if kind in ("jersey", "jacket"):
        mid = np.interp(y, [0.95, 1.10, 1.30, 1.40, 1.50], [0.005, 0.012, 0.012, 0.0, -0.005]); th, t = about("upperarm01", "lowerarm01")
        if kind == "jacket": t2 = about("lowerarm01", "wrist"); th = np.where(t2[1] > 0, t2[0], th)
        p = np.where(z < mid, 0, 1)                                          # front, back
        sleeve = (t > 0.012) & (arm > 0.35)
        # A sleeve is one piece, closed along its underside.
        return np.where(sleeve, np.where(s > 0, 2, 4) + (np.abs(th) > 0) * (th > 0), p)
    if kind == "shorts":
        th, t = about("upperleg01", "lowerleg01"); return np.where(s > 0, 0, 2) + (th > 0)
    if kind == "socks":
        th, t = about("lowerleg01", "foot"); return np.where(s > 0, 0, 2) + (np.cos(th) > 0)
    return np.zeros(len(rest), int)

def hidden(b):
    """Over 0 where skin is well under cloth."""
    return np.maximum.reduce([jersey_field(b) - 0.025, shorts_field(b) - 0.025, sock_field(b) - 0.015, mitt_field(b) - 0.008, np.where(b.legW > 0.5, b.shank - b.shankL - 0.010, -1.0)])
def groove(rest, x, half=0.05):
    """How far the middle of the seat lies below the line across it, millimetres, worst first (under 0: it stands out)."""
    out = []
    for y in np.arange(0.86, 1.10, 0.01):
        m = (abs(rest[:, 1] - y) < 0.007) & (rest[:, 2] > 0.02); a = m & (abs(abs(rest[:, 0]) - half) < 0.008); b = m & (abs(rest[:, 0]) < 0.008)
        if a.sum() > 3 and b.sum() > 1:
            n = vn_mid(x[m]); out.append((round(1000 * float((x[a][:, 1:].mean(0) - x[b][:, 1:].mean(0)) @ n), 1), round(float(y), 2)))
    return sorted(out, reverse=True)
def vn_mid(p): c = p[:, 1:].mean(0) - np.array([1.05, -0.05 + 0.10]); return c / np.linalg.norm(c)

def grip(d, w): return np.exp(-(d / w) ** 2)          # elastic: 1 at a hem, gone a few `w` from it

def build(body, fine, quick=False):
    """`body` subdivided twice, for cloth that drapes; `fine` once, for what sits tight on hands."""
    s = 400 if quick else 1100; out = {}; span = body.spanned()
    g = span.cut(shorts_field(body), 0.0012); d = g.rim()
    out["shorts"] = g.settle(d, race=0.75, smooth=7, gap=0.0010, ease=1.006, push=8e-7, bend=1.2e-6, cling=0.02, pin=0.5 * grip(d, 0.012), steps=s, seed=3, grip=0.6, gravity=(0, -3, 0))
    # The jersey lies over the shorts as well as over him.
    import copy
    o = copy.copy(span); o.x = np.concatenate([span.x, g.x]); o.n = np.concatenate([span.n, vnormals(g.x, g.T)])
    g = span.cut(jersey_field(body), 0.0030); g.body = o; d = g.rim(); arm = np.clip(g.W[:, ARMS].sum(1) * 1.6, 0, 1)
    out["jersey"] = g.settle(d, race=0.66 + 0.34 * arm, hem=0.009, smooth=9, gap=0.0024 - 0.0008 * grip(d, 0.01), ease=1.014 + 0.016 * arm, push=7e-7, bend=9e-7, cling=0.010,
                             pin=0.4 * grip(d, 0.016), steps=s, seed=5, grip=0.70, gravity=(0, -2.5, 0))
    n = vnormals(g.x, g.T); g.x = g.x + smoothed(g, n * pocket(g.rest, g.W)[:, None], 10)
    g = body.cut(sock_field(body), 0.0014); d = g.rim()
    out["socks"] = g; g.x = level(g, smoothed(g, g.x, 4), g.rim())             # tight: it lies on the leg as it is
    g = fine.cut(mitt_field(fine), 0.0013); out["mitts"] = g; g.rim()
    return out


def save(path, **parts):
    """parts: name -> dict of arrays."""
    np.savez(path, **{f"{k}.{a}": v for k, d in parts.items() for a, v in d.items()})


if __name__ == "__main__":
    import sys, time
    from posing import write_obj
    t = time.time(); r = Rider(); b = Body(r); fine = Body(r, 1); d = sys.argv[1]
    out = build(b, fine, "quick" in sys.argv); show = {}
    for k, g in out.items():
        write_obj(f"{d}/{k}.obj", g.x, g.T); print(k, len(g.x), len(g.T)); show[k] = dict(x=g.x, rest=g.rest, T=g.T, W=g.W, edge=g.edge, rim=g.rim())
    for k in ("shorts", "jersey"): print("seat,", k, "middle below the line across (mm, at height):", groove(out[k].rest, out[k].x)[:4])
    f = hidden(fine); T, (x,) = clip(fine.T, -f, [fine.x]); write_obj(d + "/skin.obj", x, T)
    save(d + "/kit.npz", **show); print("skin", len(x), "%.1f s" % (time.time() - t))
