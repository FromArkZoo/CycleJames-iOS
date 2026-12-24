"""Packs the jacket for the app: cj_rider_jacket.bin, in export.py's format, with how he puts it on.

python export_jacket.py <build dir> <CourseTextures dir>

Parts: "worn" on his own bones; "shell" and "lining" (its inside) on the anchors, bound as they lie in the chest's frame at `done`.
Tracks: `anchors` frames x anchors x 12 x int16 (three columns of the map, then the anchor's place, over 4), from `from` at `fps`;
`moves` frames x 30 x float32 at `movesFps` from 0: shares of right hand, left hand and trunk that are his (not riding), lean, tilt, nape, look
down and to the right (radians), then for each hand its place, turn (quaternion x y z w), elbow's direction and grip.
"""
import os, shutil, sys
import numpy as np
from scipy.spatial.transform import Rotation
import cloth
from export import File, weld_split
from dress import ready
from moves import DONE, END, PINCH
from kit import BONES

if __name__ == "__main__":
    d, out = sys.argv[1:3]; mv, j, _ = ready(d); a, flat = np.load(d + "/anchors.npz"), np.load(d + "/flat_jacket.npz"); T = j["T"]; f = File(); K = len(a["centre"]); z = j["zip"]
    p, uv, t = weld_split(flat["jacket.uv"].astype(float), T, len(j["x"])); n = cloth.vnormals(j["x"], T); s = n[z[:, 0]] + n[z[:, 1]]; n[z[:, 0]] = n[z[:, 1]] = s / np.linalg.norm(s, axis=1, keepdims=True); f.part("worn", "jacket", "body", j["x"][p], n[p], uv, t, j["W"][p])
    W = np.zeros((len(j["x"]), K)); np.put_along_axis(W, a["index"], a["share"], 1); f.part("shell", "jacket", "body", a["x"][p], a["n"][p], uv, t, W[p]); f.part("lining", "lining", "body", a["x"][p], -a["n"][p], uv, t[:, ::-1], W[p])
    M = a["move"].transpose(2, 0, 1, 3)                              # frame, anchor, column (the last its place), axis
    assert abs(M).max() < 4; tracks = f.put(np.round(M.reshape(len(M), K, 12) / 4 * 32767).astype(np.int16)); fps = 30; rows = []
    for t1 in np.arange(0, END + 1e-6, 1 / fps):
        _, b = mv.at(t1); r = [o(t1) for o in mv.own] + [np.radians(q(t1)) for q in (mv.lean, mv.tilt, mv.nape, mv.down, mv.yaw)]
        for s in (0, 1): h = mv.hands[s](t1); H = b["hand" + "RL"[s]]; q = Rotation.from_matrix(H[:3, :3]).as_quat(); q = q if q[3] >= 0 else -q; r += [*H[:3, 3], *q, *h[3:6], h[9]]
        rows.append(r)
    moves = f.put(np.array(rows, np.float32)); g = lambda q: [float(v) for v in np.asarray(q).ravel().round(5)]
    size = f.write(out + "/cj_rider_jacket.bin", dressing=dict(anchors=K, frames=len(a["t"]), fps=float(1 / np.median(np.diff(a["t"]))), first=float(a["t"][0]), done=DONE, end=END, zipped=12.05, moves=len(rows), movesFps=fps, tracks=tracks, movesAt=moves, centre=g(a["centre"])))
    tot = size
    for q in ("color", "normal", "rough", "ao"): shutil.copy(d + f"/jacket_{q}.jpg", out + f"/cj_rider_jacket_{q}.jpg"); tot += os.path.getsize(d + f"/jacket_{q}.jpg")
    print({q["name"]: (q["vertices"], q["triangles"]) for q in f.parts}, "%.2f MB, with its sheets %.2f MB" % (size / 1e6, tot / 1e6))
