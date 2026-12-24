"""Packs the rider for the app: cj_rider.bin (meshes, skeleton, measurements) and the cj_rider_*.jpg sheets.

python export.py <build dir> <CourseTextures dir>

The file: "CJR1", the length of a JSON header, the header, then each part's streams (RiderModel.swift reads them):
  positions 3 x int16 over the part's box, normals and tangents 2 x int16 octahedral (the tangent's side in the spare int16),
  places on the sheet 2 x uint16 (v down), 4 bones and 4 weights as bytes, triangles as uint16 or uint32.
A bone's bind matrix is its frame in the riding pose, laid out just as RiderRig lays it out when he rides.
"""
import json, os, shutil, struct, sys
import numpy as np
from posing import Rider, unit, frame, bike, BB
from kit import BONES
import cloth


def frame_x(y, xhint): y = unit(y); z = unit(np.cross(xhint, y)); return np.stack([np.cross(y, z), y, z], 1)
def mat(R, o): M = np.eye(4); M[:3, :3] = R; M[:3, 3] = o; return M


def skeleton(r):
    r.fingers(r.G, r.P); G, P, J = r.G, r.P, r.J; B = {}; X = np.array([1.0, 0, 0])
    B["pelvis"] = mat(G["root"], r.hip); waist = P["spine03"]; sh = {s: r.seg["arm" + s][0] for s in (".R", ".L")}; mid = (sh[".R"] + sh[".L"]) / 2
    B["chest"] = mat(frame_x(mid - waist, X), waist); cz = B["chest"][:3, 2]; nb, at = P["neck01"], P["head"]
    B["neck"] = mat(frame(nb - at, cz), nb); B["head"] = mat(G["head"], at)
    hoods, joints = {}, {}
    for s, x in ((".R", 1), (".L", -1)):
        q = s[1]; hip, knee, end, pole, _, _ = r.seg["leg" + s]; B["thigh" + q] = mat(frame(hip - knee, -pole), hip); B["shank" + q] = mat(frame(knee - end, -pole), knee)
        F, ankle = r.seg["foot" + s]; B["foot" + q] = mat(F, ankle); B["clav" + q] = mat(B["chest"][:3, :3], P["clavicle" + s])
        a, e, w, pole, _, _ = r.seg["arm" + s]; B["upper" + q] = mat(frame(a - e, pole), a); B["fore" + q] = mat(frame(e - w, pole), e); B["twist" + q] = B["fore" + q].copy()
        along = unit(J["finger3-1" + s] - J["wrist" + s]); across = unit(J["finger2-1" + s] - J["finger5-1" + s]); rest = frame(-along, np.cross(along, across) * x)
        B["hand" + q] = mat(G["wrist" + s] @ rest, w)
        for f in range(1, 6):
            for j in (1, 2, 3): b = f"finger{f}-{j}{s}"; B[f"f{f}{j}{q}"] = mat(G[b] @ rest, P[b])
    inv = np.linalg.inv; loc = lambda b, p: (inv(B[b]) @ np.r_[p, 1])[:3].round(5).tolist(); L = r.seg
    d = mid - waist
    m = dict(hipHalf=float(abs(sh[".R"][0] * 0 + r.seg["leg.R"][0][0])), hip=[float(-(r.hip[2] - BB[2])), float(r.hip[1])], pelvisTilt=float(np.radians(r.spine["root"])),
             thigh=L["leg.R"][4], shank=L["leg.R"][5], upperArm=L["arm.R"][4], forearm=L["arm.R"][5], waist=loc("pelvis", waist), shoulder=loc("clavR", sh[".R"]), clavicle=loc("chest", P["clavicle.R"]),
             shoulderMid=float(np.linalg.norm(d)), lean=float(np.arctan2(d[1], -d[2])), neckBase=loc("chest", nb), neckLength=float(np.linalg.norm(at - nb)), neckExt=float(np.arctan2(unit(at - nb) @ cz, unit(at - nb) @ B["chest"][:3, 1])),
             elbow=[float(v) for v in unit(L["arm.R"][3])], eyes=[0.0, 0.056, -0.098])
    return B, m


def oct16(n):
    n = n / np.maximum(np.abs(n).sum(1, keepdims=True), 1e-12); p = n[:, :2].copy(); m = n[:, 2] < 0; q = (1 - abs(p[:, ::-1])) * np.where(p >= 0, 1, -1); p[m] = q[m]; return np.clip(np.round(p * 32767), -32767, 32767).astype(np.int16)


def weld_split(uv, T, n):
    """One vertex per point and place on the sheet. uv per corner -> (point of each vertex, its uv, triangles)."""
    key = np.concatenate([T.reshape(-1, 1), np.round(uv.reshape(-1, 2) * 65535).astype(int)], 1); u, inv = np.unique(key, axis=0, return_inverse=True)
    return u[:, 0], u[:, 1:] / 65535, inv.reshape(T.shape)


def tangents(x, n, uv, T):
    e1, e2 = x[T[:, 1]] - x[T[:, 0]], x[T[:, 2]] - x[T[:, 0]]; d1, d2 = uv[T[:, 1]] - uv[T[:, 0]], uv[T[:, 2]] - uv[T[:, 0]]; det = d1[:, 0] * d2[:, 1] - d1[:, 1] * d2[:, 0]; s = np.where(det >= 0, 1.0, -1.0)
    tu, tv = (e1 * d2[:, 1:2] - e2 * d1[:, 1:2]) * s[:, None], (e2 * d1[:, :1] - e1 * d2[:, :1]) * s[:, None]; t, b = np.zeros_like(x), np.zeros_like(x)
    for k in range(3): np.add.at(t, T[:, k], tu); np.add.at(b, T[:, k], tv)
    t -= (t * n).sum(1, keepdims=True) * n; l = np.linalg.norm(t, axis=1, keepdims=True); alt = np.cross(n, [0.3, 0.9, 0.2]); t = np.where(l > 1e-12, t / np.maximum(l, 1e-12), alt / np.linalg.norm(alt, axis=1, keepdims=True))
    return t, np.where((np.cross(n, t) * b).sum(1) >= 0, 1, -1)


def four(W):
    ix = np.argsort(-W, 1)[:, :4]; w = np.take_along_axis(W, ix, 1); w = w / w.sum(1, keepdims=True); q = np.floor(w * 255).astype(int); q[:, 0] += 255 - q.sum(1); return ix.astype(np.uint8), q.astype(np.uint8)


def order(T):
    """Triangles near each other in space follow each other: kind to the vertex cache."""
    return T


class File:
    def __init__(self): self.blob, self.parts = bytearray(), []
    def put(self, a): a = np.ascontiguousarray(a); o = len(self.blob); self.blob += a.tobytes(); self.blob += b"\0" * (-len(self.blob) % 4); return o
    def part(self, name, material, group, x, n, uv, T, W):
        lo, hi = x.min(0), x.max(0); size = np.maximum(hi - lo, 1e-6); t, side = tangents(x, n, uv, T); q = np.round((x - lo) / size * 65535).astype(np.uint16); ix, w = four(W); big = len(x) > 65535
        uv16 = np.round(np.stack([uv[:, 0], 1 - uv[:, 1]], 1).clip(0, 1) * 65535).astype(np.uint16)
        self.parts.append(dict(name=name, material=material, group=group, vertices=len(x), triangles=len(T), low=lo.tolist(), size=size.tolist(), wide=bool(big),
                               at=[self.put(np.concatenate([q.view(np.int16), side[:, None].astype(np.int16)], 1)), self.put(np.concatenate([oct16(n), oct16(t)], 1)), self.put(uv16), self.put(np.concatenate([ix, w], 1)), self.put(T.astype(np.uint32 if big else np.uint16))]))
    def write(self, path, **head):
        h = json.dumps(dict(head, parts=self.parts), separators=(",", ":")).encode(); h += b" " * (-(len(h) + 8) % 16)
        open(path, "wb").write(b"CJR1" + struct.pack("<I", len(h)) + h + self.blob); return len(h) + 8 + len(self.blob)


if __name__ == "__main__":
    d, out = sys.argv[1:3]; r = Rider(); B, m = skeleton(r); kit, flat, skin = np.load(d + "/kit.npz"), np.load(d + "/flat.npz"), np.load(d + "/skin.npz"); f = File()
    def garment(names, src, sheet):
        X, N, U, F, W, o = [], [], [], [], [], 0
        for k in names:
            x, T = src[k + ".x"], src[k + ".T"]; n = cloth.vnormals(x, T); p, uv, t = weld_split(sheet[k + ".uv"].astype(float), T, len(x)); X.append(x[p]); N.append(n[p]); U.append(uv); W.append(src[k + ".W"][p]); F.append(t + o); o += len(p)
        return map(np.concatenate, (X, N, U, F, W))
    for name, names in (("jersey", ["jersey"]), ("kit", ["shorts", "socks", "mitts"])): x, n, uv, T, W = garment(names, kit, flat); f.part(name, "kit", "body", x, n, uv, T, W)
    for name, k, g in (("limbs", "limbs", "body"), ("face", "head", "head")): f.part(name, "skin", g, skin[k + ".x"], skin[k + ".n"], skin[k + ".uv"], skin[k + ".T"], skin[k + ".W"])
    if os.path.exists(d + "/gear.npz"):
        g = np.load(d + "/gear.npz")
        for name in sorted({q.split(".")[0] for q in g.files}): f.part(name, str(g[name + ".material"]), str(g[name + ".group"]), *(g[f"{name}.{a}"] for a in ("x", "n", "uv", "T", "W")))
    size = f.write(out + "/cj_rider.bin", bones=[dict(name=b, bind=B[b].T.round(6).ravel().tolist()) for b in BONES], measures=m)
    if os.path.exists(d + "/bike.npz"):
        g, k = np.load(d + "/bike.npz"), File(); one = lambda a: np.eye(1, len(BONES))[np.zeros(len(a), int)]
        for name in ("paint", "soft", "carbon"): x, n, uv, T = (g[f"{name}.{a}"] for a in ("x", "n", "uv", "T")); k.part(name, name, "bike", x, n, uv, T, one(x))
        size += k.write(out + "/cj_rider_bike.bin"); f.parts += k.parts
    total = size
    for q in sorted(os.listdir(d)):
        if q.split("_")[0] in ("kit", "skin", "gear", "jacket", "bike", "tyre") and q.endswith(".jpg"): shutil.copy(os.path.join(d, q), os.path.join(out, "cj_rider_" + q)); total += os.path.getsize(os.path.join(d, q))
    print({p["name"]: (p["vertices"], p["triangles"]) for p in f.parts}, "mesh %.2f MB, all %.2f MB" % (size / 1e6, total / 1e6)); print({k: np.round(v, 3).tolist() for k, v in m.items()})
