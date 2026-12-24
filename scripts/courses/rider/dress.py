"""Puts the jacket on him. The cloth is worn to begin with and comes off him as his movements run backwards; played forwards, he puts it on.

python dress.py <build dir> [from [to]]   reads jacket.npz, kit.npz, skin.npz; writes dress.npz (points per frame, in the rig)
"""
import sys, time
import numpy as np
from kit import ramp, ARMS, BONES
from moves import Moves, choreography, pose, mat, inv, PINCH, DONE
from posing import unit, frame
import cloth

FPS, TAKE, HELD, OPEN = 60, 3.25, 4.45, 4.35       # the roll opens from TAKE; his right hand lets go of the collar at HELD


def ready(d):
    """His movements, fitted to the jacket as it lies on him."""
    mv = Moves(); j = {k[7:]: v for k, v in np.load(d + "/jacket.npz").items()}; kit = np.load(d + "/kit.npz")
    mv.set_hands([(0, "wrist", (.3, .1, -.3), (.8, -.4, .4), 100, 0, 0, 1), (20, "wrist", (.3, .1, -.3), (.8, -.4, .4), 100, 0, 0, 1)], [(0, "wrist", (-.3, .1, -.3), (-.8, -.4, .4), 100, 0, 0, 1), (20, "wrist", (-.3, .1, -.3), (-.8, -.4, .4), 100, 0, 0, 1)])
    def chest(x, W, t): C, _ = mv.trunk(t); C = inv(C); return pose(x, W, mv.skin(t)) @ C[:3, :3].T + C[:3, 3]
    q = chest(j["x"], j["W"], 11.4); z = j["zip"][:, 0]; line = q[z]; s = np.linspace(0, 1, len(z)); rest = j["rest"]
    front = lambda k: [np.interp(k, s, line[:, a]) for a in range(3)]; near = lambda p, r: np.linalg.norm(rest - rest[np.linalg.norm(rest - p, axis=1).argmin()], axis=1) < r
    j["left"] = near(np.array([.105, 1.487, -.01]), 0.034); j["right"] = near(np.array([-.105, 1.487, -.01]), 0.034); jr = kit["jersey.rest"]; m = (abs(jr[:, 0]) < .03) & (abs(jr[:, 1] - 1.146) < .006) & (jr[:, 2] > .05)
    pocket = chest(kit["jersey.x"][m], kit["jersey.W"][m], 1.6).mean(0)
    choreography(mv, front, q[j["left"]].mean(0), q[j["right"]].mean(0), pocket); return mv, j, kit


class Arm:
    """The line a sleeve runs down: shoulder, elbow, wrist, fingertips and on into the air; and which way is out all along it."""
    def __init__(self, C, b, s):
        q = "RL"[s]; g = lambda n: C @ b[n]; H = g("hand" + q); self.P = [g("upper" + q)[:3, 3], g("fore" + q)[:3, 3], H[:3, 3]]; self.P.append(self.P[2] - H[:3, 1] * 0.165); z = g("fore" + q)[:3, 2]; self.u = np.r_[0, np.cumsum([np.linalg.norm(self.P[k + 1] - self.P[k]) for k in range(3)])]
        self.F = [g("upper" + q)[:3, :3], g("fore" + q)[:3, :3], frame(self.P[2] - self.P[3], z)]
    def at(self, u):
        P, U = self.P, self.u; d = [(P[k + 1] - P[k]) / (U[k + 1] - U[k]) for k in range(3)]; k = np.clip(np.searchsorted(U, u, side="right") - 1, 0, 2); D = np.stack(d); c = np.stack(P[:3])[k] + (u - U[k])[:, None] * D[k]
        w1, w2 = ramp(U[1] - .05, U[1] + .05, u), ramp(U[2] - .03, U[2] + .03, u); w = np.stack([(1 - w1), w1 * (1 - w2), w2], 1); R = np.einsum("nk,kij->nij", w, np.stack(self.F)); y = R[:, :, 1]; y = y / np.linalg.norm(y, axis=1, keepdims=True); z = R[:, :, 2]; z = z - (z * y).sum(1, keepdims=True) * y; z /= np.linalg.norm(z, axis=1, keepdims=True)
        # Round the elbow, not into its corner.
        for j, r in ((1, .05), (2, .03)): m = abs(u - U[j]) < r; h = (r - abs(u[m] - U[j])) ** 2 / (4 * r); c[m] += h[:, None] * (d[j] - d[j - 1])
        return c, np.stack([np.cross(y, z), y, z], 2)
    def along(self, x):
        best, out = np.full(len(x), 9.0), np.zeros(len(x))
        for k in range(3): a, b = self.P[k], self.P[k + 1]; l = self.u[k + 1] - self.u[k]; d = (b - a) / l; t = (x - a) @ d; tc = np.clip(t, -0.2 if k == 0 else 0, l); e = np.linalg.norm(x - a - tc[:, None] * d, axis=1); m = e < best; best[m], out[m] = e[m], self.u[k] + tc[m]
        return out


def rolled(rest, W):
    """The jacket rolled up as it sits in his pocket: 17 cm long, 7 cm thick, along x."""
    x, y, z = rest.T; half = 0.082; q = np.abs(((x + half) / (4 * half) % 1) * 4 * half - 2 * half) - half; s = 1.62 - y; th = 0.0062; r = np.sqrt(0.009 ** 2 + np.clip(s, 0, 1) * th / np.pi) + 0.0014 * (z > 0) + 0.0009 * np.sin(x * 90 + y * 40); a = 2 * np.pi * r / th
    return np.stack([q * 1.04, r * np.cos(a), r * np.sin(a)], 1)


def touching(mv, kit, skin):
    """What the cloth can touch: jersey, bare skin and mitts, shorts, neck; as points with a side, at any moment. And which of them are arm."""
    k = kit; P, N, V = [], [], []
    def put(x, nn, w, m): P.append(x[m]); N.append(nn[m]); V.append(w[m])
    for g, step in (("jersey", 2), ("shorts", 3), ("mitts", 1)): x = k[g + ".x"]; nn = cloth.vnormals(x, k[g + ".T"]); m = np.zeros(len(x), bool); m[::step] = True; m &= x[:, 1] > 0.80 if g == "shorts" else True; put(x, nn, k[g + ".W"], m)
    for g in ("limbs", "head"): x, w = skin[g + ".x"], skin[g + ".W"]; m = (w[:, ARMS + list(range(20, 50))].sum(1) > .5) if g == "limbs" else np.arange(len(x)) % 2 == 0; put(x, skin[g + ".n"], w, m)
    P, N, V = np.concatenate(P), np.concatenate(N), np.concatenate(V)
    def body(t): M = mv.skin(t); A = np.tensordot(V, M[:, :3], (1, 0)); q = np.einsum("nij,nj->ni", A[:, :, :3], N); return np.einsum("nij,nj->ni", A[:, :, :3], P) + A[:, :, 3], q / np.linalg.norm(q, axis=1, keepdims=True)
    return body, V[:, ARMS].sum(1) > .5


def run(d, start=DONE, stop=1.55, log=True):
    mv, j, kit = ready(d); skin = np.load(d + "/skin.npz"); T, rest, W, zp = j["T"], j["rest"], j["W"], j["zip"]; n = len(rest); t0 = time.time()
    body, _ = touching(mv, kit, skin)
    worn = pose(j["x"], W, mv.skin(DONE)); C, b = mv.at(DONE); arms = W[:, ARMS].sum(1); side = np.where(rest[:, 0] >= 0, 0, 1); sleeve = ramp(.35, .8, arms); ring = np.zeros(n); U = np.zeros(n); off = np.zeros((n, 3))
    J = mv.r.J; qr = rest * np.where(rest[:, :1] >= 0, 1, -1) ** np.array([1, 0, 0]); A0 = [J[q + ".R"] for q in ("upperarm01", "lowerarm01", "wrist")]        # by the standing shape, where the arms are straight
    for k0 in (0, 1): d0 = unit(A0[k0 + 1] - A0[k0]); l0 = np.linalg.norm(A0[k0 + 1] - A0[k0]); t0_ = (qr - A0[k0]) @ d0; U = np.where((t0_ > 0) | (k0 == 0), t0_ * ([mv.la, mv.lb][k0] / l0) + k0 * mv.la, U)
    for s in (0, 1): A = Arm(C, b, s); m = side == s; c, R = A.at(U[m]); off[m] = np.einsum("nji,nj->ni", R, worn[m] - c)
    ring = np.exp(-(U / .035) ** 2) * sleeve; roll = rolled(rest, W); c = cloth.Dress(worn, T, rest, worn); rng = np.random.default_rng(4); ph = rng.uniform(0, 6.28, (3, 4))
    ts = np.arange(DONE, stop - 1e-6, -1 / FPS); out = np.zeros((len(ts), n, 3), np.float32); out[0] = worn; b1, bn = body(ts[0])
    held = {}
    def targets(t):
        """Where each point is drawn to, and how firmly."""
        C, b = mv.at(t); aim, hold = np.zeros((n, 3)), np.zeros(n)
        for s in (0, 1):
            sl = float(mv.slide[s](t)); A = Arm(C, b, s); m = (side == s) & (sleeve > 0); u = U[m] + sl; p, R = A.at(u); aim[m] = p + np.einsum("nij,nj->ni", R, off[m]); hold[m] = sleeve[m] * (0.010 + 0.060 * ring[m] + 0.110 * ramp(0, .04, u) * (1 - ramp(mv.la + mv.lb - .03, mv.la + mv.lb + .03, u))) * (1 - ramp(A.u[3] - .02, A.u[3] + .05, u))      # (firmly where the arm is in it: a quick bend of the elbow would leave it behind)
        z = float(mv.zip(t)) * (len(zp) - 1)
        if 10.2 < t: i = np.nonzero(abs(np.arange(len(zp)) - z) < 2.5)[0]; ix = zp[i].ravel(); aim[ix] = pose(j["x"][ix], W[ix], mv.skin(t)); hold[ix] = 0.10
        for name, s, a, e in (("left", 1, TAKE, 6.25), ("right", 0, TAKE, HELD)):
            if a <= t <= e: H = C @ b["hand" + "RL"[s]]; p = (H @ np.r_[PINCH * [1 - 2 * s, 1, 1], 1])[:3]; m = j[name]; q = worn[m] - worn[m].mean(0); aim[m] = p + 0.8 * q; hold[m] = 0.25 * ramp(e, e - .35, t)
        if t < OPEN:
            H = C @ b["handR"]; g = ramp(OPEN, TAKE, t); at = H @ mat(np.eye(3), [-.004, -.088, -.058]); q = roll @ at[:3, :3].T + at[:3, 3]; aim = q * 1.0 if g > 0 else aim; hold = np.maximum(hold * (1 - g), 1 - np.exp(-0.5 * 400 ** g / 600)) if g > 0 else hold
        return aim, hold
    a1, h1 = targets(ts[0])
    for i, t in enumerate(ts[1:], 1):
        b0 = b1; b1, bn = body(t); a0, h0 = a1, h1; a1, h1 = targets(t); a0 = np.where((h0 > 0)[:, None], a0, a1)
        C, _ = mv.trunk(t); q = (c.x - C[:3, 3]) @ C[:3, :3]; shelter = 1 - .65 * ramp(.02, .10, q[:, 2]) * ramp(.30, .18, abs(q[:, 0])) * ramp(.50, .38, q[:, 1])
        gust = np.stack([sum(np.sin(c.x @ kk * 2 + t * om + ph[a, m]) for m, (kk, om) in enumerate((((3, 5, 2), 7.0), ((-5, 3, 4), 11.0), ((8, -6, 5), 17.0), ((4, 9, -7), 23.0)))) for a in range(3)], 1) * .33
        wind = np.array([0, 0, 3.4]) + gust * [.7, .7, 1.0]; wind = wind * shelter[:, None]; ng = int(round(float(mv.zip(t)) * len(zp))); g = ramp(OPEN, TAKE, t)
        c.c = (1e-8 + 3e-5 * g, 4e-7 + 3e-5 * g, 6e-7 + 3e-5 * g)
        out[i] = c.step(b0, b1, bn, 0.0050, a0, a1, h1, wind * (1 - g), zip=zp[:ng] if t > 10.2 else None, thick=0.0095 if t > 4.1 else 0.0, damp=0.996 - .05 * g)
        if log and i % 120 == 0: E = c.k[1][0]; l = np.linalg.norm(c.x[E[:, 0]] - c.x[E[:, 1]], axis=1) / c.k[2][0]; print("t %.2f  %.0f s  stretched %.2f, fastest %.1f m/s" % (t, time.time() - t0, np.percentile(l, 99), np.linalg.norm(c.v, axis=1).max()), flush=True)
    return mv, ts, out


if __name__ == "__main__":
    d = sys.argv[1]; mv, ts, x = run(d); assert np.isfinite(x).all(); np.savez(d + "/dress.npz", t=ts, x=x)
