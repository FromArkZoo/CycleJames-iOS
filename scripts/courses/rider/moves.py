"""How he puts his jacket on: where his back, head, arms and fingers are at every moment.

Everything above the saddle is keyed in the frame of his chest (x right, y up the back, z behind him; the waist is its origin), so the
app can play it on a rider who keeps pedalling. A key for a hand gives the wrist (or the point between finger and thumb), which way
the elbow points, how far the forearm is turned (degrees: 0 palm up as when carrying a tray, 180 palm down) and how the wrist bends.
"""
import numpy as np
from scipy.interpolate import PchipInterpolator, CubicSpline
from posing import Rider, unit, frame, rotx, roty, rotz, two_bone
from export import skeleton, mat
from kit import BONES

PINCH = np.array([0.028, -0.126, -0.042])            # between the tips of thumb and finger, in the right hand
END, DONE = 14.8, 13.3                                # hands back on the bars; from DONE on the jacket is simply worn
ramp = lambda a, b, t: (lambda q: q * q * (3 - 2 * q))(np.clip((t - a) / (b - a), 0, 1))
inv = np.linalg.inv


class Moves:
    def __init__(self, r=None):
        self.r = r or Rider(); self.B, self.m = skeleton(self.r); m = self.m; self.bind = np.stack([self.B[b] for b in BONES]); self.unbind = inv(self.bind)
        self.sh = np.array([m["clavicle"][0] + m["shoulder"][0], m["shoulderMid"], 0.0]); self.cl = np.array(m["clavicle"]); self.neck0 = np.array(m["neckBase"]); self.la, self.lb = m["upperArm"], m["forearm"]
        self.turn = [(inv(self.B["fore" + s]) @ self.B["hand" + s])[:3, :3] for s in "RL"]
        key = lambda *k: PchipInterpolator(*np.array(k, float).T)
        # Lean of the chest and the pelvis from upright, the neck back from the chest, the look down and to the right; degrees.
        self.lean = key((0, 50), (1.0, 46), (2.3, 20), (3.2, 15), (6.0, 14), (7.4, 20), (8.6, 17), (9.6, 15), (10.2, 16), (12.4, 16), (DONE, 24), (END, 34))
        self.tilt = key((0, 24), (1.0, 20), (2.4, 11), (12.4, 11), (DONE, 13), (END, 20))
        self.nape = key((0, 12), (2.4, -4), (10.2, -7), (12.4, -7), (DONE, -2), (END, 6))
        self.down = key((0, 8), (1.2, 12), (2.6, 34), (3.6, 30), (4.6, 30), (6.2, 16), (7.2, 12), (8.6, 10), (9.6, 34), (10.4, 42), (11.4, 36), (12.2, 14), (END, 8))
        self.yaw = key((0, 0), (1.3, 16), (2.6, 8), (3.6, 8), (4.8, 18), (6.4, 4), (7.4, -26), (8.3, -24), (9.4, -4), (10.4, 0), (END, 0))
        # How much of each is played, against riding on as before.
        self.own = [lambda t: ramp(0.0, 0.8, t) * (1 - ramp(DONE, 14.5, t)), lambda t: ramp(1.1, 1.9, t) * (1 - ramp(DONE, 14.4, t)), lambda t: ramp(0.2, 2.3, t) * (1 - ramp(DONE - .1, END, t))]
        # How far each sleeve still has to go up its arm, metres.
        self.slide = [key((0, .80), (4.55, .80), (5.1, .50), (5.6, .22), (6.15, 0), (6.6, 0), (7.4, .06), (8.3, .06), (9.0, 0), (END, 0)), key((0, .80), (7.60, .80), (8.1, .50), (8.6, .20), (9.1, 0), (END, 0))]
        self.zip = key((0, 0), (10.35, 0), (10.6, .05), (11.4, .55), (12.0, 1), (END, 1))
        self.hands = None

    # MARK: bones
    def arm(self, s, wrist, pole, roll, flex=0.0, dev=0.0, grip=1.0):
        """Bones of the right (0) or left (1) arm in the chest's frame, as RiderRig.arm lays them out."""
        x, q = 1 - 2 * s, "RL"[s]; a = self.sh * [x, 1, 1]; e, w = two_bone(a, np.asarray(wrist, float), self.la, self.lb, unit(np.asarray(pole, float))); pole = unit(np.asarray(pole, float)); F = frame(e - w, pole)
        H = F @ roty(x * np.radians(roll)) @ rotx(np.radians(flex)) @ rotz(x * np.radians(dev)); T = F.T @ H @ self.turn[s].T; tw = 2 * np.arctan2(T[0, 2] - T[2, 0], 1 + np.trace(T)); tw = 2 * np.arctan2((T[0, 2] - T[2, 0]) / 1.0, max(1 + np.trace(T), 1e-6)) if False else self.yturn(T)
        out = {"clav" + q: mat(np.eye(3), self.cl * [x, 1, 1]), "upper" + q: mat(frame(a - e, pole), a), "fore" + q: mat(F, e), "twist" + q: mat(F @ roty(0.6 * tw), e), "hand" + q: mat(H, w)}
        for f in range(1, 6):
            p = "hand" + q
            for j in (1, 2, 3): b = f"f{f}{j}{q}"; out[b] = out[p] @ self.curl(self.B[p], self.B[b], grip); p = b
        return out
    @staticmethod
    def yturn(R):
        w = np.sqrt(max(1 + np.trace(R), 0)) / 2
        y = (R[0, 2] - R[2, 0]) / (4 * w) if w > 1e-3 else np.sqrt(max(1 + R[1, 1] - R[0, 0] - R[2, 2], 0)) / 2
        a = 2 * np.arctan2(y, w); return (a + np.pi) % (2 * np.pi) - np.pi
    @staticmethod
    def curl(parent, child, g):
        M = inv(parent) @ child; R = M[:3, :3]; c = np.clip((np.trace(R) - 1) / 2, -1, 1); a = np.arccos(c)
        if a < 1e-4: return M
        k = np.array([R[2, 1] - R[1, 2], R[0, 2] - R[2, 0], R[1, 0] - R[0, 1]]) / (2 * np.sin(a)); K = np.array([[0, -k[2], k[1]], [k[2], 0, -k[0]], [-k[1], k[0], 0]]); t = a * g
        return mat(np.eye(3) + np.sin(t) * K + (1 - np.cos(t)) * K @ K, M[:3, 3])

    def trunk(self, t):
        """Chest in the rig, and pelvis, neck and head in the chest's frame."""
        m = self.m; hip = np.array([0, m["hip"][1], 0.0965 - m["hip"][0]]); P = mat(rotx(-np.radians(self.tilt(t))), hip); C = mat(rotx(-np.radians(self.lean(t))), (P @ np.r_[m["waist"], 1])[:3])
        n = np.radians(self.nape(t)); at = self.neck0 + np.array([0, np.cos(n), np.sin(n)]) * m["neckLength"]; g = roty(-np.radians(self.yaw(t))) @ rotx(-np.radians(self.down(t))); c = inv(C)
        return C, {"chest": np.eye(4), "pelvis": c @ P, "neck": mat(frame(self.neck0 - at, np.array([0, 0, 1.0])), self.neck0), "head": mat(c[:3, :3] @ g, at)}

    def set_hands(self, *keys):
        """keys: per hand a list of (time, "wrist" | "pinch", place, elbow, turn, bend, sideways, grip)."""
        self.hands = []
        for s, K in enumerate(keys):
            rows = []; x = 1 - 2 * s
            for t, kind, p, pole, roll, flex, dev, grip in K:
                p = np.array(p, float); w = p.copy()
                if kind == "pinch":
                    for _ in range(25): h = self.arm(s, w, pole, roll, flex, dev, grip)["hand" + "RL"[s]]; w = w + 0.7 * (p - (h @ np.r_[PINCH * [x, 1, 1], 1])[:3])
                rows.append(np.r_[t, w, unit(np.array(pole, float)), roll, flex, dev, grip])
            rows = np.array(rows); self.hands.append(PchipInterpolator(rows[:, 0], rows[:, 1:]))

    def at(self, t):
        C, b = self.trunk(t)
        for s in (0, 1): h = self.hands[s](np.clip(t, *self.hands[s].x[[0, -1]])); b.update(self.arm(s, h[:3], h[3:6], *h[6:]))
        return C, b
    def skin(self, t):
        """Matrices that take a point from the pose it was modelled in to `t`, in the rig (legs stay)."""
        C, b = self.at(t); return np.stack([C @ b[n] @ self.unbind[i] if n in b else np.eye(4) for i, n in enumerate(BONES)])


def pose(x, W, M):
    A = np.tensordot(W, M[:, :3], (1, 0)); return np.einsum("nij,nj->ni", A[:, :, :3], x) + A[:, :, 3]


def choreography(mv, front, shoulder, collar, pocket):
    """front(k): the zip's line on him, 0 hem to 1 collar; shoulder: where the left hand holds the jacket by his right shoulder; collar: its other side; pocket: his middle pocket's mouth (all in the chest's frame)."""
    f = lambda k: np.array(front(k)); up = np.array([0, 1.0, 0]); ahead = np.array([0, 0, -1.0]); P, Q = "pinch", "wrist"
    R = [(0.0, Q, (.33, .06, -.20), (.8, -.3, .5), 100, 0, 0, .9),
         (0.8, Q, (.35, .00, .03), (.7, -.35, .7), 80, 0, 0, .5),
         (1.35, P, pocket + [.02, .035, .035], (.70, -.30, .75), 48, -8, 0, .55),
         (1.65, P, pocket + [.0, -.012, .012], (.70, -.30, .75), 48, -8, 0, 1.0),
         (1.95, P, pocket + [.05, .10, .065], (.75, -.15, .7), 50, 0, 0, 1.15),
         (2.4, Q, (.39, .06, .03), (.75, -.35, .65), 70, 0, 0, 1.15),
         (2.8, Q, (.30, .10, -.27), (.8, -.4, .4), 105, 0, 0, 1.15),
         (3.2, P, (.05, .20, -.37), (.8, -.5, .3), 120, 0, 0, 1.15),
         (3.6, P, (.13, .30, -.40), (.8, -.5, .3), 125, 0, 0, 1.2),
         (4.0, P, (.20, .37, -.42), (.8, -.5, .3), 125, 0, 0, 1.2),
         (4.4, Q, (.27, .18, -.24), (.8, -.4, .5), 110, 0, 0, .9),
         (4.7, Q, (.22, .22, -.28), (.8, -.4, .5), 100, 0, 0, .75),
         (5.1, Q, (.30, .24, -.42), (.75, -.6, .3), 95, 0, 0, .65),
         (5.7, Q, (.36, .22, -.46), (.75, -.6, .3), 95, 0, 0, .7),
         (6.2, Q, (.33, .16, -.40), (.8, -.5, .4), 100, 0, 0, .9),
         (6.9, P, f(.70) + [.07, .02, -.035], (.85, -.4, .3), 120, 0, 0, 1.2),
         (8.3, P, f(.66) + [.09, .02, -.045], (.85, -.4, .3), 120, 0, 0, 1.2),
         (9.1, P, f(.45) + [.08, .0, -.05], (.85, -.4, .3), 120, 0, 0, 1.2),
         (9.8, P, f(.10) + [.05, .0, -.045], (.85, -.2, .4), 125, 0, 0, 1.15)]
    for t in (10.3, 10.6, 11.0, 11.4, 11.7, 12.0, 12.2): z = float(mv.zip(t)); R.append((t, P, f(z) + [.004, 0, -.016], (.85 - .45 * z, -.2 - .5 * z, .35 - .9 * z), 125 - 35 * z, 0, 0, 1.2))
    R += [(12.5, P, f(1.0) + [.03, -.04, -.06], (.45, -.7, -.4), 95, 0, 0, 1.0), (DONE, Q, (.26, .23, -.41), (.7, -.62, .38), 106, 0, 0, .95), (END, Q, (.25, .26, -.44), (.64, -.64, .43), 102, 0, 0, 1.0)]
    L = [(0.0, Q, (-.25, .28, -.44), (-.64, -.64, .43), 102, 0, 0, 1.0),
         (1.6, Q, (-.27, .22, -.42), (-.7, -.6, .35), 102, 0, 0, .9),
         (2.3, Q, (-.25, .06, -.30), (-.8, -.45, .4), 100, 0, 0, .8),
         (3.0, P, (-.03, .20, -.36), (-.8, -.5, .3), 115, 0, 0, .9),
         (3.25, P, (-.02, .21, -.38), (-.8, -.5, .3), 120, 0, 0, 1.2),
         (3.6, P, (-.02, .32, -.38), (-.8, -.5, .3), 125, 0, 0, 1.2),
         (4.0, P, (.00, .38, -.36), (-.8, -.5, .3), 125, 0, 0, 1.2),
         (4.5, P, (.10, .36, -.34), (-.8, -.5, .3), 125, 0, 0, 1.2),
         (5.0, P, (.17, .35, -.27), (-.8, -.45, .2), 128, 0, 0, 1.2),
         (5.6, P, (.15, .41, -.15), (-.8, -.3, .1), 130, 0, 0, 1.2),
         (6.15, P, shoulder + [-.004, .008, -.012], (-.8, -.25, -.1), 132, 0, 0, 1.2),
         (6.35, P, shoulder + [-.02, .04, -.03], (-.8, -.25, -.1), 130, 0, 0, .9),
         (6.8, Q, (-.27, .08, -.24), (-.8, -.4, .4), 110, 0, 0, .7),
         (7.25, Q, (-.35, .00, .06), (-.8, -.1, .6), 100, 0, 0, .55),
         (7.65, Q, (-.27, .02, .16), (-.75, .0, .7), 110, 0, 0, .5),
         (8.1, Q, (-.43, -.02, .10), (-.7, .2, .7), 110, 0, 0, .5),
         (8.55, Q, (-.52, .05, -.10), (-.5, -.3, .8), 105, 0, 0, .55),
         (9.0, Q, (-.40, .10, -.33), (-.75, -.5, .4), 105, 0, 0, .7),
         (9.7, P, f(.10) + [-.06, .0, -.045], (-.85, -.2, .4), 120, 0, 0, 1.1),
         (10.3, P, f(.0) + [-.02, -.005, -.022], (-.85, -.15, .4), 125, 0, 0, 1.2),
         (12.2, P, f(.0) + [-.02, -.005, -.022], (-.85, -.15, .4), 125, 0, 0, 1.2),
         (12.5, P, f(.0) + [-.05, .01, -.04], (-.85, -.2, .4), 120, 0, 0, 1.0), (DONE, Q, (-.26, .23, -.41), (-.7, -.62, .38), 106, 0, 0, .95), (END, Q, (-.25, .26, -.44), (-.64, -.64, .43), 102, 0, 0, 1.0)]
    mv.set_hands(R, L); return mv
