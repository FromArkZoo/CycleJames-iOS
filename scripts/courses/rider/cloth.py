"""ctypes face of cloth.c, and the mesh helpers the garments are cut with."""
import ctypes as C, os, subprocess
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__)); OUT = os.path.join(HERE, "../debug/rider/build")
lib_path = os.path.join(OUT, "cloth.dylib")
if not os.path.exists(lib_path) or os.path.getmtime(lib_path) < os.path.getmtime(os.path.join(HERE, "cloth.c")):
    os.makedirs(OUT, exist_ok=True)
    subprocess.run(["clang", "-O3", "-ffast-math", "-Wno-misleading-indentation", "-shared", "-o", lib_path, os.path.join(HERE, "cloth.c")], check=True)
L = C.CDLL(lib_path)
class V3(C.Structure): _fields_ = [("x", C.c_float), ("y", C.c_float), ("z", C.c_float)]
def f(a): a = np.ascontiguousarray(a, np.float32); return a, a.ctypes.data_as(C.c_void_p)
def i(a): a = np.ascontiguousarray(a, np.int32); return a, a.ctypes.data_as(C.c_void_p)


def vnormals(v, T):
    n = np.zeros_like(v); c = np.cross(v[T[:, 1]] - v[T[:, 0]], v[T[:, 2]] - v[T[:, 0]])
    for k in range(3): n += np.stack([np.bincount(T[:, k], c[:, a], len(v)) for a in range(3)], 1)
    return n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-12)


def edges_of(T):
    e = np.sort(np.concatenate([T[:, [0, 1]], T[:, [1, 2]], T[:, [2, 0]]]), 1)
    return np.unique(e, axis=0)


def bends_of(T):
    """The two points facing each other across every inner edge."""
    e = np.concatenate([T[:, [0, 1, 2]], T[:, [1, 2, 0]], T[:, [2, 0, 1]]]); k = np.sort(e[:, :2], 1)
    o = np.lexsort((k[:, 1], k[:, 0])); k, w = k[o], e[o, 2]
    same = (k[1:] == k[:-1]).all(1); return np.stack([w[:-1][same], w[1:][same]], 1)


def closest(q, body, qn=None, bn=None, cell=0.012, reach=6):
    out = np.zeros(len(q), np.int32); a, pa = f(q); b, pb = f(body)
    if qn is not None: c, pc = f(qn); d, pd = f(bn)
    else: pc = pd = None
    L.closest(pa, pc, len(q), pb, pd, len(body), C.c_float(cell), reach, out.ctypes.data_as(C.c_void_p)); return out


def settle(x, T, rest, body, bodyn, gap, ease=1.0, pull=2e-7, push=2e-6, bend=3e-6, cling=0.0, pin=None, home=None, gravity=(0, -9.8, 0), dt=1 / 600, steps=1500, damp=0.985, grip=0.35, seed=1, rough=0.0004, riding=None, race=0.0):
    """x: start; rest: the same points as cut (lengths come from there, times `ease` per point)."""
    n = len(x); E = edges_of(T); B = bends_of(T); one = np.ones(n)
    ease, cling, gap = ease * one, cling * one, gap * one
    r = np.random.default_rng(seed); x = np.array(x + r.normal(0, rough, x.shape), np.float32)
    race = race * one
    def cut(e):
        l, k = np.linalg.norm(rest[e[:, 0]] - rest[e[:, 1]], axis=1), race[e].mean(1)
        return l if riding is None else l * (1 - k) + np.linalg.norm(riding[e[:, 0]] - riding[e[:, 1]], axis=1) * k
    l = cut(E) * (ease[E[:, 0]] + ease[E[:, 1]]) / 2
    bl = cut(B) * (ease[B[:, 0]] + ease[B[:, 1]]) / 2
    o = r.permutation(len(E)); E, l = E[o], l[o]; o = r.permutation(len(B)); B, bl = B[o], bl[o]
    per = lambda k, e: (k * one)[e].mean(1)
    keep = [i(T), i(E), f(l), f(per(pull, E)), f(per(push, E)), i(B), f(bl), f(per(bend, B)), f(body), f(bodyn), f(gap), f(cling), f(pin if pin is not None else 0 * one), f(home if home is not None else x)]
    p = [k[1] for k in keep]
    L.settle(n, x.ctypes.data_as(C.c_void_p), p[0], len(T), len(E), p[1], p[2], p[3], p[4], len(B), p[5], p[6], p[7], p[8], p[9], len(body), p[10], p[11], p[12], p[13],
             V3(*gravity), C.c_float(dt), steps, C.c_float(damp), C.c_float(grip))
    return x.astype(np.float64)


class Dress:
    """Cloth that keeps moving: frames of `dress` (cloth.c), one after another."""
    def __init__(self, x, T, rest, lengths, pull=1e-8, push=4e-7, bend=6e-7, seed=2):
        r = np.random.default_rng(seed); E, B = edges_of(T), bends_of(T); E, B = E[r.permutation(len(E))], B[r.permutation(len(B))]; d = lambda e: np.linalg.norm(lengths[e[:, 0]] - lengths[e[:, 1]], axis=1)
        self.x, self.v = np.array(x, np.float32), np.zeros_like(x, np.float32); self.k = [i(T), i(E), f(d(E)), i(B), f(d(B)), f(rest)]; self.c = pull, push, bend
    def step(self, b0, b1, bn, gap, aim0, aim1, hold, wind, drag=16.0, zip=None, gravity=(0, -9.8, 0), dt=1 / 60, steps=10, damp=0.996, grip=0.25, thick=0.007):
        T, E, l, B, bl, rest = self.k; n = len(self.x); z = i(np.zeros((0, 2)) if zip is None else zip); a = [f(q) for q in (b0, b1, bn, gap * np.ones(n), aim0, aim1, hold, wind)]; p = lambda q: q[1]; q = C.c_float
        L.dress(n, self.x.ctypes.data_as(C.c_void_p), self.v.ctypes.data_as(C.c_void_p), p(T), len(T[0]), len(E[0]), p(E), p(l), q(self.c[0]), q(self.c[1]), len(B[0]), p(B), p(bl), q(self.c[2]), len(z[0]), p(z),
                p(a[0]), p(a[1]), p(a[2]), len(b1), p(a[3]), p(a[4]), p(a[5]), p(a[6]), p(a[7]), q(drag), V3(*gravity), q(dt / steps), steps, q(damp), q(grip), p(rest), q(thick)); return self.x


def subdivide(faces, attrs, creased=False):
    """One Catmull-Clark step over quads; every array in `attrs` (positions, UVs, weights ...) goes through the same step."""
    Q = np.asarray(faces); n = attrs[0].shape[0]
    he = np.concatenate([Q[:, [0, 1]], Q[:, [1, 2]], Q[:, [2, 3]], Q[:, [3, 0]]]); key = np.sort(he, 1)
    E, inv, cnt = np.unique(key, axis=0, return_inverse=True, return_counts=True); inv = inv.reshape(-1); m = len(Q)
    edge = cnt == 1; fid = np.tile(np.arange(m), 4); used = np.zeros(n, bool); used[Q] = True
    eb = np.zeros(n, bool); eb[E[edge]] = True
    out = []
    for A in attrs:
        fp = A[Q].mean(1); mid = A[E].mean(1); s = np.zeros((len(E),) + A.shape[1:]); np.add.at(s, inv, fp[fid])
        ep = np.where(edge[:, None], mid, (mid * 2 + s) / 4) if not creased else mid
        if creased: out.append(np.concatenate([A, ep, fp])); continue
        val = np.bincount(Q.ravel(), minlength=n).astype(float); Fs = np.zeros_like(A, float)
        for k in range(4): np.add.at(Fs, Q[:, k], fp)
        ne = np.bincount(E.ravel(), minlength=n).astype(float); Rs = np.zeros_like(A, float)
        for k in range(2): np.add.at(Rs, E[:, k], mid)
        v = np.maximum(val, 1)[:, None]; vn = (Fs / v + 2 * Rs / np.maximum(ne, 1)[:, None] + (v - 3) * A) / v
        Bs = np.zeros_like(A, float); be = E[edge]
        for k in range(2): np.add.at(Bs, be[:, k], A[be[:, 1 - k]])
        vb = 0.75 * A + 0.125 * Bs
        vn = np.where(eb[:, None], vb, vn); vn = np.where(used[:, None], vn, A); out.append(np.concatenate([vn, ep, fp]))
    e = inv.reshape(4, m).T + n; c = np.arange(m) + n + len(E)
    q = np.concatenate([np.stack([Q[:, k], e[:, k], c, e[:, k - 1]], 1) for k in range(4)])
    return q, out


def tris(Q): return np.concatenate([Q[:, [0, 1, 2]], Q[:, [0, 2, 3]]])


def clip(T, field, attrs):
    """Keeps field > 0, cutting triangles along the line where it is 0."""
    s = field > 0; k = s[T].sum(1); keep = T[k == 3]; n = len(field); new, cache, out = [], {}, []
    def cut(a, b):
        key = (min(a, b), max(a, b))
        if key not in cache: cache[key] = n + len(new); new.append((a, b, field[a] / (field[a] - field[b])))
        return cache[key]
    for t in T[(k == 1) | (k == 2)]:
        i = [q for q in range(3) if s[t[q]]] if s[t].sum() == 1 else [q for q in range(3) if not s[t[q]]]
        a, b, c = t[i[0]], t[(i[0] + 1) % 3], t[(i[0] + 2) % 3]
        if s[a]: out.append((a, cut(a, b), cut(a, c)))
        else: ab, ac = cut(a, b), cut(a, c); out += [(ab, b, c), (ab, c, ac)]
    T = np.concatenate([keep, np.array(out, int).reshape(-1, 3)])
    if new:
        a, b, w = np.array([q[0] for q in new]), np.array([q[1] for q in new]), np.array([q[2] for q in new])[:, None]
        attrs = [np.concatenate([A, A[a] * (1 - w) + A[b] * w]) for A in attrs]
    u, inv = np.unique(T, return_inverse=True); return inv.reshape(T.shape), [A[u] for A in attrs]
