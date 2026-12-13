"""Bake the 90s room: lights, lightmap atlas, check renders, reflection panorama.

usage: python -I bake_room.py -- <room.glb> <meta.json> <outdir> [--res 2048] [--samples 256] [--renders-only] [--no-renders]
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
opt = {"res": 2048, "samples": 256, "renders_only": False, "no_renders": False, "rsamples": 48, "exposure": 0.0}
i = 3
while i < len(args):
    a = args[i]
    if a == '--res': opt["res"] = int(args[i + 1]); i += 1
    elif a == '--samples': opt["samples"] = int(args[i + 1]); i += 1
    elif a == '--rsamples': opt["rsamples"] = int(args[i + 1]); i += 1
    elif a == '--exposure': opt["exposure"] = float(args[i + 1]); i += 1
    elif a == '--renders-only': opt["renders_only"] = True
    elif a == '--no-renders': opt["no_renders"] = True
    i += 1
os.makedirs(outdir, exist_ok=True)
meta = json.load(open(meta_path))
t0 = time.time()

C.fresh()
objs = C.import_glb(glb)
C.unparent_all(objs)
n = C.dedupe_materials(objs)
print("materials after dedupe:", n)

LIGHTS = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'room_lights.json')))

unlit, glass, lit = [], [], []
info_by_obj = {}
for o in objs:
    base = o.name.split('.')[0]
    if base in C.UNLIT:
        unlit.append(o)
    elif base in C.GLASS:
        glass.append(o)
    else:
        lit.append(o)
for o in unlit + glass:
    m = o.material_slots[0].material if o.material_slots else None
    inf = C.material_info(m, o.name)
    info_by_obj[o.name] = inf
    stored = dict(inf)
    stored["tex_name"] = inf["tex"].name if inf["tex"] is not None else None
    stored["tex"] = None
    stored["uv"] = list(inf["uv"])
    o["nf_info"] = json.dumps(stored)

# Unlit parts glow in the bake (the importer's unlit setup is invisible to bounced light).
for o in unlit:
    base = o.name.split('.')[0]
    inf = info_by_obj[o.name]
    strength = LIGHTS["emission"].get(base, 1.0)
    em = C.make_emission_material(inf, strength, "bake_" + base)
    o.material_slots[0].material = em
for o in glass:
    o.hide_render = True

# Fine bump detail (woodchip, fabric weave, radiator channels) is far finer than a lightmap
# texel and aliases into blotches when baked; bake the smooth surfaces instead.
for m in bpy.data.materials:
    pb = C.principled(m)
    if pb is not None and pb.inputs['Normal'].is_linked:
        for link in list(pb.inputs['Normal'].links):
            m.node_tree.links.remove(link)
room = C.join(lit, "room_lm")
print("joined:", len(room.data.polygons), "faces,", len(room.data.materials), "materials")

# --- lights -------------------------------------------------------------------
sc = bpy.context.scene
world = bpy.data.worlds.new("dusk")
world.use_nodes = True
bg = world.node_tree.nodes.get('Background')
bg.inputs['Color'].default_value = (*LIGHTS["world"]["color"], 1.0)
bg.inputs['Strength'].default_value = LIGHTS["world"]["strength"]
sc.world = world


def add_light(name, kind, pos, power, color, **kw):
    ld = bpy.data.lights.new(name, kind)
    ld.energy = power
    ld.color = color
    for k, v in kw.items():
        setattr(ld, k, v)
    ob = bpy.data.objects.new(name, ld)
    sc.collection.objects.link(ob)
    ob.location = pos
    return ob


L = LIGHTS
sun_dir = C.B(meta["sun"]["target"]) - C.B(meta["sun"]["pos"])
sun = add_light("sun", 'SUN', C.B(meta["sun"]["pos"]), L["sun"]["strength"], C.hex_rgb(meta["sun"]["color"]),
                angle=math.radians(L["sun"]["angle_deg"]))
sun.rotation_euler = sun_dir.to_track_quat('-Z', 'Y').to_euler()
spot = add_light("pendant", 'SPOT', C.B(meta["lamp"]["pos"]), L["pendant"]["power"], C.hex_rgb(meta["lamp"]["color"]),
                 spot_size=2 * meta["lamp"]["angle"], spot_blend=meta["lamp"]["penumbra"], shadow_soft_size=0.06)
spot.rotation_euler = (0, 0, 0)  # points down -Z
up = add_light("uplight", 'POINT', C.B(meta["up"]["pos"]) + Vector((0, 0, 0.12)), L["uplight"]["power"],
               C.hex_rgb(meta["up"]["color"]), shadow_soft_size=0.05)
lava = add_light("lava", 'POINT', C.B(meta["lava"]["pos"]) + Vector((0, -0.08, 0)), L["lava"]["power"],
                 C.hex_rgb(meta["lava"]["color"]), shadow_soft_size=0.04)

# The picture's glow on the room (a typical game's average light).
pw = meta["picture_world"]
s = meta["tv_scale_in_room"]
bpy.ops.mesh.primitive_plane_add(size=1.0, location=C.B(pw) + Vector((0, -0.0005, 0)))
glow = bpy.context.active_object
glow.name = "picture_glow"
glow.scale = (meta["picture_size_local"][0] * s, meta["picture_size_local"][1] * s, 1)
glow.rotation_euler = (math.radians(90), 0, 0)  # face -Y in Blender = +Z in glTF (towards the seat)
gm = bpy.data.materials.new("picture_glow")
gm.use_nodes = True
gnt = gm.node_tree
for nd in list(gnt.nodes):
    gnt.nodes.remove(nd)
go = gnt.nodes.new('ShaderNodeOutputMaterial')
ge = gnt.nodes.new('ShaderNodeEmission')
ge.inputs['Color'].default_value = (*L["picture"]["color"], 1)
ge.inputs['Strength'].default_value = L["picture"]["strength"]
gnt.links.new(ge.outputs['Emission'], go.inputs['Surface'])
glow.data.materials.append(gm)
try:
    glow.visible_camera = False
except Exception:
    pass

C.cycles(opt["samples"], bounces=4)

# --- check renders --------------------------------------------------------------
pc = meta["picture_world"]
seat_eye = (pc[0], pc[1] + 0.03, pc[2] + meta["dist"])


def three_cam(name, pos, target, hfov):
    return C.add_camera(name, C.B(pos), C.B(target), fov_deg=hfov)


Z0 = meta["dims"]["Z0"]
tgt = (pc[0] + 0.15, 0.62, Z0 + 0.5)
th, ph, r = 0.42, 1.17, 2.45
ov = (tgt[0] + r * math.sin(ph) * math.sin(th), tgt[1] + r * math.cos(ph), tgt[2] + r * math.sin(ph) * math.cos(th))
cam_over = three_cam("cam_over", ov, tgt, 70)
cam_seat = three_cam("cam_seat", seat_eye, pc, 90)
cam_wide = three_cam("cam_wide", (0.9, 1.25, 1.4), (-0.6, 0.8, -1.2), 80)

if not opt["no_renders"]:
    for cam, tag in ((cam_over, "over"), (cam_seat, "seat"), (cam_wide, "wide")):
        C.render_still(cam, os.path.join(outdir, f"render_{tag}.png"), 640, 400, opt["rsamples"], opt["exposure"])
        print("render", tag, round(time.time() - t0, 1), "s")

if opt["renders_only"]:
    sys.exit(0)

# --- reflection panorama from the seat (linear, standard view) -------------------
pcd = bpy.data.cameras.new("pano")
pcd.type = 'PANO'
try:
    pcd.panorama_type = 'EQUIRECTANGULAR'
except Exception:
    pcd.cycles.panorama_type = 'EQUIRECTANGULAR'
pano = bpy.data.objects.new("pano", pcd)
sc.collection.objects.link(pano)
pano.location = C.B(seat_eye)
pano.rotation_euler = (math.radians(90), 0, 0)  # look along +Y Blender = -Z glTF (towards the set)
glow.hide_render = False
C.render_still(pano, os.path.join(outdir, "env_room.png"), 1024, 512, max(32, opt["rsamples"]), 0.0, view='Standard')
print("panorama", round(time.time() - t0, 1), "s")

# --- lightmap bake ----------------------------------------------------------------
C.lightmap_unwrap(room, margin=0.0035)
res = opt["res"]
img = bpy.data.images.new("room_lightmap", res, res, alpha=False, float_buffer=True)
C.setup_bake_target(room, img)
sc.cycles.samples = opt["samples"]
tb = time.time()
C.bake_diffuse(room, margin_px=6)
print("bake", res, opt["samples"], "took", round(time.time() - tb, 1), "s")
arr = C.image_to_numpy(img)
import numpy as np  # noqa: E402
np.save(os.path.join(outdir, "room_lightmap_raw.npy"), arr[:, :, :3])
bpy.ops.wm.save_as_mainfile(filepath=os.path.join(outdir, "room_baked.blend"))
print("done", round(time.time() - t0, 1), "s")
