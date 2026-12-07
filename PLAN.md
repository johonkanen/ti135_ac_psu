# Plan: the AC in/out PSU on the Tz100 card, with Linux

What is left to do. The power supply and its FPGA logic come from
[ti60_ac_inout_psu](https://github.com/johonkanen/ti60_ac_inout_psu); the card is
[efinix_soc_board](https://github.com/johonkanen/efinix_soc_board) with a Ti135N484C4 running Linux on its hard
RISC-V. What has been done, with its measurements, is in this file's history: `git show 222ef6f:PLAN.md` (to
2026-12-05) and the commit messages since. `next.md` has where the work stands, `issues.md` the card's state.

## Rules learned (keep to them)

- **The power stage stays off** unless the user is at the bench.
- **The card is written over the network only** (bundles through psud; no JTAG, no console). Poll the card at
  `bringup/find_card.sh`'s address: its DHCP address changes. An FPGA image uploaded alone is replaced by the
  root filesystem's at the next start: ship images in a bundle.
- **Efinity is narrower than nvc**, and a testbench does not show it. In synthesised VHDL: no reads of out ports,
  no out port field as an instance's actual, no attributes ('range) of unconstrained out parameters. Each of these
  passed every testbench and failed on the card (builds 521d5a0, 6c7d255).
- **A fabric master that writes the SoC's memory stops when the SoC resets** (ring_writer drops its ring): a
  reboot hands the memory back to the boot code (issues.md 12).
- Commit before building; an image carries its commit's hash.
- **A new VHDL file goes into make_project.py's source list** too (vunit_run.py finds it by its folder, Efinity
  does not: "not compiled in library 'efxlib'").
- **A pin change in gen_peri.py needs `build.sh peri`** before `compile`: compile takes the interface file as it
  is, and ports without a pin there still build (e0718c4's first image had the flywire unplaced). Check the
  pin in `tz100_soc_application.peri.xml` before installing.

## 1. The power stage at the bench (with the user)

Before connecting: the pin check passes (check_card_pins.py, 49 pins); the J3 static check is skipped (the gate
supplies' series capacitors, BRINGUP.md step 9). The face panel is connected, its touch calibrated, STOP counted
(2026-12-06; STOP ends a DHB run at once). To settle with the user: the protection limits and the scaling (the Ti60 baseboard's defaults; the baseboard's
revision), and the reference image for task 5 step 1's comparison (20737c1's code with the ring writer's fix).

Done 2026-12-06 (issues.md, Proven): gate supplies; DHB precharge, run and voltage control at no load, the
secondary inverted (issues.md 15). Next for the DHB: wider command limits (+-0.1, +-0.2: the switch-on transient
grows with them), a 500 ms run, a load on the secondary.

In the Ti60's order: gate supplies, DHB precharge and run, input boost, output bridge open loop, observer, closed
loop, sequencer start and stop, trips. Recalibrate the measurements for this card's chain (the baseboard revision
to be confirmed; the scaling is psud's: the scope page's table or /scaling). Try a changed control law loaded at
run time and the waveform table played. The face panel's LCD is not connected yet.

## 2. The overlaps in driving the power stage (proposal for the user's review; nothing built)

Each step alters how the gates are driven, so each is built and tried at the bench with the user before the next,
the previous image kept in the other RAUC slot.

**Step 1: the drivers apart from their tests.** Built 2026-12-06 (bd1186c): dhb_driver and output_bridge_driver,
proven the same as before clock by clock in simulation, and checked on the card without the power stage. Left: its
bench check with the user (the bench steps below, against captures of the image before it, 20737c1).

**Step 2: one module for the trips, the watchdogs and why the supply stopped.**
- `fpga/psu/supply_protection`: dhb_protection's trips, the boost's overvoltage stop, one watchdog with one kick
  register, the panel STOP sequence (now in psu_core), and the first cause of a stop latched with the measurement
  log's clock count. Out: trip, stop_output, stop_dhb, inhibit_boost, the cause. The old status bits read from the
  cause, so psud keeps working; the system page shows the cause.
- Proof: dhb_protection_tb and input_boost_control_tb unchanged, a supply_protection_tb (each cause, two at once:
  the first kept), psu_core_tb with a trip, a watchdog lapse and the panel STOP in a run, the gates off in the same
  clocks as now.

**Step 3: the DC links filtered once, the DHB's voltage loop on the processor (behaviour changes).**
- `fpga/source/measurements/dc_link_filter`: both links' first order filter and switching period means from the
  scaled stream, for the DHB controller, voltage_modulator, the boost and the precharge.
- The precharge compares scaled volts instead of averaged ADC counts. **Decided (user, 2026-12-06): its margin
  register is in volts** (5.0 V where it was 84 counts); psud and the pages change with it.
- dhb_voltage_controller keeps its registers and the phase scaling; its PI becomes a program on
  output_control_processor's core, stepped once a switching period (40 k/s, now each secondary reading, 107 k/s):
  ki per update retuned (x 2.7), the crossover checked against the 0.6 ms filter.
- Proof: a DHB plant model (link capacitances, a phase to current gain measured at the bench first) closed around
  the old and the new controller, step responses within 10 %; the core's cycles per period with all three programs
  measured in output_control_processor_tb.

**Bench steps, each step:** the gate supplies alone with the bridges off; the boost from 30 V; the DHB precharge
and a run; the output bridge open loop and the closed loop into the resistive load; each stop during a run (over
current and over voltage with lowered limits, the watchdog, the panel STOP, a sequencer timeout); captures against
the image before the step; then the source raised in steps.

## 3. The measurement log's history

The log takes every scaled measurement, 1.55 M records/s (25 MB/s), so its 4 MB ring holds the last 0.17 s. For a
longer history (the user's choice): a larger ring (memory from the scope's 512 MB ring, `g_deep_records`), or fewer
records (a decimation or a per channel mean in the logger), or both. Pages reading the history do not exist yet.

## 4. A blank card in one step (designed, not built)

`bringup/install_card.sh`, with JTAG and without the console: the flash written with both FPGA images, the boot
code and a U-Boot environment holding the PC's address (`serverip`); U-Boot, finding no kernel in either slot, runs
`netinstall` (DHCP, then Image, linux.dtb and rootfs.cpio.uboot over TFTP, `tz100.install=<server>`); the root
filesystem's early init script then fetches emmc.img.gz and its MD5, writes and checks the eMMC (three tries) and
restarts. The PC side starts a TFTP server for the time of it and waits for the card by its name. The same path
brings back a card whose eMMC is lost. To settle when built: whether U-Boot's gzwrite can be trusted now (it
would remove the initramfs step); try it first on a card with a good slot B.

## 5. Smaller open items

- The Ti60's open items that remain (its OPEN_ITEMS.md): the boost's peak current cutoff, measurement noise (a
  shared carrier so the ADCs sample at quiet points), the output's start offset, iac_out's offset.
- The corrupted application image test (issues.md 1), which needs a power cycle afterwards.
- A start that never reaches Linux leaves no record without the console.
