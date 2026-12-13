"""Export a baked .blend to Nightfall's compact runtime format (.nfm: JSON head + zlib body) and PNG textures.

usage: python -I export_scene.py -- <baked.blend> <raw_lightmap.npy|-> <outdir> <prefix> [--scale 4.0]
Coordinates are written Y-up (Godot), triangles clockwise (Godot's front faces), UVs with v down.
"""
import sys
import os
import json
import zlib
import struct
import hashlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy  # noqa: E402
import numpy as np  # noqa: E402
import common as C  # noqa: E402

args = sys.argv[sys.argv.index('--') + 1:]
blend, raw, outdir, prefix = args[0], args[1], args[2], args[3]
LM_SCALE = 8.0
if '--scale' in args:
    LM_SCALE = float(args[args.index('--scale') + 1])
os.makedirs(outdir, exist_ok=True)
bpy.ops.wm.open_mainfile(filepath=blend)

# --- lightmap: denoise, then store sqrt(L / scale) in 8 bits (decoded as c*c*scale) -----
lm_file = None
if raw != '-':
    arr = np.load(raw)
    mask = (arr.sum(axis=2) > 0).astype(np.float32)
    den = C.denoise(arr)
    # keep the bake's own margins: where the bake wrote nothing, stay black
    den = den * mask[:, :, None] + arr * (1 - mask[:, :, None])
    den = np.maximum(den, 0)
    p = np.percentile(den[mask > 0], [50, 99, 99.9])
    print("lightmap median/99/99.9:", p)
    # Half-float RGB, rows top-down, zlib-compressed: smooth when filtered (an 8-bit RGBM
    # multiplier stepped visibly between texels on large walls).
    hgt, wid = den.shape[:2]
    half = np.ascontiguousarray(den[::-1, :, :3].astype(np.float16))
    # Keep 7 of the 10 mantissa bits (0.8% steps): invisible, and it halves the download.
    half = (half.view(np.uint16) & np.uint16(0xFFF8)).view(np.float16)
    raw_bytes = half.tobytes()
    packed_lm = zlib.compress(raw_bytes, 9)
    lm_file = prefix + "_lightmap.nfl"
    with open(os.path.join(outdir, lm_file), 'wb') as fh:
        fh.write(b'NFL1' + struct.pack('<IIII', wid, hgt, len(packed_lm), len(raw_bytes)) + packed_lm)
    print("lightmap file", lm_file, len(raw_bytes), "->", len(packed_lm))
    LM_SCALE = 1.0

textures = {}


def texture_file(img):
    if img is None:
        return None
    if img.name in textures:
        return textures[img.name]
    data = None
    if img.packed_file is not None:
        data = bytes(img.packed_file.data)
    if data is None or not data.startswith(b'\x89PNG'):
        # write via numpy from pixels
        w, h = img.size
        a = np.empty(w * h * 4, dtype=np.float32)
        img.pixels.foreach_get(a)
        a = a.reshape(h, w, 4)
        name = f"{prefix}_tex_{len(textures)}.png"
        C.numpy_to_png(a, os.path.join(outdir, name))
    else:
        digest = hashlib.sha1(data).hexdigest()[:10]
        name = f"tex_{digest}.png"
        path = os.path.join(outdir, name)
        if not os.path.exists(path):
            open(path, 'wb').write(data)
    textures[img.name] = name
    return name


body = bytearray()
surfaces = []


def put(arr):
    off = len(body)
    body.extend(arr.tobytes())
    return off


def export_object(obj, kind, info_override=None, skip=()):
    me = obj.data
    me.calc_loop_triangles()
    mw = obj.matrix_world
    nm = mw.to_3x3().inverted().transposed()
    uv0 = me.uv_layers.get('UVMap')
    uv1 = me.uv_layers.get('lightmap')
    corner_normals = me.corner_normals
    by_mat = {}
    for tri in me.loop_triangles:
        by_mat.setdefault(tri.material_index, []).append(tri)
    for mi, tris in by_mat.items():
        if mi in skip:
            continue
        mat = me.materials[mi] if mi < len(me.materials) else None
        info = info_override or C.material_info(mat, obj.name)
        verts = {}
        pos, nor, t0, t1, idx = [], [], [], [], []
        for tri in tris:
            corner = []
            for k in range(3):
                li = tri.loops[k]
                vi = tri.vertices[k]
                p = mw @ me.vertices[vi].co
                n = (nm @ corner_normals[li].vector).normalized()
                a = uv0.data[li].uv if uv0 else (0.0, 0.0)
                b = uv1.data[li].uv if uv1 else (0.0, 0.0)
                key = (round(p.x, 5), round(p.y, 5), round(p.z, 5), round(n.x, 3), round(n.y, 3), round(n.z, 3),
                       round(a[0], 5), round(a[1], 5), round(b[0], 6), round(b[1], 6))
                v = verts.get(key)
                if v is None:
                    v = len(pos)
                    verts[key] = v
                    pos.append((p.x, p.z, -p.y))
                    nor.append((n.x, n.z, -n.y))
                    t0.append((a[0], 1.0 - a[1]))
                    t1.append((b[0], 1.0 - b[1]))
                corner.append(v)
            idx.extend((corner[0], corner[2], corner[1]))  # clockwise for Godot
        P = np.asarray(pos, dtype=np.float32)
        N = np.asarray(nor, dtype=np.float32)
        U0 = np.asarray(t0, dtype=np.float32)
        U1 = np.asarray(t1, dtype=np.float32)
        I = np.asarray(idx, dtype=np.uint32)
        lo = P.min(axis=0).tolist()
        hi = P.max(axis=0).tolist()
        surf = {
            "name": f"{obj.name}:{info['name']}", "kind": kind, "vertices": len(pos), "indices": len(idx),
            "pos": put(P), "nor": put(N), "uv0": put(U0), "uv1": put(U1) if uv1 else -1, "idx": put(I),
            "aabb": [lo, hi],
            "mat": {
                "color": [round(x, 5) for x in info["color"]], "rough": round(info["rough"], 4), "metal": round(info["metal"], 4),
                "emit": [round(x, 5) for x in info["emit"]], "alpha": round(info["alpha"], 4), "clearcoat": round(info["clearcoat"], 3),
                "unlit": bool(info["unlit"]), "tex": texture_file(info["tex"]), "uv": list(info["uv"]),
            },
        }
        surfaces.append(surf)


def is_plain(info):
    return info["tex"] is None and max(info["emit"]) <= 0.0 and info["alpha"] >= 0.999 and not info["unlit"]


def srgb(c):
    c = max(0.0, min(1.0, c))
    return c * 12.92 if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055


def export_plain_merged(obj):
    """All untextured parts in one surface: colour per vertex, roughness/metal in UV0."""
    me = obj.data
    me.calc_loop_triangles()
    mw = obj.matrix_world
    nm = mw.to_3x3().inverted().transposed()
    uv1 = me.uv_layers.get('lightmap')
    cn = me.corner_normals
    infos = {}
    verts = {}
    pos, nor, t0, t1, col, idx = [], [], [], [], [], []
    for tri in me.loop_triangles:
        mi = tri.material_index
        if mi not in infos:
            mat = me.materials[mi] if mi < len(me.materials) else None
            infos[mi] = C.material_info(mat, obj.name)
        info = infos[mi]
        if not is_plain(info):
            continue
        rough = info["rough"]
        if info["clearcoat"] > 0:
            rough = min(rough, rough + (0.1 - rough) * info["clearcoat"])
        rgb = tuple(round(srgb(x), 4) for x in info["color"][:3])
        corner = []
        for k in range(3):
            li = tri.loops[k]
            p = mw @ me.vertices[tri.vertices[k]].co
            n = (nm @ cn[li].vector).normalized()
            b = uv1.data[li].uv if uv1 else (0.0, 0.0)
            key = (round(p.x, 5), round(p.y, 5), round(p.z, 5), round(n.x, 3), round(n.y, 3), round(n.z, 3),
                   round(b[0], 6), round(b[1], 6), rgb, round(rough, 3), round(info["metal"], 3))
            v = verts.get(key)
            if v is None:
                v = len(pos)
                verts[key] = v
                pos.append((p.x, p.z, -p.y))
                nor.append((n.x, n.z, -n.y))
                t0.append((rough, info["metal"]))
                t1.append((b[0], 1.0 - b[1]))
                col.append((rgb[0], rgb[1], rgb[2], 1.0))
            corner.append(v)
        idx.extend((corner[0], corner[2], corner[1]))
    if not pos:
        return set()
    P = np.asarray(pos, dtype=np.float32)
    surfaces.append({
        "name": f"{obj.name}:plain", "kind": "lit_vc", "vertices": len(pos), "indices": len(idx),
        "pos": put(P), "nor": put(np.asarray(nor, dtype=np.float32)), "uv0": put(np.asarray(t0, dtype=np.float32)),
        "uv1": put(np.asarray(t1, dtype=np.float32)), "col": put(np.asarray(col, dtype=np.float32)),
        "idx": put(np.asarray(idx, dtype=np.uint32)), "aabb": [P.min(axis=0).tolist(), P.max(axis=0).tolist()],
        "mat": {"color": [1, 1, 1, 1], "rough": 0.6, "metal": 0.0, "emit": [0, 0, 0], "alpha": 1.0, "clearcoat": 0.0,
                "unlit": False, "tex": None, "uv": [0, 0, 1, 1, 0]},
    })
    return {mi for mi, inf in infos.items() if is_plain(inf)}


lm_obj = next((o for o in bpy.data.objects if o.type == 'MESH' and o.name.endswith('_lm')), None)
if lm_obj:
    merged = export_plain_merged(lm_obj)
    export_object(lm_obj, "lit", skip=merged)

info_cache = {}
for o in bpy.data.objects:
    if o.type != 'MESH' or o == lm_obj:
        continue
    base = o.name.split('.')[0]
    if base in C.UNLIT or base in C.GLASS:
        stored = o.get("nf_info")
        info = json.loads(stored) if stored else None
        if info is not None and info.get("tex_name"):
            info["tex"] = bpy.data.images.get(info["tex_name"])
        elif info is not None:
            info["tex"] = None
        if info is None:
            info = C.material_info(o.material_slots[0].material if o.material_slots else None, o.name)
        info["uv"] = tuple(info["uv"])
        export_object(o, "glass" if base in C.GLASS else "unlit", info)

# Names of special parts survive in surface names; the headset finds them there.
head = {"version": 1, "lightmap": lm_file, "lightmap_scale": LM_SCALE, "surfaces": surfaces, "body_size": len(body)}
raw_body = bytes(body)
packed = zlib.compress(raw_body, 9)
head["body_packed"] = len(packed)
hj = json.dumps(head, separators=(',', ':')).encode()
with open(os.path.join(outdir, prefix + ".nfm"), 'wb') as f:
    f.write(b'NFM1' + struct.pack('<I', len(hj)) + hj + packed)
tri = sum(s["indices"] for s in surfaces) // 3
print(f"{prefix}: {len(surfaces)} surfaces, {tri} triangles, body {len(raw_body)} -> {len(packed)} bytes, textures {len(textures)}")
