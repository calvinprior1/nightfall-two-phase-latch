# Nightfall: two-phase latch (experimental)

A small experimental change to the Android video library of
[Nightfall](https://github.com/tB0nE/nightfall) (GPL-3.0), built by GitHub Actions.

**What it changes.** With Balanced Pacing switched on, decoded frames normally wait in a
two-frame queue. This build replaces that with a phase-aware rule:

- a frame goes straight to the display path, exactly as with pacing off,
- unless frames have been arriving close to the headset's refresh; then a frame that lands
  in the half refresh before the next one is held and shown at the following refresh.

Frames that arrive slightly early or late then fall on the same side every time, instead of
alternating into repeat/skip pairs. Delay is added only while arrivals sit near the refresh.

**Status.** Simulated only (0.1% repeated frames against 3-5% at 1 ms arrival jitter, for
about 3 ms more average delay). Not yet validated on a headset. Use at your own risk.

**Source.** `apply_change.py` applies the change to tB0nE/nightfall at commit
`914c724fda69f42751df3b906e75271edf8af8f8`. The workflow in `.github/workflows/build.yml`
clones that commit, applies the change and builds `libnightfall-stream` for arm64 Android.
