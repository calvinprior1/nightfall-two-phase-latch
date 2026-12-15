#!/usr/bin/env python3
"""Install-Nightfall-Retro - Nightfall with the TV Set and the 90s Room, installed over your current copy.

  python Install-Nightfall-Retro.py            build, sign and install
  python Install-Nightfall-Retro.py restore    put back the previous two-phase copy

What it does:
  1. Copies the official Nightfall v0.9.2 app file and puts in, from this folder:
       - the video library (libnightfall-stream.build-14.so: two-phase latch + Adaptive Pacing),
       - Nightfall-Retro-Overlay-3.zip: the TV Set and 90s Room plus the Adaptive Pacing setting.
     The debug port option stays on. Nothing else in the app changes.
  2. Signs the copy with the same signing tool as before, so it installs over your current copy.
  3. After you type YES: installs it. Settings and the Meteor pairing are kept.
"""
import glob
import hashlib
import json
import os
import struct
import subprocess
import sys
import time
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
OFFICIAL_SHA256 = "4e1c4b8b94f66bb7beda48e5da61737ca30d4e80e761a6961be634686b9acd62"
LIB_FILE = os.path.join(HERE, "libnightfall-stream.build-14.so")
LIB_SHA256 = "f8b10466aedac2265ef7d8485fc8cce4eba305d7c87b52a87484d51e509091ce"
LIB_ENTRY = "lib/arm64-v8a/libnightfall-stream.android.template_release.arm64.so"
OVERLAY_FILE = os.path.join(HERE, "Nightfall-Retro-Overlay-3.zip")
OVERLAY_SHA256 = "907605dd5237394d3b08c6adbd638a0aca60344c3ab20aa52ae535a1f8be8966"
RELEASES = "https://github.com/calvinprior1/nightfall-two-phase-latch/releases/download/"
OVERLAY_URL = "https://github.com/calvinprior1/nightfall-two-phase-latch/raw/retro-tv-room/retro/dist/Nightfall-Retro-Overlay-3.zip"
LIB_URL = RELEASES + "build-14/libnightfall-stream.android.arm64.so"
OFFICIAL_URL = "https://github.com/tB0nE/nightfall/releases/download/v0.9.2/Nightfall-Android-v0.9.2-arm64-v8a.apk"
OFFICIAL_FILE = os.path.join(HERE, "Nightfall-Android-v0.9.2-arm64-v8a.apk")
SIGNER_URL = "https://github.com/patrickfav/uber-apk-signer/releases/download/v1.3.0/uber-apk-signer-1.3.0.jar"
SIGNER_FILE = os.path.join(HERE, "uber-apk-signer-1.3.0.jar")
SIGNER_SHA256 = "e1299fd6fcf4da527dd53735b56127e8ea922a321128123b9c32d619bba1d835"
OPTION = b"--nf-dev-bridge"
UNSIGNED = os.path.join(HERE, "Nightfall-retro-unsigned.apk")
OUT_DIR = os.path.join(HERE, "Nightfall-retro-signed")
PREVIOUS = os.path.join(HERE, "Nightfall-twophase-signed")
PACKAGE = "app.nightfall.quest"
STORE_EXT = (".png", ".nfl", ".nfm")


def stop(message):
    print("\n" + message)
    input("Press Enter to close.")
    sys.exit(1)


def find(candidates):
    for item in candidates:
        if item and os.path.isfile(item):
            return item
    return None


def run(command, timeout=600):
    print("  > " + " ".join(('"%s"' % part) if " " in part else part for part in command))
    done = subprocess.run(command, capture_output=True, text=True, timeout=timeout)
    text = ((done.stdout or "") + (done.stderr or "")).strip()
    for line in text.splitlines()[-25:]:
        print("    " + line)
    return done.returncode, text


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def fetch(url, path, expected_sha256, what):
    """Download a missing file from GitHub and check it before use."""
    import urllib.request
    print(f"  Not in this folder: {what}. Downloading it from GitHub...")
    temporary = path + ".part"
    with urllib.request.urlopen(url, timeout=120) as response, open(temporary, "wb") as out:
        total = int(response.headers.get("Content-Length") or 0)
        done = 0
        while True:
            block = response.read(1 << 20)
            if not block:
                break
            out.write(block)
            done += len(block)
            if total:
                print(f"\r    {done * 100 // total}%", end="", flush=True)
    print()
    if sha256_file(temporary) != expected_sha256:
        os.remove(temporary)
        stop(f"The downloaded {what} does not match the expected file. Nothing was changed.")
    os.replace(temporary, path)


def options_with_flag(blob):
    count = struct.unpack_from("<i", blob, 0)[0]
    offset, options = 4, []
    for _ in range(count):
        length = struct.unpack_from("<i", blob, offset)[0]
        offset += 4
        options.append(blob[offset:offset + length])
        offset += length
    if offset != len(blob):
        raise ValueError("launch-options file has an unexpected layout")
    if OPTION not in options:
        options.append(OPTION)
    return struct.pack("<i", len(options)) + b"".join(struct.pack("<i", len(item)) + item for item in options)


def compose(source, lib_file, overlay_file, out_file, check_hashes=True):
    """Official app + library + overlay -> unsigned app. Returns the number of entries replaced/added."""
    new_lib = open(lib_file, "rb").read()
    overlay = zipfile.ZipFile(overlay_file)
    manifest = json.loads(overlay.read("overlay.json"))
    files = manifest["files"]
    if check_hashes:
        for name, meta in files.items():
            if hashlib.sha256(overlay.read(name)).hexdigest() != meta["sha256"]:
                raise ValueError("overlay entry damaged: " + name)
    original = zipfile.ZipFile(source)
    seen = set()
    with zipfile.ZipFile(out_file, "w") as output:
        for info in original.infolist():
            name = info.filename
            if name.startswith("META-INF/") and (name.endswith((".RSA", ".DSA", ".EC", ".SF")) or name == "META-INF/MANIFEST.MF"):
                continue
            if name == "assets/_cl_":
                data = options_with_flag(original.read(name))
            elif name == LIB_ENTRY:
                data = new_lib
            elif name in files:
                data = overlay.read(name)
                seen.add(name)
            else:
                data = original.read(name)
            entry = zipfile.ZipInfo(name, date_time=info.date_time)
            entry.compress_type = info.compress_type
            entry.external_attr = info.external_attr
            entry.create_system = info.create_system
            output.writestr(entry, data)
        for name in sorted(files):
            if name in seen:
                continue
            if not files[name]["new"]:
                raise ValueError("overlay replaces an entry the app does not have: " + name)
            entry = zipfile.ZipInfo(name, date_time=(2026, 12, 13, 0, 0, 0))
            entry.compress_type = zipfile.ZIP_STORED if name.endswith(STORE_EXT) else zipfile.ZIP_DEFLATED
            entry.external_attr = 0o644 << 16
            output.writestr(entry, overlay.read(name))
    check = zipfile.ZipFile(out_file)
    if check.testzip() is not None:
        raise ValueError("the written copy fails its own check")
    if hashlib.sha256(check.read(LIB_ENTRY)).hexdigest() != LIB_SHA256:
        raise ValueError("the library in the copy is not the expected one")
    for name, meta in files.items():
        if hashlib.sha256(check.read(name)).hexdigest() != meta["sha256"]:
            raise ValueError("entry not written correctly: " + name)
    return len(files)


def build_copy():
    if not os.path.isfile(OFFICIAL_FILE):
        fetch(OFFICIAL_URL, OFFICIAL_FILE, OFFICIAL_SHA256, "the official Nightfall v0.9.2 app (113 MB)")
    source = OFFICIAL_FILE
    print("  Official app file:", os.path.basename(source))
    if sha256_file(source) != OFFICIAL_SHA256:
        stop("That file is not the official v0.9.2 app. Stopping so nothing mismatched gets installed.")
    if not os.path.isfile(LIB_FILE):
        fetch(LIB_URL, LIB_FILE, LIB_SHA256, "the video library (build 14)")
    if sha256_file(LIB_FILE) != LIB_SHA256:
        stop("libnightfall-stream.build-14.so is not the expected file (build 14).")
    if not os.path.isfile(OVERLAY_FILE):
        fetch(OVERLAY_URL, OVERLAY_FILE, OVERLAY_SHA256, "the TV Set and 90s Room files")
    if sha256_file(OVERLAY_FILE) != OVERLAY_SHA256:
        stop("Nightfall-Retro-Overlay-3.zip is not the expected file (wrong or damaged download).")
    count = compose(source, LIB_FILE, OVERLAY_FILE, UNSIGNED)
    print("  Copy written (%d files from the overlay): %s" % (count, os.path.basename(UNSIGNED)))


def sign():
    java = find([r"C:\Program Files\Java\jdk-21\bin\java.exe"] + glob.glob(r"C:\Program Files\Java\*\bin\java.exe")
                + glob.glob(r"C:\Program Files\Eclipse Adoptium\*\bin\java.exe")) or "java"
    if not os.path.isfile(SIGNER_FILE):
        fetch(SIGNER_URL, SIGNER_FILE, SIGNER_SHA256, "the signing tool (uber-apk-signer 1.3.0)")
    signer = SIGNER_FILE
    try:
        subprocess.run([java, "-version"], capture_output=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        stop("Java is needed to sign the app. Install a Java runtime (for example Eclipse Temurin 21) and run this again.")
    os.makedirs(OUT_DIR, exist_ok=True)
    for old in glob.glob(os.path.join(OUT_DIR, "*.apk")):
        try:
            os.remove(old)
        except OSError:
            pass
    code, _ = run([java, "-jar", signer, "-a", UNSIGNED, "-o", OUT_DIR, "--allowResign"])
    signed = find(sorted(glob.glob(os.path.join(OUT_DIR, "*Signed*.apk"))))
    if code != 0 or not signed:
        stop("Signing did not produce a file. Copy the lines above to Claude.")
    print("  Signed copy:", signed)
    return signed


def install(apk, what):
    adb = find([r"C:\platform-tools\adb.exe", os.path.join(os.environ.get("APPDATA", ""), "SideQuest", "platform-tools", "adb.exe")]) or "adb"

    def headset_ready(seconds=90):
        told = False
        for _ in range(seconds // 3):
            listing = subprocess.run([adb, "devices"], capture_output=True, text=True, timeout=30).stdout
            if any(line.strip().endswith("device") for line in listing.splitlines()[1:]):
                return True
            if not told:
                print("  Headset not visible. Plug in the USB cable, put the headset on or wake it. Waiting...")
                told = True
            time.sleep(3)
        return False

    try:
        subprocess.run([adb, "version"], capture_output=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        stop("adb (Android platform-tools) was not found. Install SideQuest or platform-tools to C:\\platform-tools and run this again.")
    if not headset_ready():
        stop("No headset found. Connect the Quest by USB cable, wake it, then run this again.")
    print()
    print(f"  This installs {what} over the Nightfall on the headset. Settings and pairing are kept.")
    if input("  Type YES to go ahead: ").strip().upper() != "YES":
        stop("Stopped. Nothing was changed on the headset.")
    run([adb, "shell", "am", "force-stop", PACKAGE], timeout=30)
    text = ""
    for _ in range(3):
        if not headset_ready():
            break
        _, text = run([adb, "install", "-r", apk], timeout=900)
        if "Success" in text or ("no devices" not in text and "offline" not in text):
            break
        time.sleep(3)
    if "Success" not in text and ("UPDATE_INCOMPATIBLE" in text or "signatures do not match" in text):
        print("\n  The headset will not update in place because the installed app was signed differently.")
        print("  Installing would need Nightfall uninstalled first, which clears its settings and Meteor pairing.")
        if input("  Type YES to uninstall and install: ").strip().upper() != "YES":
            stop("Stopped. Nothing was changed on the headset.")
        run([adb, "uninstall", PACKAGE], timeout=120)
        _, text = run([adb, "install", apk], timeout=900)
    if "Success" not in text:
        stop("The install did not report Success. Copy the lines above to Claude.")


def main():
    if len(sys.argv) > 1 and sys.argv[1].lower() == "restore":
        print("PUT BACK NIGHTFALL WITHOUT THE TV SET AND ROOM\n")
        previous = find(sorted(glob.glob(os.path.join(PREVIOUS, "*Signed*.apk"))))
        if previous:
            install(previous, "the previous copy")
        else:
            # No earlier copy here: put back the plain official v0.9.2, signed the same way so it updates in place.
            global UNSIGNED
            if not os.path.isfile(OFFICIAL_FILE):
                fetch(OFFICIAL_URL, OFFICIAL_FILE, OFFICIAL_SHA256, "the official Nightfall v0.9.2 app (113 MB)")
            if sha256_file(OFFICIAL_FILE) != OFFICIAL_SHA256:
                stop("The official app file is not the expected v0.9.2.")
            UNSIGNED = OFFICIAL_FILE
            install(sign(), "the plain official v0.9.2")
        print("\nDone. Nightfall is back to the copy without the TV Set and room.")
        input("\nPress Enter to close.")
        return
    print("NIGHTFALL WITH TV SET, 90s ROOM AND ADAPTIVE PACING: build, sign, install\n")
    print("STEP 1 - make the copy")
    build_copy()
    print("\nSTEP 2 - sign it")
    signed = sign()
    print("\nSTEP 3 - install on the headset")
    install(signed, "the Adaptive Pacing copy (with TV Set and 90s Room)")
    print("\nInstalled. In the headset:")
    print("  - TV Set: open the menu, tap the gear (Settings), scroll to TV Set: Black, Silver, Wood, Off.")
    print("  - 90s Room: Display tab > Background > 90s Room (passthrough turns off by itself).")
    print("  - Settings > 90s Room: Time, Lamp, Sounds, CRT Corner.")
    print("  - Sharp Distance (Settings > TV Set) puts the screen where small text is readable.")
    print("  - Balanced Pacing (Settings) now cycles Off > Adaptive > On. Adaptive is the new one: no added")
    print("    delay normally; after a late frame it plays the bunched frames in order instead of jumping.")
    print("  If anything goes wrong, run 'Restore Nightfall.cmd'.")
    input("\nPress Enter to close.")


if __name__ == "__main__":
    try:
        main()
    except subprocess.TimeoutExpired:
        stop("A step took too long and was stopped. Copy the lines above to Claude.")
    except Exception as error:
        stop(f"Stopped on an error: {type(error).__name__}: {error}")
