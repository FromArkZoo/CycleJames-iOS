"""Photographs the boughs, tufts and trees of grow.py, square on and without perspective. Runs in Blender:

    /Applications/Blender.app/Contents/MacOS/Blender -b --python-exit-code 1 --python scripts/courses/textures/plants/render.py -- \
        boughs|tufts|trees [name ...] [spp=48] [views=1]

Each picture is .cache/plants/shots/<name>_<view>.exr with the layers alb (colour, linear), nrm (which way the surface faces, y up), and
Combined: how much of the sky the point sees, and in its alpha the coverage; and beside it <name>_<view>.json with its frame in metres.
A bough has three views: top, side and front. A tree has VIEWS of them, from azimuths a sixth of a turn apart.
"""
import json
import math
import sys
import time
from pathlib import Path

import bpy
import numpy as np
from mathutils import Matrix

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE)); sys.path.insert(0, str(HERE.parent))
sys.dont_write_bytecode = True
from plants import grow  # noqa: E402
from plants.frames import BOUGH_PX, TUFT_PX, TREE_PX, VIEWS  # noqa: E402

CACHE = HERE.parents[1] / ".cache"; SHOTS = CACHE / "plants" / "shots"; SHOTS.mkdir(parents=True, exist_ok=True)
ZUP = Matrix(((1, 0, 0, 0), (0, 0, -1, 0), (0, 1, 0, 0), (0, 0, 0, 1)))          # y up to Blender's z up
BARK = dict(spruceBark="fir_tree_01/textures/fir_tree_01_bark_diff_2k.jpg", larchBark="pine_bark/colour.jpg", leafBark="tree_small_02/textures/tree_small_02_branch_diff_2k.jpg")


def scene(spp):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    sc = bpy.context.scene; c = sc.cycles; r = sc.render
    r.engine = "CYCLES"; c.device = "CPU"; c.samples = spp; c.use_adaptive_sampling = False; c.use_denoising = False
    c.max_bounces = 0; c.transparent_max_bounces = 48; c.pixel_filter_type = "BLACKMAN_HARRIS"; c.filter_width = 1.5
    r.film_transparent = True; r.use_persistent_data = True; r.threads_mode = "FIXED"; r.threads = 6
    if hasattr(r.image_settings, "media_type"):
        r.image_settings.media_type = "MULTI_LAYER_IMAGE"
    r.image_settings.file_format = "OPEN_EXR_MULTILAYER"; r.image_settings.color_depth = "16"; r.image_settings.exr_codec = "ZIP"
    for n in ("alb", "nrm"):
        a = sc.view_layers[0].aovs.add(); a.name = n; a.type = "COLOR"
    # An open sky, and less light from the ground.
    w = bpy.data.worlds.new("sky"); sc.world = w; w.use_nodes = True; t = w.node_tree; t.nodes.clear()
    g = t.nodes.new("ShaderNodeTexCoord"); s = t.nodes.new("ShaderNodeSeparateXYZ"); m = t.nodes.new("ShaderNodeMapRange")
    m.inputs["From Min"].default_value = -.25; m.inputs["From Max"].default_value = .35; m.inputs["To Min"].default_value = .30; m.inputs["To Max"].default_value = 1.0
    b = t.nodes.new("ShaderNodeBackground"); o = t.nodes.new("ShaderNodeOutputWorld")
    t.links.new(g.outputs["Generated"], s.inputs[0]); t.links.new(s.outputs["Z"], m.inputs["Value"]); t.links.new(m.outputs["Result"], b.inputs["Color"]); t.links.new(b.outputs[0], o.inputs["Surface"])
    cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam")); cam.data.type = "ORTHO"; cam.data.clip_start = .01; cam.data.clip_end = 400
    sc.collection.objects.link(cam); sc.camera = cam
    return sc, cam


materials = {}
ONE = False        # one view only, to look at


def material(key, leaf=True):
    """`key`: "colour picture|coverage picture|normal picture"; the points' own tint on top."""
    if key in materials:
        return materials[key]
    colour, cover, _ = key.split("|")
    m = bpy.data.materials.new(key[-50:]); m.use_nodes = True; t = m.node_tree; t.nodes.clear(); L = t.links.new
    tint = t.nodes.new("ShaderNodeAttribute"); tint.attribute_name = "tint"; out = tint.outputs["Color"]

    def picture(name, data):
        n = t.nodes.new("ShaderNodeTexImage"); n.image = bpy.data.images.load(str(CACHE / "scans" / name), check_existing=True)
        n.image.colorspace_settings.name = "Non-Color" if data else "sRGB"
        return n
    if colour:
        mix = t.nodes.new("ShaderNodeVectorMath"); mix.operation = "MULTIPLY"
        L(picture(colour, False).outputs["Color"], mix.inputs[0]); L(tint.outputs["Vector"], mix.inputs[1]); out = mix.outputs[0]
    cut = None
    if cover:
        cut = t.nodes.new("ShaderNodeMath"); cut.operation = "GREATER_THAN"; cut.inputs[1].default_value = .5; L(picture(cover, True).outputs["Color"], cut.inputs[0])
    geo = t.nodes.new("ShaderNodeNewGeometry")
    for name, value in (("alb", out), ("nrm", geo.outputs["Normal"])):
        a = t.nodes.new("ShaderNodeOutputAOV"); a.aov_name = name
        if cut:
            k = t.nodes.new("ShaderNodeVectorMath"); k.operation = "SCALE"; L(value, k.inputs[0]); L(cut.outputs[0], k.inputs["Scale"]); value = k.outputs[0]
        L(value, a.inputs["Color"])
    d = t.nodes.new("ShaderNodeBsdfDiffuse"); d.inputs["Color"].default_value = (1, 1, 1, 1); end = d.outputs[0]
    if cover or not colour:
        # Light comes through a needle or a leaf: both its sides count.
        k = t.nodes.new("ShaderNodeBsdfTranslucent"); k.inputs["Color"].default_value = (1, 1, 1, 1); x = t.nodes.new("ShaderNodeMixShader"); x.inputs[0].default_value = .4
        L(end, x.inputs[1]); L(k.outputs[0], x.inputs[2]); end = x.outputs[0]
    if cut:
        k = t.nodes.new("ShaderNodeBsdfTransparent"); x = t.nodes.new("ShaderNodeMixShader"); L(cut.outputs[0], x.inputs[0]); L(k.outputs[0], x.inputs[1]); L(end, x.inputs[2]); end = x.outputs[0]
    o = t.nodes.new("ShaderNodeOutputMaterial"); L(end, o.inputs["Surface"])
    materials[key] = m
    return m


def mesh(name, p, n, uv, c, f, m, mats):
    me = bpy.data.meshes.new(name); nv, nf = len(p), len(f)
    me.vertices.add(nv); me.vertices.foreach_set("co", np.asarray(p, np.float32).ravel())
    me.loops.add(nf * 3); me.loops.foreach_set("vertex_index", np.asarray(f, np.int32).ravel())
    me.polygons.add(nf); me.polygons.foreach_set("loop_start", np.arange(0, nf * 3, 3, dtype=np.int32))
    me.polygons.foreach_set("material_index", np.asarray(m, np.int32)); me.polygons.foreach_set("use_smooth", np.ones(nf, bool))
    for x in mats:
        me.materials.append(material(x))
    u = np.asarray(uv, np.float32)[np.asarray(f).ravel()].copy(); u[:, 1] = 1 - u[:, 1]
    me.uv_layers.new(name="UVMap").data.foreach_set("uv", u.ravel())
    a = me.attributes.new("tint", "FLOAT_VECTOR", "POINT"); a.data.foreach_set("vector", np.asarray(c, np.float32).ravel())
    me.update(calc_edges=True); me.normals_split_custom_set_from_vertices(np.asarray(n, np.float32))
    return me


loaded = {}


def bough(name):
    if name not in loaded:
        d = np.load(CACHE / "plants" / "meshes" / f"{name}.npz")
        loaded[name] = (mesh(name, d["p"], d["n"], d["uv"], d["c"], d["f"], d["m"], [str(x) for x in d["mats"]]), d["p"].min(0), d["p"].max(0))
    return loaded[name][0]


def put(sc, me, M):
    o = bpy.data.objects.new(me.name, me); o.matrix_world = ZUP @ Matrix(M.tolist()); sc.collection.objects.link(o)
    return o


def shoot(sc, cam, name, right, up, centre, w, h, px, back, extra=None):
    """Looks at `centre` against `back`; `right` and `up` in the picture; w x h metres, px points a metre."""
    R = np.stack([right, up, back], 1); M = np.eye(4); M[:3, :3] = R; M[:3, 3] = np.asarray(centre) + np.asarray(back) * 60
    cam.matrix_world = ZUP @ Matrix(M.tolist()); W, H = max(int(math.ceil(w * px)), 4), max(int(math.ceil(h * px)), 4)
    sc.render.resolution_x, sc.render.resolution_y, sc.render.resolution_percentage = W, H, 100
    cam.data.ortho_scale = max(W, H) / px; cam.data.sensor_fit = "AUTO"
    sc.render.filepath = str(SHOTS / f"{name}.exr"); t = time.time(); bpy.ops.render.render(write_still=True)
    (SHOTS / f"{name}.json").write_text(json.dumps(dict(right=list(map(float, right)), up=list(map(float, up)), back=list(map(float, back)), centre=list(map(float, centre)),
                                                       w=float(W / px), h=float(H / px), px=float(px), **(extra or {}))))
    print(f"SHOT {name} {W} x {H} in {time.time() - t:.1f} s", flush=True)


X, Y, Z = np.eye(3)


def boughs(sc, cam, names):
    for n in names or grow.BOUGHS:
        o = put(sc, bough(n), np.eye(4)); _, lo, hi = loaded[n]; c = (lo + hi) / 2; s = (hi - lo) * 1.02
        px = BOUGH_PX / s[0]
        shoot(sc, cam, f"{n}_top", X, -Z, c, s[0], s[2], px, Y)
        shoot(sc, cam, f"{n}_side", X, Y, c, s[0], s[1], px, Z)
        shoot(sc, cam, f"{n}_front", -Z, Y, c, s[2], s[1], px, X)
        bpy.data.objects.remove(o)


def tufts(sc, cam, names):
    for n in names or grow.TUFTS:
        o = put(sc, bough(n), np.eye(4)); _, lo, hi = loaded[n]
        # From a little above, as a rider sees them; the foot cut off where the ground is.
        h = hi[1] * 1.02; shoot(sc, cam, f"{n}_side", X, Y, (0, h / 2, 0), 1.10, h, TUFT_PX / 1.10, Z)
        bpy.data.objects.remove(o)


def trees(sc, cam, names):
    sys.path.insert(0, str(HERE))
    from plants.tubes import tube
    for n in names or grow.TREES:
        t = grow.plan(n); obs = []; H, half = t["height"], t["half"]
        for b, M in t["boughs"]:
            obs.append(put(sc, bough(b), M))
        for P, R in t["wood"]:
            p, nn, uv, f = tube(np.asarray(P), np.asarray(R), 10)
            obs.append(put(sc, mesh("wood", p, nn, uv, np.ones((len(p), 3)), f, np.zeros(len(f), int), [BARK[t["bark"]] + "||"]), np.eye(4)))
        px = TREE_PX.get(n, 376) / (H * 1.03)
        for v in range(VIEWS if not ONE else 1):
            a = v * grow.TAU / VIEWS; back = np.array([math.cos(a), 0, math.sin(a)]); right = np.array([math.sin(a), 0, -math.cos(a)])
            shoot(sc, cam, f"{n}_{v}", right, Y, (0, H * 1.03 / 2 - H * .01, 0), half * 2, H * 1.03, px, back, dict(height=H, half=half))
        for o in obs:
            bpy.data.objects.remove(o)


if __name__ == "__main__":
    a = sys.argv[sys.argv.index("--") + 1:]; spp = next((int(x[4:]) for x in a if x.startswith("spp=")), 48); ONE = "views=1" in a; a = [x for x in a if "=" not in x]
    dict(boughs=boughs, tufts=tufts, trees=trees)[a[0]](*scene(spp), a[1:])
