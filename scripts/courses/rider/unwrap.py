"""Lays each garment out flat, like the pattern it would be sewn from.   blender -b -P unwrap.py -- in.npz out.npz

in: <part>.v (standing shape), <part>.T, <part>.seam (point pairs); out: <part>.uv, one per triangle corner."""
import sys
import bpy, bmesh
import numpy as np
src, dst = sys.argv[sys.argv.index("--") + 1:]
d = np.load(src); out = {}
for name in sorted({k.split(".")[0] for k in d.files}):
    v, T, seam = d[name + ".v"], d[name + ".T"], {tuple(e) for e in np.sort(d[name + ".seam"], 1).tolist()}
    me = bpy.data.meshes.new(name); me.from_pydata(v.tolist(), [], T.tolist()); me.validate(); ob = bpy.data.objects.new(name, me); bpy.context.collection.objects.link(ob)
    assert len(me.polygons) == len(T), (name, len(me.polygons), len(T))
    for e in me.edges: e.use_seam = tuple(sorted(e.vertices)) in seam
    bpy.context.view_layer.objects.active = ob; ob.select_set(True)
    bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.unwrap(method="MINIMUM_STRETCH", margin=0.012, iterations=40)
    bpy.ops.uv.select_all(action="SELECT"); bpy.ops.uv.average_islands_scale(); bpy.ops.uv.pack_islands(rotate=False, margin=0.012)
    bpy.ops.object.mode_set(mode="OBJECT")
    uv = np.zeros(len(me.loops) * 2); me.uv_layers.active.data.foreach_get("uv", uv); uv = uv.reshape(-1, 3, 2)
    # Same corners in the same order?
    lv = np.zeros(len(me.loops), int); me.loops.foreach_get("vertex_index", lv); assert (lv.reshape(-1, 3) == T).all(), name
    a = v[T]; A3 = np.linalg.norm(np.cross(a[:, 1] - a[:, 0], a[:, 2] - a[:, 0]), axis=1) / 2; e1, e2 = uv[:, 1] - uv[:, 0], uv[:, 2] - uv[:, 0]
    A2 = (e1[:, 0] * e2[:, 1] - e1[:, 1] * e2[:, 0]) / 2
    print("%s: %d corners, uses %.0f %% of the square, %.0f px a metre at 2048, %d flipped" % (name, len(uv) * 3, 100 * np.abs(A2).sum(), 2048 * np.sqrt(np.abs(A2).sum() / A3.sum()), (A2 < 0).sum()))
    out[name + ".uv"] = uv.astype(np.float32); ob.select_set(False)
np.savez(dst, **out)
