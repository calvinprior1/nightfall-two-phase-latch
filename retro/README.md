# TV Set and 90s Room for Nightfall

A late-90s widescreen tube TV around Nightfall's main screen (passthrough or not), and a 1998
bedroom background with the TV on a cabinet and a games console beside it. Built on Nightfall
v0.9.2 (tB0nE/nightfall commit 914c724, GPL v3), with this repository's two-phase / direct video
library (build 13).

## Install (Windows, Quest connected by USB with developer mode)

Put `installer/Install-Nightfall-Retro.cmd` and `.py` in the folder that holds
`Nightfall-Android-v0.9.2-arm64-v8a.apk` and `uber-apk-signer-1.3.0.jar`, then run the `.cmd`.
It downloads the overlay (`dist/Nightfall-Retro-Overlay.zip`, from this branch) and the build 13
library (release build-13) when they are not beside it, checks every file's SHA-256, builds the app, signs it and installs it in place
(settings and Meteor pairing kept).

In the headset: Settings (gear) > TV Set; Display > Background > 90s Room; Settings > TV Set >
Sharp Distance puts the screen where small text is readable (picture 60 degrees wide: about
1,500 of a 1080p stream's 1,920 pixels reach the eye at Quest 3's 25 pixels per degree).

## Source

- `nightfall-retro.patch`: the change to Nightfall (code, menu strings in every language, CJK
  font subsets, tests, docs). Apply to commit 914c724 with `git am`; then copy `assets/` to
  `assets/retro/` in the project.
- `pipeline/`: how the assets are made. `design-preview.html` is the approved design;
  `design-preview-export.html` + `export_glb.py` export the TV and room as glTF; the `blend/`
  scripts (Blender 5.3 as the `bpy` Python module) bake the lighting with Cycles, render the
  reflection panoramas, denoise with OIDN and write the runtime files; `build_overlay.py` builds
  the overlay that the installer applies to the official app.
- `installer/`: the Windows installer.

Support this work: https://ko-fi.com/calvinprior
