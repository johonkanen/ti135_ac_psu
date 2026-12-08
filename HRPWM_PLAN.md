# High resolution PWM for the DHB: plan

Written 2026-12-08. Nothing of this is built. `PLAN.md` has the rest of the work, `issues.md` the card's state.

## Where it stands

No high resolution technique is in use. The DHB's modulator, carrier and dead time run on dhb_clock, 200 MHz,
and every gate edge falls on a clock: a step of 5 ns in a period of 6.25 us (160 kHz, 1250 counts).

- The phase between the primary and the secondary leg, the DHB voltage controller's output, moves in steps of
  5 ns. On the bench the controller works within about +-16 counts (+-80 ns: psud's limits of +-0.05 of a
  quarter period), so its whole working range is some 30 steps.
- The four gate pins (`dab_pwm_pri_hi_iso`, `dab_pwm_pri_lo_iso`, `dab_pwm_hi_sec`, `dab_pwm_lo_sec`: HSIO pins
  as 1.8 V LVCMOS) have no I/O register (`register_option="none"` in the pin description): each gate goes from
  a fabric flip-flop through routing to its pad, so the four differ by their routing, and that changes from
  build to build. Finer steps than this skew are only worth it once the gates leave from I/O registers.
- The dead time is 100 ns (20 counts); the precharge's pulses are set in counts too.

## What the device offers

From Efinity 2026.2's documentation (the Titanium primitives guide's EFX_GPIO_V3, the Python API's GPIO
properties); the timing limits are not in those and are to be checked (below).

| feature | what it gives | note |
|---|---|---|
| I/O register (`OUT_REG` REG) | the four gates leave on the same clock edge | no gain in resolution; removes the routing skew |
| DDIO (`OUT_REG` DDIO_RESYNC) | two bits a clock: 2.5 ns at 200 MHz | as the RGMII transmit pins use at 125 MHz |
| output serializer (`OUT_REG` SERIAL, `OUTFASTCLK_PIN`) | four bits a slow clock, O[0] first, a fast clock beside the slow one: 1.25 ns with the fabric still at 200 MHz | single ended HSIO pins have it: no LVDS pair needed |
| static output delay (`OUTDELAY` 0..15) | a fixed delay a pin | to trim the pins against each other, not to modulate |
| LVDS transmitter's serializer (up to 10:1) | finer still | needs LVDS pairs and a receiver on the baseboard: a hardware change |

The serializer is the user's "gearing with DDR registers", already in the pad: the modulator stays at 200 MHz
and hands each gate four bits a clock.

## What limits the use of it

- The gate path: four SN74AXC8T245 level translators, the isolated gate drivers, the SiC switches. Their
  delays differ part to part by nanoseconds and move with temperature; their jitter is far under a nanosecond.
  A constant difference does not hurt the control (the voltage loop takes it out); steps that are monotonic and
  small is what it needs. Steps of about 1 ns are a sensible end: below that the path's own drift is larger.
- The switching itself: with zero voltage switching the voltage's edge comes when the current has swung the
  node, not at the gate's edge, so the effective phase is not the commanded one to a nanosecond.
- Whether finer steps are needed at all is not measured yet: the first step below finds that out.

## Steps

Each step is built, simulated and checked on the bench before the next; the gate timing changes in steps 2 to
4, so each is reviewed by the user before it is built.

1. **Measure what 5 ns costs now.** At idle and with a load on the output: the controller's phase over time
   (does it hop between two counts?), and what one count moves: the secondary DC link's ripple at the hopping
   frequency, the DHB current's mean. From this: is finer resolution worth it, and how fine. Needs the aligned
   start installed (1bf15d1) and the links' readings on a plateau, or the reading's error hides it.

2. **The phase's last bits spread over periods (no hardware feature).** A first order sigma-delta on the phase
   command's fraction in dhb_voltage_controller: the phase alternates between two neighbouring counts so that
   its mean is the commanded value. The controller's scale gets fraction bits (it has them: the command is a
   fixed point number, only its rounding to counts changes). The links' capacitors average the alternation; its
   ripple is one count's effect at a few kHz, to be seen in step 1's measurement. This may be enough on its own.
   Proof: dhb_voltage_controller_tb (the mean phase over 256 periods the command to 1/256 count); on the bench
   the controller's command no longer hopping in whole counts.

3. **The gates from I/O registers.** `OUT_REG` REG on the four DHB gate pins, clocked by dhb_clock (and the
   same for the output and input bridges' gates on their clock). No change in resolution; the four gates then
   leave together whatever the routing, and the dead time at the pads is the dead time set. Proof: the timing
   report's clock to output for the four pins equal; on the bench the dead time measured at the gate drivers'
   inputs against the 100 ns set.

4. **The serializer: 1.25 ns.** A 400 MHz output of the PSU's PLL beside its 200 MHz (2000 MHz VCO: 125 = /16,
   200 = /10, 400 = /5; to be checked in gen_peri.py's calc), `OUT_REG` SERIAL on the four pins.
   - dhb_modulator's switch times in quarter counts (a period 5000, the phase limit 1250); bridge_carrier and
     dhb_deadtime keep counting clocks, and carry each state change's two fraction bits to the pins: a gate that
     turns on at fraction r sends 0 for its first r bits of that clock and 1 for the rest, one that turns off
     the other way round. Both gates of a leg take the same fraction, so the dead time is unchanged.
   - Only the secondary leg needs the fraction (the phase is its place against the primary); the primary can
     stay on whole clocks. The precharge's pulses stay in clocks.
   - dhb_phase and the controller's scale in quarter counts (1250 a quarter period); psud's gains keep their
     meaning in seconds a volt.
   - Proof: dhb_modulator_tb and dhb_bridge_tb with the pins' four bits put back into a waveform at 1.25 ns
     (every edge where the switch times say, the dead time never under its setting, no pulse shorter than a
     clock); dhb_test_equivalence_tb against the reference with the fraction at 0. On the bench: the phase
     stepped by one quarter count, the gates' edges at the gate drivers 1.25 ns apart (the ADP3450 samples at
     8 ns: averaged edge crossings, or a faster scope), and the DHB current's mean a quarter of a count's.

5. **Finer than 1.25 ns, only if step 4's measurement asks for it.** Step 2's spreading on top of step 4 (a
   mean resolution of 1.25 ns / 256), or a faster pair of clocks (240 / 480 MHz: 1.04 ns, for 0.2 ns of gain a
   new clock domain for the modulator: not worth it), or the LVDS serializer with a receiver on the next
   baseboard (a note for the hardware's next revision if step 1 shows the need).

## To check before step 4

- The serializer's clocks: the fast clock twice the slow one and their phase relation (the Titanium data
  sheet's HSIO chapter, the Interface Designer's check of the pin), and the highest fast clock for 1.8 V LVCMOS
  on HSIO in this speed grade (C4).
- That the PSU's PLL can give 100, 125, 200 and 400 MHz together (gen_peri.py asserts 125 and 200 today), and
  that the 400 MHz clock may be used as a serializer clock only (no fabric logic on it).
- The pins' state at power up and through the FPGA's reconfiguration with SERIAL (the J3 translators' output
  enable already holds the gates off until every gate drive has been low for 10 ms).
- The four pins' static delay steps (`OUTDELAY`: the step's size is not in the documents read), for trimming.
