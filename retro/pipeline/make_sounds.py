"""Synthesised room sounds for the 90s room (original, no samples)."""
import numpy as np, wave, sys
from scipy.signal import butter, sosfilt
OUT = sys.argv[1]
rng = np.random.default_rng(7)

def save(name, x, sr):
    x = np.clip(x, -1, 1)
    with wave.open(f"{OUT}/{name}", "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr)
        w.writeframes((x * 32000).astype('<i2').tobytes())

def loopable(x, sr, fade=0.5):
    """Crossfade the tail into the head so the loop has no seam."""
    n = int(fade * sr)
    head, tail = x[:n], x[-n:]
    t = np.linspace(0, 1, n)
    body = x[n:-n].copy()
    joined = tail * np.cos(t * np.pi / 2) + head * np.sin(t * np.pi / 2)
    return np.concatenate([joined, body])

def band(x, lo, hi, sr, order=2):
    return sosfilt(butter(order, [lo, hi], 'bandpass', fs=sr, output='sos'), x)

def low(x, f, sr, order=2):
    return sosfilt(butter(order, f, 'lowpass', fs=sr, output='sos'), x)

sr = 22050
# room tone: soft low rumble, a little air, faint mains hum
n = sr * 13
brown = np.cumsum(rng.standard_normal(n)); brown -= low(brown, 0.5, sr, 1); brown /= np.abs(brown).max()
air = band(rng.standard_normal(n), 200, 2500, sr) * 0.05
t = np.arange(n) / sr
hum = 0.02 * np.sin(2 * np.pi * 50 * t) + 0.008 * np.sin(2 * np.pi * 100 * t)
tone = low(brown, 180, sr) * 0.5 + air + hum
save("snd_room_tone.wav", loopable(tone / np.abs(tone).max() * 0.6, sr), sr)

# rain on a window: wash of filtered noise that breathes, with drops
n = sr * 13
t = np.arange(n) / sr
wash = band(rng.standard_normal(n), 400, 7000, sr) * (0.7 + 0.3 * low(rng.standard_normal(n), 0.4, sr, 1) * 8)
drops = np.zeros(n)
for _ in range(1400):
    i = rng.integers(0, n - 400); a = rng.uniform(0.2, 1.0)
    k = np.arange(300); f = rng.uniform(1800, 5200)
    drops[i:i + 300] += a * np.sin(2 * np.pi * f * k / sr) * np.exp(-k / rng.uniform(20, 60))
rain = wash * 0.35 + band(drops, 900, 9000, sr) * 0.25
save("snd_rain.wav", loopable(rain / np.abs(rain).max() * 0.7, sr), sr)

# CRT whine: the line-scan tone (PAL, 15,625 Hz) with a faint buzz; 2 s holds whole cycles
sr2 = 44100
t = np.arange(sr2 * 2) / sr2
whine = 0.25 * np.sin(2 * np.pi * 15625 * t) + 0.03 * np.sin(2 * np.pi * 100 * t) + 0.015 * np.sin(2 * np.pi * 300 * t)
save("snd_crt_whine.wav", whine, sr2)

# degauss: the relay's clunk, then the coil's decaying hum
n = int(sr * 1.3)
t = np.arange(n) / sr
clunk = np.sin(2 * np.pi * 75 * t) * np.exp(-t / 0.05) * 0.9 + band(rng.standard_normal(n), 600, 4000, sr) * np.exp(-t / 0.008) * 0.6
coil = (np.sin(2 * np.pi * 50 * t) + 0.5 * np.sin(2 * np.pi * 100 * t) + 0.25 * np.sign(np.sin(2 * np.pi * 50 * t))) * np.exp(-t / 0.32) * 0.35
coil *= np.clip(t / 0.03, 0, 1)
d = clunk + coil
d[-200:] *= np.linspace(1, 0, 200)
save("snd_degauss.wav", d / np.abs(d).max() * 0.9, sr)
print("ok")
