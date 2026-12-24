"""Puts the body in the riding position: seated, hands on the hoods, both feet half way through a pedal stroke.

That pose is the one the app's skeleton is bound in, so the pedalling legs never bend it far from its modelled shape.
Rig space, metres (human.py). `BIKE` numbers are RiderBike.swift's `BikeGeometry`.
"""
import numpy as np
from human import Human, BODY

ZBB, BB_H = 0.0965, 0.263
def bike(f, u, x=0.0): return np.array([x, u, ZBB - f])
BB = bike(0, BB_H)
PEDAL_X = 0.105


def unit(v): return v / max(np.linalg.norm(v), 1e-12)
def rotx(a): c, s = np.cos(a), np.sin(a); return np.array([[1, 0, 0], [0, c, -s], [0, s, c]])
def roty(a): c, s = np.cos(a), np.sin(a); return np.array([[c, 0, s], [0, 1, 0], [-s, 0, c]])
def rotz(a): c, s = np.cos(a), np.sin(a); return np.array([[c, -s, 0], [s, c, 0], [0, 0, 1]])
def frame(y, zhint):
    """RiderRig.frame: y kept, z as near zhint as it can be; columns x, y, z."""
    y = unit(y); z = unit(zhint - zhint @ y * y); return np.stack([np.cross(y, z), y, z], 1)
def axis_angle(a, t):
    a = unit(a); K = np.array([[0, -a[2], a[1]], [a[2], 0, -a[0]], [-a[1], a[0], 0]])
    return np.eye(3) + np.sin(t) * K + (1 - np.cos(t)) * K @ K
def partial(R, k):
    """R turned only k of the way."""
    t = np.arccos(np.clip((np.trace(R) - 1) / 2, -1, 1))
    if t < 1e-6: return np.eye(3)
    a = np.array([R[2, 1] - R[1, 2], R[0, 2] - R[2, 0], R[1, 0] - R[0, 1]]) / (2 * np.sin(t))
    return axis_angle(a, t * k)
def two_bone(root, target, a, b, pole):
    d = target - root; n = np.linalg.norm(d); u = d / n; D = np.clip(n, abs(a - b) + 1e-3, (a + b) * 0.9995)
    c = np.clip((a * a + D * D - b * b) / (2 * a * D), -1, 1); s = np.sqrt(1 - c * c); v = unit(pole - pole @ u * u)
    return root + u * a * c + v * a * s, root + u * D


class Quat:
    @staticmethod
    def of(R):
        m = R; t = np.trace(m)
        if t > 0: s = 2 * np.sqrt(t + 1); q = [s / 4, (m[2, 1] - m[1, 2]) / s, (m[0, 2] - m[2, 0]) / s, (m[1, 0] - m[0, 1]) / s]
        else:
            i = int(np.argmax(np.diag(m))); j, k = (i + 1) % 3, (i + 2) % 3
            s = 2 * np.sqrt(1 + m[i, i] - m[j, j] - m[k, k]); q = [0] * 4
            q[0] = (m[k, j] - m[j, k]) / s; q[1 + i] = s / 4; q[1 + j] = (m[j, i] + m[i, j]) / s; q[1 + k] = (m[k, i] + m[i, k]) / s
        return np.array(q)


def dqs(v, W, mats):
    """Dual-quaternion skinning: keeps a joint's volume where blended matrices would pinch it."""
    Q = np.stack([Quat.of(M[:3, :3]) for M in mats])
    T = np.stack([M[:3, 3] for M in mats])
    root = Q[0]; Q = np.where((Q @ root)[:, None] < 0, -Q, Q)
    w, x, y, z = Q.T; tx, ty, tz = T.T
    D = 0.5 * np.stack([-tx * x - ty * y - tz * z, tx * w + ty * z - tz * y, -tx * z + ty * w + tz * x, tx * y - ty * x + tz * w], 1)
    q, d = W @ Q, W @ D
    n = np.linalg.norm(q, axis=1, keepdims=True); q, d = q / n, d / n
    w, u = q[:, :1], q[:, 1:]; dw, du = d[:, :1], d[:, 1:]
    t = 2 * (w * du - dw * u + np.cross(u, du))
    return v + 2 * np.cross(u, np.cross(u, v) + w * v) + t


class Rider:
    # Lean of the back, degrees forward of upright, from the pelvis to the head.
    SPINE = {"root": 25, "spine05": 29, "spine04": 33, "spine03": 38, "spine02": 43, "spine01": 52, "neck01": 40, "neck02": 26, "neck03": 13, "head": 7}
    SCALE = 0.98
    HIP = bike(-0.206, 1.012)           # midway between the hip joints
    FOOT_PITCH = np.radians(14)

    def __init__(self, human=None, spine=None, hip=None):
        h = self.h = human or Human()
        self.rest = h.v * self.SCALE
        J = {b: h.head(b) * self.SCALE for b in h.rig}
        tails = {b: h.tail(b) * self.SCALE for b in h.rig}
        # MakeHuman turns the arm half way down the deltoid and sets the hips wide: the real joints.
        for s, x in ((".R", 1), (".L", -1)):
            J["upperarm01" + s] = np.array([x * 0.176, 1.452, -0.014]); J["shoulder01" + s] = J["upperarm01" + s]
            J["upperleg01" + s] = np.array([x * 0.095, 0.963, 0.000])
        self.J, self.tails = J, tails
        self.spine = dict(self.SPINE, **(spine or {}))
        self.hip = self.HIP if hip is None else hip
        self.order = []
        def walk(b):
            self.order.append(b)
            for c in h.rig:
                if h.parents[c] == b: walk(c)
        walk("root")
        self.solve()

    def solve(self):
        J, h = self.J, self.h
        G, P = {}, {}                                    # each bone's turn from rest, and where its joint goes
        mid = (J["upperleg01.R"] + J["upperleg01.L"]) / 2
        G["root"] = rotx(-np.radians(self.spine["root"]))
        base = lambda p: G["root"] @ (p - mid) + self.hip
        P["root"] = base(J["root"])
        # Middle of the ankle's circle.
        self.seg = {}
        for s, x in ((".R", 1), (".L", -1)):
            pedal = BB + np.array([x * PEDAL_X, 0, 0]); F = rotx(-self.FOOT_PITCH) @ roty(-x * 0.06)
            ankle = pedal + F @ np.array([0, 0.093, 0.140])
            self.seg["foot" + s] = (F, ankle)
        for b in self.order[1:]:
            p = h.parents[b]; P[b] = G[p] @ (J[b] - J[p]) + P[p]
            s = b[-2:]; x = 1 if s == ".R" else -1
            if b in self.spine: G[b] = rotx(-np.radians(self.spine[b]))
            elif b in ("clavicle.R", "clavicle.L"):
                # Shoulders come forward and a little up to reach the hoods.
                G[b] = G[p] @ roty(x * np.radians(16)) @ rotz(x * np.radians(7))
            elif b[:10] == "upperarm01":
                P[b] = G[p] @ (J[b] - J[p]) + P[p]
                self.arm(s, x, G, P)
            elif b[:10] == "upperleg01": self.leg(s, x, G, P)
            elif b not in G: G[b] = G[p]
        self.G, self.P = G, P

    def leg(self, s, x, G, P):
        J = self.J; a, b, c = J["upperleg01" + s], J["lowerleg01" + s], J["foot" + s]
        F, ankle = self.seg["foot" + s]
        la, lb = np.linalg.norm(b - a), np.linalg.norm(c - b)
        pole = unit(np.array([x * 0.10, 0.25, -1.0]))
        hip = P["upperleg01" + s]; knee, end = two_bone(hip, ankle, la, lb, pole)
        fwd = np.array([0, 0, -1.0])
        R1 = frame(hip - knee, -pole) @ frame(a - b, -fwd).T
        R2 = frame(knee - end, -pole) @ frame(b - c, -fwd).T
        # The thigh's root turns only part of the way about its own length: skin at the hip doesn't wring.
        G["upperleg01" + s] = R1; G["upperleg02" + s] = R1; G["lowerleg01" + s] = R2; G["lowerleg02" + s] = R2
        toe = J["toe2-1" + s] - c; yaw = np.arctan2(toe[0], -toe[2])
        G["foot" + s] = F @ roty(yaw)
        P["lowerleg01" + s] = knee
        self.seg["leg" + s] = (hip, knee, end, pole, la, lb)

    ELBOW = (0.62, -0.62, 0.42)
    WEB = (0.546, 0.929, 0.209)        # where the web of thumb and finger sits on the hood: forward, up, out
    HAND = (14.0, 4.0, 40.0)           # palm: down at the fingers, toe-in, rolled from palm-down towards palm-in; degrees

    def arm(self, s, x, G, P):
        J = self.J; a, b, c = J["upperarm01" + s], J["lowerarm01" + s], J["wrist" + s]
        la, lb = np.linalg.norm(b - a), np.linalg.norm(c - b)
        H = self.hand(s, x)
        web = (J["finger1-2" + s] + J["finger2-1" + s]) / 2
        wrist = bike(self.WEB[0], self.WEB[1], x * self.WEB[2]) - H @ (web - c)
        pole = unit(np.array([x * self.ELBOW[0], self.ELBOW[1], self.ELBOW[2]]))
        sh = P["upperarm01" + s]; elbow, end = two_bone(sh, wrist, la, lb, pole)
        # The elbow is a hinge: its axis in the A-pose goes to its axis here.
        rest_out = unit((b - a) / la - unit(c - a)); out = unit((elbow - sh) / la - unit(end - sh))
        R1 = frame(sh - elbow, out) @ frame(a - b, rest_out).T
        R2 = frame(elbow - end, out) @ frame(b - c, rest_out).T
        G["upperarm01" + s] = R1; G["upperarm02" + s] = R1
        G["lowerarm01" + s] = R2; P["lowerarm01" + s] = elbow
        self.seg["arm" + s] = (sh, elbow, end, pole, la, lb)
        # The forearm's two bones share the hand's turn about its length.
        hl = R2.T @ H; ax = unit(c - b)
        q = Quat.of(hl); tw = 2 * np.arctan2(q[1:] @ ax, q[0]); tw = (tw + np.pi) % (2 * np.pi) - np.pi
        self.twist = getattr(self, "twist", {}); self.twist[s] = np.degrees(tw)
        G["lowerarm02" + s] = R2 @ axis_angle(ax, tw * 0.6)
        G["wrist" + s] = H

    def hand(self, s, x):
        J = self.J
        along = unit(J["finger3-1" + s] - J["wrist" + s])
        across = unit(J["finger2-1" + s] - J["finger5-1" + s])          # towards the thumb
        rest = frame(-along, np.cross(along, across) * x)                # z out of the back of the hand
        down, toe, roll = np.radians(self.HAND)
        d = np.array([-x * np.sin(toe), -np.sin(down), -np.cos(toe) * np.cos(down)])
        back = unit(np.array([x * np.sin(roll), np.cos(roll), 0]))
        return frame(-d, back) @ rest.T

    # Fingers round the hood: turn at each joint, degrees (index, middle, ring, little), and how far each leans to its neighbour.
    CURL = {2: (30, 44, 20), 3: (42, 52, 28), 4: (54, 58, 34), 5: (58, 60, 36)}
    FAN = {2: 5, 3: 0, 4: -4, 5: -9}
    # The thumb's bones along the hood's inner side (right hand).
    THUMB = ((-0.30, -0.42, -0.86), (-0.05, -0.42, -0.90), (0.16, -0.40, -0.90))
    def fingers(self, G, P):
        J, h = self.J, self.h
        for s, x in ((".R", 1), (".L", -1)):
            H = G["wrist" + s]
            across = unit(J["finger2-1" + s] - J["finger5-1" + s]); fore = unit(J["finger3-1" + s] - J["wrist" + s])
            across = unit(across - across @ fore * fore); back = np.cross(fore, across) * x
            for f in (2, 3, 4, 5):
                fan = axis_angle(back, x * np.radians(self.FAN[f]))
                for j in (1, 2, 3):
                    b = f"finger{f}-{j}{s}"; R = fan @ axis_angle(across, x * np.radians(sum(self.CURL[f][:j])))
                    p = h.parents[b]; P[b] = G[p] @ (J[b] - J[p]) + P[p]; G[b] = H @ R
            for j in (1, 2, 3):
                b = f"finger1-{j}{s}"; d = np.array(self.THUMB[j - 1]) * [x, 1, 1]
                p = h.parents[b]; P[b] = G[p] @ (J[b] - J[p]) + P[p]
                a = H @ unit(self.tails[b] - J[b]); d = unit(d); ax = np.cross(a, d)
                G[b] = axis_angle(ax, np.arctan2(np.linalg.norm(ax), a @ d)) @ H
        self.G, self.P = G, P

    def matrices(self, order):
        out = []
        for b in order:
            M = np.eye(4); M[:3, :3] = self.G[b]; M[:3, 3] = self.P[b] - self.G[b] @ self.J[b]; out.append(M)
        return np.stack(out)

    def bone_weights(self):
        """Row per skin vertex, column per bone of `order`."""
        W = np.zeros((19158, len(self.order)))
        for k, b in enumerate(self.order):
            w = self.h.weights.get(b)
            if w is not None: W[w[:, 0].astype(int), k] = w[:, 1]
        W[W.sum(1) == 0, 0] = 1
        return W / W.sum(1, keepdims=True)

    def posed(self, smooth=8):
        self.fingers(self.G, self.P)
        W = self.bone_weights()[:BODY]; rest = self.rest[:BODY]
        v = dqs(rest, W, self.matrices(self.order))
        return mush(rest, v, self.h, smooth) if smooth else v


def adjacency(h):
    import scipy.sparse as sp
    e = set()
    for f in h.faces:
        if max(f) < BODY:
            for a, b in zip(f, f[1:] + f[:1]): e.add((a, b)); e.add((b, a))
    e = np.array(sorted(e)); A = sp.csr_matrix((np.ones(len(e)), (e[:, 0], e[:, 1])), (BODY, BODY))
    return sp.diags(1 / np.maximum(A.sum(1).A1, 1)) @ A


def tri_faces(h): return np.array([t for f in h.faces if max(f) < BODY for t in ((f[0], f[1], f[2]), (f[0], f[2], f[3]))[: len(f) - 2]])

def normals(v, F):
    n = np.zeros_like(v); c = np.cross(v[F[:, 1]] - v[F[:, 0]], v[F[:, 2]] - v[F[:, 0]])
    for k in range(3): np.add.at(n, F[:, k], c)
    return n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-12)


def mush(rest, v, h, n):
    """Delta mush: the skinned shape smoothed, with the resting shape's own detail put back on it."""
    A = adjacency(h); F = tri_faces(h)
    def sm(p):
        for _ in range(n): p = 0.5 * p + 0.5 * (A @ p)
        return p
    nb = np.zeros(BODY, int); nb[F[:, 0]] = F[:, 1]; nb[F[:, 1]] = F[:, 2]; nb[F[:, 2]] = F[:, 0]
    def frames(p):
        z = normals(p, F); x = p[nb] - p; x -= (x * z).sum(1, keepdims=True) * z; x /= np.maximum(np.linalg.norm(x, axis=1, keepdims=True), 1e-9)
        return np.stack([x, np.cross(z, x), z], 2)
    rs, vs = sm(rest), sm(v)
    d = np.einsum("nji,nj->ni", frames(rs), rest - rs)
    m = vs + np.einsum("nij,nj->ni", frames(vs), d)
    # Hands, feet and face keep the exact skinning.
    lim = np.ones(BODY)
    for b, w in h.weights.items():
        if b.startswith(("finger", "metacarpal", "toe", "foot", "wrist", "head", "jaw", "or", "levator", "special", "temporalis", "risorius", "eye", "tongue", "neck03")):
            i = w[:, 0].astype(int); ok = i < BODY; lim[i[ok]] -= w[ok, 1]
    lim = np.clip(lim, 0, 1)[:, None]
    return v + (m - v) * lim


def write_obj(path, v, F):
    with open(path, "w") as f:
        f.write("".join("v %.5f %.5f %.5f\n" % tuple(p) for p in v)); f.write("".join("f %d %d %d\n" % tuple(t + 1) for t in F))


if __name__ == "__main__":
    import sys
    r = Rider(); v = r.posed()
    for k, s in r.seg.items():
        if k[:3] in ("arm", "leg"):
            a, m, e, _, la, lb = s; ang = np.degrees(np.arccos(np.clip(unit(a - m) @ unit(e - m), -1, 1)))
            print(k, "joints", np.round(a, 3), np.round(m, 3), np.round(e, 3), "lengths %.3f %.3f bend %.0f" % (la, lb, 180 - ang))
    print("forearm twist", r.twist, "head", np.round(r.P["head"], 3), "neck", np.round(r.P["neck01"], 3))
    write_obj(sys.argv[1], v, tri_faces(r.h))
