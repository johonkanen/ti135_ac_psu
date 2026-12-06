# Next

Written 2026-12-05 (evening) for the next session. `issues.md` has the card's state, `PLAN.md` the plans and what
came of them, in the order they were made.

## Where the FPGA module work stopped (2026-12-05, late)

MODULES_PLAN.md's tasks, each in PLAN.md's "The FPGA's structure" with its numbers:
- Done and checked on the card: task 1 (blocks in the memory access, 38981a5), task 2 (the measurement log,
  abb2bc2 + psud 5575510; the ring holds only 0.17 s at 25 MB/s, a longer history is the user's choice: a bigger
  ring or fewer records), task 3 (axi_stream_pkg, 7e307dc after the failed build 521d5a0; see the Efinity note
  in PLAN.md).
- Task 4 (the module bodies on their records): all committed (82ba67d .. 6c7d255), the 195 testbenches pass,
  build 6c7d255 met timing (+0.710 ns). Its bundle was installed (23:43; RAUC succeeded, the card rebooting) but
  the card was not seen again before the session ended (find_card.sh found nothing hours later: powered off or
  off the network?): **whether 6c7d255 came up is not known, nothing checked on the card.** Next: `IP=$(bringup/find_card.sh)`, `curl -s http://$IP/update` (fpga version 06c7d255,
  confirmed; if it fell back to the golden image, install the bundle again and poll find_card's address), then
  the checks of MODULES_PLAN.md (/system's measurements, the stream, a capture, the end-to-end test,
  measurement_log_check.py, bringup/memory_access_test.sh), a dated paragraph in PLAN.md, push.
  Left with their glue on purpose: async_fifo (records with an unconstrained element, assigned whole), the outputs
  of input_boost_control and ad_subsystem's scope and pins outputs (read inside or assigned in parts).
- Task 5: the proposal is in PLAN.md ("The overlaps in driving the power stage"), waiting for the user's review;
  nothing built. Its step 3 needs a decision on the precharge margin's register (counts or volts).
- Lessons kept in PLAN.md: Efinity mishandles out port reads and 'range of unconstrained out parameters (nvc
  does not), so a passing testbench is not enough; psud puts the root filesystem's FPGA image back over one
  uploaded alone; the card's DHCP address changes (it was .103 last), so always poll find_card.sh.

## Where it stands

The first card (Ti135N484C4) runs this repository's images and is worked with over the network only: the pages
(`http://tz100-psu.local/`), SSH (`ssh admin@tz100-psu.local`, password admin, sudo), `bringup/find_card.sh` and
`bringup/card.sh 'command'`. Updates are one file, `linux/output/images/update.raucb` (Linux, psud, the pages, the
control programs and the FPGA application image), through the system page or
`curl --data-binary @linux/output/images/update.raucb http://tz100-psu.local/update`.

Done on 2026-12-05 (each in PLAN.md with its measurements):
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

1. With the user at the bench: the power stage on this card (PLAN.md "Order", step 4), in the Ti60's order; the
   measurements' calibration for this card's chain (the scaling is psud's: the scope page's table or /scaling);
   a changed control law loaded and tried; the waveform table played.
2. Without the bench: a one-step installation of a blank card (PLAN.md, "A blank card"); then the Ti60's open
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
