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
