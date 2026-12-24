"""Prints the kit: colour, stitching and weave for jersey, shorts, socks and mitts, all from places on the standing body.

python paint.py <build dir> [jacket]   reads kit.npz and flat.npz (jacket.npz, flat_jacket.npz); writes kit_color/normal/rough/ao .jpg and kit_ao.npz (per vertex)
"""
import os, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont
from bake import Canvas, sky, step, noise, fbm, srgb, linear, hexc, save
from human import SRC
from posing import Rider, unit
from kit import SLEEVE, SHORTS, SOCK, COLLAR
import cloth

NAVY, MIDNIGHT, INK = linear(hexc("103762")), linear(hexc("152340")), linear(hexc("17192b"))
W1, W2, W3, CYAN, WHITE = linear(hexc("ffc04a")), linear(hexc("fb8327")), linear(hexc("dd4334")), linear(hexc("12aed0")), linear(hexc("ecebe6"))
BLACK = np.array([0.0125, 0.0128, 0.0145], np.float32)
def warm(t): t = np.clip(t, 0, 1)[:, None]; return np.where(t < 0.5, W1 + (W2 - W1) * t * 2, W2 + (W3 - W2) * (t * 2 - 1))
def lerp(c, d, k): return c + (np.asarray(d) - c) * k[:, None]
def line(x, half, soft=0.0008): return 1 - step(half - soft, half + soft, abs(x))
def band(x, a, b, soft=0.0008): return step(a - soft, a + soft, x) * (1 - step(b - soft, b + soft, x))


class Text:
    """Words, to be looked up in metres about their middle."""
    def __init__(self, text, height, font="/System/Library/Fonts/Avenir Next.ttc", index=8, track=0.0, slant=0.0, px=220):
        f = ImageFont.truetype(font, px, index=index); x, w = 60, []
        for c in text: w.append(x); x += f.getlength(c) + track * px
        im = Image.new("L", (int(x + 60), int(px * 1.6))); g = ImageDraw.Draw(im)
        for c, q in zip(text, w): g.text((q, px * 0.2), c, 255, font=f)
        b = im.getbbox(); im = im.crop((b[0] - 4, b[1] - 4, b[2] + 4, b[3] + 4)); self.a = np.asarray(im, np.float32) / 255; self.k = (b[3] - b[1]) / height; self.slant = slant
        self.width = (b[2] - b[0]) / self.k
    def __call__(self, u, v):
        h, w = self.a.shape; x = (u + v * self.slant) * self.k + w / 2; y = h / 2 - v * self.k
        from scipy.ndimage import map_coordinates
        return map_coordinates(self.a, [y - 0.5, x - 0.5], order=1, mode="constant")


def monogram(u, v, size=1.0, w=0.0055):
    """The app's CJ, 7 cm across at size 1: how much of each place it covers."""
    p = np.stack([u, v], 1) / size
    def seg(a, b): a, b = np.array(a), np.array(b); t = np.clip(((p - a) @ (b - a)) / ((b - a) @ (b - a)), 0, 1); return np.linalg.norm(p - a - t[:, None] * (b - a), axis=1)
    c, r, gap = np.array([-0.024, 0]), 0.028, 0.75; d = p - c; C = abs(np.linalg.norm(d, axis=1) - r); e = [c + r * np.array([np.cos(gap), s * np.sin(gap)]) for s in (1, -1)]
    C = np.where(abs(np.arctan2(d[:, 1], d[:, 0])) < gap, np.minimum(np.linalg.norm(p - e[0], axis=1), np.linalg.norm(p - e[1], axis=1)), C)
    jx, hy, hr = 0.034, -0.012, 0.016; S = seg((jx, 0.030), (jx, hy)); q = p - np.array([jx - hr, hy])
    H = np.where(q[:, 1] <= 0, abs(np.linalg.norm(q, axis=1) - hr), np.minimum(np.linalg.norm(p - [jx, hy], axis=1), np.linalg.norm(p - [jx - 2 * hr, hy], axis=1)))
    return 1 - step(-0.0008, 0.0008, (np.minimum(np.minimum(C, S), H) - w) * size)


class Kit:
    def __init__(self, d, S=2048, src="kit", flat="flat"):
        self.d, self.r = d, Rider(); kit, flat = np.load(d + f"/{src}.npz"), np.load(d + f"/{flat}.npz"); self.names = [k[:-3] for k in flat.files if k.endswith(".uv")]
        self.parts = {k: dict(uv=flat[k + ".uv"], T=kit[k + ".T"], rest=kit[k + ".rest"], x=kit[k + ".x"], rim=kit[k + ".rim"], W=kit[k + ".W"]) for k in self.names}
        self.c = Canvas(S, float(flat["side"]), self.parts)
    def limb(self, p, a, b):
        """Metres down the limb a-b of the nearer side, and the angle about it: 0 inside, pi / 2 in front, pi outside."""
        J = self.r.J; s = np.where(p[:, 0] >= 0, 1.0, -1.0); q = p * np.stack([s, s * 0 + 1, s * 0 + 1], 1); A, B = J[a + ".R"], J[b + ".R"]; d = unit(B - A); q = q - A; t = q @ d; q = q - t[:, None] * d
        f = np.array([0, 0, -1.0]); f = unit(f - f @ d * d); i = np.cross(f, d); return t, np.arctan2(q @ f, q @ i), s
    def ambient(self, others):
        """Sky each point of the cloth sees in the riding pose, past everything else on him."""
        V, T, o = [], [], 0
        for v, t in others: V.append(v); T.append(t + o); o += len(v)
        V, T = np.concatenate(V), np.concatenate(T); out = {}
        for k, p in self.parts.items(): out[k] = sky(V, T, p["x"], cloth.vnormals(p["x"], p["T"]), lift=0.004, far=0.30)
        return out

    # Weaves and stitches, as heights in metres.
    @staticmethod
    def hexes(u, v, a):
        """0 in the middle of each hole of a mesh with holes `a` apart, 1 on the threads."""
        x, y = u / a, v / (a * 0.8660254); r = np.floor(y); best = np.full(len(u), 9.0, np.float32)
        for k in (0, 1): yy = r + k; xx = np.round(x - 0.5 * (yy % 2)) + 0.5 * (yy % 2); best = np.minimum(best, np.hypot(x - xx, (y - yy) * 0.8660254))
        return step(0.18, 0.42, best)
    @staticmethod
    def seam(c, i, dist, along, colour=None, width=0.0026):
        """A flatlock seam: a raised tape with stitches across it, in a groove."""
        t = 1 - step(width * 0.7, width * 1.2, abs(dist)); st = 0.5 + 0.5 * np.sin(along * 2 * np.pi / 0.0030); c.h[i] += 0.00035 * t * (0.55 + 0.45 * st) - 0.00030 * np.exp(-((abs(dist) - width * 1.9) / 0.0016) ** 2)
        c.rgb[i] *= (1 - 0.35 * np.exp(-((abs(dist) - width * 1.5) / 0.0011) ** 2))[:, None]
        if colour is not None: c.rgb[i] = lerp(c.rgb[i], colour, t * (0.45 + 0.35 * st))
    @staticmethod
    def hem(c, i, rim, depth, along, stitches=True):
        """The cloth turned under at an edge and sewn down `depth` up from it."""
        c.h[i] += 0.0005 * (1 - step(depth - 0.0012, depth + 0.0012, rim)) - 0.0004 * np.exp(-((rim - depth) / 0.0012) ** 2); c.rgb[i] *= (1 - 0.30 * np.exp(-((rim - depth) / 0.0010) ** 2))[:, None]
        c.ao[i] *= 1 - 0.35 * np.exp(-rim / 0.0016)
        if stitches: c.h[i] += 0.00022 * line(rim - depth + 0.0022, 0.0006) * (0.5 + 0.5 * np.sin(along * 2 * np.pi / 0.0032))

    def jersey(self):
        c, k = self.c, "jersey"; i = c.at[k]; p = c.on(k, self.parts[k]["rest"]); x, y, z = p.T; f = c.flat(k); rim = c.on(k, self.parts[k]["rim"]); arm = c.on(k, self.parts[k]["W"][:, [12, 13, 14, 15, 16, 17]].sum(1))
        t, th, s = self.limb(p, "upperarm01", "lowerarm01"); mid = np.interp(y, [0.95, 1.10, 1.30, 1.40, 1.50], [0.005, 0.012, 0.012, 0.0, -0.005]); back = z > mid
        sl = step(0.004, 0.016, t) * step(0.25, 0.45, arm)                       # the sleeve
        u = np.where(back, x, -x)                                                 # to the right, as seen
        tone = fbm(p * 26, 3, 4); rgb = np.repeat(NAVY[None], len(i), 0)
        # Contour lines of a mountain, tone on tone.
        hill = fbm(np.stack([x, y * 1.15, z * 0.4], 1) * 5.5, 4, 11) * 4.5; g = abs(hill - np.round(hill)); rgb = lerp(rgb, NAVY * 1.75 + 0.004, (1 - step(0.035, 0.075, g)) * 0.55)
        rgb = lerp(rgb, NAVY * 0.62, step(1.42, 1.50, y) * 0.5)
        # Side panels of open mesh.
        side = 1 - step(0.034, 0.0375, abs(z - mid) + 0.10 * step(1.30, 1.42, y)); side = side * (1 - sl) * step(0.06, 0.10, abs(x)); hx = self.hexes(f[:, 0], f[:, 1], 0.0032)
        rgb = lerp(rgb, MIDNIGHT * 0.9, side)
        # The band round the chest, amber above and red below, with the cyan line under it.
        yb = y + 0.0; w = band(yb, 1.292, 1.392) * (1 - sl); rgb = lerp(rgb, warm(1 - (yb - 1.292) / 0.100), w); rgb = lerp(rgb, CYAN, band(yb, 1.2770, 1.2835) * (1 - sl))
        # Sleeve: warm cuff, cyan line above it.
        d = SLEEVE - t; rgb = lerp(rgb, warm(d / 0.034), band(d, -1, 0.034) * sl); rgb = lerp(rgb, CYAN, band(d, 0.040, 0.0445) * sl)
        word = Text("CYCLEJAMES", 0.030, track=0.05, slant=0.10); fr = (~back) & (sl < 0.5)
        a = np.where(fr, word(u, y - 1.342), 0) + np.where(back & (sl < 0.5), Text("CYCLEJAMES", 0.036, track=0.05, slant=0.10)(u, y - 1.342), 0); rgb = lerp(rgb, WHITE, np.clip(a, 0, 1) * 0.96)
        rgb = lerp(rgb, WHITE, np.where(back & (sl < 0.5), monogram(u, y - 1.222, 1.05), 0) * 0.96)
        rgb = lerp(rgb, WHITE, np.where(fr & (x > 0), 0, 0) + np.where(fr, monogram(u - 0.062, y - 1.243, 0.42), 0) * 0.96)
        w7 = Text("STELVIO  2758 m", 0.0085, track=0.10, index=5); rgb = lerp(rgb, WHITE, np.where(back & (sl < 0.5), w7(u, y - 1.413), 0) * 0.85)
        # Collar.
        n = (COLLAR[0] - p) @ COLLAR[1]; col = (1 - step(0.0215, 0.0230, n)) * (arm < 0.2); rgb = lerp(rgb, W3 * 0.95, col)
        c.rgb[i] = rgb * (1 + 0.05 * tone)[:, None]
        c.rough[i] = 0.62 + 0.05 * tone + 0.06 * side
        c.h[i] += 0.00016 * hx * side + 0.00003 * noise(np.stack([f[:, 0] / 0.0016, f[:, 1] / 0.0030, f[:, 0] * 0], 1), 5); c.rgb[i] *= (1 - 0.45 * side * (1 - hx))[:, None]
        # Pockets: elastic and a reflective strip along the top, seams down between them, the load's own creases.
        pk = back & (sl < 0.5) & (abs(x) < 0.150); top = 0.988 + 0.168 - 0.010 * (abs(x) / 0.14) ** 2; q = y - top; ins = pk & (q < 0.004)
        el = np.where(pk, band(q, -0.013, 0.0), 0); c.rgb[i] = lerp(c.rgb[i], NAVY * 0.7, el); c.h[i] += 0.0010 * np.where(pk, step(0.0008, -0.0008, q), 0) + 0.00025 * el * np.sin(x * 2 * np.pi / 0.0045)
        c.ao[i] *= 1 - 0.55 * np.where(pk, np.exp(-np.clip(q, 0, 1) / 0.0045) * (q > -0.0006), 0); c.rgb[i] *= (1 - 0.5 * np.where(pk, np.exp(-np.clip(q, 0, 1) / 0.0022) * (q > -0.0004), 0))[:, None]
        ref = np.where(pk, band(q, -0.0205, -0.0165), 0); c.rgb[i] = lerp(c.rgb[i], np.array([0.42, 0.43, 0.45]), ref); c.rough[i] = c.rough[i] * (1 - ref) + 0.30 * ref
        for xs in (-0.050, 0.050, -0.147, 0.147): m = np.where(back & (sl < 0.5) & (q < 0.0) & (abs(x - xs) < 0.02), 1, 0) > 0; self.seam(c, i[m], (x - xs)[m], y[m], width=0.0020)
        # Seams: sides, armholes, shoulders.
        body = sl < 0.5; near = body & (abs(x) > 0.06) & (y < 1.47); m = near & (abs(abs(z - mid) - 0.036 + 0.10 * step(1.30, 1.42, y)) < 0.014) & (side < 2) & (y < 1.36); self.seam(c, i[m], (abs(z - mid) - 0.036 + 0.10 * step(1.30, 1.42, y))[m], y[m], width=0.0016)
        m = (abs(t - 0.010) < 0.014) & (arm > 0.18); self.seam(c, i[m], (t - 0.010)[m], th[m] * 0.055)
        # The zip, in its placket.
        m = fr & (abs(x) < 0.03); zx = x[m]; zi = i[m]; teeth = 0.5 + 0.5 * np.sign(np.sin(y[m] * 2 * np.pi / 0.0026)) * np.sign(zx); c.h[zi] += 0.0006 * line(zx, 0.0075) + 0.0007 * line(zx, 0.0024) * (0.4 + 0.6 * teeth)
        c.rgb[zi] = lerp(c.rgb[zi], np.array([0.02, 0.02, 0.022]), line(zx, 0.0040)); c.rgb[zi] = lerp(c.rgb[zi], np.array([0.30, 0.30, 0.32]), line(zx, 0.0020) * (0.35 + 0.65 * teeth)); c.rough[zi] = c.rough[zi] * (1 - line(zx, 0.0024)) + 0.34 * line(zx, 0.0024)
        c.rgb[zi] *= (1 - 0.4 * np.exp(-((abs(zx) - 0.0085) / 0.0013) ** 2))[:, None]
        # Edges: a silicone gripper behind, a laser-cut cuff.
        hemline = body & (n > 0.06); m = hemline & (rim < 0.03); self.hem(c, i[m], rim[m], 0.016, x[m] + z[m]); m = (sl > 0.5) & (rim < 0.03); self.hem(c, i[m], rim[m], 0.026, th[m] * 0.05, False); m = (n < 0.05) & (rim < 0.03) & (arm < 0.2); self.hem(c, i[m], rim[m], 0.0215, x[m])

    def jacket(self):
        """A light shell: orange nylon with a fine ripstop grid, navy sides and cuffs, a black zip, one bright strip that throws light back."""
        c, k = self.c, "jacket"; i = c.at[k]; p = c.on(k, self.parts[k]["rest"]); x, y, z = p.T; f = c.flat(k); rim = c.on(k, self.parts[k]["rim"]); arm = c.on(k, self.parts[k]["W"][:, [12, 13, 14, 15, 16, 17]].sum(1)); n = (COLLAR[0] + COLLAR[1] * 0.024 - p) @ COLLAR[1]
        t, th, s = self.limb(p, "upperarm01", "lowerarm01"); tf, thf, _ = self.limb(p, "lowerarm01", "wrist"); L = np.linalg.norm(self.r.J["wrist.R"] - self.r.J["lowerarm01.R"]); cuff = np.where(arm > 0.5, L - 0.002 - tf, 1.0)
        mid = np.interp(y, [0.95, 1.10, 1.30, 1.40, 1.50], [0.005, 0.012, 0.012, 0.0, -0.005]); back = z > mid; sl = ((t > 0.010) & (arm > 0.35)).astype(float); u = np.where(back, x, -x); fr = (~back) & (sl < 0.5); bk = back & (sl < 0.5)
        ORANGE = linear(hexc("f4581c")); tone = fbm(p * 22, 3, 21); rgb = np.repeat(ORANGE[None], len(i), 0); body = 1 - sl
        side = (1 - step(0.032, 0.0345, abs(z - mid) + 0.12 * step(1.28, 1.42, y))) * body * step(0.06, 0.10, abs(x)); under = step(0.50, 0.56, np.cos(np.where(tf > 0, thf, th))) * sl; dark = np.maximum(side, under); rgb = lerp(rgb, NAVY * 0.85, dark)
        rgb = lerp(rgb, CYAN, np.where(fr | bk, band(abs(z - mid) + 0.12 * step(1.28, 1.42, y), 0.0350, 0.0385) * step(0.06, 0.10, abs(x)), 0))
        # Nylon: the ripstop's thicker threads every 5 mm, and the crinkles of cloth that lives rolled up in a pocket.
        g = np.minimum(abs((f[:, 0] / 0.0050) % 1 - 0.5), abs((f[:, 1] / 0.0050) % 1 - 0.5)); rip = 1 - step(0.035, 0.085, g); c.h[i] += 0.00007 * rip + 0.00004 * noise(np.stack([f[:, 0] / 0.0013, f[:, 1] / 0.0013, f[:, 0] * 0], 1), 15); rgb = rgb * (1 + 0.10 * rip)[:, None]
        q = np.stack([f[:, 0], f[:, 1], f[:, 0] * 0], 1); w = q + 0.010 * np.stack([noise(q * 24, 51), noise(q * 24, 52), q[:, 0] * 0], 1); cr = sum(a * (1 - 2 * abs(noise(w * k2 + 3.7 * m, 60 + m))) for m, (k2, a) in enumerate(((17, 1.0), (31, 0.6), (58, 0.32)))); calm = step(0.0, 0.030, rim); c.h[i] += 0.00075 * cr * (0.35 + 0.65 * calm)
        white = np.where(bk, monogram(u, y - 1.268, 1.30), 0) + np.where(bk, Text("CYCLEJAMES", 0.0270, track=0.06, slant=0.10)(u, y - 1.372), 0) + np.where(fr, monogram(u - 0.066, y - 1.335, 0.46), 0); rgb = lerp(rgb, WHITE, np.clip(white, 0, 1) * 0.97)
        c.rgb[i] = rgb * (1 + 0.05 * tone)[:, None]; c.rough[i] = 0.60 + 0.05 * tone + 0.05 * dark
        # What throws light back: a strip over the tail, and one round each forearm.
        ref = np.where(bk, band(y, 1.028, 1.043), 0) + band(cuff, 0.060, 0.070) * sl; c.rgb[i] = lerp(c.rgb[i], np.array([0.46, 0.47, 0.49]), np.clip(ref, 0, 1) * 0.95); c.rough[i] = c.rough[i] * (1 - ref) + 0.28 * ref
        # Seams: armholes, sides, the yoke across the back, the collar's foot.
        m = (abs(t - 0.010) < 0.014) & (arm > 0.18); self.seam(c, i[m], (t - 0.010)[m], th[m] * 0.055, width=0.0022); e = abs(z - mid) + 0.12 * step(1.28, 1.42, y) - 0.0335; m = (body > 0.5) & (abs(x) > 0.06) & (abs(e) < 0.014) & (y < 1.36); self.seam(c, i[m], e[m], y[m], width=0.0016)
        e = y - 1.412 - 0.10 * x * x; m = bk & (abs(e) < 0.014); self.seam(c, i[m], e[m], x[m], width=0.0020); m = (abs(n - 0.044) < 0.014) & (arm < 0.2); self.seam(c, i[m], (n - 0.044)[m], x[m], width=0.0018)
        # Collar edge, elastic cuffs and hem.
        col = (1 - step(0.0085, 0.0095, n)) * (arm < 0.2); c.rgb[i] = lerp(c.rgb[i], NAVY * 0.7, col); el = (1 - step(0.0190, 0.0200, cuff)) * sl; c.rgb[i] = lerp(c.rgb[i], MIDNIGHT * 0.6, el); c.h[i] += 0.00045 * el * np.sin(thf * 0.030 * 2 * np.pi / 0.0038); c.rough[i] = c.rough[i] * (1 - el) + 0.75 * el
        hem = (body > 0.5) & (n > 0.10); hd = np.where(hem, rim, 1.0); hd = np.where(hem & (abs(x) < 0.03) & fr, np.maximum(hd, y - y[fr].min()), hd); el = 1 - step(0.0155, 0.0165, hd); c.rgb[i] = lerp(c.rgb[i], MIDNIGHT * 0.7, el); c.h[i] += 0.00030 * el * np.sin((x + z) * 2 * np.pi / 0.0050); m = hd < 0.03; self.hem(c, i[m], hd[m], 0.016, (x + z)[m]); m = cuff < 0.035; self.hem(c, i[m], cuff[m], 0.0195, thf[m] * 0.03); c.ao[i] *= 1 - 0.3 * np.exp(-rim / 0.0016)
        # The zip: tape, teeth, and a flap sewn down each side.
        m = (~back) & (abs(x) < 0.035) & (body > 0.5); zx, zi = x[m], i[m]; teeth = 0.5 + 0.5 * np.sign(np.sin(y[m] * 2 * np.pi / 0.0032)) * np.sign(zx); c.rgb[zi] = lerp(c.rgb[zi], np.array([0.016, 0.016, 0.018]), line(zx, 0.0075)); c.h[zi] += 0.0010 * line(zx, 0.0034) * (0.35 + 0.65 * teeth) - 0.0005 * band(abs(zx), 0.0036, 0.0070)
        c.rgb[zi] = lerp(c.rgb[zi], np.array([0.05, 0.05, 0.055]), line(zx, 0.0030) * teeth); c.rough[zi] = c.rough[zi] * (1 - line(zx, 0.0034)) + 0.32 * line(zx, 0.0034); c.h[zi] += 0.0004 * np.exp(-((abs(zx) - 0.0085) / 0.0012) ** 2); self.seam(c, zi, abs(zx) - 0.0125, y[m], width=0.0010); c.rough[zi] += 0.25 * band(abs(zx), 0.0034, 0.0075)

    def shorts(self):
        c, k = self.c, "shorts"; i = c.at[k]; p = c.on(k, self.parts[k]["rest"]); x, y, z = p.T; f = c.flat(k); rim = c.on(k, self.parts[k]["rim"]); t, th, s = self.limb(p, "upperleg01", "lowerleg01"); L = np.linalg.norm(self.r.J["lowerleg01.R"] - self.r.J["upperleg01.R"])
        d = L - SHORTS - t; tone = fbm(p * 30, 3, 9); rgb = np.repeat(BLACK[None], len(i), 0); out = step(0.62, 0.66, np.cos(th - np.pi) * 1.0) * step(0.30, 0.0, -d)
        leg = y < 0.93; out = np.where(leg, out, step(0.62, 0.66, np.cos(th - np.pi)))
        rgb = lerp(rgb, BLACK * 1.0 + np.array([0.004, 0.006, 0.012]), out)
        c.h[i] += 0.00010 * self.hexes(f[:, 0], f[:, 1], 0.0030) * out + 0.00002 * noise(np.stack([f[:, 0] / 0.0014, f[:, 1] / 0.0014, f[:, 0] * 0], 1), 6)
        # Gripper: a wide soft band with warm lines and the name on the outside.
        gr = band(d, -1, 0.052) * leg; rgb = lerp(rgb, MIDNIGHT * 0.55, gr); rgb = lerp(rgb, warm(0.15 + 0.85 * (d - 0.040) / 0.010), band(d, 0.0400, 0.0500) * leg); rgb = lerp(rgb, CYAN, band(d, 0.0535, 0.0560) * leg)
        rr = 0.062; ang = np.where(s > 0, th - np.pi, np.pi - th); ang = (ang + np.pi) % (2 * np.pi) - np.pi; u = -ang * rr                    # round the outside of the leg, to the right as seen from there
        w = Text("CYCLEJAMES", 0.0145, track=0.10); rgb = lerp(rgb, WHITE, np.where(leg, w(u, d - 0.021), 0) * 0.92); rgb = lerp(rgb, WHITE, np.where(leg, monogram(u, d - 0.105, 0.55), 0) * 0.92)
        c.rgb[i] = rgb * (1 + 0.06 * tone)[:, None]; c.rough[i] = 0.50 + 0.05 * tone + 0.10 * gr
        # Seams: the panel's two edges, up the middle, the inside of the leg, the seat pad's outline.
        e = np.arccos(np.clip(np.cos(th - np.pi), -1, 1)); m = abs(e - 0.876) < 0.35; self.seam(c, i[m], (e - 0.876)[m] * 0.075, t[m], BLACK * 2.2, 0.0018)
        # No seam up the middle behind: the pad's panel is one piece, sewn down at its sides.
        m = (z > 0.02) & (y > 0.83) & (y < 1.09); e2 = abs(x) - 0.078 - 0.018 * step(0.90, 1.05, y); m &= abs(e2) < 0.014; self.seam(c, i[m], e2[m], y[m], BLACK * 2.0, 0.0016); m = leg & (abs(th) < 0.35) & (d > 0.052); self.seam(c, i[m], th[m] * 0.07, t[m], BLACK * 2.0)
        self.hem(c, i, rim, 0.003, t, False); m = leg & (d < 0.07); self.seam(c, i[m], (d - 0.052)[m], th[m] * 0.065, BLACK * 2.0, 0.0016)

    def socks(self):
        c, k = self.c, "socks"; i = c.at[k]; p = c.on(k, self.parts[k]["rest"]); t, th, s = self.limb(p, "lowerleg01", "foot"); L = np.linalg.norm(self.r.J["foot.R"] - self.r.J["lowerleg01.R"]); d = t - (L - SOCK); rim = c.on(k, self.parts[k]["rim"])
        tone = fbm(p * 45, 3, 3); r = 0.036; a = th * r; rgb = np.repeat((WHITE * 0.93)[None], len(i), 0); rgb = lerp(rgb, warm((d - 0.016) / 0.026), band(d, 0.016, 0.042)); rgb = lerp(rgb, NAVY, band(d, 0.046, 0.050))
        u = ((np.where(s > 0, th - np.pi, np.pi - th) + np.pi) % (2 * np.pi) - np.pi) * -r; rgb = lerp(rgb, NAVY * 0.8, monogram(u, -(d - 0.078), 0.42)); rib = np.cos(a * 2 * np.pi / 0.0042); knit = np.sin(d * 2 * np.pi / 0.0024)
        c.rgb[i] = rgb * (0.94 + 0.05 * tone + 0.045 * rib)[:, None]; c.h[i] += 0.00022 * rib + 0.00006 * knit * (0.5 + 0.5 * rib); c.rough[i] = 0.86; self.hem(c, i, rim, 0.012, a, False)

    def mitts(self):
        c, k = self.c, "mitts"; i = c.at[k]; p = c.on(k, self.parts[k]["rest"]); f = c.flat(k); rim = c.on(k, self.parts[k]["rim"]); n = c.on(k, cloth.vnormals(self.parts[k]["rest"], self.parts[k]["T"])); J = self.r.J
        bk = np.zeros(len(i)); al = np.zeros(len(i)); ac = np.zeros(len(i))
        for s, x in ((".R", 1), (".L", -1)):
            m = p[:, 0] * x > 0; along = J["finger3-1" + s] - J["wrist" + s]; b = unit(np.cross(along, J["finger2-1" + s] - J["finger5-1" + s])) * x; l = np.linalg.norm(along); bk[m] = n[m] @ b; al[m] = (p[m] - J["wrist" + s]) @ (along / l) / l; ac[m] = (p[m] - J["wrist" + s]) @ np.cross(b, along / l) * x
        back = step(0.05, 0.15, bk); tone = fbm(p * 60, 3, 8); leather = Image.open(os.path.join(SRC, "fabric/Leather037", [q for q in os.listdir(os.path.join(SRC, "fabric/Leather037")) if "Color" in q][0])).convert("L"); q = np.asarray(leather, np.float32) / 255; q = q / q.mean()
        g = q[(f[:, 1] / 0.10 * q.shape[0]).astype(int) % q.shape[0], (f[:, 0] / 0.10 * q.shape[1]).astype(int) % q.shape[1]]
        rgb = lerp(np.repeat((np.array([0.030, 0.031, 0.034]))[None], len(i), 0) * g[:, None], INK * 1.1, back); rgb = lerp(rgb, warm(1 - (al - 0.80) / 0.09), band(al, 0.80, 0.89, 0.006) * back); rgb = lerp(rgb, CYAN, band(al, 0.755, 0.775, 0.005) * back)
        c.rgb[i] = rgb * (1 + 0.06 * tone)[:, None]; c.h[i] += 0.00012 * self.hexes(f[:, 0], f[:, 1], 0.0030) * back + 0.0002 * (g - 1) * (1 - back); c.rough[i] = 0.55 + 0.12 * back; m = abs(bk - 0.10) < 0.4; self.seam(c, i[m], (bk[m] - 0.10) * 0.02, al[m] * 0.09, None, 0.0016); self.hem(c, i, rim, 0.0055, al * 0.09)


if __name__ == "__main__":
    import time
    t = time.time(); d = sys.argv[1]; what = sys.argv[2] if len(sys.argv) > 2 else "kit"; k = Kit(d) if what == "kit" else Kit(d, 1536, "jacket", "flat_jacket")
    for n in k.names: getattr(k, n)()
    def obj(p):
        v, f = [], []
        for l in open(p):
            if l[0] == "v": v.append([float(q) for q in l.split()[1:4]])
            elif l[0] == "f": f.append([int(q.split("/")[0]) - 1 for q in l.split()[1:4]])
        return np.array(v), np.array(f)
    others = [(p["x"], p["T"]) for p in k.parts.values()] + [obj(d + "/skin.obj"), obj(d + "/bike2.obj")] + ([obj(d + "/shorts.obj")] if what == "jacket" else [])
    ao = k.ambient(others); np.savez(d + f"/{what}_ao.npz", **ao)
    for n, a in ao.items(): k.c.ao[k.c.at[n]] *= k.c.on(n, a)
    print("painted %.1f s; sky seen:" % (time.time() - t), {n: "%.2f" % a.mean() for n, a in ao.items()})
    k.c.fill(); S = k.c.S; save(d + f"/{what}_color.jpg", srgb(k.c.rgb).reshape(S, S, 3), 92); save(d + f"/{what}_normal.jpg", k.c.normal() * 0.5 + 0.5, 90); save(d + f"/{what}_rough.jpg", k.c.rough.reshape(S, S), 85)
    a = Image.fromarray((np.clip(k.c.ao, 0, 1) * 255).astype(np.uint8).reshape(S, S)).resize((S // 2, S // 2), Image.BOX); a.save(d + f"/{what}_ao.jpg", quality=88); print("%.1f s" % (time.time() - t))
