# Switching noise in the card's measurements, 2026-12-08

A baseline for the next hardware revision: what the Ti135 card's own ADCs read while the power stage switches,
on the first baseboard (the card on 030bf21f). Repeat the same runs on a new board and compare.

## Conditions

- Input 121 V DC from a bench supply; the input boost holds the primary DC link at 130 V (40 kHz, one low side
  switch, duty about 0.1); the DHB runs at 150 kHz and holds the secondary link at 130 V; the output bridge off,
  no load. The precharge resistor's bypass relay closed (after the start's first boost).
- Everything here is as the card's ADCs see it: real noise on the nodes and pickup in the measuring circuits are
  not told apart. No oscilloscope measurement of the nodes, of the LCD's SPI lines or of the auxiliary rails yet.
- One operating point.

## Results

Scatter (standard deviation) of single readings, V:

| reading | supply off | boost alone (through the resistor) | boost and DHB, idle |
|---|---|---|---|
| vac_in (input voltage, bipolar measurement) | 1.1 | 6.4 | 14.3 (single readings 57 .. 192 V around a mean of 121 V) |
| vfilt_in (after the relay and input filter) | 0.3 | 2.6 | 1.9 |
| vdc_in (primary DC link) | 0.2 | 3.9 (the ramp to 130 V in it) | 1.2 |
| vdc_out (secondary DC link) | 0.2 | 0.2 | 1.2 |

At idle, the readings sorted by where they fall in the switching periods (idle_12M5.npz, vac_in_phase.png):

| reading | mean over the DHB's period (6.67 us) | mean over the boost's period (25 us) | sd at the quietest DHB phase | at the worst |
|---|---|---|---|---|
| vac_in | 101 .. 139 V | 116 .. 126 V | 5.0 | 20 |
| vfilt_in | 115.3 .. 120.0 V | 116.3 .. 119.2 V | 0.88 | 3.1 |
| vdc_in | 129.5 .. 130.5 V | 129.7 .. 130.4 V | 0.30 | 3.3 |
| vdc_out | | | 0.17 | 1.3 |

- vac_in's noise follows the DHB's switching more than the boost's, and vfilt_in, the same node past the relay,
  has a seventh of it: likely common mode pickup in vac_in's measurement, not a real swing (issues.md 24).
- The output voltage's reading (vfilt_out, taken 8 us after each of the output bridge's leg 1 edges) differs by
  8.3 V between the rising and the falling edge, and the output current's stream has spikes of about +-3 A after
  each edge, still decaying 5 us on (issues.md 21; the FPGA now takes a per-edge offset off).
- The face panel: the buttons' background colours flicker while the boost runs, at an SPI clock of 12.5 MHz and
  of 62.5 MHz alike, the FPGA's colour registers constant; the text (all ones and zeros on the wire) is right.
  Most likely a glitch on the LCD's SCK (issues.md 23). The touch input: no false touch in 39 looks at idle.
- The card froze once on this day with the bridges idle (issues.md 22); its cause is not known.

## Where the pickup points

- vac_in's sense amplifier: its common mode rejection against the bridges' switching.
- The face panel's cable: SCK's routing and return against the input bridge; a series resistor on SCK.
- vfilt_out's and the output current's sensing near the output bridge's edges.
- The DC links' sensing: 3 V of error for a reading taken on a DHB edge.

## Files

- `start_to_idle.npz`: a supply start, 62.5 kS/s, 4 s from 0.4 s before the boost starts. Channels: input test
  (the boost's lanes), pri 1 vdc_in, pri 0 vac_in, pri 3 vfilt_in, sdm iac_in mean, sec 0 vdc_out, dhb test,
  sdm iac_in.
- `idle_12M5.npz`: 20 ms at idle, 12.5 MS/s. Channels: input test (bit 5: the boost's gate), pri 0 vac_in,
  pri 3 vfilt_in, pri 1 vdc_in, sdm iac_in, sdm iac_in mean, dhb test (bits 1, 2, 4, 5: the DHB's gates),
  sec 0 vdc_out. The board ADCs give about 107,000 readings a second a channel: a reading repeats until the next.
- `scaling.json`: counts to units, `(sample - zero) / perUnit`, by channel name.
- `vac_in_phase.png`: vac_in's readings against the boost's and the DHB's switching phase.

An npz holds `samples` (int, a column a channel), `names` and `header` (JSON strings: the channel names, the
sample rate, `pre`: the samples before the trigger).
