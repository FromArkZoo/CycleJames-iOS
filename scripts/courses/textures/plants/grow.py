"""How the Stelvio's trees have grown: boughs put together from scanned ones (parts.py), and whole trees from those boughs.

Plain numpy, y up, metres. `render.py` (Blender) photographs what is grown here; `cards.py` puts the photographs on the
app's light meshes, bough by bough in the same places, so a tree is the same one near by and far off.

- BOUGHS: name -> function giving [(part, matrix, tint)] and [(points, radii)] of wood; root at the origin, tip along +x
- TREES: the kinds, each `plan(kind)` -> dict(height, wood, boughs=[(bough, matrix)])
- TUFTS: strips of meadow and the like, 1 m wide, along x
"""
import json
import math
from pathlib import Path

import numpy as np

SPRUCE, LARCH, AROLLA, BROADLEAF, MUGO, BUSH = 0, 1, 2, 3, 4, 103
TAU = 2 * math.pi


def turn(az=0., pitch=0., roll=0.):
    """A bough's frame: rolled round its own axis, raised by `pitch`, then swung to `az` (0 = +x, a quarter turn = +z)."""
    ca, sa, cp, sp, cr, sr = math.cos(az), math.sin(az), math.cos(pitch), math.sin(pitch), math.cos(roll), math.sin(roll)
    Rx = np.array([[1, 0, 0], [0, cr, -sr], [0, sr, cr]])
    Rz = np.array([[cp, -sp, 0], [sp, cp, 0], [0, 0, 1]])
    Ry = np.array([[ca, 0, -sa], [0, 1, 0], [sa, 0, ca]])
    return Ry @ Rz @ Rx


def at(o, R, s=1.):
    M = np.eye(4); M[:3, :3] = R * s; M[:3, 3] = o
    return M


def tint(r, k=.10, warm=.06):
    """No two twigs the same green."""
    g = 1 + r.normal(0, k); w = r.normal(0, warm)
    return (g * (1 + w), g, g * (1 - w))


def green(r, by=(.72, 1.10, .98)):
    """The scanned pine is a Scots pine at the end of winter; ours are fresher."""
    return tuple(a * b for a, b in zip(tint(r, .09), by))


# ---------------------------------------------------------------- boughs

# The fullest of the scanned boughs (parts.py prints them all): name, length.
FIR = [(f"fir{k}", None) for k in (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 14)]
FIR_SMALL = [(f"fir{k}", None) for k in (59, 62, 65, 67, 68, 69, 70, 73, 74, 76, 78, 80)]
PINE = [(f"pine{k}", None) for k in (18, 21, 22, 26, 34, 36, 38, 44)]


def spine(L, up, sag, tip, n=14):
    """A bough's stem: it leaves at the slope `up`, sags by `sag` of its length and lifts its tip again."""
    u = np.linspace(0, 1, n)
    y = L * (up * u - sag * u ** 1.7 + tip * np.clip(u - .55, 0, 1) ** 2 * 2.2)
    return np.stack([L * u, y, np.zeros(n)], 1)


def along(P, u):
    i = u * (len(P) - 1); k = min(int(i), len(P) - 2); q = P[k] + (P[k + 1] - P[k]) * (i - k); d = P[k + 1] - P[k]
    return q, math.atan2(d[1], d[0])


def spruce_bough(seed, L, up=.0, sag=.30, tip=.30, droop=(.10, .50), bare=.10, step=.115, reach=.44, thin=0.):
    """Norway spruce: side twigs both ways from the stem, hanging the more the older they are, a comb of them underneath."""
    r = np.random.default_rng(seed); P = spine(L, up, sag, tip); out = []
    n = int(L * (1 - bare) / step)
    for k in range(n):
        u = bare + (1 - bare) * (k + .5) / n
        o, a = along(P, u)
        full = (reach * L * (1 - u) ** .75 + .16) * min(1, .45 + 2.2 * (u - bare))
        for sd in (-1, 1):
            if r.random() < thin:
                continue
            l = full * r.uniform(.72, 1.12); part = (FIR_SMALL if l < .8 else FIR)[r.integers(12)][0]
            hang = -(droop[0] + (droop[1] - droop[0]) * (1 - u) * r.uniform(.6, 1.3))
            R = turn(sd * r.uniform(.70, 1.12), a * .6 + hang, sd * r.uniform(-.1, .5))
            out.append((part, l, o - R[:, 0] * l * .20, R, tint(r)))
        if r.random() < 1.3 - thin:                              # the comb underneath
            l = full * r.uniform(.45, .8)
            R = turn(r.uniform(-1.2, 1.2), -r.uniform(.8, 1.35), r.uniform(-3, 3))
            out.append((FIR_SMALL[r.integers(12)][0], l, o - R[:, 0] * l * .24, R, tint(r, .10)))
    o, a = along(P, .93)
    out.append((FIR[r.integers(12)][0], .22 * L * .5 + .28, o, turn(0, a, 0), tint(r)))
    return out, [(P, np.linspace(.0085 * L, .003, len(P)))]


def young_bough(seed, L, up=.35, sag=.18):
    """From the upper crown: raised, dense, no curtain."""
    return spruce_bough(seed, L, up=up, sag=sag, tip=.25, droop=(.0, .30), bare=.05, step=.085, reach=.52)


def larch_bough(seed, L, up=.05, sag=.22, tip=.30, step=.062, bare=.06):
    """Thin twigs, most of them hanging, each with its rosettes of soft needles: light comes through everywhere."""
    r = np.random.default_rng(seed); P = spine(L, up, sag, tip); out = []
    n = int(L * (1 - bare) / step)
    for k in range(n):
        u = bare + (1 - bare) * (k + .5) / n; o, a = along(P, u)
        full = (.36 * L * (1 - u) ** .8 + .24) * min(1, .6 + 2 * u)
        for sd in (-1, 1):
            if r.random() < .10:
                continue
            l = full * r.uniform(.6, 1.2)
            out.append((f"larch{r.integers(6)}", l, o, turn(sd * r.uniform(.55, 1.2), a * .5 - r.uniform(.05, .85), r.uniform(-3, 3)), tint(r, .11)))
        if r.random() < .8:
            out.append((f"larch{r.integers(6)}", full * r.uniform(.5, 1.0), o, turn(r.uniform(-1, 1), -r.uniform(1.0, 1.5), r.uniform(-3, 3)), tint(r, .11)))
    o, a = along(P, .95)
    out.append((f"larch{r.integers(6)}", .30, o, turn(0, a, 0), tint(r)))
    return out, [(P, np.linspace(.0085 * L, .003, len(P)))]


def arolla_bough(seed, L, up=.10, sag=-.10, tip=.45, bare=.22, step=.17):
    """Stone pine: a bare stem, then thick brushes of long needles that turn upwards."""
    r = np.random.default_rng(seed); P = spine(L, up, sag, tip); out = []
    n = int(L * (1 - bare) / step)
    for k in range(n):
        u = bare + (1 - bare) * (k + .5) / n; o, a = along(P, u)
        for sd in (-1, 1):
            l = (.34 * L * (1 - u) ** .7 + .34) * r.uniform(.75, 1.15)
            out.append((PINE[r.integers(8)][0], l, o, turn(sd * r.uniform(.5, 1.05), a * .5 + r.uniform(.0, .5), r.uniform(-.4, .4)), green(r)))
        if r.random() < .5:
            out.append((PINE[r.integers(8)][0], .30 * L * (1 - u) + .30, o, turn(r.uniform(-.4, .4), r.uniform(.6, 1.1), 0), green(r)))
    o, a = along(P, .92)
    out.append((PINE[r.integers(8)][0], .55, o, turn(0, a, 0), green(r)))
    return out, [(P, np.linspace(.020 * L, .007, len(P)))]


def mugo_bough(seed, L):
    """Dwarf pine: it lies down, then stands up; brushes all along."""
    r = np.random.default_rng(seed); P = spine(L, .12, -.10, .85); out = []
    n = max(int(L / .16), 4)
    for k in range(n):
        u = .15 + .85 * (k + .5) / n; o, a = along(P, u)
        for sd in (-1, 0, 1):
            l = (.26 * L * (1 - u) + .34) * r.uniform(.8, 1.15)
            out.append((PINE[r.integers(8)][0], l, o, turn(sd * r.uniform(.4, .95), a * .6 + r.uniform(.35, .95), r.uniform(-.5, .5)), green(r, (.80, 1.12, .78))))
    return out, [(P, np.linspace(.010 * L, .005, len(P)))]


def leaf_bough(seed, L, part, count, big, by, k=.10, warm=.05, spread=.95):
    """The end of a limb: sprays all round it, spread flat, their leaves to the light."""
    r = np.random.default_rng(seed); P = spine(L, .10, .10, .10); out = []
    fresh = lambda: tuple(a * b for a, b in zip(tint(r, k, warm), by))
    for q in range(count):
        u = .18 + .82 * (q + r.uniform(.2, .8)) / count; o, a = along(P, u)
        sd = 1 if q % 2 else -1
        out.append((f"{part}{r.integers(6)}", big * r.uniform(.75, 1.2) * (1.1 - .35 * u), o,
                    turn(sd * r.uniform(.2, spread), a + r.normal(.12, .38), r.uniform(-3.1, 3.1) if r.random() < .3 else r.normal(0, .5)), fresh()))
    o, a = along(P, .95)
    out.append((f"{part}{r.integers(6)}", big, o, turn(0, a, 0), fresh()))
    return out, [(P, np.linspace(.012 * L, .004, len(P)))]


ASH, OVAL = (1.06, 1.0, .80), (.70, .98, 1.05)       # the scans turned to the greens of a mountain summer
BOUGHS = {
    # Spruce: old boughs from the foot of the crown, middling ones, young ones from the top, a thin old one.
    "spruceOld": lambda: spruce_bough(1, 3.2, sag=.32, tip=.34, droop=(.12, .55)),
    "spruceOld2": lambda: spruce_bough(2, 3.0, up=-.05, sag=.24, tip=.36, droop=(.25, .80), thin=.10),
    "spruceMid": lambda: spruce_bough(3, 2.1, up=.10, sag=.24, tip=.28, droop=(.12, .60), step=.095),
    "spruceYoung": lambda: young_bough(4, 1.3),
    "larchOld": lambda: larch_bough(11, 2.8), "larchMid": lambda: larch_bough(12, 1.9, up=.12), "larchYoung": lambda: larch_bough(13, 1.1, up=.35, sag=.12, step=.065),
    "arollaOld": lambda: arolla_bough(21, 2.4), "arollaMid": lambda: arolla_bough(22, 1.6, up=.25, bare=.12),
    "mugoA": lambda: mugo_bough(31, 1.9), "mugoB": lambda: mugo_bough(32, 1.4),
    "ashA": lambda: leaf_bough(41, 1.7, "ash", 9, 1.05, ASH), "ashB": lambda: leaf_bough(42, 1.4, "ash", 7, 1.0, ASH, spread=1.2),
    "ovalA": lambda: leaf_bough(43, 1.7, "oval", 14, 1.05, OVAL), "ovalB": lambda: leaf_bough(44, 1.4, "oval", 11, 1.0, OVAL, spread=1.2),
}
BOUGH_LENGTH = dict(spruceOld=3.2, spruceOld2=3.0, spruceMid=2.1, spruceYoung=1.3, larchOld=2.8, larchMid=1.9, larchYoung=1.1, arollaOld=2.4, arollaMid=1.6,
                    mugoA=1.9, mugoB=1.4, ashA=1.7, ashB=1.4, ovalA=1.7, ovalB=1.4)


# ---------------------------------------------------------------- larch twigs, which no scan has

def larch_twig(seed, L=.55):
    """A twig with a rosette of soft flat needles on every short shoot; single needles along the year's new end."""
    r = np.random.default_rng(seed); p, n, c, f = [], [], [], []

    def needle(o, d, l, w, col):
        d = d / np.linalg.norm(d); s = np.cross(d, r.standard_normal(3)); s /= np.linalg.norm(s); b = len(p)
        m = o + d * l * .55 + np.array([0, -.06 * l, 0]); e = o + d * l + np.array([0, -.22 * l, 0]); nn = d * .85 + np.array([0, .5, 0])
        p.extend([o, m - s * w * .5, m + s * w * .5, e]); n.extend([nn] * 4); c.extend([col] * 4); f.extend([(b, b + 1, b + 2), (b + 1, b + 3, b + 2)])
    wob = [r.normal(0, .02) for _ in range(4)]
    line = lambda u: np.array([L * u, wob[0] * math.sin(3 * u) + wob[1] * math.sin(7 * u), wob[2] * math.sin(4 * u) + wob[3] * math.sin(6 * u)]) * np.array([1, L, L])
    # The wood: a thin three-sided rod.
    for k in range(9):
        o = line(k / 8)
        for q in range(3):
            v = np.array([0, math.cos(q * TAU / 3), math.sin(q * TAU / 3)]); p.append(o + v * (.0030 - .0018 * k / 8)); n.append(v); c.append((.20, .145, .095))
    for k in range(8):
        for q in range(3):
            a, b = k * 3 + q, k * 3 + (q + 1) % 3; f.extend([(a, a + 3, b), (b, a + 3, b + 3)])
    x = .03; g = np.array([.155, .245, .055])
    while x < .80:
        o = line(x / 1.0); up = r.standard_normal(3); up[0] *= .3; up /= np.linalg.norm(up); tone = r.uniform(.80, 1.2)
        for _ in range(int(r.uniform(20, 32))):
            v = r.standard_normal(3); v /= np.linalg.norm(v); v = v + up * .9 + np.array([.25, 0, 0])
            needle(o, v, r.uniform(.028, .046), .0029, g * tone * r.uniform(.8, 1.2) * np.array([r.uniform(.9, 1.15), 1, 1]))
        x += r.uniform(.026, .046) * .55 / L
    for q in np.linspace(.80, 1.0, 34):
        v = r.standard_normal(3); v /= np.linalg.norm(v); needle(line(q), v + np.array([.9, 0, 0]), r.uniform(.022, .036), .0026, g * r.uniform(.95, 1.3))
    p = np.array(p, np.float32)
    return dict(p=p, n=np.array(n, np.float32), c=np.array(c, np.float32), f=np.array(f, np.int32), length=L)


# ---------------------------------------------------------------- trees

def stem(r, H, r0, lean, wave=.0, top=.985, n=12):
    a = r.uniform(0, TAU); q = np.linspace(0, 1, n); w = r.uniform(0, TAU)
    x = lean * H * q ** 1.6; s = wave * H * np.sin(q * 5 + w) * q
    P = np.stack([x * math.cos(a) - s * math.sin(a), H * top * q, x * math.sin(a) + s * math.cos(a)], 1)
    R = r0 * ((1 - q) ** .85 * .97 + .03); R[0] *= 1.28
    return P, R


def on(P, y):
    k = int(np.clip(np.searchsorted(P[:, 1], y) - 1, 0, len(P) - 2)); f = (y - P[k, 1]) / (P[k + 1, 1] - P[k, 1])
    return P[k] + (P[k + 1] - P[k]) * f


def conifer(seed, sp, H, wide, base, count, ragged, lean, r0, old, mid, young, pitch, power, holes=0., wave=0., foot=.25):
    """Boughs round a stem by the golden angle. `wide`: the lowest boughs' reach; `pitch`: how they stand at the foot and at the top."""
    r = np.random.default_rng(seed); P, R = stem(r, H, r0, lean, wave); boughs = []
    sun = r.uniform(0, TAU); gaps = [(r.uniform(.05, .85), r.uniform(0, TAU), r.uniform(.05, .11), r.uniform(.5, .9)) for _ in range(int(holes * 10))]
    for q in range(count):
        f = min(max((q + .5 + r.normal(0, 1.6)) / count, .002), .998); y = base + (H * .975 - base) * f ** .86; k = (y - base) / (H - base)
        az = q * 2.39996 + r.normal(0, .28)
        if any(abs(k - g[0]) < g[2] and math.cos(az - g[1]) > g[3] for g in gaps):
            continue
        L = wide * (1 - k) ** power * (foot + (1 - foot) * min(k * 5, 1)) * (1 + .13 * math.cos(az - sun)) * (1 + r.normal(0, ragged)) + .10 + .006 * H
        if r.random() < ragged * .30:
            L *= .55
        L = max(L, .20)
        name = young if L < BOUGH_LENGTH[mid] * .60 or k > .86 else mid if L < BOUGH_LENGTH[old[0]] * .72 else old[r.integers(len(old))]
        s = L / BOUGH_LENGTH[name]
        boughs.append((name, at(on(P, y), turn(az, pitch[0] + (pitch[1] - pitch[0]) * k ** 1.3 + r.normal(0, .09), r.normal(0, .12)), s)))
    # The leader.
    for a in range(4):
        boughs.append((young, at(on(P, H * (.945 + .008 * a)), turn(a * 2.4 + .4, .95, r.uniform(-3, 3)), (.024 - .003 * a) * H / BOUGH_LENGTH[young])))
    boughs.append((young, at(on(P, H * .945), turn(0, 1.5, 0), .052 * H / BOUGH_LENGTH[young])))
    return dict(species=sp, height=H, wood=[(P, R)], boughs=boughs, bark={SPRUCE: "spruceBark", LARCH: "larchBark", AROLLA: "larchBark"}[sp])


def broadleaf(seed, H, crown, base, lobes, per, names, bark, r0, lean=.02, slim=1.0, light=0.):
    """A stem that forks into limbs, a cloud of boughs round the end of each: gaps between the clouds, light through the edges."""
    r = np.random.default_rng(seed); wood, boughs = [], []
    P, R = stem(r, H * .72, r0, lean, .012, 1., 10); R = r0 * (1 - .72 * np.linspace(0, 1, 10)) * np.r_[1.3, 1.05, np.ones(8)]
    wood.append((P, R)); c = np.array([P[-1, 0] * .6, base + (H - base) * .50, P[-1, 2] * .6]); rad = np.array([crown, (H - base) * .54, crown * slim])
    ends = []
    for k in range(lobes):
        y = 1 - 2 * (k + .5) / lobes; y = y * .94 + .06; a = k * 2.39996 + r.normal(0, .35); q = math.sqrt(max(1 - y * y, 0))
        if k == 0: y, q = .92, .1                               # the middle is the highest
        v = np.array([math.cos(a) * q, y, math.sin(a) * q]) * r.uniform(.50, .74) * np.array([1, 1.12 if k == 0 else 1 - .22 * max(y, 0) * q, 1])
        e = c + v * rad; start = on(P, np.clip(e[1] - (.55 + .6 * q) * crown * r.uniform(.6, 1), base * .75, H * .70))
        m = (start + e) / 2 + np.array([0, .10 * crown, 0]) + r.normal(0, .05 * crown, 3)
        t = np.linspace(0, 1, 7)[:, None]; Q = start * (1 - t) ** 2 + 2 * m * t * (1 - t) + e * t ** 2
        wood.append((Q, np.linspace(r0 * .36, r0 * .07, 7))); ends.append((e, v, Q))
    for e, v, Q in ends:
        size = r.uniform(.40, .56)
        for q in range(per):
            d = r.standard_normal(3); d /= np.linalg.norm(d); out = v / np.linalg.norm(v)
            if d @ out < -.35:
                d = -d
            if d[1] < -.55:
                d[1] *= -.5
            root = Q[r.integers(3, 7)] + d * rad * size * r.uniform(.02, .38); L = np.linalg.norm(rad * d) * size * r.uniform(.75, 1.15)
            name = names[r.integers(len(names))]
            az, pt = math.atan2(d[2], d[0]), math.asin(np.clip(d[1] / np.linalg.norm(d), -1, 1)) * .75
            L = float(np.clip(L, .09 * H, .17 * H)); boughs.append((name, at(root, turn(az, pt, r.normal(0, .5)), L / BOUGH_LENGTH[name])))
    # A few inside, so the sky doesn't show straight through.
    for q in range(int(lobes * per * light)):
        d = r.standard_normal(3); d /= np.linalg.norm(d); name = names[r.integers(len(names))]
        boughs.append((name, at(c + d * rad * r.uniform(.1, .5), turn(r.uniform(0, TAU), r.uniform(-.3, .7), r.normal(0, .5)), .15 * H / BOUGH_LENGTH[name])))
    return dict(species=BROADLEAF, height=H, wood=wood, boughs=boughs, bark=bark)


def shrub(seed, sp, H, wide, count, names, rise, bark, long=.62):
    """Many stems from one foot, the outer ones lying lower; boughs up each of them."""
    r = np.random.default_rng(seed); wood, boughs = [], []
    for k in range(count):
        q = math.sqrt((k + .5) / count); a = k * 2.39996 + r.normal(0, .3)
        up = 1.45 - (1.45 - rise) * q + r.normal(0, .08); reach = (H * math.sin(up) + wide * math.cos(up)) * r.uniform(.72, 1.05) * (.9 if q < .3 else 1)
        foot = np.array([math.cos(a), 0, math.sin(a)]) * wide * .16 * q; name = names[r.integers(len(names))]; L = reach * long
        d = turn(a, up)[:, 0]
        o = foot + d * max(reach - L, 0) * .55
        o[1] = max(o[1], .02)
        boughs.append((name, at(o, turn(a, up * .90, r.normal(0, .5)), L / BOUGH_LENGTH[name])))
        wood.append((np.stack([foot, o + d * .05, o + d * L * .4]), np.array([.011, .008, .004]) * H))
        if k % 2 or sp == MUGO:                                # filling the foot
            boughs.append((name, at(foot + d * .05, turn(a + r.normal(0, .6), up * .55, r.normal(0, .5)), L * .72 / BOUGH_LENGTH[name])))
    return dict(species=sp, height=H, wood=wood, boughs=boughs, bark=bark)


SP = dict(old=("spruceOld", "spruceOld2"), mid="spruceMid", young="spruceYoung"); LA = dict(old=("larchOld",), mid="larchMid", young="larchYoung")
AR = dict(old=("arollaOld",), mid="arollaMid", young="arollaMid")
# name -> (heights it stands for in the app, plan)
TREES = {
    "spruceA": ((11, 99), lambda: conifer(61, SPRUCE, 25., 3.6, 1.2, 250, .13, .008, .27, **SP, pitch=(-.32, .62), power=.70, holes=.3)),
    "spruceB": ((11, 99), lambda: conifer(62, SPRUCE, 22., 3.0, 2.6, 200, .22, .014, .24, **SP, pitch=(-.40, .55), power=.66, holes=.6)),
    "spruceC": ((11, 99), lambda: conifer(63, SPRUCE, 28., 4.0, 1.6, 260, .16, .006, .30, **SP, pitch=(-.38, .60), power=.78, holes=.4)),
    "spruceD": ((0, 11), lambda: conifer(64, SPRUCE, 8.5, 2.2, .25, 120, .14, .010, .10, **SP, pitch=(-.12, .75), power=.95, foot=.75)),
    "spruceE": ((0, 11), lambda: conifer(65, SPRUCE, 6.0, 1.45, .15, 90, .20, .015, .07, **SP, pitch=(-.05, .80), power=.85, foot=.7, holes=.3)),
    "larchA": ((9, 99), lambda: conifer(71, LARCH, 21., 3.4, 3.4, 150, .26, .016, .25, **LA, pitch=(-.12, .60), power=.70, holes=.9, wave=.004)),
    "larchB": ((9, 99), lambda: conifer(72, LARCH, 18., 3.6, 2.6, 130, .32, .028, .26, **LA, pitch=(-.05, .55), power=.60, holes=1.1, wave=.008)),
    "larchC": ((0, 9), lambda: conifer(73, LARCH, 7.5, 1.7, .5, 85, .22, .02, .08, **LA, pitch=(.05, .75), power=.85, foot=.7, holes=.4)),
    "arollaA": ((7, 99), lambda: conifer(81, AROLLA, 14., 2.6, 1.8, 105, .20, .015, .24, **AR, pitch=(-.02, .70), power=.52, holes=.5, foot=.5)),
    "arollaB": ((0, 99), lambda: conifer(82, AROLLA, 9., 2.0, .8, 75, .26, .030, .17, **AR, pitch=(.05, .75), power=.50, holes=.6, wave=.01, foot=.6)),
    "ashTree": ((2.5, 99), lambda: broadleaf(91, 13., 4.3, 2.4, 19, 9, ("ashA", "ashB"), "leafBark", .19, light=.15)),
    "ovalTree": ((2.5, 99), lambda: broadleaf(92, 11., 4.1, 2.0, 18, 9, ("ovalA", "ovalB"), "leafBark", .20, light=.12)),
    "slimTree": ((2.5, 99), lambda: broadleaf(93, 14., 3.0, 2.2, 18, 8, ("ashB", "ashA"), "leafBark", .15, .035, .9, light=.10)),
    "mugoLow": ((0, 99), lambda: shrub(95, MUGO, 1.7, 1.9, 26, ("mugoA", "mugoB"), .25, "larchBark", .80)),
    "mugoHigh": ((0, 99), lambda: shrub(96, MUGO, 2.3, 1.7, 24, ("mugoA", "mugoB"), .45, "larchBark", .80)),
    "hazel": ((0, 99), lambda: shrub(97, BUSH, 2.3, 1.7, 34, ("ovalA", "ovalB"), .40, "leafBark")),
    "alder": ((0, 99), lambda: shrub(98, BUSH, 2.0, 1.9, 34, ("ashB", "ashA"), .30, "leafBark")),
}


def plan(name):
    """With `height` and `half`, how high and how wide it has really grown, by its boughs' own reach (merge.py's extents.json)."""
    t = TREES[name][1](); t["name"] = name; t["range"] = TREES[name][0]
    ext = json.loads((Path(__file__).resolve().parents[2] / ".cache" / "plants" / "extents.json").read_text()); top, side = [], []
    for b, M in t["boughs"]:
        q = np.c_[np.array(ext[b]), np.ones(len(ext[b]))] @ np.asarray(M).T
        top.append(q[:, 1].max()); side.append(np.hypot(q[:, 0], q[:, 2]).max())
    t["height"] = float(np.max(top)); t["half"] = float(np.percentile(side, 99))
    return t


# ---------------------------------------------------------------- the ground's plants

def strip(seed, items, width=1.0, deep=.26):
    """`items`: (parts, how many, smallest and largest size, tint, how far they may lean); set thickest in the middle, thin at both ends."""
    r = np.random.default_rng(seed); out = []
    for parts, count, (lo, hi), col, lean in items:
        for k in range(count):
            x = np.clip(r.normal(0, .24) if k % 3 == 0 else r.uniform(-.47, .47), -.46, .46) * width; z = r.uniform(-.5, .5) * deep
            s = r.uniform(lo, hi) * (1 - .55 * (2 * abs(x / width)) ** 2.5)
            g = tint(r, .10, .05)
            n = parts[r.integers(len(parts))]; R = turn(r.uniform(0, TAU), r.normal(0, lean), r.normal(0, lean)) * s
            out.append((n, None, np.array([x, -.012, z]) - R @ np.array(MIDDLE.get(n, (0, 0, 0))), R, tuple(a * b for a, b in zip(g, col))))
    return out, []


# Where a plant's own middle is, if its scan has it elsewhere.
MIDDLE = {"heath0": (-.24, 0, 0)}
GA, GB = [f"grassA{k}" for k in range(8)], [f"grassB{k}" for k in range(5)]
TALL = ["grassA8", "grassA9", "grassA10", "grassB4", "grassB3", "grassB2"]
FRESH, DRY, STRAW = (.86, 1.02, .80), (1.0, 1.0, 1.0), (.74, .86, .66)
TUFTS = {
    "grass": lambda: strip(1, [(GA, 54, (1.0, 1.7), FRESH, .10), (TALL, 30, (1.0, 1.6), FRESH, .14)]),
    "grass2": lambda: strip(2, [(GB, 60, (1.0, 1.7), FRESH, .12), (TALL, 20, (1.1, 1.7), FRESH, .16), (["weed0", "weed1", "weed2"], 8, (1., 1.6), FRESH, .1)]),
    "flowers": lambda: strip(3, [(GA + GB, 54, (.9, 1.5), FRESH, .12), (["dandelion0", "dandelion1", "dandelion2"], 9, (1.2, 1.9), DRY, .08), (TALL, 10, (1., 1.5), FRESH, .14)]),
    "flowers2": lambda: strip(4, [(GB + GA, 54, (.9, 1.5), FRESH, .12), ([f"celandine{k}" for k in range(5)], 12, (1.2, 1.9), DRY, .1), (TALL, 10, (1., 1.5), FRESH, .14)]),
    "sedge": lambda: strip(5, [(["dry" + x for x in GB], 60, (1.0, 1.7), STRAW, .12), (["dry" + x for x in TALL], 26, (.9, 1.5), STRAW, .18)]),
    "herbs": lambda: strip(6, [([f"nettle{k}" for k in (0, 1, 4, 5)], 34, (1.6, 2.8), DRY, .08), (GA, 16, (1.0, 1.6), FRESH, .1), (["weed0", "weed1"], 8, (1.4, 2.2), DRY, .1)]),
    "fern": lambda: strip(7, [([f"fern{k}" for k in range(4)], 9, (.70, 1.05), DRY, .16), (GA, 12, (.8, 1.2), FRESH, .1)], deep=.34),
    "heath": lambda: strip(8, [(["heath0"], 34, (.9, 1.5), DRY, .25), (["dry" + x for x in GB], 12, (.7, 1.1), DRY, .1)]),
}
