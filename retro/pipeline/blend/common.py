"""Shared helpers for the Nightfall retro scene bake (Blender 5.3 as a Python module)."""
import bpy
import math
import json
import os
import struct
import zlib
from mathutils import Vector, Matrix

UNLIT = {"outside", "vcr_display", "hifi_display", "bulb", "tv_led", "console_led", "lava_glass"}
GLASS = {"window_glass", "cabinet_glass"}


def B(v):
    """three.js / glTF (Y up) -> Blender (Z up)."""
    return Vector((v[0], -v[2], v[1]))


def hex_rgb(h):
    """sRGB hex -> linear tuple."""
    def lin(c):
        c /= 255.0
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    return (lin((h >> 16) & 255), lin((h >> 8) & 255), lin(h & 255))


def fresh():
    bpy.ops.wm.read_factory_settings(use_empty=True)


def import_glb(path):
    bpy.ops.import_scene.gltf(filepath=path)
    return [o for o in bpy.context.scene.objects if o.type == 'MESH']


def principled(mat):
    if not mat or not mat.node_tree:
        return None
    for n in mat.node_tree.nodes:
        if n.type == 'BSDF_PRINCIPLED':
            return n
    return None


def linked_image(node_input):
    """Follow a socket back to an image texture node (through mapping, separate etc.)."""
    if node_input is None or not node_input.is_linked:
        return None, None
    seen = set()
    stack = [node_input.links[0].from_node]
    while stack:
        n = stack.pop()
        if n in seen:
            continue
        seen.add(n)
        if n.type == 'TEX_IMAGE':
            mapping = None
            vec = n.inputs.get('Vector')
            if vec is not None and vec.is_linked:
                m = vec.links[0].from_node
                if m.type == 'MAPPING':
                    mapping = m
            return n, mapping
        for i in n.inputs:
            if i.is_linked:
                stack.append(i.links[0].from_node)
    return None, None


def mapping_values(mapping):
    if mapping is None:
        return (0.0, 0.0, 1.0, 1.0, 0.0)
    loc = mapping.inputs['Location'].default_value
    rot = mapping.inputs['Rotation'].default_value
    sca = mapping.inputs['Scale'].default_value
    return (round(loc[0], 5), round(loc[1], 5), round(sca[0], 5), round(sca[1], 5), round(rot[2], 5))


def material_info(mat, obj_name=""):
    """Plain description of a glTF-imported material for the headset shader."""
    p = principled(mat)
    info = {"name": mat.name if mat else "none", "color": [1, 1, 1, 1], "rough": 0.6, "metal": 0.0,
            "emit": [0, 0, 0], "tex": None, "uv": (0.0, 0.0, 1.0, 1.0, 0.0), "alpha": 1.0, "clearcoat": 0.0,
            "unlit": False}
    if p is None:
        # glTF unlit materials import as a node group; find the colour from any image or RGB node.
        if mat and mat.node_tree:
            for n in mat.node_tree.nodes:
                if n.type == 'TEX_IMAGE' and n.image:
                    info["tex"] = n.image
                    vec = n.inputs.get('Vector')
                    if vec is not None and vec.is_linked and vec.links[0].from_node.type == 'MAPPING':
                        info["uv"] = mapping_values(vec.links[0].from_node)
                if n.type == 'RGB':
                    c = n.outputs[0].default_value
                    info["color"] = [c[0], c[1], c[2], 1.0]
            # importer keeps the factor in a mix node or as base colour on a group; fall back to viewport colour
            if info["tex"] is None and info["color"] == [1, 1, 1, 1]:
                c = mat.diffuse_color
                info["color"] = [c[0], c[1], c[2], 1.0]
        info["unlit"] = True
        return info
    bc = p.inputs['Base Color']
    img, mapping = linked_image(bc)
    if img is not None:
        info["tex"] = img.image
        info["uv"] = mapping_values(mapping)
        # glTF baseColorFactor: the texture is linked straight in when the factor is white,
        # otherwise through a multiply (Mix) node whose other colour input holds the factor.
        factor = [1.0, 1.0, 1.0]
        src = bc.links[0].from_node
        if src.type in ('MIX', 'MIX_RGB'):
            for inp in src.inputs:
                if inp.type == 'RGBA' and not inp.is_linked:
                    dv = inp.default_value
                    factor = [dv[0], dv[1], dv[2]]
                    break
        info["color"] = factor + [1.0]
    else:
        c = bc.default_value
        info["color"] = [c[0], c[1], c[2], 1.0]
    info["rough"] = float(p.inputs['Roughness'].default_value)
    info["metal"] = float(p.inputs['Metallic'].default_value)
    a = p.inputs['Alpha']
    info["alpha"] = float(a.default_value) if not a.is_linked else 1.0
    ec = p.inputs.get('Emission Color')
    es = p.inputs.get('Emission Strength')
    if ec is not None and es is not None:
        e = ec.default_value
        s = float(es.default_value)
        info["emit"] = [e[0] * s, e[1] * s, e[2] * s]
    cc = p.inputs.get('Coat Weight')
    if cc is not None:
        info["clearcoat"] = float(cc.default_value)
    return info


def material_key(info):
    t = info["tex"].name if info["tex"] is not None else ""
    r = lambda v: round(float(v), 3)
    return (t, tuple(r(x) for x in info["color"]), r(info["rough"]), r(info["metal"]), tuple(r(x) for x in info["emit"]),
            info["uv"], r(info["alpha"]), r(info["clearcoat"]), info["unlit"])


def dedupe_materials(objs):
    """Point every slot at one material per distinct look."""
    seen = {}
    for o in objs:
        for slot in o.material_slots:
            m = slot.material
            if m is None:
                continue
            k = material_key(material_info(m))
            if k in seen:
                slot.material = seen[k]
            else:
                seen[k] = m
    return len(seen)


def ensure_explicit_uv(mat, uv_name):
    """Image nodes without a vector input use the render-active UV map; pin them to the texture UVs."""
    if not mat or not mat.node_tree:
        return
    nt = mat.node_tree
    for n in list(nt.nodes):
        if n.type == 'TEX_IMAGE':
            vec = n.inputs.get('Vector')
            if vec is not None and not vec.is_linked:
                uvn = nt.nodes.new('ShaderNodeUVMap')
                uvn.uv_map = uv_name
                nt.links.new(uvn.outputs['UV'], vec)
            elif vec is not None and vec.is_linked:
                src = vec.links[0].from_node
                if src.type == 'MAPPING':
                    mv = src.inputs.get('Vector')
                    if mv is not None and not mv.is_linked:
                        uvn = nt.nodes.new('ShaderNodeUVMap')
                        uvn.uv_map = uv_name
                        nt.links.new(uvn.outputs['UV'], mv)


def make_emission_material(info, strength=1.0, name=None):
    m = bpy.data.materials.new(name or ("emit_" + info["name"]))
    m.use_nodes = True
    nt = m.node_tree
    for n in list(nt.nodes):
        nt.nodes.remove(n)
    out = nt.nodes.new('ShaderNodeOutputMaterial')
    em = nt.nodes.new('ShaderNodeEmission')
    em.inputs['Strength'].default_value = strength
    c = info["color"]
    em.inputs['Color'].default_value = (c[0], c[1], c[2], 1.0)
    if info["tex"] is not None:
        tx = nt.nodes.new('ShaderNodeTexImage')
        tx.image = info["tex"]
        uvn = nt.nodes.new('ShaderNodeUVMap')
        uvn.uv_map = 'UVMap'
        mp = nt.nodes.new('ShaderNodeMapping')
        u = info["uv"]
        mp.inputs['Location'].default_value = (u[0], u[1], 0)
        mp.inputs['Scale'].default_value = (u[2], u[3], 1)
        mp.inputs['Rotation'].default_value = (0, 0, u[4])
        nt.links.new(uvn.outputs['UV'], mp.inputs['Vector'])
        nt.links.new(mp.outputs['Vector'], tx.inputs['Vector'])
        nt.links.new(tx.outputs['Color'], em.inputs['Color'])
    elif max(info["emit"]) > 0:
        e = info["emit"]
        em.inputs['Color'].default_value = (e[0], e[1], e[2], 1.0)
    nt.links.new(em.outputs['Emission'], out.inputs['Surface'])
    return m


def join(objs, name):
    bpy.ops.object.select_all(action='DESELECT')
    for o in objs:
        o.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]
    if len(objs) > 1:
        bpy.ops.object.join()
    j = bpy.context.view_layer.objects.active
    j.name = name
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    return j


def unparent_all(objs):
    for o in objs:
        if o.parent is not None:
            mw = o.matrix_world.copy()
            o.parent = None
            o.matrix_world = mw


def lightmap_unwrap(obj, margin=0.004):
    me = obj.data
    lm = me.uv_layers.get('lightmap') or me.uv_layers.new(name='lightmap')
    me.uv_layers.active = lm
    bpy.ops.object.select_all(action='DESELECT')
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj
    bpy.ops.object.mode_set(mode='EDIT')
    bpy.ops.mesh.select_all(action='SELECT')
    bpy.ops.uv.smart_project(angle_limit=math.radians(60), island_margin=margin, area_weight=0.0,
                             correct_aspect=True, scale_to_bounds=False)
    bpy.ops.uv.pack_islands(margin=margin, rotate=True)
    bpy.ops.object.mode_set(mode='OBJECT')
    return lm


def setup_bake_target(obj, image, uv_main='UVMap'):
    for slot in obj.material_slots:
        m = slot.material
        if not m:
            continue
        ensure_explicit_uv(m, uv_main)
        nt = m.node_tree
        node = nt.nodes.get('NF_LIGHTMAP') or nt.nodes.new('ShaderNodeTexImage')
        node.name = 'NF_LIGHTMAP'
        node.image = image
        for other in nt.nodes:
            other.select = False
        node.select = True
        nt.nodes.active = node


def cycles(samples, bounces=4):
    sc = bpy.context.scene
    sc.render.engine = 'CYCLES'
    sc.cycles.device = 'CPU'
    sc.cycles.samples = samples
    sc.cycles.use_adaptive_sampling = False
    sc.cycles.max_bounces = bounces
    sc.cycles.diffuse_bounces = bounces
    sc.cycles.glossy_bounces = 2
    sc.cycles.transmission_bounces = 2
    sc.cycles.caustics_reflective = False
    sc.cycles.caustics_refractive = False
    try:
        sc.render.threads_mode = 'AUTO'
    except Exception:
        pass


def bake_diffuse(obj, margin_px=8):
    sc = bpy.context.scene
    sc.render.bake.margin = margin_px
    try:
        sc.render.bake.margin_type = 'EXTEND'
    except Exception:
        pass
    sc.render.bake.use_clear = True
    bpy.ops.object.select_all(action='DESELECT')
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj
    me = obj.data
    lm = me.uv_layers['lightmap']
    me.uv_layers.active = lm
    lm.active_render = True
    bpy.ops.object.bake(type='DIFFUSE', pass_filter={'DIRECT', 'INDIRECT'}, margin=margin_px, use_clear=True)
    me.uv_layers['UVMap'].active_render = True


def image_to_numpy(img):
    import numpy as np
    w, h = img.size
    a = np.empty(w * h * 4, dtype=np.float32)
    img.pixels.foreach_get(a)
    return a.reshape(h, w, 4)


def numpy_to_png(arr, path):
    """arr: h x w x 3 or 4 floats 0..1, bottom row first (Blender order)."""
    import numpy as np
    h, w = arr.shape[:2]
    ch = arr.shape[2]
    data = (np.clip(arr[::-1], 0, 1) * 255.0 + 0.5).astype(np.uint8)
    raw = b''.join(b'\x00' + data[y].tobytes() for y in range(h))
    color_type = 6 if ch == 4 else 2

    def chunk(tag, payload):
        c = struct.pack('>I', len(payload)) + tag + payload
        return c + struct.pack('>I', zlib.crc32(tag + payload) & 0xffffffff)
    png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, color_type, 0, 0, 0))
    png += chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b'')
    with open(path, 'wb') as f:
        f.write(png)


def denoise(arr, kind="RTLightmap"):
    """OIDN on an HDR lightmap (h x w x 3). RTLightmap is OIDN's filter trained for baked lightmaps."""
    try:
        import numpy as np
        import pyoidn
    except Exception as e:
        print("denoise unavailable:", e)
        return arr
    dev = pyoidn.Device()
    dev.commit()
    src = np.ascontiguousarray(arr[:, :, :3].astype(np.float32))
    out = np.zeros_like(src)
    flt = pyoidn.Filter(dev, kind)
    flt.set_image(pyoidn.OIDN_IMAGE_COLOR, src, pyoidn.OIDN_FORMAT_FLOAT3)
    flt.set_image(pyoidn.OIDN_IMAGE_OUTPUT, out, pyoidn.OIDN_FORMAT_FLOAT3)
    if kind == "RT":
        flt.set_bool("hdr", True)
    flt.commit()
    flt.execute()
    err = dev.get_error()
    if err and err[0]:
        print("oidn error", err)
        return arr
    flt.release()
    dev.release()
    return out


def look_at(cam, target):
    d = Vector(target) - cam.location
    cam.rotation_euler = d.to_track_quat('-Z', 'Y').to_euler()


def add_camera(name, pos, target, fov_deg=None, lens=None):
    cd = bpy.data.cameras.new(name)
    cam = bpy.data.objects.new(name, cd)
    bpy.context.scene.collection.objects.link(cam)
    cam.location = Vector(pos)
    look_at(cam, target)
    if fov_deg:
        cd.sensor_fit = 'HORIZONTAL'
        cd.angle = math.radians(fov_deg)
    if lens:
        cd.lens = lens
    cd.clip_start = 0.02
    return cam


def render_still(cam, path, w, h, samples, exposure=0.0, view='AgX'):
    sc = bpy.context.scene
    sc.camera = cam
    sc.render.resolution_x = w
    sc.render.resolution_y = h
    sc.render.resolution_percentage = 100
    sc.cycles.samples = samples
    sc.cycles.use_denoising = True
    try:
        sc.cycles.denoiser = 'OPENIMAGEDENOISE'
    except Exception:
        pass
    sc.view_settings.view_transform = view
    sc.view_settings.exposure = exposure
    sc.render.image_settings.file_format = 'PNG'
    sc.render.filepath = path
    bpy.ops.render.render(write_still=True)
