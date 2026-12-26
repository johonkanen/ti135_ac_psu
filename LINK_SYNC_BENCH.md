# link_sync on the bench: the held duty and the sine

What is checked: with `link_sync` on, the secondary link's synchronous readings keep coming at every held duty of
the output, by the other ways db92578 added (`fpga/psu/link_sync.vhd`, registers 1428 and 1429). Before it all of
them could be blanked at some duties, and after 500 us the DHB's controller and the protection had the free running
reading, up to 27 V off, for good. In simulation (`link_fallback_tb`) no duty is left without, the longest gap
74 us, the largest error 3.1 V. No load. Run on 2026-12-23, all passed on 3a9597a: Results.

The power stage runs: someone at the bench throughout, a hand near the source's switch and the panel's STOP.

## Before

1. At the bench: the source as on 2026-12-10 (links at 130 V), its current limit set, **nothing on the output**,
   nobody touching the power stage. The input and the links hold their voltage with the supply "off".
2. The card: `curl http://CARD/update` shows version 0db92578 or later, confirmed; `/system` shows the supply off.
   One card only: `find_card.sh`'s address is the card the power stage is on. Pages of psud may be
   open to watch when psud has the hold (the script says so if it has not); with an older psud none, for a page
   counts as someone there and the supply then outlives a lost script (issues.md 13).
3. `python3 bringup/bench/link_sync_held.py CARD OUT --dry`: the registers 1420..1429 read
   66049 (66048 before 2026-12-26), 337 (395 in db92578), .., 625, 62500, .., 6250, 719; a capture comes; nothing is started.

## The runs

Each ends with the supply stopped, powered off, and link_sync as it was before (kept on on the card since 2026-12-26). Go on only if the one before passed.

1. **Idle:** `link_sync_idle.py CARD OUT --control 0x010201`. Passes: the links at 130 V, no trip, `vdc_in sync` and
   `vdc_out sync` within about 0.5 V of each other's level, sd under 0.5 V.
2. **One held duty:** `link_sync_held.py CARD OUT --duties 0.5`. The output at 0 V.
3. **The sweep:** `link_sync_held.py CARD OUT`: 0.5 to 0.69 and down to 0.31, 1 s each, the output within
   about +-50 V. Passes at each duty: conversions a second above 0, the reading unchanged for less than 500 us
   (about 100 expected; equal readings count as unchanged), within 5 V of the primary's, no trip.
4. **The sine:** `sine_50hz.py CARD OUT` (50 V peak, 50 Hz; first with link_sync off, then on), then
   `sine_summary.py OUT_*.npz`. Passes: no trip, the amplitude 49 to 50 V, the residual under 2 V rms, `sec sync`
   within 129 .. 131 V or little wider, the longest without a change under 500 us (287 before).
5. **As it was before, only if wanted:** `link_sync_held.py CARD OUT --patience 0 --duties 0.5,0.52,0.54,0.56,0.58`.
   Shows whether the bench has the fault that was fixed. The protection may trip on the wrong readings: that
   stops the DHB and ends the run.

## Stop at once

A trip, a link away from 130 V by more than 10 V, a sound or a smell, or the card gone from the network: the panel's
STOP, then the source off. psud stops the supply 3 s after a script's last message, the FPGA's watchdogs after that.

## Results

### 2026-12-23, image db92578, links 130 V, no load (`bringup/measurements/2026-12-23_link_sync`)

- **Idle:** both links' synchronous readings 130.0 V, sd 0.18 (primary) and 0.21 V (secondary).
- **Held duties, 0.31 .. 0.69:** 18 of the sweep's 19 steps, no trip, conversions at every one (30,000 .. 54,000 a
  second), the reading unchanged for 256 us at most. Off 0.5 the readings stay in 129.3 .. 130.7 V, sd 0.20 .. 0.24 V,
  where the free running reading is off by up to 23 V (107.4 V at 0.54, 144.5 V at 0.44).
- **At 0.5 they are worse than the free running one:** in turn about 127.4 and 132.6 V (sd 2.5 V, mean 130.8; four
  captures alike), the free running reading 129.5 .. 131.2 V. No conversions came there in December. Both legs'
  edges fall together at 0.5; that these are half the blanking's readings is likely, not shown. To better before
  link_sync is on by default. Why, and what was changed: below.
- **The sweep's last step (0.5 again) was lost with the card's network** (issues.md 13); psud stopped the supply 3 s
  after the last message, the gate supplies stayed on until the network was back.
- **Not run:** the sine, and link_sync as it was before.

### The readings at 0.5: the cause and the change (simulated 2026-12-23, then on the card: below)

- **The cause:** the captures show the DHB's gate rising with the output's edges at 0.5. The link's reading at
  6.16 us then has the output's own conversion (asked for 5 us after an edge, made at 8 us) take its place, and
  the one a DHB period on falls on the next edge. None is left, so the other place is read with half the
  blanking, 2.5 us after an edge. `link_fallback_tb` with that alignment gives errors of 2.7 .. 3.1 V.
- **The change:** the reading at 5.7 us (register 1421 = 337, 395 before). On this alignment the places from 4.75
  to 6.25 us are clear of the blanking and the output's conversions at every duty, and the link's reading was found
  right from 5.2 to 6.3 us. In simulation, 0.05 .. 0.95: none off by more than 0.1 V, 24 us at most between two.
- **Also:** `board_adc` drops a link reading when an output edge comes while its sample is taken (100 ns): the
  blanking came too late for an edge within 25 ns of it, 27 V off in simulation. Not seen on the bench.

### 2026-12-23, image 3a9597a (the change), links 130 V, no load (`bringup/measurements/2026-12-23_link_sync_3a9597a`)

- **0.5 held:** the readings 129.3 .. 130.7 V in all four captures at 0.5 (127.4 and 132.6 V in turn before), about
  78,000 .. 81,000 conversions a second, unchanged for 75 us at most.
- **The sweep, 0.31 .. 0.69, all 19 steps:** 129.3 .. 130.7 V at every one, 39,000 conversions a second or more,
  unchanged for 200 us at most, no trip. The free running reading 107.4 .. 148.0 V.
- **The sine, 50 V peak, 50 Hz, 1 s each:**

  | link_sync | amplitude | residual | `sec free` | `sec sync` | longest without a change |
  |---|---|---|---|---|---|
  | off | 49.92 V | 1.63 V rms | 110.3 .. 148.0 V | - | - |
  | on | 49.54 V | 1.53 V rms | 110.5 .. 148.7 V | 129.3 .. 130.7 V, sd 0.22 | 250 us |

- **Not shown:** a load, another link voltage, a longer run; whether `board_adc` dropped any reading (nothing counts
  them). Run 1 (idle) was not repeated. link_sync is off in the FPGA by default; since 2026-12-26 the card keeps it
  on (`link_sync_control`, POWER_STAGE_TESTS.md); a run under load is still to come.
