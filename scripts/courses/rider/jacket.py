"""Cuts his jacket: a light shell that goes over the jersey and its full pockets, with long sleeves, a high collar and a zip.

python jacket.py <build dir>   reads kit.npz, writes jacket.npz (as kit.npz, with `zip`: the pairs of points the zip closes)
"""
import copy, sys, time
import numpy as np
from kit import Body, Rider, Garment, ARMS, COLLAR, ramp, grip, smoothed, save
from posing import write_obj
import cloth
from cloth import vnormals

HEM = 1.004, 0.078                  # height of the hem in front (standing), and how much longer the tail is


def field(b):
    p = b.rest; arm = np.where(b.armW > 0.5, b.foreL - 0.002 - b.fore, 1.0); back = ramp(-0.10, 0.11, p[:, 2]); hem = np.where(b.armW > 0.5, 1.0, p[:, 1] - (HEM[0] - HEM[1] * back))
    nb, up = COLLAR; neck = np.where(b.armW > 0.2, 1.0, (nb + up * 0.024 - p) @ up); return np.minimum(np.minimum(arm, hem), neck)


def opened(T, rest, others):
    """The front parted from hem to collar: points on the middle line are doubled for the triangles on his left."""
    mid = (abs(rest[:, 0]) < 1e-5) & (rest[:, 2] < 0.0); ix = np.nonzero(mid)[0]; new = np.full(len(rest), -1); new[ix] = len(rest) + np.arange(len(ix)); left = rest[T].mean(1)[:, 0] < 0
    T = T.copy(); T[left] = np.where(new[T[left]] >= 0, new[T[left]], T[left]); o = np.argsort(rest[ix, 1] - rest[ix, 2] * 0.3); return T, [np.concatenate([a, a[ix]]) for a in [rest] + others], np.stack([ix[o], new[ix[o]]], 1)


def make(d, r=None):
    r = r or Rider(); kit = np.load(d + "/kit.npz"); b = Body(r, 1); s = b.spanned(220); g = s.cut(field(b), 0.0085); jx, jT, jr = kit["jersey.x"], kit["jersey.T"], kit["jersey.rest"]
    o = copy.copy(s); keep = np.r_[0:len(s.x)]; sx, sT = kit["shorts.x"], kit["shorts.T"]; o.x = np.concatenate([s.x[keep], jx, sx]); o.n = np.concatenate([s.n[keep], vnormals(jx, jT), vnormals(sx, sT)]); g.body = o; rim = g.rim(); arm = np.clip(g.W[:, ARMS].sum(1) * 1.6, 0, 1)
    p = g.rest; nb, up = COLLAR; collar = ramp(0.05, 0.02, (nb - p) @ up) * (1 - arm); cuff = grip(rim, 0.016)
    g.settle(rim, race=0.70 + 0.30 * arm, hem=0.006, smooth=3, gap=0.0036 + 0.0035 * collar, ease=1.055 + 0.030 * arm - 0.03 * cuff, push=2.5e-7, bend=5e-7, cling=0.0015, pin=0.25 * cuff + 0.02 * collar, steps=1500, seed=11, grip=0.35, gravity=(0, -5, 0.8))
    T, (rest, x, W, rim), pairs = opened(g.T, g.rest, [g.x, g.W, rim]); e = np.zeros(len(rest), bool); e[pairs.ravel()] = True
    return dict(x=x, rest=rest, T=T, W=W, edge=np.nonzero(rim < 1e-6)[0], rim=rim, zip=pairs)


if __name__ == "__main__":
    t = time.time(); d = sys.argv[1]; g = make(d); save(d + "/jacket.npz", jacket=g); write_obj(d + "/jacket.obj", g["x"], g["T"]); E = cloth.edges_of(g["T"])
    print("jacket", len(g["x"]), "points", len(g["T"]), "faces, edges %.1f mm, zip %d teeth, %.1f s" % (1000 * np.median(np.linalg.norm(g["rest"][E[:, 0]] - g["rest"][E[:, 1]], axis=1)), len(g["zip"]), time.time() - t))
