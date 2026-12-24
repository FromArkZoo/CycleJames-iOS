"""The skin that shows (face and neck, forearms, fingers, legs), on a sheet of its own.

python skin.py <build dir>   writes skin.npz (split along the sheet's seams) and skin_color/normal/rough/ao .jpg
"""
import os, sys, time
import numpy as np
from PIL import Image
from scipy.ndimage import map_coordinates, gaussian_filter
from bake import Canvas, sky, step, noise, fbm, srgb, linear, save
from human import SRC, BODY
from posing import Rider, unit
from kit import Body, hidden, COLLAR, jersey_field, SOCK, SHORTS, SLEEVE
from cloth import subdivide, tris, clip, vnormals
from flatten import pack


def split(body, levels):
    """The body cut along MakeHuman's own seams: arrays per split point, triangles, the sheet's places."""
    r = body.r; Q = np.array([u for f, u in zip(r.h.faces, r.h.fuv) if max(f) < BODY]); at = [r.h.uv]
    for _ in range(levels): Q, at = subdivide(Q, at, creased=True)
    a = np.stack([body.Q.ravel(), Q.ravel()], 1); u, inv = np.unique(a, axis=0, return_inverse=True); return u[:, 0], at[0][u[:, 1]], tris(inv.reshape(body.Q.shape))


def build():
    r = Rider(); parts = {}
    for name, lv in (("head", 0), ("limbs", 1)):
        b = Body(r, lv)
        if lv == 0:                                          # smoothed as the limbs are, at the same number of points
            f = Body(r, 1); n = len(b.x); b.x, b.rest = f.x[:n], f.rest[:n]; b.n, b.rn = vnormals(b.x, b.T), vnormals(b.rest, b.T)
        ix, uv, T = split(b, lv); neck = b.rest[:, 1] > 1.40; arm = b.armW > 0.2; n = (COLLAR[0] - b.rest) @ COLLAR[1]
        f = np.where(neck & ~arm, 0.045 - n, -1.0) if name == "head" else np.where(neck & ~arm, -1.0, -np.maximum(hidden(b), -1)); f = f[ix]
        T, (rest, x, n, W, uv) = clip(T, f, [b.rest[ix], b.x[ix], b.n[ix], b.W[ix], uv])
        c = uv[T].mean(1); inside = ((c[:, 0] < 0.165) & (c[:, 1] > 0.54) & (c[:, 1] < 0.64)) | ((c[:, 0] > 0.75) & (c[:, 1] < 0.145)); T = T[~inside]                  # the mouth's inside
        if name == "head":
            e = np.sort(np.concatenate([T[:, [0, 1]], T[:, [1, 2]], T[:, [2, 0]]]), 1); _, i0 = np.unique(np.round(rest, 5), axis=0, return_inverse=True); i0 = i0.reshape(-1); g, c2 = np.unique(np.sort(i0[e], 1), axis=0, return_counts=True); j = np.unique(g[c2 == 1]); first = np.zeros(i0.max() + 1, int); first[i0] = np.arange(len(i0)); L = first[j]; hp = rest[L] - r.J["head"]; L = L[(abs(hp[:, 0]) < 0.035) & (hp[:, 1] < -0.02) & (hp[:, 1] > -0.07) & (hp[:, 2] < -0.05)]
            q = rest[L]; mid = np.array([[a[0], *q[abs(q[:, 0] - a[0]) < 0.004][:, 1:].mean(0)] for a in q]); d = mid - q
            from scipy.spatial import cKDTree
            dist, k = cKDTree(q).query(rest); w = np.exp(-(dist / 0.0035) ** 2)[:, None] * (dist < 0.02)[:, None]; M = r.G["head"]; rest = rest + d[k] * w; x = x + (d[k] * w) @ M.T; print("lips", len(L), "apart by %.1f mm" % (2000 * abs(d[:, 1]).max()))
        u, inv = np.unique(T, return_inverse=True); parts[name] = dict(rest=rest[u], x=x[u], n=n[u], W=W[u] / W[u].sum(1, keepdims=True), src=uv[u], T=inv.reshape(T.shape))
    return r, parts


def layout(parts, scale=dict(head=0.80, leg=1.25, arm=1.45, hand=1.35)):
    """Each piece of the source sheet, scaled by how much it matters, packed into one square."""
    from scipy.sparse import csr_matrix; from scipy.sparse.csgraph import connected_components
    lay, boxes = [], {}
    for k, p in parts.items():
        T, m = p["T"], len(p["rest"]); E = np.r_[T[:, [0, 1]], T[:, [1, 2]]]; nc, c = connected_components(csr_matrix((np.ones(len(E)), (E[:, 0], E[:, 1])), (m, m)), directed=False)
        for i in range(nc):
            j = np.nonzero(c == i)[0]; y = p["rest"][j, 1].mean(); kind = "head" if k == "head" else "leg" if y < 0.9 and abs(p["rest"][j, 0]).mean() < 0.35 else "hand" if len(j) < 1500 and p["src"][j, 1].mean() < 0.25 else "arm"
            q = p["src"][j] * scale[kind]; q = q - q.min(0); lay.append((k, j, q)); boxes[len(lay) - 1] = q.max(0)
    side, w = min((max(w, pack(boxes, 0.010, w)[1]), w) for w in np.linspace(0.4, 1.4, 201)); at, _ = pack(boxes, 0.010, w); side += 0.012
    for p in parts.values(): p["uv"] = np.zeros((len(p["rest"]), 2))
    for i, (k, j, q) in enumerate(lay): parts[k]["uv"][j] = (q + at[i] + 0.006) / side
    return side


def calm(n, bare, by=3):
    """No bumps at the pieces' edges, where two of them meet on him."""
    from scipy.ndimage import distance_transform_edt
    S = n.shape[0]; k = np.clip(distance_transform_edt(~bare.reshape(S, S)) / by - 0.5, 0, 1)[..., None]; n = n * k + np.array([0, 0, 1.0]) * (1 - k); return n / np.linalg.norm(n, axis=2, keepdims=True)


def paint(d, r, parts, S=1536):
    c = Canvas(S, 1.0, {k: dict(uv=p["uv"][p["T"]], T=p["T"]) for k, p in parts.items()}); J = r.J
    skins = [linear(np.asarray(Image.open(os.path.join(SRC, "mhassets/x/skins", q)).convert("RGB"), np.float32) / 255) for q in ("young_caucasian_male/young_lightskinned_male_diffuse.png", "middleage_caucasian_male/middleage_lightskinned_male_diffuse.png")]
    A = skins[0] * 0.5 + skins[1] * 0.5; lum = A.mean(2); fine = lum / gaussian_filter(lum, 5) - 1; N = A.shape[0]
    for k, p in parts.items():
        i = c.at[k]; q = c.on(k, p["rest"]); s = c.on(k, p["src"]); xy = [(1 - s[:, 1]) * N - 0.5, s[:, 0] * N - 0.5]
        rgb = np.stack([map_coordinates(A[..., a], xy, order=1, mode="nearest") for a in range(3)], 1); pore = map_coordinates(fine, xy, order=1, mode="nearest"); grey = rgb.mean(1); x, y, z = q.T
        # A rider's tan, uneven as tans are; weathered on the face and forearms.
        blot = fbm(q * 34, 3, 21); rgb = rgb * np.array([0.66, 0.60, 0.555]) * (1 + 0.05 * blot + 0.9 * pore)[:, None]; fr = noise(q * 420, 77); rgb = rgb * (1 - 0.16 * step(0.45, 0.75, fr) * step(-0.2, 0.5, blot))[:, None]; rough = 0.50 + 0.05 * blot + 0.05 * noise(q * 700, 78); h = pore * 0.0011 + 0.00006 * noise(q * 1300, 79)
        if k == "head":
            H = J["head"]; hy, hz = y - H[1], z - H[2]                       # from the top of the neck
            # Short hair: over the ears and down to the nape, faded at its edge.
            line = np.interp(hz, [-0.10, -0.045, -0.018, 0.012, 0.030, 0.07], [0.135, 0.115, 0.040, 0.055, 0.004, -0.040]); hair = step(-0.010, 0.012, hy - line); ear = (abs(x) > 0.066) & (abs(hz - 0.008) < 0.034) & (abs(hy - 0.030) < 0.042); hair = hair * ~ear
            st = noise(np.stack([x * 900, y * 160, z * 700], 1), 3) * 0.6 + noise(np.stack([x * 1700, y * 260, z * 1500], 1), 4) * 0.4
            rgb = rgb * (1 - hair)[:, None] + np.array([0.040, 0.026, 0.017]) * (1 + 0.55 * st)[:, None] * hair[:, None]; h = h * (1 - hair) + 0.0005 * st * hair; rough = rough * (1 - hair) + 0.62 * hair
            # A day's beard: jaw, chin, lip.
            face = step(0.02, -0.03, hz); lip = step(1.25, 0.85, np.hypot(x / 0.026, (hy + 0.0445) / 0.0085)) * (hz < -0.07); low = step(0.004, -0.030, hy - np.interp(abs(x), [0, 0.02, 0.05, 0.075], [-0.012, -0.014, -0.020, 0.012])) * step(-0.125, -0.085, hy)
            bd = low * face * (1 - hair) * (1 - lip); dots = np.clip(noise(q * 1500, 9) * 0.5 + 0.5, 0, 1); rgb = rgb * (1 - bd * (0.20 + 0.30 * dots))[:, None] * (1 - bd[:, None] * np.array([0.10, 0.04, 0.0])); h += 0.00012 * dots * bd
            rgb = rgb * (1 + 0.10 * step(0.02, 0.0, abs(hy - 0.01)) * step(0.02, 0.05, abs(x)) * face)[:, None] ** np.array([1.0, -0.4, -0.4]); rough -= 0.08 * face * (1 - bd)
        else:
            arm = c.on(k, p["W"][:, 12:].sum(1)) > 0.5; leg = ~arm
            # Veins under thin skin: forearms, the inside and front of the calves.
            def along(a, b0):                                       # metres down a limb and round it: veins run along
                Z = np.where(x[:, None] > 0, 1, [-1, 1, 1]); A0, B0 = J[a] * Z, J[b0] * Z; d0 = unit(J[b0] - J[a]) * Z; t0 = ((q - A0) * d0).sum(1); o = q - A0 - t0[:, None] * d0; f0 = np.array([0, 0, -1.0]) - (np.array([0, 0, -1.0]) * d0).sum(1)[:, None] * d0; f0 /= np.linalg.norm(f0, axis=1, keepdims=True); return t0, np.arctan2((o * f0).sum(1), (o * np.cross(d0, f0)).sum(1) * np.sign(x))
            ta, aa = along("lowerarm01.R", "wrist.R"); tl, al = along("lowerleg01.R", "foot.R"); t = np.where(arm, ta, tl); a = np.where(arm, aa, al)
            w = np.stack([np.cos(a) * 1.15 + x.clip(-1, 1) * 9, np.sin(a) * 1.15, t * 6.5], 1); w = w * 1.7 + 0.30 * np.stack([noise(q * 26, 31), noise(q * 26, 32), noise(q * 26, 33) * 0], 1); v = abs(noise(w, 41)); vein = np.exp(-(v / 0.030) ** 2) * step(0.0, 0.5, noise(q * 9, 43) + 0.2)
            k2 = np.where(arm, step(0.02, 0.08, t), 0.45 * step(0.05, 0.12, t)); h += 0.00022 * vein * k2; rgb = rgb * (1 - (0.09 * vein * k2)[:, None] * np.array([1.0, 0.40, 0.15]))
            kn = np.exp(-((y - J["lowerleg01.R"][1]) / 0.05) ** 2) * leg; rgb = rgb * (1 - kn[:, None] * np.array([0.0, 0.06, 0.07])); rough = rough - 0.05 * leg                       # shaved, oiled legs
            # Paler where the kit usually covers him.
            sh = c.on(k, p["W"][:, 4:6].sum(1)); L = np.linalg.norm(J["lowerleg01.R"] - J["upperleg01.R"]); d1 = J["upperleg01.R"][1] - y - (L - SHORTS); pale = np.where(leg & (y > 0.5), 1 - step(0.004, 0.012, d1), 0); rgb = rgb * (1 + 0.28 * pale)[:, None] ** np.array([0.8, 1.0, 1.15])
        c.rgb[i] = rgb; c.h[i] = h; c.rough[i] = rough
    return c


if __name__ == "__main__":
    t = time.time(); d = sys.argv[1]; r, parts = build(); layout(parts); c = paint(d, r, parts); kit = np.load(d + "/kit.npz"); V, T, o = [], [], 0
    for v, f in [(p["x"], p["T"]) for p in parts.values()] + [(kit[k + ".x"], kit[k + ".T"]) for k in ("jersey", "shorts", "socks", "mitts")]: V.append(v); T.append(f + o); o += len(v)
    V, T = np.concatenate(V), np.concatenate(T)
    for k, p in parts.items(): p["ao"] = sky(V, T, p["x"], p["n"], lift=0.003, far=0.25); c.ao[c.at[k]] = c.on(k, p["ao"]); print(k, len(p["x"]), "points", len(p["T"]), "faces, sky %.2f" % p["ao"].mean())
    # A point on the sheet is a different size on each piece; one scale is near enough for pores.
    bare = c.tri < 0; c.fill(); S = c.S; c.px = 0.00075; save(d + "/skin_color.jpg", srgb(c.rgb).reshape(S, S, 3), 92); save(d + "/skin_normal.jpg", calm(c.normal(), bare) * 0.5 + 0.5, 88); save(d + "/skin_rough.jpg", c.rough.reshape(S, S), 82)
    Image.fromarray((np.clip(c.ao, 0, 1) * 255).astype(np.uint8).reshape(S, S)).resize((S // 2, S // 2), Image.BOX).save(d + "/skin_ao.jpg", quality=86)
    np.savez(d + "/skin.npz", **{f"{k}.{a}": v for k, p in parts.items() for a, v in p.items()}); print("%.1f s" % (time.time() - t))
