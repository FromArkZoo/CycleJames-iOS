"""Seams and flat patterns for the kit: kit.npz -> flat.npz (through Blender's unwrap), packed upright and at true scale in one square."""
import os, subprocess, sys
import numpy as np
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components
from kit import panels, Rider, BONES
import cloth


def seams(k, T, rest, W, r):
    """Edges the pattern is cut along; the piece each triangle belongs to."""
    if k == "mitts":
        # The back of the hand and the palm, as a mitt is made.
        n = cloth.vnormals(rest, T); E = cloth.edges_of(T); m = len(rest); A = csr_matrix((np.ones(2 * len(E)), (np.r_[E[:, 0], E[:, 1]], np.r_[E[:, 1], E[:, 0]])), (m, m)); f = np.zeros(m)
        for s, x in ((".R", 1), (".L", -1)):
            J = r.J; along = J["finger3-1" + s] - J["wrist" + s]; back = np.cross(along, J["finger2-1" + s] - J["finger5-1" + s]) * x; back /= np.linalg.norm(back); q = rest[:, 0] * x > 0; f[q] = n[q] @ back
        for _ in range(12): f = 0.5 * f + 0.5 * (A @ f) / A.sum(1).A1
        p = (f > 0.10).astype(int) + 2 * (rest[:, 0] < 0)
    else: p = panels(k, rest, W, r)
    q = p[T]; tp = np.where(q[:, 0] == q[:, 1], q[:, 0], q[:, 2])
    e = np.concatenate([T[:, [0, 1]], T[:, [1, 2]], T[:, [2, 0]]]); s = np.sort(e, 1); o = np.lexsort((s[:, 1], s[:, 0])); s = s[o]; t = np.tile(tp, 3)[o]
    same = (s[1:] == s[:-1]).all(1); a, b, E = t[:-1][same], t[1:][same], s[:-1][same]; cut = a != b; m = rest[E].mean(1)
    if k in ("jersey", "jacket"):
        # Within a sleeve only the edge along its underside is cut.
        sl = (a >= 2) & (b >= 2) & (a // 2 == b // 2); c = r.J["upperarm01.R"], r.J["lowerarm01.R"], r.J["wrist.R"]
        q = m.copy(); q[:, 0] = abs(q[:, 0]); D = (c[1] - c[0]) / np.linalg.norm(c[1] - c[0]); t2 = (q - c[0]) @ D; ax = c[0] + t2[:, None] * D
        far = t2 > np.linalg.norm(c[1] - c[0]); D2 = (c[2] - c[1]) / np.linalg.norm(c[2] - c[1]); ax[far] = c[1] + ((q[far] - c[1]) @ D2)[:, None] * D2
        cut &= ~(sl & (((q - ax) @ np.array([0.72, 0.69, 0])) > 0))
    if k == "shorts": cut &= ~((a // 2 == b // 2) & (abs(m[:, 0]) > np.interp(m[:, 1], [0.6, 0.98], [0.150, 0.095])))
    if k == "socks": cut &= ~((a // 2 == b // 2) & (m[:, 2] < r.J["foot.R"][2]))
    return E[cut], tp


def islands(uv, T):
    """Corners that share a point and a place in the flat belong together."""
    key = np.concatenate([T.reshape(-1, 1), np.round(uv.reshape(-1, 2) * 1e5).astype(int)], 1); _, c = np.unique(key, axis=0, return_inverse=True); c = c.reshape(-1, 3)
    n = c.max() + 1; g = csr_matrix((np.ones(2 * len(c)), (np.r_[c[:, 0], c[:, 1]], np.r_[c[:, 1], c[:, 2]])), (n, n)); _, l = connected_components(g, directed=False); return l[c[:, 0]]


def upright(uv, T, rest, up):
    """One island turned so `up` (a direction per triangle in 3-D) runs up the flat, and scaled to metres."""
    p = rest[T]; e1, e2 = p[:, 1] - p[:, 0], p[:, 2] - p[:, 0]; u1, u2 = uv[:, 1] - uv[:, 0], uv[:, 2] - uv[:, 0]
    A3 = np.linalg.norm(np.cross(e1, e2), axis=1) / 2; A2 = abs(u1[:, 0] * u2[:, 1] - u1[:, 1] * u2[:, 0]) / 2; k = np.sqrt(A3.sum() / A2.sum())
    # Gradient of the flat along `up`, summed over the piece.
    g11, g12, g22 = (e1 * e1).sum(1), (e1 * e2).sum(1), (e2 * e2).sum(1); det = np.maximum(g11 * g22 - g12 ** 2, 1e-18); b1, b2 = (e1 * up).sum(1), (e2 * up).sum(1)
    a, b = (g22 * b1 - g12 * b2) / det, (g11 * b2 - g12 * b1) / det; d = ((a[:, None] * u1 + b[:, None] * u2) * A3[:, None]).sum(0); d /= np.linalg.norm(d)
    return (uv @ np.array([[d[1], d[0]], [-d[0], d[1]]])) * k


def pack(boxes, pad, width):
    """Shelves, tallest first; returns places and the height used."""
    at, x, y, row = {}, 0.0, 0.0, 0.0
    for i in sorted(boxes, key=lambda i: -boxes[i][1]):
        w, h = boxes[i]
        if x + w + pad > width and x > 0: x, y, row = 0.0, y + row + pad, 0.0
        at[i] = (x, y); x += w + pad; row = max(row, h)
    return at, y + row


if __name__ == "__main__":
    d, name = sys.argv[1:3]; names = sys.argv[3:]; kit = dict(np.load(d + "/kit.npz")); kit.update(np.load(d + "/jacket.npz") if "jacket" in names else {}); r = Rider(); put = {}; piece = {}
    for k in names:
        T, rest, W = kit[k + ".T"], kit[k + ".rest"], kit[k + ".W"]; E, piece[k] = seams(k, T, rest, W, r); put[k + ".v"], put[k + ".T"], put[k + ".seam"] = rest, T, E
    np.savez(d + f"/{name}_in.npz", **put)
    subprocess.run(["/Applications/Blender.app/Contents/MacOS/Blender", "-b", "--factory-startup", "-P", os.path.join(os.path.dirname(os.path.abspath(__file__)), "unwrap.py"), "--", d + f"/{name}_in.npz", d + f"/{name}_out.npz"],
                   check=True, stdout=open(d + "/unwrap.log", "w"), stderr=subprocess.STDOUT)
    raw = np.load(d + f"/{name}_out.npz"); lay, boxes = {}, {}
    for k in names:
        T, rest = kit[k + ".T"], kit[k + ".rest"]; uv = raw[k + ".uv"].astype(float); isl = islands(uv, T)
        for i in range(isl.max() + 1):
            m = isl == i; up = np.zeros((m.sum(), 3)); up[:, 1] = 1; pc = np.bincount(piece[k][m]).argmax()
            c = rest[T[m]].mean((0, 1)); s = ".R" if c[0] > 0 else ".L"
            if k in ("jersey", "jacket") and pc >= 2: up[:] = r.J["upperarm01" + s] - r.J["lowerarm01" + s]
            if k == "mitts": up[:] = r.J["wrist" + s] - r.J["finger3-1" + s]
            q = upright(uv[m], T[m], rest, up / np.linalg.norm(up[0])); q -= q.min((0, 1)); lay[k, i] = (m, q, pc, s); boxes[k, i] = q.max((0, 1))
    best = min(((max(w, pack(boxes, 0.012, w)[1]), w) for w in np.linspace(0.8, 2.4, 161))); side, w = best; at, _ = pack(boxes, 0.012, w); side += 0.012; out = {}
    for k in names: out[k + ".uv"] = np.zeros((len(kit[k + ".T"]), 3, 2), np.float32); out[k + ".piece"] = piece[k]
    for (k, i), (m, q, pc, s) in lay.items():
        out[k + ".uv"][m] = (q + at[k, i] + 0.006) / side
        a = kit[k + ".rest"][kit[k + ".T"][m]]; A3 = np.linalg.norm(np.cross(a[:, 1] - a[:, 0], a[:, 2] - a[:, 0]), axis=1); u = q; A2 = (u[:, 1, 0] - u[:, 0, 0]) * (u[:, 2, 1] - u[:, 0, 1]) - (u[:, 1, 1] - u[:, 0, 1]) * (u[:, 2, 0] - u[:, 0, 0])
        t = A2 / np.maximum(A3, 1e-12); print("%-7s piece %d %s  %5d faces  %.2f x %.2f m  stretch %.2f-%.2f  flipped %d" % (k, pc, s, m.sum(), *boxes[k, i], *np.sqrt(np.clip(np.percentile(t, [2, 98]), 0, None)), (A2 < 0).sum()))
    out["side"] = side; np.savez(d + f"/{name}.npz", **out); print("square of %.2f m: %.0f px a metre at 2048" % (side, 2048 / side))
