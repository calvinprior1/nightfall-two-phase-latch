#!/usr/bin/env python3
"""Build the TV Set / 90s Room overlay for Nightfall v0.9.2 and test-compose the app from it.

Inputs: the official v0.9.2 APK, the Godot export pack of the modified project (for the
compiled scripts, locale files and CJK fonts), and the baked retro assets. The overlay holds
every changed or new APK entry plus a rebuilt assets.sparsepck (Godot's file index for the
package), so the headset sees the new files with their true sizes.
"""
import hashlib
import json
import os
import struct
import sys
import zipfile

OFFICIAL = '/home/claude/work/nf/nightfall.apk'
OFFICIAL_SHA256 = '4e1c4b8b94f66bb7beda48e5da61737ca30d4e80e761a6961be634686b9acd62'
PACK = '/tmp/nf_pack_mod.zip'
ASSETS = sys.argv[1] if len(sys.argv) > 1 else '/home/claude/work/retro/game_final'
OUT_DIR = '/home/claude/work/retro/dist'
OVERLAY = os.path.join(OUT_DIR, 'Nightfall-Retro-Overlay.zip')
STORE_EXT = ('.png', '.nfl', '.nfm')  # already compressed


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def allowed(name):
    if name.startswith('locale/') and name.endswith('.json'):
        return True
    if name.startswith('.godot/imported/noto-sans-cjk') and name.endswith('.fontdata'):
        return True
    if name.endswith('.gdc') or name.endswith('.gd.remap'):
        return True
    return name.startswith('src/retro/')


def read_sparse(blob):
    magic, ver, ma, mi, pa, flags = struct.unpack_from('<4sIIIII', blob, 0)
    assert magic == b'GDPC' and ver == 4 and flags & 4, (magic, ver, flags)
    file_base, dir_off = struct.unpack_from('<QQ', blob, 24)
    header = blob[:dir_off]
    off = dir_off
    count = struct.unpack_from('<I', blob, off)[0]
    off += 4
    entries = []
    for _ in range(count):
        sl = struct.unpack_from('<I', blob, off)[0]
        off += 4
        path = blob[off:off + sl].rstrip(b'\0').decode()
        off += sl
        o, size = struct.unpack_from('<QQ', blob, off)
        off += 16
        md5 = blob[off:off + 16]
        off += 16
        fl = struct.unpack_from('<I', blob, off)[0]
        off += 4
        entries.append([path, o, size, md5, fl])
    assert off == len(blob)
    return header, entries


def write_sparse(header, entries):
    out = bytearray(header)
    out += struct.pack('<I', len(entries))
    for path, o, size, md5, fl in entries:
        p = path.encode()
        pad = (4 - len(p) % 4) % 4
        out += struct.pack('<I', len(p) + pad) + p + b'\0' * pad
        out += struct.pack('<QQ', o, size) + md5 + struct.pack('<I', fl)
    return bytes(out)


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    apk_bytes = open(OFFICIAL, 'rb').read()
    assert sha256(apk_bytes) == OFFICIAL_SHA256, 'not the official v0.9.2 APK'
    apk = zipfile.ZipFile(OFFICIAL)
    names = set(apk.namelist())
    pack = zipfile.ZipFile(PACK)
    files = {}
    for n in pack.namelist():
        if not allowed(n):
            continue
        data = pack.read(n)
        target = 'assets/' + n
        if target in names and apk.read(target) == data:
            continue
        files[target] = data
    for f in sorted(os.listdir(ASSETS)):
        files['assets/assets/retro/' + f] = open(os.path.join(ASSETS, f), 'rb').read()

    header, entries = read_sparse(apk.read('assets/assets.sparsepck'))
    known = {e[0] for e in entries}
    for e in entries:
        target = 'assets/' + e[0]
        if target in files:
            e[2] = len(files[target])
            e[3] = hashlib.md5(files[target]).digest()
    for target in sorted(files):
        rel = target[len('assets/'):]
        if rel not in known:
            entries.append([rel, 0, len(files[target]), hashlib.md5(files[target]).digest(), 0])
    files['assets/assets.sparsepck'] = write_sparse(header, entries)

    manifest = {
        'what': 'Nightfall v0.9.2 + TV Set and 90s Room (overlay)',
        'official_sha256': OFFICIAL_SHA256,
        'files': {n: {'sha256': sha256(d), 'size': len(d), 'new': n not in names} for n, d in sorted(files.items())},
    }
    with zipfile.ZipFile(OVERLAY, 'w') as z:
        z.writestr('overlay.json', json.dumps(manifest, indent=1))
        for n, d in sorted(files.items()):
            info = zipfile.ZipInfo(n, date_time=(2026, 12, 13, 0, 0, 0))
            info.compress_type = zipfile.ZIP_STORED if n.endswith(STORE_EXT) else zipfile.ZIP_DEFLATED
            z.writestr(info, d)
    new = sum(1 for v in manifest['files'].values() if v['new'])
    print(f"overlay: {len(files)} entries ({new} new), {os.path.getsize(OVERLAY)} bytes, sha256 {sha256(open(OVERLAY, 'rb').read())}")


if __name__ == '__main__':
    main()
