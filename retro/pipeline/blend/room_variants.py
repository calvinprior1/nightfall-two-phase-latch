"""Room bakes that share one lightmap layout.

  prep:     python -I room_variants.py -- prep <room.glb> <meta.json> <outdir>
  variant:  python -I room_variants.py -- bake <outdir> <variant> [--res N] [--samples N] [--env]

Variants (linear light adds, so the headset combines them):
  evening / night / rain   everything except the ceiling lamp and the picture's glow
  lamp                     the ceiling lamp (pendant spot, up-light, glowing shade) alone
  glow                     the TV picture as a white light alone (tinted live by the stream)
Faces carry an integer attribute nf_part: 0 room, 1 the set, 2 the pad.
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
mode = args[0]
PARTS = {"tv_set": 1, "pad": 2}


def opt(name, default, cast=int):
    return cast(args[args.index(name) + 1]) if name in args else default


def top_part(obj):
    o = obj
    while o is not None:
        base = o.name.split('.')[0]
        if base in PARTS:
            return PARTS[base]
        o = o.parent
    return 0


if mode == 'prep':
    glb, meta_path, outdir = args[1], args[2], args[3]
    os.makedirs(outdir, exist_ok=True)
    C.fresh()
    objs = C.import_glb(glb)
    part_of = {o.name: top_part(o) for o in objs}
    C.unparent_all(objs)
    C.dedupe_materials(objs)
    lights = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'room_lights.json')))
    unlit, glass, lit = [], [], []
    for o in objs:
        base = o.name.split('.')[0]
        (unlit if base in C.UNLIT else glass if base in C.GLASS else lit).append(o)
    for o in unlit + glass:
        m = o.material_slots[0].material if o.material_slots else None
        inf = C.material_info(m, o.name)
        stored = dict(inf)
        stored["tex_name"] = inf["tex"].name if inf["tex"] is not None else None
        stored["tex"] = None
        stored["uv"] = list(inf["uv"])
        o["nf_info"] = json.dumps(stored)
    for o in unlit:
        base = o.name.split('.')[0]
        info = json.loads(o["nf_info"])
        info["tex"] = bpy.data.images.get(info["tex_name"]) if info["tex_name"] else None
        em = C.make_emission_material(info, lights["emission"].get(base, 1.0), "bake_" + base)
        o.material_slots[0].material = em
        o["nf_strength"] = lights["emission"].get(base, 1.0)
    for o in glass:
        o.hide_render = True
    for m in bpy.data.materials:
        pb = C.principled(m)
        if pb is not None and pb.inputs['Normal'].is_linked:
            for link in list(pb.inputs['Normal'].links):
                m.node_tree.links.remove(link)
    for o in lit:
        me = o.data
        attr = me.attributes.get('nf_part') or me.attributes.new('nf_part', 'INT', 'FACE')
        attr.data.foreach_set('value', [part_of.get(o.name, 0)] * len(me.polygons))
    room = C.join(lit, "room_lm")
    C.lightmap_unwrap(room, margin=0.0035)
    # the picture's light source
    meta = json.load(open(meta_path))
    pw, s = meta["picture_world"], meta["tv_scale_in_room"]
    bpy.ops.mesh.primitive_plane_add(size=1.0, location=C.B(pw) + Vector((0, -0.0005, 0)))
    glow = bpy.context.active_object
    glow.name = "picture_glow"
    glow.scale = (meta["picture_size_local"][0] * s, meta["picture_size_local"][1] * s, 1)
    glow.rotation_euler = (math.radians(90), 0, 0)
    gm = bpy.data.materials.new("picture_glow")
    gm.use_nodes = True
    for nd in list(gm.node_tree.nodes):
        gm.node_tree.nodes.remove(nd)
    out = gm.node_tree.nodes.new('ShaderNodeOutputMaterial')
    em = gm.node_tree.nodes.new('ShaderNodeEmission')
    em.name = "GLOW"
    gm.node_tree.links.new(em.outputs['Emission'], out.inputs['Surface'])
    glow.data.materials.append(gm)
    try:
        glow.visible_camera = False
    except Exception:
        pass
    bpy.context.scene["nf_meta"] = json.dumps(meta)
    bpy.ops.wm.save_as_mainfile(filepath=os.path.join(outdir, "room_prep.blend"))
    print("prep done", len(room.data.polygons), "faces")
    sys.exit(0)

# ------------------------------------------------------------------ bake a variant
outdir, variant = args[1], args[2]
res = opt('--res', 2048)
samples = opt('--samples', 96)
t0 = time.time()
bpy.ops.wm.open_mainfile(filepath=os.path.join(outdir, "room_prep.blend"))
sc = bpy.context.scene
meta = json.loads(sc["nf_meta"])
V = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'room_variants.json')))[variant]
room = bpy.data.objects["room_lm"]
glow = bpy.data.objects["picture_glow"]

world = bpy.data.worlds.new("w_" + variant)
world.use_nodes = True
bg = world.node_tree.nodes.get('Background')
bg.inputs['Color'].default_value = (*V["world"], 1.0)
bg.inputs['Strength'].default_value = 1.0
sc.world = world

# self-lit parts: scale each by the variant's factor
for o in bpy.data.objects:
    if o.type != 'MESH' or "nf_strength" not in o:
        continue
    base = o.name.split('.')[0]
    k = V["emission"].get(base, V["emission"].get("*", 1.0))
    for slot in o.material_slots:
        for nd in slot.material.node_tree.nodes:
            if nd.type == 'EMISSION':
                nd.inputs['Strength'].default_value = float(o["nf_strength"]) * k
                if base == "outside" and "outside_tint" in V:
                    pass
    if base == "outside" and "outside_tint" in V:
        mat = o.material_slots[0].material
        nt = mat.node_tree
        emn = next(nd for nd in nt.nodes if nd.type == 'EMISSION')
        tex = next((nd for nd in nt.nodes if nd.type == 'TEX_IMAGE'), None)
        if tex is not None:
            mix = nt.nodes.new('ShaderNodeMix')
            mix.data_type = 'RGBA'
            mix.blend_type = 'MULTIPLY'
            mix.inputs['Factor'].default_value = 1.0
            col_in = [i for i in mix.inputs if i.type == 'RGBA']
            col_out = [o for o in mix.outputs if o.type == 'RGBA'][0]
            for link in list(emn.inputs['Color'].links):
                nt.links.remove(link)
            nt.links.new(tex.outputs['Color'], col_in[0])
            col_in[1].default_value = (*V["outside_tint"], 1)
            nt.links.new(col_out, emn.inputs['Color'])
# the lamp shade glows only in the lamp variant
for m in room.data.materials:
    pb = C.principled(m)
    if pb is not None and pb.inputs.get('Emission Strength') is not None and pb.inputs['Emission Strength'].default_value > 0:
        if "shade_emission" not in m:
            m["shade_emission"] = pb.inputs['Emission Strength'].default_value
        pb.inputs['Emission Strength'].default_value = m["shade_emission"] * V.get("shade", 0.0)
gem = glow.data.materials[0].node_tree.nodes["GLOW"]
gem.inputs['Color'].default_value = (1, 1, 1, 1)
gem.inputs['Strength'].default_value = V.get("glow", 0.0)
glow.hide_render = V.get("glow", 0.0) <= 0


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


if V.get("sun", 0) > 0:
    sd = C.B(meta["sun"]["target"]) - C.B(meta["sun"]["pos"])
    sun = add_light("sun", 'SUN', C.B(meta["sun"]["pos"]), V["sun"], C.hex_rgb(meta["sun"]["color"]), angle=math.radians(V.get("sun_angle", 1.5)))
    sun.rotation_euler = sd.to_track_quat('-Z', 'Y').to_euler()
if V.get("pendant", 0) > 0:
    add_light("pendant", 'SPOT', C.B(meta["lamp"]["pos"]), V["pendant"], C.hex_rgb(meta["lamp"]["color"]),
              spot_size=2 * meta["lamp"]["angle"], spot_blend=meta["lamp"]["penumbra"], shadow_soft_size=0.06)
    add_light("uplight", 'POINT', C.B(meta["up"]["pos"]) + Vector((0, 0, 0.12)), V["uplight"], C.hex_rgb(meta["up"]["color"]), shadow_soft_size=0.05)
if V.get("lava", 0) > 0:
    add_light("lava", 'POINT', C.B(meta["lava"]["pos"]) + Vector((0, -0.08, 0)), V["lava"], C.hex_rgb(meta["lava"]["color"]), shadow_soft_size=0.04)
if V.get("streetlamp", 0) > 0:
    w = meta["window"]
    add_light("streetlamp", 'POINT', C.B((w["x"] - 2.2, 2.9, w["z"] - 0.6)), V["streetlamp"], (1.0, 0.62, 0.30), shadow_soft_size=0.15)
if V.get("sky_fill", 0) > 0:
    w = meta["window"]
    bpy.ops.mesh.primitive_plane_add(size=1.0, location=C.B((w["x"] - 0.4, (w["y0"] + w["y1"]) / 2, w["z"])))
    p = bpy.context.active_object
    p.scale = (w["w"], w["y1"] - w["y0"], 1)
    p.rotation_euler = (0, math.radians(90), 0)  # normal along +X (into the room)
    m = bpy.data.materials.new("skyfill")
    m.use_nodes = True
    for nd in list(m.node_tree.nodes):
        m.node_tree.nodes.remove(nd)
    o2 = m.node_tree.nodes.new('ShaderNodeOutputMaterial')
    e2 = m.node_tree.nodes.new('ShaderNodeEmission')
    e2.inputs['Color'].default_value = (*V["sky_color"], 1)
    e2.inputs['Strength'].default_value = V["sky_fill"]
    m.node_tree.links.new(e2.outputs['Emission'], o2.inputs['Surface'])
    p.data.materials.append(m)
    try:
        p.visible_camera = False
    except Exception:
        pass

C.cycles(samples, bounces=4)

if '--env' in args:
    pc = meta["picture_world"]
    seat_eye = (pc[0], pc[1] + 0.03, pc[2] + meta["dist"])
    pcd = bpy.data.cameras.new("pano")
    pcd.type = 'PANO'
    try:
        pcd.panorama_type = 'EQUIRECTANGULAR'
    except Exception:
        pcd.cycles.panorama_type = 'EQUIRECTANGULAR'
    pano = bpy.data.objects.new("pano", pcd)
    sc.collection.objects.link(pano)
    pano.location = C.B(seat_eye)
    pano.rotation_euler = (math.radians(90), 0, 0)
    C.render_still(pano, os.path.join(outdir, f"env_{variant}.png"), 1024, 512, 32, 0.0, view='Standard')
    cam = C.add_camera("check", C.B((0.9, 1.25, 1.4)), C.B((-0.6, 0.8, -1.2)), fov_deg=80)
    C.render_still(cam, os.path.join(outdir, f"check_{variant}.png"), 480, 300, 24, 0.0)
    print("env", round(time.time() - t0, 1))

img = bpy.data.images.new("lm_" + variant, res, res, alpha=False, float_buffer=True)
C.setup_bake_target(room, img)
sc.cycles.samples = samples
C.bake_diffuse(room, margin_px=6 if res >= 2048 else 4)
import numpy as np  # noqa: E402
np.save(os.path.join(outdir, f"lm_{variant}.npy"), C.image_to_numpy(img)[:, :, :3])
print("baked", variant, res, samples, round(time.time() - t0, 1), "s")
