# Next

Written 2026-12-05, brought up to date 2026-12-06. `issues.md` has the card's state, `PLAN.md` what is left to do.

## Where the work stands (2026-12-06)

- MODULES_PLAN.md's tasks 1 to 4 are done and checked on the card. Task 5 (PLAN.md, section 2): step 1 (the
  bridges' drivers apart from their tests, bd1186c) is built, proven equivalent in simulation and checked on the
  card without the power stage (the card now runs 5173227, which includes it); its bench check with the user comes before step 2. The
  precharge margin is to be in volts (decided 2026-12-06, part of step 3).
- PLAN.md holds only what is left; what was done is in `git show 222ef6f:PLAN.md` and the commit messages.
- The hangs after installs (issues.md 12) were reboots on the application image with the measurement log still
  writing into the memory U-Boot uses; fixed in 5173227 (the card runs it, confirmed). The card was off the
  network for two minutes once on 20737c1 (issues.md 13).
- At the bench (2026-12-06, the baseboard connected, 120 V input): the gate supplies, the DHB's precharge, run and
  voltage control at no load work (issues.md, Proven). The DHB needs its secondary inverted (issues.md 15): the
  default since 096f7aa, which the card runs (installed and confirmed 2026-12-06; register 787 reads 1). Next
  with the user: the DHB's wider limits and a load (PLAN.md, section 1). The bench was left with the gate
  supplies off and the secondary DC link still charged (78 V, draining slowly).
- Stopped 2026-12-07 morning. The card runs c79dfb6 (192.168.1.108; gate supplies off at the stop): the boot
  console on the LCD (SPI at 62.5 MHz), the center aligned output bridge, the sync voltage and mid current
  samples, the observer once a period. Not yet built: the mid sample's delay as a register (1154, default 170
  clocks = 1.36 us, the commit after c6a1660): build and install it first.
- The output current's zeros were calibrated (psud's scaling, kept: output -340.6, DHB -192.8, input -169.2:
  each within ~10 mA at 0 A). The voltage's zero is not: vfilt_out reads ~2.5 V at 0 V (needs a known 0 V).
- The mid sample's delay: the adaptive midpoint sampler settled at 27.2 bits (1.36 us) at 0 V, not the 2.4 us
  assumed; at 2.4 us the mid sample read +75 mA too much while switching. Check with the new image: at 0 V open
  loop the mid sample's mean ~0 A; tune register 1154 if not.
- The closed loop (+-10 V square wave, 2026-12-07): stable, ~1 A peaks, but the observer's du ran to +-9 V
  with the output voltage (the current loop integrating a small current error: 0.06 A over 5 ms is 9 V), so
  the control held the observer's estimate at +-10 V while the real output overshot to ~20 V and decayed to
  ~3 V. Redo it after the delay fix and the voltage zero; if du still wanders, slow the observer's current
  loop or strengthen its voltage loop.
- The eMMC hang (12-06 night, "Card stuck being busy" at the root file system's journal recovery) and the
  network drops (issues.md 13, again 12-07: link up, rx in-errors rising) are open.
- Then the DAB at 160 kHz (the plan below).
- The bench has the ADP3450 scope on USB (attached to WSL with `usbipd bind --force` and `attach`); CH1 is on the
  card's 5 V input; the skill `adp3450-scope` drives it.

## Where it stands

The first card (Ti135N484C4) runs this repository's images and is worked with over the network only: the pages
(`http://tz100-psu.local/`), SSH (`ssh admin@tz100-psu.local`, password admin, sudo), `bringup/find_card.sh` and
`bringup/card.sh 'command'`. Updates are one file, `linux/output/images/update.raucb` (Linux, psud, the pages, the
control programs and the FPGA application image), through the system page or
`curl --data-binary @linux/output/images/update.raucb http://tz100-psu.local/update`.

Done on 2026-12-05 (each in `git show 222ef6f:PLAN.md` with its measurements):
- the stream at the link's speed, 117 MB/s (7.35 MS/s, eight channels): the DDR at 3200 Mbps, sends from the ring
  by reference;
- the scope's ring 512 MB, captures up to 32,000,000 samples sent from the ring;
- psud owns the scaling; a system page (the card's state, the updates, the control programs, the logs);
- control programs loaded into the FPGA's processor at run time (`daemon/programs/control.prog`);
- the waveform table 16,384 points;
- SSH, the card found by its name; the golden FPGA image and the boot code written over the network;
- what Linux said before a reset kept and shown on the system page.

## Waiting for the user

1. (done 2026-12-05) A power cycle with the fixed golden image (fda392d): it started and reloaded to the
   application image by itself. Not yet seen: a start without the JTAG and serial adapter (the UART's receive
   pin is then open; if the card stops in U-Boot, that is why).
2. The corrupted application image test (BRINGUP.md step 8, last case): needs a power cycle after it.
3. The face panel: its LCD is not connected.

## Next work

1. With the user at the bench: the power stage on this card (PLAN.md, section 1), in the Ti60's order; the
   measurements' calibration for this card's chain (the scaling is psud's: the scope page's table or /scaling);
   a changed control law loaded and tried; the waveform table played.
2. Without the bench: a one-step installation of a blank card (PLAN.md, section 4); then the Ti60's open
   items (OPEN_ITEMS.md of ti60_ac_inout_psu).

## Notes

- Every FPGA change restarts Linux (no partial reconfiguration on Titanium). Build: `fpga/tz100_soc/build.sh golden`,
  `compile`, `images` one after the other (both at once has failed in Efinity's interface step), then
  `linux/build.sh`, then upload the bundle. A request to psud within 180 s confirms the new image.
- Commit before building what goes on a card: the images carry the commit's hash (the version register), and a
  golden image is taken only as the committed build that runs as the application image.
- After a JTAG load the FPGA cannot reload itself until a power cycle; load the application image, never the
  golden one (issues.md 9).
- The bench supply's current limit froze the card once (issues.md 7): `stress-ng --vm 4 --vm-bytes 150M --verify`
  shows it within minutes.
- Measure the stream with a client run by Windows' Python (`daemon/tests/stream_check.py`,
  `capture_check.py`): WSL's NAT loses packets at that rate. The pages are checked in headless Edge
  (`daemon/tests/browser_page.py`).
- The PC's sleep detaches the USB adapter from WSL (`usbipd.exe attach --wsl --busid 4-3`, then
  `bringup/console/conlog.py`); nothing but JTAG and the console needs it.
