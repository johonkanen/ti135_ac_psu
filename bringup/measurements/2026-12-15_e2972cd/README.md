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

## 75 V and 100 V, 50 Hz (a6275b0's bundle: the new psud, the same FPGA image)

`sine_50hz_75v_*.npz`, `sine_50hz_100v_*.npz` (sine_50hz.py --amplitude 75 / 100; summed up by
bringup/bench/sine_summary.py). No load, no trip in either. A first try at 75 V earlier in the day lost the
network 12 periods in (issues.md 13); nothing of it is kept.

|                          | 75 V, sync off  | 75 V, sync on    | 100 V, sync off | 100 V, sync on   |
|--------------------------|-----------------|------------------|-----------------|------------------|
| output, fitted amplitude | 73.5 V          | 74.1 V           | 97.4 V          | 96.6 V           |
| offset                   | -0.09 V         | +0.08 V          | +0.36 V         | -0.43 V          |
| residual, V rms          | 2.39            | 1.90             | 5.76            | 6.79             |
| secondary, free running  | 109.3 .. 152.5  | 110.3 .. 151.8   | 107.2 .. 157.3  | 110.8 .. 157.3   |
| secondary, sync          |                 | 129.3 .. 130.7, sd 0.23 |          | 129.0 .. 130.7, sd 0.24 |
| primary, sync            |                 | 129.4 .. 130.5, sd 0.18 |          | 129.5 .. 130.5, sd 0.19 |
| longest without a changed secondary sync value |  | 250 us     |                 | 200 us           |

- 100 V is past what the bridge gives from a 130 V link: the tops are flat at about 95 / -94 V (a 200 us mean),
  the control's u_ref at its limit there (raw +-5716, the same both ways; +-5065 at 75 V). The fit's 97 V and
  the residual are that clipped shape, not noise: the error is +6 .. 7 V at 30 .. 80 % of the peak and -8 V at
  the top. 75 V is not clipped (tops 75.3 / -76.7 V).
- The secondary's sync reading is as at 50 V at both amplitudes, with readings through the whole cycle.
- The free running reading goes to 152.5 V (75 V) and 157.3 V (100 V), over the 150 V the card had as
  dhb_overvoltage on 12-10, and nothing tripped: what the protection compares, and its setting on this slot,
  not looked at yet.

## The overvoltage protection against these readings

dhb_protection trips when a link reads over its limit for a set number of readings in a row; on the card 150 V
and 8 readings (registers 1121, 1125, psud's settings). It reads the scaler's link channels, so link_reading's
choice: the free running reading with link sync off, the sync reading with it on.

Readings over a limit in the captures (count, the longest run in a row):

|                | over 140 V | over 145 V | over 150 V |
|----------------|------------|------------|------------|
| 50 V, sync off | 39, 1      | 12, 1      | 0          |
| 75 V, sync off | 100, 1     | 40, 1      | 8, 1       |
| 100 V, sync off| 60, 1      | 25, 1      | 9, 1       |
| 50 V, sync on  | 61, 40     | 23, 23     | 0          |
| 75 V, sync on  | 64, 29     | 37, 22     | 8, 8       |
| 100 V, sync on | 52, 21     | 30, 20     | 13, 13     |

- Link sync off: the readings over the limit are single ones, never two in a row, so the count of 8 keeps the
  protection quiet; that is why nothing tripped at 152 and 157 V.
- Link sync on: the protection has the sync reading (130.7 V at most). But the free running readings then come
  in runs: each sync conversion restarts the ADC's round, so they fall at one place against the output's edges,
  and near -16 V of output they read 151 .. 157 V for 200 .. 300 us on end (8 in a row at 75 V, 13 at 100 V)
  with the link at 130 V.
- So the fallback is not safe as it is: were the sync readings to stop for the hold window (500 us) in that
  stretch, the protection would be handed 8 readings over 150 V in a row and trip, and the DHB's controller a
  link 25 V high. Not seen (the longest time without a changed sync value is 375 us), but the margin is one
  hold window, and 1423 / 1427 say more than half of the secondary's requests do not convert.
