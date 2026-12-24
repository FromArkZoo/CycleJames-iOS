"""A bent tapering tube: stems, limbs, twigs."""
import numpy as np


def tube(P, R, sides=7):
    p, n, uv, f = [], [], [], []
    d = np.gradient(P, axis=0); d /= np.linalg.norm(d, axis=1)[:, None]
    along = np.r_[0, np.cumsum(np.linalg.norm(np.diff(P, axis=0), axis=1))]
    ref = np.array([0., 1, 0]) if abs(d[0][1]) < .8 else np.array([1., 0, 0])
    for k in range(len(P)):
        a = np.cross(d[k], ref); a /= np.linalg.norm(a); b = np.cross(d[k], a)
        for q in range(sides + 1):
            t = q / sides * 2 * np.pi; v = a * np.cos(t) + b * np.sin(t)
            p.append(P[k] + v * R[k]); n.append(v); uv.append((q / sides * max(round(R[0] * 6.28 / .8), 1), along[k] / .8))
    for k in range(len(P) - 1):
        for q in range(sides):
            a = k * (sides + 1) + q; f += [(a, a + 1, a + sides + 1), (a + 1, a + sides + 2, a + sides + 1)]
    return np.array(p), np.array(n), np.array(uv), np.array(f)
