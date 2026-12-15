"""A sine capture of sine_50hz.py summed up: the output's fitted amplitude, offset and residual, the mid
current's peak, the link readings' range and the longest time without a changed sync value.

    sine_summary.py CAPTURE.npz ..."""
import sys
import numpy as np
link = lambda r: (r + 15.197) / 16.857480
vfilt = lambda r: (8153.273 - r) / 16.327
for name in sys.argv[1:]:
    z = np.load(name, allow_pickle=True); s = z["samples"].astype(float); fs = 1562500.0
    t = np.arange(len(s)) / fs; v = vfilt(s[:, 3])
    A = np.c_[np.sin(2 * np.pi * 50 * t), np.cos(2 * np.pi * 50 * t), np.ones_like(t)]
    c, *_ = np.linalg.lstsq(A, v, rcond=None); res = v - A @ c
    print(name.split("/")[-1])
    print(f"  output: amplitude {np.hypot(c[0], c[1]):.2f} V, offset {c[2]:+.2f} V, residual {res.std():.2f} V rms, "
          f"reading {v.min():.1f} .. {v.max():.1f} V")
    for what, col in (("sec free", 1), ("sec sync", 2), ("pri sync", 6)):
        x = link(s[:, col]); ch = np.flatnonzero(np.diff(x) != 0)
        if len(ch) < 2: print(f"  {what}: no readings"); continue
        print(f"  {what}: {x.min():.1f} .. {x.max():.1f} V, mean {x.mean():.2f}, sd {x.std():.2f}, "
              f"{len(ch)} changes, longest without {np.diff(ch).max() / fs * 1e6:.0f} us")
