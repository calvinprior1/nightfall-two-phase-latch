# Nightfall: TV Set, 90s Room and smooth-streaming setup — developer notes

Unofficial work on top of **Nightfall v0.9.2** (tB0nE/nightfall, commit `914c724`, GPL v3) and
**Nightfall Meteor** (Vibepollo/Vibeshine host). Written for the Nightfall developer and anyone
maintaining this fork. Source: `calvinprior1/nightfall-two-phase-latch`, branch `retro-tv-room`
(`retro/`), plus the earlier branches for the video library.

Support the author of this add-on: https://ko-fi.com/calvinprior

---

## 1. Summary

| Area | What changed | Where |
|---|---|---|
| Headset video timing | Two-phase latch and optional direct video path in `libnightfall-stream` (build 13) | branch `two-phase-latch`, release `build-13` |
| PC host pacing | Virtual monitor 1000 Hz (`frame_limiter_auto_virtual_framegen = vrr`), RTSS cap = stream rate + 0.006, host limiter off, encoder high priority, watcher that restores the virtual monitor's refresh | `pc-setup/NightfallSmooth.ps1` |
| TV Set | Baked late-90s 16:9 tube TV around the main screen, follows/scales with it | `src/retro/` |
| 90s Room | Background 4: baked 1998 bedroom with TV + games console | `src/retro/`, `assets/retro/` |
| Legibility rule | Picture placed at 60° (Sharp Distance) | `retro_scene.gd` |
| Menus | Settings > TV Set (TV Set, Sharp Distance); Display > Background > 90s Room | `menu_schema.gd`, locales |
| Update 2 | Measured-refresh RTSS cap + frame report (PC); Silver/Wood sets, CRT Corner, room times/lamp/stream-colour glow, sounds, warm-up, pad pick-up, readable-distance hint, `miss:N/min` (headset) | see §8 |
| Install | Overlay applied to the official APK, signed with uber-apk-signer, `adb install -r` | `files/Install-Nightfall-Retro.py` |

---

## 2. The timing model (why the judder went away)

Three independent rates; only the game cap is fractional.

1. **Headset display: 72 Hz.** Set by Nightfall together with the stream rate. Quest has no VRR
   and only whole-number refresh rates, so the source must fit the display.
2. **Game cap: stream rate + 0.006 fps** (72.006) in RTSS, `Limit=72006, LimitDenominator=1000`,
   `PassiveWait=1`. A slight surplus means a new frame is always available at each headset vsync;
   the surplus (≈1 frame per 167 s) is dropped by the latch. A deficit would instead repeat a frame
   periodically, which is the visible judder. Tested alternatives: 72.000 (repeats), 72.050
   (more host re-timing, worse).
3. **Virtual display: 1000 Hz.** At 72 Hz the virtual display's vblank beat against the game's
   frames and the host metronome re-anchored repeatedly. From `src/platform/windows/display_base.cpp`:
   the host metronome runs at the client fps and takes zero-timeout snapshots; on a miss it
   re-anchors on the next frame, and `wgc_pacing_smoothing` only snaps back within
   `min(2 ms, interval/4)`. At 288 Hz frames arrive on a 3.47 ms grid so snaps rarely qualify
   (~6 re-timings/min); at 1000 Hz capture is effectively immediate.
   `frame_limiter_auto_virtual_framegen = vrr` holds the virtual display at 1000 Hz
   (`createVirtualDisplay fps=1000000`). Windows can still bring it up at 60 Hz after a reboot;
   the watcher sets it to its highest mode (`ChangeDisplaySettingsEx`) whenever the host runs.

Host config written by the PC setup (`sunshine.conf`, backup `*.before-nightfall-smooth`):
```
frame_limiter_provider = none
nvenc_realtime_hags = disabled      # high instead of realtime GPU priority with HAGS on
frame_limiter_auto_virtual_framegen = vrr
dd_refresh_rate_option = disabled   # prefer_highest broke the display helper (APPLY result=false, 90 Hz)
```

**Headset side.** Build 13 of `libnightfall-stream` latches the newest decoded frame for each
display period (two-phase latch, measured +3.3 ms vs the stock path's ~11 ms Balanced Pacing
figure), with an optional direct video layer (off by default; ~4 ms estimated, not measured).
A UDP reporter (NFPH1, build 3+) sends landing position and wait per frame for the PC-side judge.

**Measured** (best run, 8 min, 1000 Hz, windows closed): 707–721 frames/10 s; headset 20 missing
frames/min (was 60), judder-likely 8 % (was 15 %), mean wait 9.4 ms.

**Not fixed by timing:** game-side stalls (CoD: 2–3/min, 30–50 ms) present on the laptop panel
without streaming. Evidence points at content streaming (disk reads in 63 % of stalls vs 34 %
otherwise, ~17 MB VRAM movement) and draw/driver stalls. Ruled out: shader cache, timer, disk
hardware, WMI polling, second limiter, encoder priority. Windows on the virtual monitor caused
110–120 ms freezes.

**Proposed next:** have the headset measure its real display period (from OpenXR predicted
display times, averaged) and report it, so the PC sets the cap to measured rate + margin instead of
nominal 72 + 0.006. Removes the residual drift between the PC and headset clocks.

---

## 3. TV Set and 90s Room — headset code

### Files (all new unless noted)
- `src/retro/retro_scene.gd` — Node added by `main.gd` `_ready()`. Owns modes, placement, eye
  buffers, tone mapper override, clock hands, VCR blink.
- `src/retro/retro_model.gd` — runtime loader for `.nfm` models, `.nfl` lightmaps, PNG textures.
  No editor import involved (works when files are dropped into an exported package).
- `src/retro/retro_lit.gdshader`, `retro_unlit.gdshader`, `retro_glass.gdshader`,
  `retro_common.gdshaderinc` — unshaded shaders.
- `assets/retro/` — `tv.nfm`, `tv_lightmap.nfl`, `room.nfm`, `room_lightmap.nfl`,
  `env_studio.png`, `env_room.png`, `tex_*.png`, `tv_tex_*.png` (~20 MB).
- Modified: `main.gd` (background label, two button fields, `retro_scene`), `app_settings.gd`
  (`tv_set_enabled`, reset), `settings_persistence.gd` (`screen/tv_set`), `settings_controller.gd`
  (`toggle_tv_set`, `tv_sharp_distance`; choosing 90s Room turns passthrough off),
  `menu_schema.gd` (Settings row "TV Set"), `state_manager.gd` (button label on load),
  `locale/*.json` (5 strings × 20 languages), CJK font subsets rebuilt with
  `tools/i18n/build_cjk_fonts.py`, `test/test_menu_schema.gd` (option count 25/26),
  new `test/test_retro_scene.gd`, `docs/plans/active/retro-tv-room.md`.

### Behaviour
- **TV Set** shows when XR is active, `tv_set_enabled`, the primary screen is flat, and not in a
  PCVR exclusive mode. Placement each frame:
  `k = max(w / 0.675, h / 0.38)`; `tv = screen_frame * T(-ANCHOR*k) * S(k)` with
  `ANCHOR = (0, 0.314, -0.008)` (picture centre in the set's frame). The tube opening always
  contains the picture; other aspects show the tube's black around it.
- **90s Room** shows when XR is active, passthrough off, `background_mode == 4`. The room hangs off
  the primary screen: screen basis forced level (yaw only), size forced to fit 0.711 × 0.4 m
  (Nightfall's minimum screen; the room was baked with a 34-inch set), room transform
  `level, screen_pos - level * ROOM_PICTURE` with `ROOM_PICTURE = (-0.19715, 0.79075, -1.16176)`.
- **Entering either** remembers the screen's transform/size/curvature, makes all screens flat,
  sizes the primary to the set and places it at the sharp distance straight ahead, 4° below eye
  level. Leaving restores it. **Sharp Distance**: `d = max(0.5, (w/2) / tan(30°))` = 0.87 w along
  the current head→screen direction.
- **Eye buffers.** Nightfall on Quest is projectionless (`set_submit_projection_layer(false)`,
  everything is compositor layers). While TV or room shows, `RetroScene` enables the projection
  layer and `msaa_3d = 4x`, and restores both after (not touched during PCVR handover/test).
  The screen picture stays the existing compositor layer, so its sharpness is unchanged; screen
  layers (sort 1–100) and menus draw over the eye buffers. Because of that the tube face sits only
  8 mm behind the bezel front, so the picture doesn't visibly overlap the bezel at an angle.
- **Transparency.** With passthrough the projection layer is alpha-blended as usual. With a
  particle background (compositor equirect at sort −100) and TV Set in VR, `transparent_bg` is held
  true so the background still shows around the TV (Godot sets the projection layer's alpha bit
  when a layer has negative sort order). Restored to `passthrough_enabled` afterwards.
- **Tone mapping.** The scene environment uses Filmic; the models apply AgX themselves, so the
  environment is set to Linear while they show and restored after. Nothing else Nightfall draws
  goes through it.
- **Compatibility renderer quirk.** GLES3 samples `source_color` textures without sRGB decode and
  treats ALBEDO as sRGB (`srgb_to_linear` in, `linear_to_srgb` out). Shaders take a
  `compat_srgb` uniform (set from `RenderingServer.get_current_rendering_method()`): linearise
  colour textures and write `linear_to_srgb(agx(c))`. On Forward+/Mobile they work in linear.
- **Room details.** Clock hands are live (system time); the VCR's "12:00" blinks every 0.5 s.

### Runtime formats
- `.nfm`: `"NFM1"`, u32 head length, JSON head, zlib body. Surfaces list byte offsets for
  positions/normals (float32×3), UV0/UV2 (float32×2), optional colour (float32×4, sRGB) and
  indices (u32), plus a material: kind `lit` / `lit_vc` / `unlit` / `glass`, linear colour,
  roughness, metal, clearcoat, emission, alpha, texture file and Blender mapping
  (loc, scale, rot). Y-up, clockwise triangles, V down. `lit_vc` merges all untextured parts into
  one surface (albedo per vertex; roughness/metal in UV0), 30 draw calls for the room.
- `.nfl`: `"NFL1"`, width, height, packed size, raw size (u32), zlib half-float RGB rows top-first
  (low 3 mantissa bits zeroed). An earlier RGBM PNG stepped visibly between texels.
- Shader: `col = albedo * lightmap * (1-metal) * (1-F) + env(R_model, lod = rough*7.5) * F * occl
  + emission`, Schlick Fresnel damped by roughness, reflections looked up in the model's frame
  (panoramas move with the set/room), then AgX.

### Sizes and cost
TV 7.7k triangles, 6 surfaces; room 51.4k triangles, 30 surfaces; load 85 ms / 335 ms on a desktop
CPU (expect 2–3× on Quest; loaded on first use). VRAM: room lightmap 2048² RGBH (24 MB),
TV lightmap 1024² (6 MB), textures small.

---

## 4. Asset pipeline (`retro/pipeline`)

1. `design-preview.html` — approved three.js design (original TV, console, pad, room; no real
   products or characters). `design-preview-export.html` + `export_glb.py` (headless Chrome)
   export `room.glb` (with the set at 34-inch on the cabinet), `tv.glb` (set alone) and
   `meta.json` (anchors, light positions).
2. `blend/bake_room.py`, `blend/bake_tv.py` — Blender 5.3 as `bpy`: dedupe materials, join, Smart
   UV lightmap unwrap, Cycles DIFFUSE (direct+indirect, no colour) bake. Room: 2048², 128 spp;
   lights from `room_lights.json` (sun through the window, pendant spot, up-light, lava lamp,
   picture glow, emissive dusk backdrop). Normal maps are disconnected before baking (woodchip /
   weave / radiator detail aliased into blotches). TV: 1024², 160 spp, soft studio panels + floor.
   Also render equirect reflection panoramas (room from the seat; studio from the set).
3. `blend/export_scene.py` — OIDN `RTLightmap` denoise, write `.nfl`, `.nfm`, PNGs.
4. Godot check: renders through the real shaders with the Compatibility renderer under Xvfb
   (llvmpipe) matched the Cycles reference within a few sRGB levels on walls.
5. `build_overlay.py` — export the modified project with stock Godot 4.7 (`--export-pack`),
   take changed `.gdc`, new `.gd.remap`, shaders, locales and CJK `.fontdata`, add the assets,
   and rebuild `assets/assets.sparsepck` (Godot 4.7 Android sparse bundle index: format 4,
   flags REL_FILEBASE|SPARSE_BUNDLE, relative paths padded to 4 bytes, size + MD5 per file).

Verification that the overlay matches v0.9.2: exporting the **unmodified** 914c724 with stock
Godot 4.7-stable (same engine commit 5b4e0cb) produced all 189 `.gdc` byte-identical to the
official APK. Scenes (`main.scn`, `vr_screen.scn`), `uid_cache.bin`, class cache and
`extension_list.cfg` are taken from the official APK, not from the stock editor.

---

## 5. Install path

`Install-Nightfall-Retro.py` (Windows):
1. Uses or downloads, each SHA-256-pinned: official v0.9.2 APK
   (`4e1c4b8b…`), `libnightfall-stream` build 13 (`c254ad01…`), the overlay (branch file), and
   uber-apk-signer 1.3.0 (`e1299fd6…`).
2. Composes: every APK entry as-is except `lib/arm64-v8a/libnightfall-stream…so` (build 13),
   `assets/_cl_` (+`--nf-dev-bridge`), overlay replacements; then new overlay entries
   (PNG/NFL/NFM stored). Verifies zip, library hash and every overlay entry.
3. Signs (uber-apk-signer debug keystore, cert SHA-256 `1e08a903…`, v3), zipaligns.
4. `adb install -r` after the user types YES; if the installed copy has another signature, asks
   before uninstalling (which clears app data and pairing).
`restore` reinstalls the previous signed copy, or the plain v0.9.2 re-signed with the same key.

The headset build is an overlay on the official APK, not a from-source build: the official
build needs the patched Godot (six engine patches) and its export templates. A CI build from
source is the next step for a public release.

---

## 6. Tests run

- Godot 4.7 `--check-only` on every changed and new script: no errors.
- Nightfall's GDScript suite (`test/run_gdscript_tests.sh`): all 87 scripts pass (one skipped:
  needs the native addon), including localisation (every string in 20 languages, tooltip width
  ≤ 1000 px, CJK glyph coverage) and the menu schema.
- `test/test_retro_scene.gd` with a stand-in `main`: TV sizing, anchor alignment, scaling on
  resize, Sharp Distance, room alignment, levelling a tilted screen, tone mapper and layout
  restore. 17 checks, all pass.
- Composed APK: 626 index entries consistent with their files; zipalign and v3 signature verified.
- Update 2: suite again all 87 pass; `test_retro_scene.gd` now also covers the hint, Silver and Wood
  alignment, CRT Corner on a second screen, the three times, the lamp fade, the pad and set split,
  Silver in the room (all pass, headless and rendered with the Compatibility renderer). Composed
  APK: 647 index entries consistent. `NightfallSmooth.ps1` could not be run here (no PowerShell in
  this environment): reviewed by hand, brace-balanced; first run on Windows is its real test.
- **Not yet run on a headset**: frame time with the projection layer on (TV in passthrough, room),
  comfort at 0.62 m, brightness (`RetroScene.exposure`), passthrough edges around the set.

## 7. Known limits / ideas
- Room set is fixed at 34-inch (baked); TV Set in passthrough scales freely.
- The picture glow follows the stream's average colour (one colour for the whole picture).
- Panorama reflections are captured at one point (parallax off on large flat surfaces).
- Done in update 2: measured-refresh cap, frame report, dynamic picture glow (see §8). Still open:
  frame-time logging while the room shows, from-source CI build.

## 8. Update 2 — quick wins, smoothness, room extras

### 8.1 PC: measured-refresh frame cap and frame report (`pc-setup/NightfallSmooth.ps1`)
- The watcher now runs as a **scheduled task at sign-in with highest privileges** (`schtasks /SC ONLOGON
  /RL HIGHEST`, task `NightfallSmooth`), because RTSS's `Profiles\Global` sits under Program Files.
  The old HKCU Run entry is removed on install/uninstall.
- Headset address: last `video tap [::ffff:IP]` / `Discovery probe from [::ffff:IP]` in
  `%LOCALAPPDATA%\Nightfall Meteor\meteor.log`. Every second it sends `NFSUB1` to UDP 47951 and reads
  `NFPH1 seq now_ns period_ns mean deferred arrivals held ticks since …` (latch build ≥ 3; only sent
  while display pacing is on).
- **Fit** (`class HeadsetClock`): two separate fits, so neither network jitter nor missed app frames
  bias the result.
  1. Clock ratio: `pc − hs` against `hs`, lower edge per 10 s bin (network delay only ever adds), least
     squares through the bin minima → `pc_per_hs = 1 + slope`.
  2. Refresh in headset time: `Δticks/Δhs` over 30 s stretches, mean of the top 30 % (a missed frame only
     ever removes ticks).
  `refresh_pc = rate_hs / pc_per_hs`; rejected if more than 0.05 Hz from nominal. Needs ≥ 2 min of data;
  window 10 min; reset when `period_ns` changes (72/90/120) or `ticks` goes backwards.
- **Cap**: `measured + 0.005` (milli-fps, `LimitDenominator 1000`), decided every 30 s, written only when
  it differs by ≥ 0.002 fps and the same value came out twice in a row (a stream-rate change applies at
  once). Before a measurement exists: `nominal + 0.006`; without reports at all: host
  `effective_limit_millihz` + 0.006 (the old behaviour). Written through the existing `Set-RtssLimit`
  (INI + `UpdateProfiles` in RTSSHooks64).
- **Frame report** `%LOCALAPPDATA%\NightfallSmooth\frames.txt`, per minute: nominal Hz, missing/min
  (`Δticks − Δarrivals`), held %, current limit, and Meteor's own loss totals (`totals F / I / D` from
  `video tap` lines): no loss ⇒ the missing frames came from the game/PC.

### 8.2 Headset (`src/retro/`, plus small hooks)
- **Sets**: `SETS` table in `retro_scene.gd` — Black (`tv.nfm`), Silver (`tv_silver.nfm`), Wood
  (`tv_wood.nfm`), Portable (`tv_portable.nfm`). Each has its picture centre and tube opening; 4:3 tubes
  letterbox the 16:9 picture (`k = max(w/tube.x, h/tube.y)`). All original designs (three.js in
  `pipeline/tv_variants.js`), studio-baked like the Black set. Settings > TV Set cycles
  Off → Black → Silver → Wood (`tv_style`, `tv_set_enabled` kept for compatibility).
- **CRT Corner**: the portable around the first other visible flat screen (`main.screens`).
- **Room lighting** = `time + lamp·k + glow·rgb`, three half-float lightmaps on the same UV2
  (`room_lm_{evening,night,rain,lamp,glow}.nfl`, head field `lightmaps`). `retro_lit.gdshader` gains
  `layered`, `lamp_tex`, `glow_tex`, `lamp_k`, `glow_rgb`, `emission_gain` (lamp shade), `light_tint`.
  Per-time panorama `env_<time>.png`, outside tint, Silver-set tint: `assets/retro/room.json`.
  Rain streaks are procedural in `retro_glass.gdshader` (`rain` uniform).
- **Stream-colour glow**: while the room shows, `request_ambient_sample()` every 0.1 s;
  `CompositionLayerManager.update_native_ambient_sample` now also keeps `native_ambient_average`
  (every 2nd pixel of the 32×32 sample — no GPU readback added). Linearised, smoothed (~0.2 s).
- **Silver in the room**: the baked-in Black set is split into its own mesh (`RetroModel.split_part`)
  and hidden; Silver sits at the same base position, and the room is re-anchored so Silver's picture
  lands on the screen. Wood is not put in the room (it has legs).
- **Pad**: split out of the room mesh; point within 12 cm (+5 %/m) and press grip to pick it up, release
  to settle back. Button glows mirror `Input.is_joy_button_pressed` on the first joypad.
- **Warm-up**: on the first native frame of a stream with a set or the room showing, the picture's
  brightness ramps from −1 to 0 over 1.4 s (`picture_brightness_offset()`, added in
  `native_xr_renderer.gd` to the existing brightness uniform) and the degauss sound plays.
  **Check on device** whether the native renderer clamps brightness; if it clamps at ±0.2 the effect is
  just subtler.
- **Sounds**: synthesised (`pipeline/make_sounds.py`, no samples): room tone, rain, 15,625 Hz line
  whine (+ faint buzz), degauss. `AudioStreamWAV` built from the raw WAV at run time.
- **Hint**: `Label3D` under the set when the picture spans < 50°.
- **Stutter check**: `stream_manager.gd` status line `miss:N/min` = expected (stream fps × time) −
  (Δ presented frame number − Δ frames dropped) over a rolling minute.
- Export filter: `assets/retro/*.{nfm,nfl,png,wav,json}` added to `include_filter` so a from-source export
  carries the raw files the loader reads.

### 8.2b After the first night on real hardware (14 Dec)
- **Bug, fixed:** the watcher set the stream monitor to its *highest* mode on every pass. SudoVDA
  offers 4000 Hz, Windows did not keep it, so the watcher switched display modes every ~3 s
  (1,000-3,000 missing frames/min). Now: at most 1000 Hz, once per appearance of the monitor.
- **Measured cap confirmed:** the headset measures 72.020-72.026 Hz in PC time on this PC; with the
  cap at 72.006 a frame went missing about once a minute. With measured + 0.005: 7 consecutive minutes
  with 0 missing. The last measurement per rate is kept in `measured.json` for when the headset is
  not reporting.
- `held %` in frames.txt is the two-phase latch's deliberate hold (hysteresis 0.22/0.28 of a period),
  i.e. time spent in the deferred phase. It costs latency, not smoothness.
- **Flight recorder** (`detail.csv`, every 3 s while NFPH1 reports arrive): refreshes, lost
  (Δticks − Δarrivals), the game's own fps from RTSS shared memory (`RTSSSharedMemoryV2`, app entry
  `dwTime0/dwTime1/dwFrames/dwFrameTime` at +268/+272/+276/+280; lowest of 2 Hz samples), `nvidia-smi`
  every 15 s (GPU %, VRAM, temperature, clock, encoder %, decoder %), CPU `% Processor Performance`
  and `% Processor Utility`. Purpose: tell "game presented fewer frames" from "capture/encode
  delivered fewer than the game presented". Not yet run on Windows.
- **Meteor host depth:** with `enabled = true` (default) Meteor loads its depth models at start
  (log: "562 MiB of GPU memory in use") and `DepthFeed::push` NVDEC-decodes every stream frame even
  with no depth subscriber (inference only runs with one). On a 6 GB card that is a real share.
  `Start Meteor without 3D.cmd` launches with `--no-depth`.

### 8.2c Steady clocks (14 Dec, afternoon)
- Symptom: the game beats the cap uncapped (80-100 fps) but falls below 72 when capped, with or
  without a stream. Known laptop behaviour: under a cap the GPU/CPU sit partly idle, DVFS lowers
  clocks / parks cores, and a busy frame arrives before they ramp back.
- `Enable-SteadyClocks` (while CoD runs - RTSS app name or process name `$GamePattern` - or video is
  flowing per Meteor's `video tap` totals, or NFPH1 reports arrive): on the active power scheme,
  mains values of PERFEPP and PERFEPP1 -> 0 and CPMINCORES -> 100 (old values written to
  `clocklock.json` first), `powercfg /setactive`; GPU floor via NVML `nvmlDeviceSetGpuLockedClocks`
  at 0.6 x `nvmlDeviceGetMaxClockInfo(GRAPHICS)` up to the max (many laptop GPUs return
  NOT_SUPPORTED: logged, harmless). `Disable-SteadyClocks` 60 s after both stop, at watcher start if
  `clocklock.json` exists (crash recovery), and in uninstall.
- NVML is P/Invoked in-process (`NfGpu`, its own `Add-Type`, so a failure only turns readings off;
  compiled here with `mcs -langversion:5`). It is opened only once a game/stream is active, so a
  laptop's dGPU can still sleep on the desktop. `nvidia-smi` stays as the fallback reader.
- Recorder now runs while the game runs even with no stream, samples NVML every second (clock
  min/max, pstate, power, temperature, `nvmlDeviceGetCurrentClocksEventReasons` bits, falling back to
  the deprecated throttle-reasons call) and CPU `% Processor Performance`. `detail.csv` has new
  columns (an old-format file is moved to `detail.csv.old`). frames.txt gets a per-minute
  summary in both cases.
- Not run on Windows yet (no PowerShell here); brace/quote balance and every called function checked.

### 8.2d First evening with steady clocks (14 Dec, 20:30-20:45)
- GPU floor accepted (1863-3105 MHz; ran 2595-2610 MHz), power plan already full. GPU never limited
  (45-80 % busy, nothing in the clock-event reasons). CoD ran 71-72 fps with no stream in a lobby
  but 60-67 fps in matches with or without a stream, CPU 50-90 % busy: CPU-limited.
- While streaming at 65 fps game rate, Vibepollo still delivered ~72 frames/s (popped_real 719/10 s),
  so ~7 of every 72 streamed frames repeat a game image; Nightfall's counters all read ~72.
- User reported worse latency and stutter. Earlier reports on this laptop (Downloads:
  WMI-Poller-Report, DeepCheck-Report) tie stalls to programs polling the graphics driver every
  second (Winhanced WHService querying Win32_VideoController). The 1 Hz NVML sampling added that
  evening is the same kind of polling, so: `$GpuReadings = $false`, `$LockGpuClocks = $false`
  (floor removed at watcher start from clocklock.json). Per-program CPU added instead
  (`Read-TopProcesses`, Process perf category via ReadCategory, every 30 s, no handles opened).
- The headset was updated to update 2 the same evening (TV Set / 90s Room draw eye buffers with
  4x MSAA; compositor layers are submitted with each app frame, so a late app frame also delays
  the picture). Not yet separated from the PC-side change.

### 8.3 Not done (bigger projects, deliberately left out)
From-source CI build, multiplayer couch, room scanned to the real space.

## 9. Licence
Nightfall, Nightfall Meteor, Vibepollo: GPL v3 by their authors. This fork's changes are GPL v3.
Models, textures and baked lighting were made for this project (no third-party art).

---

## 9. Adaptive Pacing (build 14, overlay 3)

**Native** (`apply_change.py` §12, release `build-14`): with Balanced Pacing on the XR clock, an
output that arrives before the poll has shown the previous one (bunched arrivals after a network,
encoder or decoder hold-up) is queued instead of overwriting it, and the queue is shown one output
per poll. While open, every output joins the queue. It closes with no skip when a poll finds it
empty (the source was late and the queued output covered it), skips one output every third poll
while two are queued, and closes after 36 polls regardless. At most two are queued (≤ 2 refreshes).
Off: identical to build 13. Switch: `NightfallStream.set_adaptive_pacing(bool)`, or `NFADAPT0/1`
on UDP 47951. Counters: `get_adaptive_pacing_stats()` and four new fields at the end of `NFPH1`
(queued, absorbed, skipped, on).

**Replay simulation** (`work/adapt/sim.py`, 3 × 10 min, 72.006 fps source on a 72 Hz poll, per min):
| case | build 13 rep/skip/multi-skip | adaptive |
|---|---|---|
| clean | 1.6 / 1.9 / 0 | 1.3 / 1.6 / 0 |
| bursts (30–50 ms hold-ups, 2.5/min) | 8.4 / 4.7 / 2.2 | 8.1 / 7.7 / 0.6 |
| game stalls (no catch-up) | 9.7 / 3.2 / 0 | 8.9 / 2.4 / 0 |
Mean wait +0.2 ms. Multi-frame jumps become single skips; a pure game stall is still a freeze.

**Headset** (`retro/adaptive-pacing.patch`, overlay 3): `adaptive_pacing` setting (default on,
saved as `stream/adaptive_pacing`); the Balanced Pacing button cycles Off → Adaptive → On;
`stream_pacing_policy.gd` passes it to the library when it changes.
