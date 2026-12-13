"""Collect the update-2 game assets into one folder and write room.json.

Inputs: game_room3/ (room export with light layers), game_variants/ (Silver, Wood, Portable),
game_release/ (Black set, studio panorama), var/env_<time>.png, sounds/.
room.json carries, per time: panorama, the outside view's tint and greyness, and the tint that
makes a studio-baked set match the room's light where the Black set stands (measured from the
lightmaps: mean light on the baked-in set's surfaces in the room / mean light on the same set in
the studio).
"""
import json, os, shutil, struct, sys, zlib
import numpy as np

R = '/home/claude/work/retro'
OUT = sys.argv[1] if len(sys.argv) > 1 else f'{R}/game_v3'
os.makedirs(OUT, exist_ok=True)


def read_nfm(path):
    d = open(path, 'rb').read()
    n = struct.unpack('<I', d[4:8])[0]
    head = json.loads(d[8:8 + n])
    body = zlib.decompress(d[8 + n:])
    return head, body


def read_nfl(path):
    d = open(path, 'rb').read()
    w, h, packed, raw = struct.unpack('<IIII', d[4:20])
    a = np.frombuffer(zlib.decompress(d[20:20 + packed]), dtype=np.float16).reshape(h, w, 3)
    return a.astype(np.float32)          # rows top-first, UV v down (as written)


def mean_light(head, body, lm, prefix):
    acc, cnt = np.zeros(3), 0
    h, w = lm.shape[:2]
    for s in head['surfaces']:
        if prefix is not None and not s['name'].startswith(prefix):
            continue
        if s['kind'] not in ('lit', 'lit_vc') or s.get('uv1', -1) < 0:
            continue
        uv = np.frombuffer(body[s['uv1']:s['uv1'] + s['vertices'] * 8], dtype=np.float32).reshape(-1, 2)
        x = np.clip((uv[:, 0] * w).astype(int), 0, w - 1)
        y = np.clip((uv[:, 1] * h).astype(int), 0, h - 1)
        v = lm[y, x]
        v = v[v.sum(axis=1) > 0]
        acc += v.sum(axis=0)
        cnt += len(v)
    return acc / max(cnt, 1)


def copy_all(src, names=None):
    for f in sorted(os.listdir(src)):
        if names is None or f in names:
            p = os.path.join(src, f)
            if os.path.isfile(p) and not f.endswith(('.import', 'DONE')):
                shutil.copy2(p, os.path.join(OUT, f))


# Black set + studio panorama from the first release; old single-lightmap room files are replaced
for f in os.listdir(f'{R}/game_release'):
    if f.startswith('room') or f == 'env_room.png':
        continue
    shutil.copy2(f'{R}/game_release/{f}', os.path.join(OUT, f))
copy_all(f'{R}/game_room3')
copy_all(f'{R}/game_variants')
copy_all(f'{R}/sounds')
for t in ('evening', 'night', 'rain'):
    shutil.copy2(f'{R}/var/env_{t}.png', os.path.join(OUT, f'env_{t}.png'))

room_head, room_body = read_nfm(os.path.join(OUT, 'room.nfm'))
tv_head, tv_body = read_nfm(os.path.join(OUT, 'tv.nfm'))
studio = mean_light(tv_head, tv_body, read_nfl(os.path.join(OUT, tv_head['lightmap'])), None)
tint = {}
for name, file in room_head['lightmaps'].items():
    tint[name] = (mean_light(room_head, room_body, read_nfl(os.path.join(OUT, file)), 'tv_set:') / studio).round(4).tolist()
print('studio mean', studio, 'tints', tint)
config = {
    'times': {
        'evening': {'env': 'env_evening.png', 'outside': [1.0, 1.0, 1.0], 'outside_grey': 0.0, 'set_tint': tint['evening']},
        'night': {'env': 'env_night.png', 'outside': [0.07, 0.08, 0.16], 'outside_grey': 0.3, 'set_tint': tint['night']},
        'rain': {'env': 'env_rain.png', 'outside': [0.55, 0.6, 0.68], 'outside_grey': 0.85, 'set_tint': tint['rain']},
    },
    'lamp_set_tint': tint['lamp'],
}
json.dump(config, open(os.path.join(OUT, 'room.json'), 'w'), indent=1)
total = sum(os.path.getsize(os.path.join(OUT, f)) for f in os.listdir(OUT))
print(len(os.listdir(OUT)), 'files', round(total / 1e6, 2), 'MB')
