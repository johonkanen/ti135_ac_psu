# Link sync on the bench, 2026-12-10 (FPGA 04d8845, DHB 160 kHz, links 130 V, no load)

Captures at 12.5 MS/s, 60000 samples (npz: samples, header, names). DC links: V = (raw + 15.197) / 16.857480.
Register 1420: bit 0 enable, bits 15:8 a request every n-th DHB period; 1421 = 719 clocks.

## Idle (`idle_*.npz`, bringup/bench/link_sync_idle.py)

| link sync | vdc_in free (std) | vdc_in sync (std) | vac_in | vdc_out free / sync (std) |
|---|---|---|---|---|
| off | 1.23 V, a reading each 9.4 us | none | each 9.4 us | 0.21 V / none |
| every period (0x101) | no readings | 0.43 V, each 6.25 us | no readings | 0.21 / 0.22 V |
| every 2nd (0x201) | 0.17 V, each 12.5 us | 0.18 V | each 12.5 us, std halved | 0.21 / 0.20 V |
| every 4th (0x401) | 0.26 V | 0.18 V | each 9.4 us | 0.21 / 0.21 V |

At every period the primary ADC only converts the sync position and vfilt_in: vdc_in's and vac_in's free-running
readings stop. Every second period leaves them running.

## The output bridge open loop (`duty_sync_*` with 0x201, `duty_nosync_*` with link sync off; link_sync_duty.py)

| duty | vdc_out free, sync off | vdc_out free, sync on | vdc_out sync |
|---|---|---|---|
| 0.5 | 129.9 V | 129.8 V | no readings |
| 0.6 / 0.4 | 129.3 V (std 3.3 V) | 126.5 / 126.2 V | 129.6 / 129.9 V |
| 0.69 | 130.0 V | 129.7 V | no readings |
| 0.31 | - | 128.3 V | 129.7 V |

- Where the sync reading arrives it holds within 0.3 V over the duties.
- At 0.5 and 0.69 every link request (one each 12.5 us) meets one of the output's and is dropped: the scaler falls
  back to the free-running reading, which with link sync on sits at one place of the period and reads up to
  3.6 V low at other duties.
- vfilt_out sync changes as often with link sync on as off at 0.5 and 0.6. At 0.69 it had readings after both
  edges with link sync on (one edge off): not explained.

## b6a86bf: the primary's every second period, the secondary's every period (`b6a86bf_*.npz`, 1420 = 0x010201)

- Idle: vdc_in sync as before (free running readings go on, vac_in's std 240 -> 40 counts). The secondary's
  vdc_out sync 0.22 V std, but its free running vfilt_out stops: every period starves the secondary ADC too.
- The output bridge running: vdc_out sync is wrong. Std 2.6 .. 4.8 V, single readings 118 .. 136 V; at 0.5 the
  readings alternate 126.2 / 132.6 V; the intervals between readings 6.25, 7.8 and 10.9 us: some conversions are
  1.56 us late. The DHB controller followed them (its phase 6 .. 16 counts). No trip.
- Not a late or unsettled conversion (first thought; board_adc_tb's
  the_second_sync_just_after_the_first_on_its_instant: a second-sync request 0 .. 3.9 us after the first's
  conversion converts on its instant on a settled mux every time). The readings' uneven intervals are the
  results' delivery: a result is read in the next frame, which waits for the next sync's instant.
- Likely the output bridge's own edges: the link requests the output's requests displace are those converted
  8 .. 11 us after an edge (the output's conversion is 8 us after it), so of four a DHB period apart the ones left
  are 1.75 .. 4.75 us after an edge; at 0.5 two are left, one after each kind of edge, reading 126.2 and 132.6 V.
  With one every second period (above) the ones left were further from the edges and read right. Not yet
  measured against the edges: a 50 Hz sine (bringup/bench/sine_50hz.py) passes every duty in one capture.

## A 50 Hz sine in closed loop, 50 V peak, no load (`sine_50hz_*.npz`, bringup/bench/sine_50hz.py; 1.5625 MS/s)

Sources: output test (bit 2 leg 1's high gate, bit 3 leg 2's), sec 0 vdc_out, vdc_out sync, vfilt_out sync,
control u_ref, sdm iac_out mid, vdc_in sync, dhb test (bit 1 the primary's high gate).

- The sine: 49.4 V peak, offset +0.06 V, the residual to a fitted sine 1.7 V rms (the reading's own noise
  0.8 V), 5 V at most. No trip, with link sync off and on.
- The secondary link's free running reading with link sync off: 110 .. 147 V (std 3.0 V), worst near +-20 V of
  output (std 6 V). This is the reading the DHB controller and the protection use today.
- The link's sync reading (0x010201) against the output bridge's last edge (`sine_50hz_link_error.png`; the
  time to 0.64 us): -17 .. +9 V in the first microsecond, by the edge's leg and direction, +-8 V at 1 .. 2 us,
  +-2.8 V at 2 .. 3, +-1.5 V at 3 .. 4, under 1 V from 4 .. 5 us on. No readings 8 .. 10 us after: the output's
  own conversion's place.

## 304ed8a: the secondary's link conversions blanked 5 us after the output's edges (`304ed8a_sine_50hz_*.npz`)

The same 50 Hz sine, 1420 = 0x010201, 1424 = 625, 1425 = 12500.

- vdc_out sync over the whole sine: 129.03 .. 130.46 V, std 0.27 V (before the blanking 107 .. 149 V, std 5.3 V);
  by the output's voltage its mean stays within 129.5 .. 130.1 V. vdc_in sync std 0.28 V. No trip.
- But no link readings at all while the output is within about +-20 V (duties 0.42 .. 0.58), 3.5 ms at each zero
  crossing, and 20 .. 60 a millisecond elsewhere (160 requests): with the legs' edges together every 12.5 us, the
  5 us blanked and the output's conversion 8 .. 11 us after, the link's four places fall in neither gap. There
  the scaler has the free running reading after 100 us.
- The free running reading with link sync on is worse than with it off: its mean 112 V at -49 V of output and
  143 V at +44 V (it sits at one place of the period).

## 304ed8a, the link's reading at the DHB period's other quiet place (1421 = 395: 6.16 us; `304ed8a_sine_50hz_delay395.npz`)

- vdc_out sync 129.27 .. 130.70 V, std 0.23 V, and its value changes 15 .. 31 times in every millisecond of the
  sine, the zero crossings too (with 719: none within +-20 V). The longest time without a change 287 us; equal
  readings in a row are not told from none (the reading's steps are 0.24 V), so the real gaps are shorter.
- vdc_in sync std 0.18 V. The sine 49.4 V, residual 1.5 V rms. No trip.
- The free running reading meanwhile 110 .. 149 V (its mean 114 V at +16 V of output, 146 V at -15 V).
