"""The rider's body: the MakeHuman base mesh (CC0), shaped into a lean road cyclist.

Read from the unpacked MPFB data folder. Everything here is in rig space, metres:
x to the rider's right, y up, -z forward (MakeHuman is decimetres, facing +z).
"""
import gzip, json, os
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.environ.get("RIDER_SOURCES", os.path.join(HERE, "../debug/rider/sources"))
DATA = os.path.join(SRC, "mpfb/x/data")
BODY = 13380                       # vertices of the skin itself; the rest are helpers and joints
TO_RIG = np.array([-0.1, 0.1, -0.1])


def load_obj(path):
    v, vt, faces, fuv, groups, g = [], [], [], [], {}, None
    for line in open(path):
        p = line.split()
        if not p: continue
        if p[0] == "v": v.append([float(x) for x in p[1:4]])
        elif p[0] == "vt": vt.append([float(x) for x in p[1:3]])
        elif p[0] == "g": g = p[1]
        elif p[0] == "f":
            c = [q.split("/") for q in p[1:]]
            faces.append([int(q[0]) - 1 for q in c])
            fuv.append([int(q[1]) - 1 if len(q) > 1 and q[1] else -1 for q in c])
            groups.setdefault(g, set()).update(faces[-1])
    return np.array(v), np.array(vt), faces, fuv, {k: np.array(sorted(s)) for k, s in groups.items()}


def target(name):
    d = np.zeros((19158, 3))
    with gzip.open(os.path.join(DATA, "targets", name + ".target.gz"), "rt") as f:
        for line in f:
            if line[0] == "#" or not line.strip(): continue
            i, x, y, z = line.split()
            d[int(i)] = float(x), float(y), float(z)
    return d


def macro(muscle, weight, height, proportions, old=0.0):
    """MakeHuman's own blend of its corner shapes for a man between 25 and 90."""
    def two(x, a, b, c): return {a: 1 - 2 * x, b: 2 * x} if x < 0.5 else {b: 2 - 2 * x, c: 2 * x - 1}
    M = two(muscle, "minmuscle", "averagemuscle", "maxmuscle")
    W = two(weight, "minweight", "averageweight", "maxweight")
    d = np.zeros((19158, 3))
    for age, wa in (("young", 1 - old), ("old", old)):
        if wa <= 0: continue
        d += wa * target(f"macrodetails/caucasian-male-{age}")
        for m, wm in M.items():
            for w, ww in W.items():
                k = wa * wm * ww
                if k <= 0: continue
                d += k * target(f"macrodetails/universal-male-{age}-{m}-{w}")
                if height != 0.5:
                    d += k * abs(2 * height - 1) * target(f"macrodetails/height/male-{age}-{m}-{w}-{'max' if height > 0.5 else 'min'}height")
                if proportions != 0.5:
                    d += k * abs(2 * proportions - 1) * target(
                        f"macrodetails/proportions/male-{age}-{m}-{w}-{'ideal' if proportions > 0.5 else 'uncommon'}proportions")
    return d


# A climber's build: strong legs, little fat, narrow arms and shoulders.
DETAILS = {
    "legs/{s}-upperleg-muscle-incr": 0.55, "legs/{s}-lowerleg-muscle-incr": 0.60,
    "legs/{s}-upperleg-fat-decr": 0.35, "legs/{s}-lowerleg-fat-decr": 0.30,
    "arms/{s}-upperarm-muscle-decr": 0.25, "arms/{s}-upperarm-fat-decr": 0.35, "arms/{s}-lowerarm-fat-decr": 0.25,
    "torso/torso-muscle-pectoral-decr": 0.35, "torso/measure-waist-circ-decr": 0.15,
    "head/head-fat-decr": 0.35, "head/head-oval": 0.35,
}


class Human:
    def __init__(self, muscle=0.72, weight=0.36, height=0.56, proportions=0.80, old=0.12):
        v, self.uv, self.faces, self.fuv, self.groups = load_obj(os.path.join(DATA, "3dobjs/base.obj"))
        v = v + macro(muscle, weight, height, proportions, old)
        for name, k in DETAILS.items():
            for s in ("l", "r") if "{s}" in name else ("",):
                v += k * target(name.format(s=s))
        self.v = v * TO_RIG
        self.v[:, 1] -= self.v[:BODY, 1].min()
        rig = json.load(open(os.path.join(DATA, "rigs/standard/rig.default.json")))
        self.rig = rig.get("bones", rig)
        w = json.load(open(os.path.join(DATA, "rigs/standard/weights.default.json")))["weights"]
        self.weights = {k: np.array(x) for k, x in w.items() if len(x)}
        self.parents = {k: b["parent"] for k, b in self.rig.items()}

    def cube(self, name):
        return self.v[self.groups[name]].mean(0)

    def point(self, end):
        if end["strategy"] == "CUBE": return self.cube(end["cube_name"])
        if end["strategy"] == "MEAN": return self.v[end["vertex_indices"]].mean(0)
        return self.v[end["vertex_index"]]

    def head(self, bone): return self.point(self.rig[bone]["head"])
    def tail(self, bone): return self.point(self.rig[bone]["tail"])


if __name__ == "__main__":
    h = Human()
    b = h.v[:BODY]
    print("height %.3f" % (b[:, 1].max() - b[:, 1].min()))
    for j in ("head", "neck01", "spine01", "spine02", "spine03", "spine04", "spine05", "clavicle.R", "shoulder01.R", "upperarm01.R", "upperarm02.R",
              "lowerarm01.R", "lowerarm02.R", "wrist.R", "finger1-1.R", "finger2-1.R", "finger5-1.R", "upperleg01.R", "upperleg02.R", "lowerleg01.R", "lowerleg02.R", "foot.R", "toe1-1.R"):
        print("%-14s %-13s" % (j, h.parents[j]), np.round(h.head(j), 3), np.round(h.tail(j), 3))
    d = lambda a, c: np.linalg.norm(h.head(a) - h.head(c))
    print("thigh %.3f shank %.3f upper %.3f fore %.3f hipHalf %.3f" % (d("upperleg01.R", "lowerleg01.R"), d("lowerleg01.R", "foot.R"),
          d("upperarm01.R", "lowerarm01.R"), d("lowerarm01.R", "wrist.R"), abs(h.head("upperleg01.R")[0])))
    leg = h.head("lowerleg01.R")[1]
    for y, n in ((h.head("upperleg01.R")[1] * 0.80, "thigh"), (leg * 0.72, "calf"), (leg, "knee")):
        s = b[(abs(b[:, 1] - y) < 0.012) & (b[:, 0] > 0.02) & (abs(b[:, 0]) < 0.35)]
        print(n, "width %.3f depth %.3f" % (np.ptp(s[:, 0]), np.ptp(s[:, 2])))
