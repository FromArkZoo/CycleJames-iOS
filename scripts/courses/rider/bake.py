"""ctypes face of bake.c, and a canvas that paints a garment's flat from places on the standing body."""
import ctypes as C, os, subprocess
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__)); OUT = os.path.join(HERE, "../debug/rider/build"); P = os.path.join(OUT, "bake.dylib")
if not os.path.exists(P) or os.path.getmtime(P) < os.path.getmtime(os.path.join(HERE, "bake.c")):
    subprocess.run(["clang", "-O3", "-ffast-math", "-shared", "-Wno-misleading-indentation", "-o", P, os.path.join(HERE, "bake.c")], check=True)
L = C.CDLL(P); vp = C.c_void_p
def fp(a): a = np.ascontiguousarray(a, np.float32); return a, a.ctypes.data_as(vp)
def ip(a): a = np.ascontiguousarray(a, np.int32); return a, a.ctypes.data_as(vp)


def raster(uv, S):
    a, p = fp(uv); tri = np.zeros(S * S, np.int32); b = np.zeros((S * S, 2), np.float32)
    L.raster(p, len(a), S, tri.ctypes.data_as(vp), b.ctypes.data_as(vp)); return tri, b


def sky(v, T, p, n, rays=96, lift=0.0015, far=0.35):
    a, pa = fp(v); t, pt = ip(T); q, pq = fp(p); m, pm = fp(n); out = np.zeros(len(q), np.float32)
    L.sky(pa, len(a), pt, len(t), pq, pm, len(q), rays, C.c_float(lift), C.c_float(far), out.ctypes.data_as(vp)); return out


def step(a, b, x): t = np.clip((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t)
def noise(p, seed=0):
    """Smooth 3-D value noise, -1 to 1."""
    r = np.random.default_rng(seed).permutation(256); q = np.floor(p).astype(int); f = p - q; f = f * f * (3 - 2 * f); out = 0
    h = lambda i, j, k: r[(r[(r[i & 255] + j) & 255] + k) & 255] / 127.5 - 1
    for i in (0, 1):
        for j in (0, 1):
            for k in (0, 1): out = out + h(q[:, 0] + i, q[:, 1] + j, q[:, 2] + k) * np.where(i, f[:, 0], 1 - f[:, 0]) * np.where(j, f[:, 1], 1 - f[:, 1]) * np.where(k, f[:, 2], 1 - f[:, 2])
    return out
def fbm(p, n=4, seed=0): return sum(noise(p * 2 ** i, seed + i) * 0.5 ** i for i in range(n)) / 1.9


class Canvas:
    """One square of texels over several meshes. `at[name]`: index of its texels; `on(name, per-vertex array)`: that array at them."""
    def __init__(self, S, side, parts):
        self.S, self.side = S, side; uv = np.concatenate([p["uv"] for p in parts.values()]); self.tri, self.b = raster(uv, S); self.parts = parts; self.at, self.first, o = {}, {}, 0
        for k, p in parts.items(): n = len(p["uv"]); self.at[k] = np.nonzero((self.tri >= o) & (self.tri < o + n))[0]; self.first[k] = o; o += n
        self.rgb = np.full((S * S, 3), 0.5, np.float32); self.h = np.zeros(S * S, np.float32); self.rough = np.full(S * S, 0.6, np.float32); self.ao = np.ones(S * S, np.float32)
        self.px = side / S                                                     # metres a texel
    def on(self, k, a):
        i = self.at[k]; t = self.parts[k]["T"][self.tri[i] - self.first[k]]; b = self.b[i]; a = np.asarray(a, np.float32); s = (slice(None),) + (None,) * (a.ndim - 1)
        return a[t[:, 0]] * (1 - b[:, 0] - b[:, 1])[s] + a[t[:, 1]] * b[:, 0][s] + a[t[:, 2]] * b[:, 1][s]
    def flat(self, k):
        """Metres along the cloth, right and up."""
        i = self.at[k]; return np.stack([i % self.S, -(i // self.S)], 1) * self.px
    def fill(self, reach=24):
        """Runs each piece's edge out over the gaps, so that no smaller copy of the picture mixes the background in."""
        from scipy.ndimage import distance_transform_edt
        S = self.S; hole = (self.tri < 0).reshape(S, S); d, (y, x) = distance_transform_edt(hole, return_indices=True); src = (y * S + x).ravel()
        for a in (self.rgb, self.h, self.rough, self.ao): a[:] = a[src]
        self.mean = None
    def normal(self, strength=1.0, islands=None):
        S = self.S; h = self.h.reshape(S, S); cov = (self.tri >= 0).reshape(S, S)
        gx = np.zeros((S, S), np.float32); gy = np.zeros((S, S), np.float32)
        gx[:, 1:-1] = (h[:, 2:] - h[:, :-2]) / 2; gy[1:-1] = (h[:-2] - h[2:]) / 2       # up the picture
        n = np.stack([-gx * strength / self.px, -gy * strength / self.px, np.ones((S, S), np.float32)], 2); n /= np.linalg.norm(n, axis=2, keepdims=True); return n


def srgb(x): x = np.clip(x, 0, 1); return np.where(x <= 0.0031308, x * 12.92, 1.055 * x ** (1 / 2.4) - 0.055)
def linear(x): x = np.asarray(x, np.float32); return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)
def hexc(s): return np.array([int(s[i:i + 2], 16) / 255 for i in (0, 2, 4)], np.float32)


def save(path, a, q=90):
    """a: 0-1, S x S (x 3)."""
    from PIL import Image
    im = Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8)); im.save(path, **({"quality": q, "subsampling": 0} if path.endswith("jpg") else {}))
