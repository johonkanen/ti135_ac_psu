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
- The cause, from board_adc: a second-sync request that comes just after the output's conversion started is
  taken (nothing waits), but the output's frame, the mux's hold and its settling do not fit in the 3 us lead:
  the link's frame starts late, off its place in the DHB's period, or before the mux has settled (the sync frame
  does not wait for the settling). vfilt_out sync itself is as before (std 13 .. 19 counts, its own instants).
