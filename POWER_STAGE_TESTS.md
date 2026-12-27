# The next tests: the CPUs at 1 GHz, then the power stage with a load

Written 2026-12-26. Two sessions, in this order. The first needs no power stage; the second runs at 800 MHz, the clock everything
so far was tried at, whatever the first one gives, so that only one thing changes at a time.

## Where the power stage is

| Works on this card, no load | When |
|---|---|
| Gate supplies, DHB precharge and run | 2026-12-06 |
| Output bridge open loop and closed loop, +-10 V, then +-50 V with `control_i_max` 3.3 A | 12-07, 12-08 |
| Boost 110 to 130 V, the whole start to idle with the bypass relay | 12-08 |
| 50 Hz sines of 50, 75 and 100 V peak; 100 V clips at about 95 V from a 130 V link | 12-15 |
| The links' synchronous reading right at every duty (`link_sync`; kept on on the card since 12-26) | 12-23 |

**Not done:** any load; each way of stopping during a run; a run longer than seconds; readings checked against a meter; a changed
control law loaded while running.

**What a load meets first:** at idle the DHB's command is at its limit already (+0.05, phase 16 of 16), so it has nothing left
to carry a load with. Raising that limit (B3) comes before the first load (B5).

The settings on the card: boost 130 V (stops at 140 V, duty 0.2 at most); DHB command +-0.05, trips at 5 A and at 150 V for 8
readings in a row; the output's current 3.3 A and voltage 89.3 V at most.

## Session A: 1 GHz, the power stage off

1000 MHz is the most a C4 chip is allowed (`gen_ips.py`, Efinix' generator). `SYS_FREQ=1000 ./build.sh peri` gives it exactly: the
system PLL at 4000 MHz, divided by 4 (2400 by 3 at 800 MHz); the memory clock (200 MHz), the DDR and the other PLLs stay.

The user near the card: a card that stands may need a power cycle, and four cores at 1 GHz draw more from the 5 V supply, whose
current limit has frozen the card before (issues.md 7). Its current is to be read off at 800 MHz and at 1 GHz.

| | Step | Passes |
|---|---|---|
| A1 | At 800 MHz: `stress-ng` on the cores and on the memory with `--verify`, 5 min each | no failure: the reference |
| A2 | The 1 GHz image in, with `try_image.sh` (the slot's bundled image kept: psud would put it back otherwise) | confirmed; the measured clock 1.25 times that at 800 MHz |
| A3 | The same `stress-ng`, 10 min each | no failure, no restart |
| A4 | The hang's patterns, 20 s each (`tz_pat`: the timer call; 64 and 128 stores with the fence) | no stop |
| A5 | The full network load with the scope, 30 min | no hang, no restart |
| A6 | The 800 MHz image back | confirmed, version 03ec10b9 |

At the first failure: A6 at once. If all pass, whether 1 GHz stays is decided after session B. There is no temperature sensor on the
card that Linux reads, and 40 minutes in a room say nothing about a warm cabinet.

**Yocto's U-Boot** in the same session (A7): the boot code 527b13cb in boot slot B, a restart, a Linux update through it.

### Results (2026-12-26)

The logs: `bringup/measurements/2026-12-26_1ghz`, the load in `2026-12-23_net_burst/load_ghz_load30.txt` and `load_yocto_boot.txt`, the
patterns in `2026-12-25_cpu_hang_patterns/ghz.txt` and `yocto_boot.txt`.

| | 800 MHz | 1 GHz (43df39c, crc32 7d0a179d) |
|---|---|---|
| A chain of additions | 770 million a second | 964 million a second |
| `stress-ng --cpu`, all methods, checked | 5 min, 0 failures, 15.5 a second | 10 min, 0 failures, 17.6 a second |
| `stress-ng --vm`, all methods, checked | 5 min, 80 MB, 0 failures | 10 min, 280 MB, 0 failures |
| The hang's three patterns, 20 s each | no stop | no stop, 2.7 to 3.3 million rounds a core |
| The full load with the scope | 51 min, 38.8 GB, 4 receive stops, no hang | 30 min, 23.5 GB, 6 receive stops, 3591 scope starts, no hang |
| The 5 V supply | | no meaningful difference (read by the user) |

- **1 GHz passed all of it.** The card is back at 800 MHz for session B.
- **The way back failed once, not for the clock's sake:** the first start of the 800 MHz image had psud without its 512 MB (issues.md 13,
  "psud got no memory for its ring"), so nobody confirmed the image, and the golden one came back after 30 s with the image
  marked failed. Uploaded again through `/update` it was confirmed at once; no power cycle was needed.
- **Yocto's boot code** starts the card, survives a restart and has taken a Linux update into slot B. The timer call's pattern goes
  20 s without a stop on it, the full load 11 min, 8.8 GB, no receive stop, no hang. It stays.

## Session B: the power stage, 800 MHz, the user at the bench throughout

**Before:** the source at 120 V with its current limit set; a hand near its switch and the panel's STOP. psud's pages may be open
to watch once the card's psud has the hold ("held" in `/ws`'s status: the script takes the card, a page shows the run and can stop
it); with an older psud no page may be open (it counts as someone there); the kernel's messages followed over SSH. Nobody touches the power stage: **the links stay
charged after "off"** (the secondary still 130 V after the last run, the primary at 114 V from the source).

**Stop at once:** a trip not asked for, a link more than 10 V from 130 V, a sound, a smell, or the card gone from the network. The
panel's STOP, then the source.

| | Step | Passes |
|---|---|---|
| B1 | **As before**, on today's software: idle, duty 0.5 held, a 50 V sine, `link_sync` on (LINK_SYNC_BENCH.md, runs 1, 2 and 4) | links 129 to 131 V, amplitude 49 to 50 V, residual under 2 V rms, no trip |
| B2 | **The stops**, each during a 20 V sine, no load: a script's stop; the panel's STOP; the script killed; the DHB's trip with its limit lowered under the link's voltage | the output and the DHB off each time, psud's log says why; after a lost script within about 3 s |
| B3 | **The DHB's reserve:** command limit 0.05, 0.075, 0.1, a start to idle and a capture at each | the command off its limit at idle, the start's current peak under 4 A |
| B4 | **The readings against a meter:** both links, the output at 0 and +-50 V held | within 1 %, or the scaling corrected in psud |
| B5 | **The first load**, a resistor on the output: held +10 V, then 50 Hz sines of 10, 25, 50, 75 V peak, 1 s each | below |
| B6 | **Longer:** 50 V for 1 min and 10 min, then 75 V for 10 min | no trip, the links steady, nothing gets too hot |
| B7 | **Steps** into the load, +-10 to +-50 V square | no trip, the current under its 3.3 A limit |
| B8 | **A changed control law** loaded, first at no load; the waveform table played | as B1 |

B5 passes with the secondary within 5 V of 130 V, the amplitude within 2 %, no trip and the DHB's command off its limit. The first of
these to fail sets the next piece of work.

**The load**, by 50 Hz sine (peak current; mean power):

| | 47 ohm | 100 ohm |
|---|---|---|
| 25 V | 0.53 A; 6.6 W | 0.25 A; 3.1 W |
| 50 V | 1.06 A; 27 W | 0.5 A; 12.5 W |
| 75 V | 1.6 A; 60 W | 0.75 A; 28 W |

100 ohm first, then 47 ohm; rated for at least twice the power, and for the full link voltage.

**Not in this session:** more than 75 V (it needs a higher link), the grid's waveforms, the drivers' rebuild (PLAN.md, section 2).

### Session B so far (2026-12-26, psud 31d834f, FPGA 03ec10b9, 800 MHz, no load)

Captures and logs: `bringup/measurements/2026-12-26_power_stage`. No trip but the one asked for.

- **B1 passed:** idle 130.0 V on both links; 0.5 held; 50 V sine 49.4 V, residual 1.4 V rms.
- **B2 (bringup/bench/stops.py):** a script's stop, 0.5 s; the overvoltage trip with its limit at 125 V, at once; the script
  killed, stopped 2.9 s later. **The panel's STOP** (13:21, b2_panel.txt): pressed as the
  sine began, the output off after 1284 periods (32 ms) of it, the DHB and the boost off, psud's log "stopped by the face panel's
  STOP button". Its delay from the press is not measured. B2 is done.
  **The script killed with psud's page open** (19:25, 2ec0a2c, b2_killed_page_open.txt): stopped 3.2 s later, the page not counted.
  It was also a start from an empty secondary (1.6 V) at the DHB's limit of 0.1: to idle in 2 s, no trip, its current not captured.
- **B3 passed (bringup/bench/dhb_limit.py), the limit now 0.1 on the card:** the command at idle about 0.045 and off its limit
  (at 0.05 it was on it 30 to 100 % of the time); the start's peak 1.1 A at 0.05, 0.075 and 0.1, with the secondary still charged
  to 129 V from the run before. A start from an empty secondary is not measured.
- **The sine to 100 V peak**, the bridge's voltage limit (control_u_max) raised from 89.3 to 115 V, link sync on:

  | asked | limit | output | residual, rms | the largest current reading |
  |---|---|---|---|---|
  | 50 V | 89.3 V | 49.5 V | 1.3 V | 0.7 A |
  | 75 V | 89.3 V | 74.6 V | 2.7 V | 2.2 A |
  | 75 V | 115 V | 74.7 V | 1.9 V | 2.3 A |
  | 90 V | 115 V | 89.3 V | 2.6 V | 3.6 A |
  | 100 V | 115 V | 99.2 V | 3.5 V | 4.4 A |

  Both links 129.3 to 130.9 V throughout. The reference reaches 107 to 115 V at 100 V: little is left. 100 V rms (141 V peak)
  needs a link of about 155 V or more, over the 150 V trip and the boost's 140 V stop.
- **To fix before a load: the output current's reading at the tops of the sine.** "sdm iac_out mid" jumps by up to 8 A from one
  25 us period to the next, more the higher the duty; the 0.873 mH inductor would need over 200 V for that, so it is the reading,
  not the current. The control follows it: the reference jitters by 5 to 10 V and the output is up to 11 V off at the tops.
  Cause: the sample in the bridge's shorter part sees the edges' spikes as that part gets narrow (issues.md 32).

- **With the current's mid samples weighted (6cb823c, image d36a8f5a, start 557), the same sines again:** no trip, both links
  as before (b5_*, sine_compare.py; the worse of link sync off and on):

  | asked | current reading's scatter, before -> now | the reference's jitter | the output's error, rms | 200 us mean, at most |
  |---|---|---|---|---|
  | 50 V | 0.16 -> 0.09 A | 0.25 -> 0.16 V | 1.5 -> 1.5 V | 3.1 -> 3.2 V |
  | 75 V | 0.42 -> 0.10 A | 0.68 -> 0.17 V | 1.9 -> 1.6 V | 5.8 -> 3.8 V |
  | 90 V | 0.78 -> 0.10 A | 1.25 -> 0.18 V | 2.8 -> 1.5 V | 9.3 -> 3.9 V |
  | 100 V | 1.01 -> 0.10 A | 1.64 -> 0.18 V | 3.8 -> 1.8 V | 11.0 -> 4.0 V |

  The reference stays under 100 V at 100 V now, 15 V from its limit.
- **The trip's current (sdm iac_out) at these voltages:** single readings to 13.5 A; it takes three in a row over 5 A, and the
  most three in a row had was 1.1 A at 50 V, 2.3 at 75, 3.0 at 90, 3.4 at 100. A load's current comes on top: up to 75 V
  into 47 ohm (1.6 A) about 3.9 A; above that a false trip is near.
- **A start with the DHB's limit at 0.1 from 53 V on the secondary:** 3.3 A at the most (1.1 A from 129 V), under the 4 A. From an
  empty secondary not measured at 0.1.

- **Sines at low levels, link sync off and on (bringup/bench/sine_levels.py, FPGA 06cb823c, no load, no trip):** the user saw a
  distorted sine from the face panel. Off, the secondary link is misread (120 V on average, single readings from 109 V) through
  the positive top of a 20 V peak sine, which stays where the edges fall on the reading; the DHB and the bridge's duty follow it.
  From the measurement log, harmonics 2 to 39:

  | V rms | THD off -> on | link readings off -> on | the DHB's current off -> on |
  |---|---|---|---|
  | 14 | 9.4 -> 2.6 % | 109..133 -> 129..131 V | -4.4..4.0 -> -2.1..1.8 A |
  | 50 | 1.7 -> 1.8 % | 110..152 -> 129..131 V | -5.7..5.4 -> -3.9..2.8 A |
  | 64 | 2.0 -> 1.9 % | 107..156 -> 129..131 V | -7.1..5.7 -> -5.3..3.4 A |

  On: 1.9 % at 7 V rms, 2.6 % at 35. A start with link sync on, the secondary charged: 1.3 A at the most. So link sync is on
  on the card, kept (`link_sync_control` 66049; still on after a restart). Left from 35 V rms up: about 1 V rms of harmonics
  with link sync on or off, the next point. Not measured: a start from an empty secondary with link sync on, any load.
- **The harmonics that were left: the observer's voltage loop too slow (`observer_voltage_hz` 200 -> 1000 on the card, kept,
  2026-12-27; psud's default is still 200).** From the b5 captures and the log, through a model of the observer and the control:
  the current reading's errors (up to about 25 mA a harmonic; 26 V an ampere at 100 Hz) and an apparent error of the bridge's
  voltage give the harmonics measured, in size and phase. The current error's own cause is not found. Measured with
  sine_levels.py, no load, link sync on, no trip (`observer_*` in the 2026-12-26 measurements; harmonics 2 to 39):

  | V rms | THD 200 -> 1000 Hz | harmonics | the DHB's current |
  |---|---|---|---|
  | 7 | 1.7 -> 1.3 % | 0.12 -> 0.09 V rms | -1.8..1.6 -> -1.9..2.1 A |
  | 14 | 2.7 -> 0.9 % | 0.38 -> 0.13 V rms | -2.1..1.8 -> -2.2..2.1 A |
  | 35 | 2.5 -> 1.3 % | 0.86 -> 0.46 V rms | -3.0..2.4 -> -3.5..2.6 A |
  | 50 | 1.7 -> 0.9 % | 0.83 -> 0.46 V rms | -3.8..3.0 -> -4.7..3.3 A |
  | 64 | 1.8 -> 0.8 % | 1.12 -> 0.52 V rms | -5.0..3.3 -> -6.2..4.0 A |

  The amplitude at 64 V: 63.1 -> 63.8 V rms. The DHB's current over 5 A at 1000 Hz: 6 of 47000 readings, never two in a row (the
  trip takes three). All of it by the card's own voltage reading: an error of that reading is not seen here, a scope on the
  output would show it. Simulated only: a load's effect, 90 V peak into 100 ohm, the output 7.1 -> 0.3 V rms off.

## To settle before session B

1. Which load resistors there are, with their power rating.
2. The source's highest current limit at 120 V.
3. The trip limits above: right for a loaded DHB, or others?
4. The baseboard's revision (it sets the voltage scaling, B4).

## The secondary's discharge (written 2026-12-26, first on the card 2026-12-27)

After "off" the secondary link stays at 130 V. The discharge empties it with the output bridge's own losses: the DHB and the boost
off, the bridge switching at its constant 40 kHz with 0 V out, the output relay (R79, `gpio_bypass_rly_iso`, `output_relay` now)
closed. The FPGA's sequencer does all of it (`supply_sequencer.vhd`); psud gives the command (`supply_discharge` on `/ws`, the
banner's Discharge button, shown only with an FPGA image that has it).

- **In order:** what is up is stopped; the gate supplies on, settled, the trip cleared; the output relay closed if it has no
  voltage over it (below; the filter still charged after a trip: left open for this discharge); the bridge started at the voltage the
  filter has and brought to 0 V at 2 V/ms; the link under 10 V for 50 ms; the relay opened,
  20 ms later the bridge off; the gate supplies off if the discharge brought them on.
- **It ends early** on a trip, a stop (the panel's STOP too), a power off, or after 120 s (why 10). It needs no page or script to stay.
- **Registers:** 1345 the end's voltage (20 fractional bits), 1346 the longest time in ms, 1347 bit 0 the relay closed during it
  (0: left open; to be tried without rebuilding).
- **Simulated** (`secondary_discharge_tb`, the bench's filter, the filter at 0 and +-100 V before it): 3125 clocks a period
  throughout, the current under 3 A; the relay closed before the bridge with the filter empty, left open with it charged.
- **On the card** (2026-12-27, 5f31eda, nothing on the terminals, the primary's source on at 114 V; no trip, each ended by itself):

  | | link | time |
  |---|---|---|
  | 1347 at 0, the relay open throughout | 118 to 9.9 V | 25.7 s (100 V after 2.6 s, 60 V 8.4 s, 20 V 19.1 s) |
  | 1347 at 1, the relay closed for it | 127 to 9.9 V | 26.2 s |
  | the same, from idle after a sine | 130 to 9.7 V | 26.1 s |

  The ripple current -3.3 to 2.8 A at 118 V, one single reading of 5.2 A 0.5 ms after the bridge's start; the filter's sync reading
  within 1.5 V of 0 on average. With the relay open the terminal read half the link (62 V at 118 V). Shorter than the 70 s reckoned
  from the ripple's loss in the filter's 0.83 ohm alone: the switching's and the core's losses come on top.
- **Not covered:** a link over the trip's voltage (150 V): the trip comes again, so it is not discharged. The relay for an ordinary output:
  below.

**Not yet on the card:** the panel's STOP in the middle of a discharge; a discharge after a trip with the filter charged.

## The output relay for an ordinary output (written 2026-12-27, first on the card the same day)

Up to 6cb823c the FPGA held the output relay (R79, between the output filter and ACOUT1) open always: nothing after it, a load or
a scope, sees the output. Now the sequencer closes it when the output is armed with the DHB running, whoever arms it (the panel, a
page, a script's `waveform_run` or `output_test`); the bridge stays armed until register 1348's time later (50 ms), and the relay
opens when the output is off or at a trip. 1348 at 0: left open, as before (psud's kept setting `output_relay_ms`).

**Never closed on a voltage** (`relay_guard.vhd`, registers 1350..1352): the relay closes only with the bridge off and both of its
sides, the filter (`vfilt_out`) and the terminal (`vac_out`), under 5 V for 20 ms in a row, a cycle of 50 Hz: means of 64 of the
board ADC's readings; no readings, or a converter at 0 or full scale, count as a voltage. Not so within 500 ms of the arm: the
output is given up with 12 as why, the DHB and the boost stay on, and the page and psud's log say so. A filter left charged by a trip
is emptied by a discharge, the relay open. 065965a does not have this: it closes the relay at every arm, and in a discharge with the
bridge running, where the open terminal has read half the link's voltage. Nothing is to be switched on with it.

- **Simulated:** `relay_guard_tb` (DC of either sign on either side, 50 Hz from outside, noise, no readings), `supply_sequencer_tb`,
  and `output_relay_tb` and `secondary_discharge_tb` with the real sequencer, guard and bridge driver: no gate high before the
  relay's time, the relay open within a few clocks of the output's end, never closed on 60 or 100 V left in the filter.
**The low sides held on for it** (written 2026-12-27, simulated): with the output armed and the filter under 5 V for 20 ms, both of the
bridge's low side switches are held on (`output_low_hold.vhd`, which keeps the dead time and the trip whatever the sequencer
does; the sequencer's register 0 bit 4), 25 ms later both sides are looked at, the relay closes on them, and 1 us after they are
let go the bridge may start. ACOUT2 is then on the link's negative side instead of floating, so a scope's earthed ground on it no
longer moves it against the open terminal. Never with more in the filter: they short it through the inductor (5 V: 0.7 A; 100 V: 13 A).
They do not empty the link. A discharge does not use them: with the scope connected it runs with the relay open.

On the card (2026-12-27, f6e69a7, the scope plugged in, the link at 130 V, register 1348 at 1000 ms and the supply stopped before
the bridge started): the 50 Hz gone with the low sides on, 1.3 V on the open terminal by the scope, the relay closed 31 ms later and
0.0 V until it opened 0.44 s after; no trip, no current over the reading's noise.

**The output off while the relay closes**: the sequencer ignored it until the bridge ran, some 0.1 s after the output on (0.6 s when it
is refused), and the output came on after an off. Now it disarms the output, the relay opens, the low sides are let go, the supply stays
at idle; so too the page's own stop of the output, which had the supply stopped by a time-out. `output_off_tb` has the off at 61
moments of the start with the bridge itself. On the card (5f31eda, 1348 at 1000 ms, the scope plugged in): the relay closed 0.25 s, the off
opened it, idle again within 0.1 s, no period of the bridge run. psud sends a status right on a command, so a script sees the
sequencer at 8 (1 ms by design, 5 ms with the ramp down) after an off: wait for the next status before judging.

**The output at 0 V** (2026-12-27, 5f31eda, nothing on the terminals): the output on from idle, the low sides, the relay, the bridge; 2 s
of it, the filter's sync reading -0.2 V on average (1.3 V standard deviation), the link 129 to 131 V; the output off, the relay open,
idle again. No trip. The current: 99.8 % of the readings within -4.4 to 3.4 A, the largest in the steady state -5.5 A, one single reading
of -7.6 A in the bridge's first ms; more than in a discharge, where the DHB is off: the reading's noise (below).
Idle after this output off was seen for 0.45 s only, the script stopping the supply by mistake.

**A 14 V rms, 50 Hz sine** (2026-12-27, 5f31eda, nothing on the terminals, by the output on and off, 3 s of it; no trip): at the filter's
sync reading 14.13 V rms, offset -0.09 V, THD 1.1 %. The output off: the relay open, 6 s at idle, then a discharge from there.
- The current's short peaks (to -6.2 A, one of -9.6 A 0.2 ms after the bridge's start) are the reading's, not the current's: a single
  conversion of 3.2 us at a switching edge, the ones before and after it nearly alike (-0.4, -5.8, -0.8 A). The trip takes 3 in a row.
- The terminal's own reading (`vac_out`) is in phase with the filter's but 12.0 V rms with 5 V of offset: free running, it has the
  switching in it, so it does not measure the output. What is on the terminals has not been measured from outside.
- The link's free running reading (the scope's `sec 0 vdc_out`) is 106 to 147 V in the sine, wrong at the switching edges; the control
  and the overvoltage trip have link sync's instead, 129 to 131 V in the sines of 2026-12-26 (not recorded in this one).

- **The open terminal at idle** (2026-12-27, 72a2ef0, the scope's probe on ACOUT1 and its ground on ACOUT2, nothing else): a 50 Hz
  waveform, -10.9 to -0.5 V on the scope, -0.8 to 10.6 V as the card reads it (the signs differ: not explained); -3.2 to 1.9 V with
  the secondary link empty. Over the guard's 5 V, so the relay would not close. It is the scope's connection
  to power and USB: both unplugged, the probe left on, the terminal read -2.2 to -1.1 V and the guard was quiet in 400 of 400. With the bridge running the terminal was 66 V, half the link.
  A higher limit is not the way round it: the pickup's means peak at 10.2 to 11.4 V, and the low sides held on take it away.
- **A start from an empty link failed** (72a2ef0, link sync kept on since 8be9a0d; why 3): link_sync's and the output's sample timer's
  conversions leave the secondary ADC one free running conversion in 12.5 us, which went to the same position every time; which one
  hung on the DHB's edges, that move by 2.8 us as the precharge's pulses widen. Past some width the secondary's own reading stood
  still, the precharge compared that and never ended (the link at 124 V of 130). From 115 V, within the margin, it reached idle. The
  filter's reading stood still at idle too, which the relay's guard takes as a voltage. Fixed: the ADC goes on with the position whose
  turn it was (`board_adc.vhd`), and the precharge takes the links' readings as the scaler has them. `dhb_start_with_link_sync_tb`
  has the failure with the source before. On the card (f4d06f7): from 91 V to idle, the precharge 141 ms to 115.6 V, the readings alive.
- **Next on the card:** the 14 V rms sine measured from outside, with a battery powered multimeter, a differential probe or an isolated
  scope: an earthed scope's ground on ACOUT2 is on a switching node once the bridge runs. Then higher levels.
