# The power stage on e2972cd (Linux 7.3.8, slot B), 2026-12-15

The first runs of the power stage on the new kernel and boot code. 120 V input, no load on the output. The card
came to e2972cd by its own fallback (issues.md 27); the link sync registers at their defaults (1421 = 395,
1424 = 625, 1425 = 62500).

- `idle.npz` (start_idle.py): idle 1.5 .. 2 s after the start, both links 130 V, no trip, held 7 s. The DHB's
  command 14 .. 16 counts of its limit of 16, as before.
- `sine_50hz_sync_off.npz`, `sine_50hz_sync_on.npz` (sine_50hz.py, 50 V, 1 s each, link sync 0x010201 in the
  second): no trip.

|                         | link sync off        | link sync on                         |
|-------------------------|----------------------|--------------------------------------|
| output                  | 49.55 V, offset 0.00 | 49.54 V, offset -0.06                |
| residual, V rms         | 1.76                 | 1.54                                 |
| secondary, free running | 110.1 .. 147.8 V     | 110.5 .. 148.7 V                     |
| secondary, sync         |                      | 129.3 .. 130.7 V, sd 0.22            |
| primary, sync           |                      | 129.4 .. 130.5 V, sd 0.18            |
| longest without a changed sync value |         | secondary 375 us, primary 38 us      |

The counters after the run (link sync on for 3.0 s, the sine 1 s of it; all zero before): requests 1422 = 240584,
1423 = 481169; conversions 1426 = 240584 (every primary request), 1427 = 199731 (41.5 % of the secondary's).
Not split between the idle time and the sine: the counters read around the sine alone would tell.
