"""Bake the TV on its own under soft studio light (how it is lit in passthrough), plus a studio reflection panorama.

usage: python -I bake_tv.py -- <tv.glb> <meta.json> <outdir> [--res 1024] [--samples 128] [--renders-only]
"""
import sys
import os
import json
import math
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy  # noqa: E402
from mathutils import Vector  # noqa: E402
import common as C  # noqa: E402

args = sys.argv[sys.argv.index('--') + 1:]
glb, meta_path, outdir = args[0], args[1], args[2]
res = int(args[args.index('--res') + 1]) if '--res' in args else 1024
samples = int(args[args.index('--samples') + 1]) if '--samples' in args else 128
renders_only = '--renders-only' in args
os.makedirs(outdir, exist_ok=True)
meta = json.load(open(meta_path))
t0 = time.time()

C.fresh()
objs = C.import_glb(glb)
C.unparent_all(objs)
C.dedupe_materials(objs)
unlit, lit = [], []
for o in objs:
    base = o.name.split('.')[0]
    (unlit if base in C.UNLIT else lit).append(o)
for o in unlit:
    m = o.material_slots[0].material if o.material_slots else None
    inf = C.material_info(m, o.name)
    stored = dict(inf)
    stored["tex_name"] = inf["tex"].name if inf["tex"] is not None else None
    stored["tex"] = None
    stored["uv"] = list(inf["uv"])
    o["nf_info"] = json.dumps(stored)
    o.material_slots[0].material = C.make_emission_material(inf, 3.0, "bake_" + o.name)
tv = C.join(lit, "tv_lm")

sc = bpy.context.scene
world = bpy.data.worlds.new("studio")
world.use_nodes = True
wn = world.node_tree.nodes
bg = wn.get('Background')
# soft room-like ambient: brighter above, darker below
grad = wn.new('ShaderNodeTexGradient')
grad.gradient_type = 'LINEAR'
coord = wn.new('ShaderNodeTexCoord')
sep = wn.new('ShaderNodeSeparateXYZ')
mapr = wn.new('ShaderNodeMapRange')
mapr.inputs['From Min'].default_value = -1.0
mapr.inputs['From Max'].default_value = 1.0
ramp = wn.new('ShaderNodeValToRGB')
ramp.color_ramp.elements[0].color = (0.05, 0.05, 0.055, 1)
ramp.color_ramp.elements[1].color = (0.42, 0.43, 0.46, 1)
world.node_tree.links.new(coord.outputs['Generated'], sep.inputs['Vector'])
world.node_tree.links.new(sep.outputs['Z'], mapr.inputs['Value'])
world.node_tree.links.new(mapr.outputs['Result'], ramp.inputs['Fac'])
world.node_tree.links.new(ramp.outputs['Color'], bg.inputs['Color'])
bg.inputs['Strength'].default_value = 0.55
sc.world = world


def emissive_panel(name, pos_three, size, strength, color=(1, 0.97, 0.92), target=(0, 0.3, 0)):
    bpy.ops.mesh.primitive_plane_add(size=1.0, location=C.B(pos_three))
    p = bpy.context.active_object
    p.name = name
    p.scale = (size[0], size[1], 1)
    d = C.B(target) - p.location
    p.rotation_euler = d.to_track_quat('Z', 'Y').to_euler()  # plane normal (+Z) faces the set
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    nt = m.node_tree
    for nd in list(nt.nodes):
        nt.nodes.remove(nd)
    out = nt.nodes.new('ShaderNodeOutputMaterial')
    em = nt.nodes.new('ShaderNodeEmission')
    em.inputs['Color'].default_value = (*color, 1)
    em.inputs['Strength'].default_value = strength
    nt.links.new(em.outputs['Emission'], out.inputs['Surface'])
    p.data.materials.append(m)
    return p


panels = [
    emissive_panel("key", (1.3, 2.1, 1.9), (1.4, 1.0), 9.0),
    emissive_panel("fill", (-1.9, 1.3, 1.0), (1.0, 1.2), 3.2, (0.92, 0.96, 1.0)),
    emissive_panel("rim", (0.4, 1.9, -1.9), (1.2, 0.8), 6.0, (0.9, 0.95, 1.0)),
    emissive_panel("top", (0.0, 2.6, 0.2), (1.6, 1.6), 2.5),
]
bpy.ops.mesh.primitive_plane_add(size=6.0, location=(0, 0, -0.0005))
floor = bpy.context.active_object
floor.name = "studio_floor"
fm = bpy.data.materials.new("floor")
fm.use_nodes = True
fp = C.principled(fm)
fp.inputs['Base Color'].default_value = (0.22, 0.22, 0.23, 1)
fp.inputs['Roughness'].default_value = 0.9
floor.data.materials.append(fm)

C.cycles(samples, bounces=4)
anchor = meta["tv_anchor_local"]
cams = [
    (C.add_camera("c34", C.B((0.75, 0.62, 1.15)), C.B((0, 0.3, -0.12)), fov_deg=50), "tv_three"),
    (C.add_camera("cback", C.B((-0.7, 0.75, -1.0)), C.B((0, 0.28, -0.25)), fov_deg=50), "tv_back"),
    (C.add_camera("cfront", C.B((0, anchor[1], 0.62)), C.B((0, anchor[1], 0)), fov_deg=90), "tv_front"),
]
for cam, tag in cams:
    C.render_still(cam, os.path.join(outdir, f"render_{tag}.png"), 560, 380, 32, 0.0)
    print("render", tag, round(time.time() - t0, 1))
if renders_only:
    sys.exit(0)

# reflection panorama seen from the set: hide the set itself
for o in [tv] + unlit:
    o.hide_render = True
pcd = bpy.data.cameras.new("pano")
pcd.type = 'PANO'
try:
    pcd.panorama_type = 'EQUIRECTANGULAR'
except Exception:
    pcd.cycles.panorama_type = 'EQUIRECTANGULAR'
pano = bpy.data.objects.new("pano", pcd)
sc.collection.objects.link(pano)
pano.location = C.B((0, anchor[1], 0.05))
pano.rotation_euler = (math.radians(90), 0, math.radians(180))  # look along +Z glTF (out of the screen)
C.render_still(pano, os.path.join(outdir, "env_studio.png"), 1024, 512, 32, 0.0, view='Standard')
for o in [tv] + unlit:
    o.hide_render = False
floor.hide_render = False

C.lightmap_unwrap(tv, margin=0.004)
img = bpy.data.images.new("tv_lightmap", res, res, alpha=False, float_buffer=True)
C.setup_bake_target(tv, img)
sc.cycles.samples = samples
tb = time.time()
C.bake_diffuse(tv, margin_px=6)
print("bake took", round(time.time() - tb, 1))
import numpy as np  # noqa: E402
np.save(os.path.join(outdir, "tv_lightmap_raw.npy"), C.image_to_numpy(img)[:, :, :3])
for p in panels + [floor]:
    bpy.data.objects.remove(p, do_unlink=True)
bpy.ops.wm.save_as_mainfile(filepath=os.path.join(outdir, "tv_baked.blend"))
print("done", round(time.time() - t0, 1))
