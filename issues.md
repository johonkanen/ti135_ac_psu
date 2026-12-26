# Status of the first card and open issues

State on 2026-12-05 (the tables as of 2026-12-04, the DDR, stream and issues 7, 9, 10 since). The first card (Ti135N484C4) is on the bench, with this repository's images
(commits up to c5c5d1e). Bring-up follows `BRINGUP.md`; the board repo's own bring-up of the same card is in
`efinix_soc_board/BRINGUP.md`.

## What runs on the card

(2026-12-23, all of it installed over the network. "Our host" is the eMMC host of `EMMC_HOST_PLAN.md`.)

- **Flash:** golden FPGA image at 0 (build 36ff1bf, crc32 9d013df1, started from at a power cycle), application
  image at 0x800000 (build 06cb823c, crc32 d36a8f5a, since 2026-12-26; 03ec10b9, crc32 e5e445d6, before; 8f06908 of 2026-12-23 was the first with hVHDL_gigabit_ethernet's
  MAC; the bundle 3a9597a's own was 2649a7b6), both with our host
  beside Efinix's controller.
  The boot code's slot A (OpenSBI and U-Boot at 0x600000, which the golden image starts) is on Efinix's
  controller, its slot B (which the application image starts) on our host: since 2026-12-26 crc32 527b13cb, all of it built
  by Yocto: OpenSBI with the fences against the CPU hang (13, `CPU_HANG.md`) and U-Boot. Slot A has the same OpenSBI since
  2026-12-26 (written from Linux into /dev/mtd1; its U-Boot of before). U-Boot's
  environment at 0x780000 with a redundant copy at 0x790000.
- **eMMC:** RAUC slots A and B (each a whole Linux with its kernel and FPGA image), data partition on /data.
  Since 2026-12-26 20:10 slot A, which the card runs, has Yocto's bundle bf12794 (the face panel's output view, branch
  lcd_upgrade), slot B 2ec0a2c, both with the FPGA image 06cb823c; on our host in HS400.
- **To mind:** an application image without our host (any build from before it) must not meet the boot code in
  slot B, whose U-Boot needs it: the boot code of before goes back first (`EMMC_HOST_PLAN.md`). A golden image
  without our host cannot start a Linux slot that is on it.
- The card cold-boots from flash into Linux on the eMMC, no JTAG; everything since has gone over the network.

## Proven on the card

| | Result |
|---|---|
| Efinity 2026.2 build | boots: the hard SoC's legacy SLB map (`HP32_MODEL = "0"`); the HP32 map hung the boot loader at its first DDR store |
| DDR | LPDDR4 at 3200 Mbps (from 1600 on 2026-12-05): `stress-ng --vm 4 --vm-bytes 85% --vm-method all --verify` 10 min, 0 failures; Linux sees 1020 MiB |
| Stream | port 5004 at the link's speed: 117 MB/s (7.35 MS/s, eight channels) for 60 s without a retransmission, every record checked (`daemon/tests/stream_check.py`), to a client run by Windows' Python; PLAN.md phase 8 |
| eMMC | HS200, tuning 3..7 (5 chosen); writes verified (Efinix eMMC controller v1.3, efinix_ess 97dbe2e) |
| eMMC, our host | (2026-12-20) HS400, 254 MB/s read (4 MiB requests; 152 MB/s with Efinix's controller), from U-Boot on; twelve warm restarts without an error; `EMMC_HOST_PLAN.md` |
| Ethernet | 1000 Mb/s, DHCP; WSL reaches the card's HTTP |
| Warm reset | `reboot` from Linux and U-Boot's `reset` come back every time (about 15 reboots) |
| Watchdog | S10watchdog feeds it; a hung daemon resets the card at 60 s and it boots again |
| Clock | NTP and the time saved on /data (no RTC) |
| Linux updates | RAUC bundles over psud's /update: A->B, B->A, fallback after three unconfirmed boots |
| FPGA updates | from a power-up: golden switches to the application image; an upload reconfigures and is confirmed; with no request for 180 s the golden image comes back and stays |
| Start time | (2026-12-10, faster_boot) the SoC's reset to psud serving: 9.1 s, from about 31 s (psud logs both times). From a reload of the golden image 10.6 s: U-Boot switches to the application image itself (1.5 s), Linux starts once. The card answers on the network about 17 s after the reset: the link is up 3.1 s after ifup and no lease is had in the 4 s after that |
| Linux + FPGA together | one bundle: psud installs the FPGA image the root filesystem carries and reconfigures |
| ADC (card ADS7056) | converts, SPI timing right; mux positions mapped to the card (fc3c351); every input at 0 V (the power board's isolated side off) |
| Gate supplies | (2026-12-06, baseboard, 91 V and 120 V input) all six on one at a time; the current modulators wake with their supplies (iac_in on supply 2, i_dab on 4, iac_out on 6), zeros within 0.1 A; each supply loads the DC link by about 1 V through the precharge resistor |
| DHB | (2026-12-06, 120 V input, no load) precharge bursts 50 to 500 ns: 500 ns for 500 ms charged the secondary from 40 to 97 V, peaks 1.5 A falling; a run needs the **secondary inverted** (not inverted: -50 A in the first period, tripped; inverted: a few amperes), the default since then; with the voltage controller (limits +-0.05) a 100 ms run closed a 14 V gap in 10 ms and held it at 0.0 to 0.2 V |
| Scope | triggered captures through the DMA into the DDR ring (512 MB, a linked list of 64 MB descriptors), up to 32,000,000 samples; up to 1,000,000 over /ws, longer ones sent from the ring through the stream's port, every record checked (`daemon/tests/capture_check.py`) |

## Open issues

1. (tested 2026-12-06) **Corrupted application image** (BRINGUP.md step 8, last case): the application
   partition's first 4 kB zeroed, a reload into it from the application image (5173227). The FPGA retried and
   loaded the golden image by itself with its error flag (register 801) set, the card back on its network 86 s
   after the reload; psud: "the FPGA application image failed to load: running the golden image", the image
   marked failed, GET /update `"fell_back": true`. The good image uploaded then was written but not loaded
   (psud: "power cycle"); a reload into it asked for by hand came back to the golden image within about 10 s,
   without retries: after a failed load the FPGA takes only the golden image until a power cycle, as psud
   assumes. After the power cycle the golden image switched to the restored image (83) and it was confirmed.
2. (resolved 2026-12-06) **ISOADA inputs read 0 V** without the baseboard. With it (its aux supply fed from the
   primary DC link): the face panel shows the title, link 1000 Mb/s and the address; with 91 V on the input, one
   second's means: vac_in 90.9 V, vfilt_in 87.5 V, vdc_in 85.0 V (the link is the input less two SiC diode drops
   and the precharge resistor's: about right, the user), vdc_out 1.6 V and vfilt_out 2.5 V with the secondary at
   0 V (the DHB off: the output side's offsets, within a few ADC steps of the amplifiers' zero). The currents
   read 126-127 A without noise: their modulators are unpowered until the gate supplies are on.
3. **No rail monitors**: R1301-R1305 are not fitted on this board (no footprints), mux X1/X2/X3/X5 float.
4. **What still needs JTAG or the console** (2026-12-05): JTAG a blank card and a card that does not start (a
   broken golden image, or a broken boot code in the first slot: the golden image is written over the network,
   PLAN.md, the boot code into a second slot that falls back to the first, next.md); the console the first
   installation of the eMMC and a start that does not reach Linux (what Linux said before a reset is kept and
   shown on the system page, PLAN.md). Day to day: SSH (`bringup/card.sh`), the pages,
   `bringup/find_card.sh`. And: **JTAG loads disable internal reconfiguration**: after `load.sh` or `flash.sh` the FPGA cannot reconfigure
   itself until a power cycle (Efinix: active mode only; CRESET_N is not on the JTAG header). psud now marks an
   image untried again when its switch does nothing.
5. **Update confirmation needs a request** to psud (decided to keep): an FPGA image without one within 180 s, or
   a Linux slot without one within its three boots, falls back.
6. **U-Boot's eMMC writes are not trusted** (gzwrite reported success while most of the image was missing, with
   the old eMMC controller); write the eMMC from a RAM-booted Linux (BRINGUP.md step 6). Not retested with v1.3.
7. **Freezes are the bench supply's current limit** (dead console, JTAG alive; on 2026-12-05 at random points of
   every boot until the limit was raised): four cores on memory are the card's peak draw. Reproduce with
   `stress-ng --vm 4 --vm-bytes 150M --verify -t 300`.
8. (closed 2026-12-05) Captures go up to 32,000,000 samples: the ring is 512 MB (the scope's DMA with a linked
   list) and a long capture is sent from it (PLAN.md).
9. **After a JTAG load of a golden image the Ethernet dies when psud asks for the application image**: psud, on a
   golden image with an untried application image in the flash, tells the FPGA to reload; after a JTAG load the
   FPGA cannot (issue 4) and from then on Linux receives nothing usable (no DHCP lease, pings unanswered; once
   also the transmit side stuck). Not a fault of the golden build: the same image booted without psud answers
   20 of 20 pings, and a card that configured itself from the flash reloads as it should. For work on a
   JTAG-loaded card load the application image (`load.sh .../application.bit`), which asks for no reload.
11. (found and fixed 2026-12-05) **A reload to the application image came back to the golden image**, or loaded it
   with a processor that never started (the console silent until the image's own 180 s fallback). Which image
   was asked for did not matter; which build asked did: the reloads asked for by the application image of build
   044183bc and by the golden image of b0289b1 failed (five of six), those asked for by other builds worked,
   with the same images in the flash. remote_update decoded cfg_ENA and cfg_CONFIG from its state's bits;
   cfg_CONFIG is asynchronous to the FPGA's reconfiguration block, and a glitch on it as the state changed
   reloaded the FPGA without the image select, as each build's routing fell. Both lines now come from
   flip-flops (fda392d). Since then: the fixed application image loaded at the first try, three reloads asked
   for by it in a row went to the application image, and the golden image is the fixed build's. A power cycle
   the same evening: the fixed golden image started, asked once, and the application image loaded. psud's guard
   against asking twice stays.
10. (not a fault) **DDR at 800 Mbps (DDR_FREQ 200) does not run**: 1600 Mbps is the slowest speed the hard DDR
   controller supports (the user, 2026-12-06); the card runs 3200.
12. (found and fixed 2026-12-06) **The card hung after a reboot on the application image**, until a power cycle:
   no start logged, no fallback. Cause: the measurement log's ring writer (since abb2bc2) kept writing its 4 MB
   ring at 0x3f400000 through the SoC's reset, into memory that U-Boot takes for itself at the next start (it
   relocates to the top of the memory); the scope's ring writer could do the same during a capture. Every hang
   followed a reboot on the application image (the bundles' installs reboot: 6c7d255, bd1186c, 3c79c70); a
   plain `reboot` reproduced it, and the same reboot with the log stopped came back in 46 s. Not the cause:
   the bench supply (the card's 5 V input never below 4.925 V on 38 recorded reloads, the ADP3450 skill), the
   reloads themselves (about 60 without a hang, 22 of them right after writing a new image), the flash's deep
   power-down (spi_low_power_mode, switched off in 3c79c70 anyway; harmless). Fix (5173227): ring_writer drops
   its ring as refused at a reset, the top level resets the ring writers with any reset of the SoC; six reboots
   with the log running all came back in 40 to 42 s. Lesson: a fabric master writing the SoC's memory must stop
   when the SoC resets.
14. (noted 2026-12-06) **The card's ADCs are ADS7046, 12 bit, not ADS7056** (the user): pin compatible, and the
   same serial frame and offset calibration (the two datasheets, SBAS785 and the ADS7056's, word for word but
   for the bit count), so ads7056.vhd reads them unchanged: the 14 bit result is the 12 bit code times 4 (the
   card's raw readings are all multiples of 4), the scaling unchanged. The step is 4 counts: about 0.24 V on the
   DC links and the AC voltages (16.9 and 16.8 counts a volt) instead of 0.06 V. Enough for the trips and the
   precharge (averaged); the voltage loops see a coarser measurement: watch their noise at the bench.
13. **The card off the network for about two minutes** (2026-12-06, build 20737c1, right after a stream check): no
   restart, no link-down in the kernel's log, 47 TCP retransmissions; it came back by itself.
   Again 2026-12-06 ~20:47 on 01581c4: about 10 minutes unreachable ("no route to host", so no ARP answer),
   no restart (uptime went on), psud's log quiet; it came back by itself. A script's commands in flight
   then partly applied (the gate supplies 4..6 switched off, 1..3 left on; the unpowered current
   modulators' readings tripped the overcurrent latch, harmless with the bridges idle).
   Again 2026-12-07 07:45 on c79dfb6, about 4 minutes, no restart: the panel showed psud's screen with the
   voltages changing and STOP answering, pings unanswered; the link stayed up (no Link Down, 1 Gb/s), no
   "receive DMA had stopped" (patch 0006's watchdog) and no transmit timeout in the kernel's log. The MAC's
   in-errors counter (TSEMAC_IF_IN_ERRORS, the driver's rx_errors) at 397 and rx_dropped at 443 after 13
   minutes, still rising at idle (~11 a minute), the categories all zero. Both drops of 12-06 and 12-07 came
   right as a script opened a /ws connection, which psud sends the last scope capture (16 MB at 1 M samples):
   a heavy transmit burst. To look at: the receive path under transmit load, what the MAC counts as in-errors.
   Again 2026-12-10 on Linux 7.3.8 (42c81a9), 3 min 40 s: the first connection to the stream after a start
   (1.56 MS/s) got less than one message, then no ping and no ARP; psud's stream ended "overrun" after 24 s with
   21.7 s in socket writes. This time it ended with "the receive DMA had stopped: ring armed again", so the
   receive side had stood for the whole time with the DMA still busy (the watchdog looks at busy only) and came
   back when the ring was full. The next two streams (one at 7.35 MS/s for 20 s) ran clean.
   Again 2026-12-15 on e2972cd's FPGA with 43d80f9's Linux (7.3.8), and this time it did not come back: 12
   periods into a 75 V, 50 Hz sine from idle (sine_50hz.py: one /ws connection open for 10 s, the third start
   of the day, two runs before it clean) the status stopped arriving; no ping, no ARP for over 15 minutes. The
   panel went on (the readings changing), the Ethernet LED blinking, "link up"; the cable out and in changed
   nothing; a power cycle brought it back. The kernel's messages of it are lost with the power cycle.
   The power stage through it: the script's stop and power off never arrived. By psud's design the output's
   and the boost's watchdogs (1 s in the FPGA) are no longer kicked 3 s after the last message, so both should
   have stopped about 4 s in, and the sequencer ends the run when the boost stops by itself (its reason 7), the
   DHB with it; psud's log did not say any of it (it has the start, then only "stopped by the face panel's
   STOP button"), so whether that is what happened is not known. Since then psud stops the supply itself 3 s
   after the last message, a second before the watchdog would, and logs that, a script's stop and why a run
   ended by the sequencer's own reason (scope.rs, supply_watch). On the card in a6275b0 and checked 2026-12-15
   (bringup/bench/supply_watch.py): idle, the script's connection closed without a stop, stopped 3.1 s later
   with the log's line. A page open in a browser counts as someone there (its heartbeat each second): with
   one open the supply stayed up. **Since 2026-12-26 a script holds the card for its run** (scope.rs, "hold"; the bench
   scripts through psud_ws.py): pages stay open and show it, only the script counts as there, and of the pages' commands
   only the stops are done; the hold ends 4.5 s after the script. On the card since then (2ec0a2c), tried with the supply
   off: a page open sees the captures, its settings and the stream are refused, the card free again 5 s after the script was killed.
   With the supply up, a 20 V sine and a page open the supply stopped 3.2 s after the script was killed.
   Again 2026-12-23 on db92578, 27 s into a sweep of held duties (link_sync_held.py, a capture of 1 MB each 1.3 s; a
   psud page was open in a browser when looked at after it): no ping, no ARP. **The cable out and in brought it back
   this time**, after about 5 minutes and without a restart, so the kernel's messages are kept: none of the network
   before the replug. The card had gone on receiving: its connections stood in SYN_RECV, its answers sent and never
   seen by the PC, so the transmit side is what stood, though the driver's count of sent packets went on. The
   receive side counts errors all the time (1295 of 12881 packets, 5 more in 10 s of quiet afterwards), not
   explained. psud stopped the supply after 3 s by itself, as its log says; the gate supplies stay on then.
   The same sweep to its end the same day on 3a9597a, no page open: the network stayed up.
   **The receive errors are not part of it** (2026-12-23): they are the spanning tree messages (BPDUs) something on
   the network sends every 2 s. Listened to on the card for 21 s: 11 of them, rx_errors 11 more, one with each; the
   MAC's CRC errors 0 since the start. They carry 38 bytes padded to the shortest frame, and the MAC most likely
   counts the length field that is not the frame's; they reach Linux whole. rx_dropped is the same frames, which
   nothing on the card takes (it stood still while they were listened to). 30 a minute, as on 2026-12-07.
   Left of the dropout: the transmit side, under a heavy burst from the card.
   Tried for the same day, the supply off (bringup/bench/net_burst.py, with net_watch.sh on the card): two clients
   connecting anew again and again, a capture of 16 MB each time, 6.5 GB over 195 connections in 4 minutes: it did
   not come, and no pause frame either. The same with hVHDL_gigabit_ethernet's MAC in the place of Efinix's
   (fpga/source/ethernet/eth_mac_soc.vhd, build 8f06908): 6.6 GB over 200 connections, no dropout, no CRC error,
   receive error or cut frame, and the spanning tree messages no longer counted as errors. Since the fault did not
   come with Efinix's MAC either, this does not show it cured. With both MACs the receive DMA stopped now and then
   under this load and patch 0006's watchdog armed it again (8 times with Efinix's, 6 with ours).
   **A cause found the same day, in the Linux driver:** the receive poll stepped one descriptor on when it found
   the one at its place empty. A poll starts so after one that took exactly its budget of 64 packets and emptied the
   ring; from then on it is ahead of the DMA and sees nothing until the ring's 512 descriptors have gone round:
   minutes on a quiet network, no message, the link up; under load a short stall and "the receive DMA had
   stopped". On the card (8f06908 with 3a9597a's Linux, the supply off) 64 small UDP packets did it at the first
   try: no ping answered, and only more packets, 23 s of them, brought it back, nothing in the kernel's log
   (bringup/bench/net_deaf.py). Patch 0022 corrects it, and a packet that waited for the next one when it came just
   as a poll ended; on the card since bundle 0a77aee
   (2026-12-23): 630 such bursts, the card answering after each; the transfer run again, 6.6 GB over 194
   connections: 1 TCP retransmission where the old driver had 514, and the DMA found stopped once, not 6 times
   (that one not explained: perhaps the ring really full). It fits the
   dropouts above but does not prove each of them: 2026-12-15 (15 minutes, a power cycle) and 2026-12-23 (SYN_RECV,
   the answers not seen by the PC) may have had something else in them.
   **The transmit side stood under load** (2026-12-23, FPGA 3ec10b9 with 0a77aee's Linux, the same transfer, after
   0.5 GB and 25 s; states_lost.card): the card ran and received, the transmit DMA was idle, an interrupt came for
   each packet given to it, but the MAC sent none and the driver took none for sent; the cable out and in did not
   help, a power cycle did. That is what the driver does after a fragment of one byte that is not its packet's last:
   the descriptor's control is then 0, which means free to it. The driver's code against a model of the DMA stands
   so at the first such fragment, and not with patch 0023. That there was such a fragment on the card is not seen,
   only concluded. It fits the dropout under a heavy burst from the card.
   On the card with patch 0023 (bundle ea66560, the same FPGA image): 2000 packets of 16 such fragments each came
   whole (bringup/bench/net_onebyte.py, onebyte.txt; not run with the old driver), and the transfer went through,
   6.6 GB over 197 connections, 2 TCP retransmissions; the receive DMA found stopped 4 times, armed again each time.
   **The transmit side can stand too, after the interface is taken down and up** (2026-12-23, 8f06908 with
   3a9597a's Linux, net_watch.sh's last step while the card was deaf): the card received again, but the transmit
   DMA stayed busy, the MAC sent no frame, the cable out and in did not help and only a power cycle did
   (bringup/measurements/2026-12-23_net_burst/hvhdl_silent.card). Done again on purpose the same day (0a77aee,
   bringup/bench/net_down_up.sh, down_up.card): it comes at once, at both downs and ups of the run, and a restart
   of the card is enough to end it. The DMA has taken two packets and waits with the third; the MAC, its transmit
   enabled, has sent none. Another reset of the transmit stream (0x20c) lets one frame out, then it stands again.
   Cause not found: neither gDMA's Verilog behind the driver's sequence, nor that with the transmit path and the
   MAC's transmitter as Efinity synthesises them, stands in simulation. The path's and the MAC's states are
   readable since 3ec10b9 (0x220..0x230, eth_tx_path.vhd). With that image the same test did not stand in 5 rounds
   (down_up_states.card), so it does not come every time. What differed: the FPGA's build, and that this run began
   28 s after the start with 121 packets sent, the one that stood 973 s after it with 480088. Which of them
   matters is not known. Again on the same FPGA image with ea66560's Linux, after the
   whole transfer (528283 packets sent, 346 s after the start): not in 5 rounds either (down_up_after_load.card).
   So the traffic before it is not enough to bring it; the FPGA's build is the first suspect (8f06908 stood), the
   Linux differs too, and chance is not ruled out. Then 8f06908's image with
   ea66560's Linux: it stood at the first down and up, 30 s after the start with some 140 packets sent
   (down_up_8f06908_again.card), and this time another reset of the transmit stream (0x20c) brought it back. So it
   goes with the FPGA's build: 8f06908 stood in both runs, 3ec10b9 in none of 10 rounds. Suspected, not proven: the
   transmit stream's reset (dma_tx_rst) comes from io_peripheralClk and goes unsynchronised to the registers of
   eth_tx_path and of gDMA's stream side in io_tseClk; the timing constraints leave out the paths between the two
   clocks, so the registers may leave the reset at different clocks, otherwise in each build. Since 299b7b4 that reset
   is synchronised to io_tseClk, one for the path, gDMA's stream side and the MAC's transmitter. On the card, built
   with three placer seeds: 20 downs and ups with each, none stood (down_up_299b7b4_seed1..3.card). Since 3ec10b9
   did not stand without it either, this is good evidence, not proof: the code before it was not built with other
   seeds to see how often it stands. On the card since bundle f1ba726 (patch 0023 and seed 1's image): 6.7 GB over
   203 connections, 2 TCP retransmissions, the receive DMA not once found stopped, and after it 20 downs and ups,
   none stood (f1ba726_two_*.txt, down_up_f1ba726.card). Known: the driver's reset of the DMA's transmit stream resets one side only of
   gDMA's crossing FIFO, so old words go out again as junk; in simulation that jammed nothing. With an FPGA image
   before 299b7b4 do not take eth0 down and up on the card.
   **The receive DMA's stops** (2026-12-23, bringup/bench/net_rxring.c on the card, reading only): one was caught, with
   all 512 descriptors completed: the ring was full, the driver behind. It ran again after 45 ms, by the watchdog.
   Under the same load (two clients) the ring holds under 64 packets in 97 % of the looks, but now and then over 448
   (ring_baseline.card, ring_one.card). CPU 0 has both of the Ethernet's interrupts and all the packets' processing.
   Meant to be tried: other CPUs for it (transmit's interrupt, RPS, threaded NAPI); not measured yet, see next.
   **A CPU hangs** (2026-12-23, four times, not explained then; the cause and the way around it, found 2026-12-26, in
   `CPU_HANG.md`): one CPU stands and does not answer the others' IPIs; RCU
   reports it after 21 s and the watchdog restarts the card. The first at about 15:21, CPU 0, 222 s after a start, the
   card idle with nothing changed (299b7b4 seed 3's image, ea66560's Linux; stall_start443.card); the second at 16:07:58,
   CPU 2, 2498 s after a start, as a transfer ended, with the transmit interrupt on CPU 1 for a minute (299b7b4 seed 1's
   image, f1ba726's Linux; txirq_restart.card). None in the kept logs of the six starts before the first (437 to 442).
   Then under load (two clients 60 s, pause 20 s, five downs and ups, over again; f1ba726's Linux): 299b7b4's image 6
   cycles without a hang with the default interrupts (load_0299b7b4.txt); with the transmit interrupt on CPU 1 it hung
   in cycle 3 (load_0299b7b4_txirq.*, CPUs 0 and 1), and 3ec10b9's image, the same setting, in cycle 4
   (load_03ec10b9_txirq.*, CPU 0): 299b7b4's reset is not what it needs. The other CPUs went on: the display's values
   changed. By RCU's lines (idle='s last number: 0x40000000 and 2 for each interrupt) the CPU stood in an interrupt in
   three of the four, in none in load_0299b7b4_txirq: not one place in the kernel. The driver's lock is taken in softirqs
   only: no deadlock seen in it. Suspected, not shown: an access or a cache operation that never ends, or the firmware.
   The receive DMA's stops: 2 in the 6 cycles, 2 in the 3 whole ones of 3ec10b9 with the interrupt moved: no cure.
   ethtool -d on this MAC has no bus error to run into (issue 31).
   **More often on Yocto, by psud's busy loop** (2026-12-23): Rust 1.94.1's libc calls futex by 98 on riscv32 with glibc,
   which this Linux does not have (422 is right): psud's waiting threads spun, all four CPUs at 100 % on an idle card.
   Of 6 starts timed with that psud 5 hung, 28 to 390 s after the start (one of them under the load test); the sixth had
   none in 946 s. Corrected (f14c82d), the CPUs 98 % idle: an hour, then 5 starts of 440 s each (the old psud for their
   first 25 s) and 24 rounds of 60 s of the transfer (42 GB, 16 of them with the transmit interrupt on CPU 1, no downs
   and ups) without a hang. **The cause is still not found**: Buildroot's psud has the right call, and hung too.
   Where the CPUs stood in two of Yocto's hangs, by a module that reads OpenSBI's memory from Linux: CPU 1 stopped first
   both times with no trap of the firmware's open, so not in OpenSBI (nor halted there by a trap it could not handle);
   the others then waited for its answer to a TLB flush (tlb_sync). Left: Linux, or the CPU itself (a bus access that
   does not end). To bring a hang on: the old psud, from a fresh start.
   **The corrected psud hung too** (2026-12-24, psud of aebc8ee, 3ec10b9's image, the load with the downs and ups): 2
   cycles without a hang with the default interrupts (load_yocto_fixed.txt), then with the transmit interrupt on CPU 1 3
   cycles and a hang in the fourth, about 4088 s after the start (load_yocto_fixed_txirq.*, the same reading module). CPU 3
   stopped first: idle, no trap of the firmware's open, signals pending that it did not take. CPU 2 then stood in the
   firmware (tlb_sync) waiting for it, in a fork's TLB flush; CPUs 0 and 1 still ran in the last report, 5 s after.
   Before it, on Buildroot with the transmit interrupt on CPU 1 (2026-12-23, 3ec10b9's image; load_*.txt):

   | Kernel | Started from | Whole cycles | Hung |
   |---|---|---|---|
   | installed (load_ctl_emmc) | eMMC | 3 | in the fourth |
   | installed (load_ctl_net) | network | 6 | no |
   | with a step log (load_diag_txirq) | network | 6 | no |
   | with a readout by the firmware's events (load_sse_txirq, load_sse_emmc) | network, eMMC | 11, 6 | no |
   | installed, a reading module (load_mod_emmc, then _long) | eMMC | 6, then 2 | in the third of _long |
   | installed, that module changed (load_mod2_emmc) | eMMC | 16 | no |

   So a clean run of 6 cycles or so says little. Two of these hangs and Yocto's under load with the old psud were caught
   by that module, which asks each CPU through the firmware (SSE events, taken also with the kernel's interrupts off): the
   stopped CPU does not answer those either. Not so, by load_yocto_base.card: that the CPU that goes on is the one at
   fault, deaf to the others; the others still answered each other after the first had stopped.
   **Where the CPU stands** (2026-12-24; the load as before, the transmit interrupt on CPU 1, 3ec10b9's image, Yocto's
   installed kernel or a copy of it with single instructions replaced, all else at its address; load_yocto_*_txirq.*):

   | Run | What was different | Whole cycles | Hung |
   |---|---|---|---|
   | nohlt | idle without wfi | 3 | in the fourth, CPU 2 first |
   | trace, trace2, trace0 | a kernel built with tracing: all events, few, none | 6, 6, 6 | no |
   | ms | a module that samples each CPU every ms | 0 | in the first, CPU 0 first |
   | noflush | the same; the Ethernet driver's 16 cache flushes (0x500F) made nop | 0 | in the first, CPU 0 |
   | nopsud | the same; psud stopped, the scope and the log not writing, a stand-in serving the load | 0 | in the first, CPU 1 |
   | ms2 | the module also reads each CPU's hrtimer_bases | 0 | in the first, CPU 0, CPU 2 some 4 s later |
   | nofence | ms2; the two `fence w,w` of __hrtimer_run_queues made nop | 1 | in the second, CPU 2 |
   | onecpu | ms2; one CPU only (`maxcpus=1`), default interrupts; 1664 MB in all | 5 | no |
   | onecpu_light | as onecpu, a lighter load (128 MB a cycle), the CPU 53 % idle | 16 | no |
   | fourcpu_slow | as onecpu with four CPUs, the transfers slowed to its pace | 0 | in the first, CPU 1, 46 s in |
   | 600mhz_idle | ms2 with the CPUs at 600 MHz (1000d53's image), before any load | - | 1.6 s after the module, CPU 0, then CPU 3 |
   | 600mhz | the same, the full load | 0 | in the first, CPU 2, 86 s in |
   | twocpu | ms2 with two CPUs (`maxcpus=2`), the full load | 5 | half a minute after the load's end, CPU 1, 642 s after the module |
   | spread | ms2, the CPUs' timers 250 us apart, Linux' ticks apart too (`skew_tick=1`) | 0 | in the first, CPU 1, 94 s in, CPU 2 0.1 s later |

   So not needed for it: wfi, the driver's cache flushes (360 MB were right without them), psud, the FPGA's writing of
   the scope's ring and the log, a heavy load, the transmit interrupt on CPU 1 (fourcpu_slow: neither). With the module
   (1000 timer interrupts a second more on each CPU) 6 of 6 runs with four CPUs hung, 46 to 200 s after the load's
   start: a quick way to bring it on. It makes the place in the timer interrupt likelier to be the one caught.
   The CPU that stops first was idle in all six and had just entered its timer interrupt. In ms2 it had written the first
   half of raw_write_seqcount_barrier (seq + 1), not the second: between them stand `fence w,w` and a few instructions
   without a loop. CPU 2 stood later in its tick with such a half-done count too, and
   CPU 1 in fourcpu_slow just as CPU 0. With the two fences away (nofence) the
   CPU came further, all its stores up to the timer taken out of the queue arrived, and it stood at the release of the
   lock: the next fence that waits for writes (`fence rw,w`), then a store. Other CPUs then stood waiting
   for the first (in the firmware's tlb_sync, or for a lock); CPU 2 in ms2 not, it stood by itself.
   Read from the memory, so what a stopped core still held is not seen; not proven, but it fits all of them: **the first
   store after a fence that waits for the earlier writes never goes**, though these writes have arrived.
   The hard SoC's cores are VexRiscv (Efinix's data sheet DS-SAPPHIREHPB 3.1). Its public source does just this
   (SpinalHDL/VexRiscv, ip/DataCache.scala, `sync`): it counts the writes not yet confirmed; a confirmation comes when the
   other cores' caches have acknowledged the line's invalidation (SpinalHDL, BmbInvalidateMonitor); after `fence w,w` a
   store is held back, tried again and again, until the count is 0. One confirmation lost or miscounted, and every store
   after the next such fence stands for good, the first ones of the firmware's trap entry too: so the core takes no
   signal of the firmware either. Which version Efinix hardened, and whether it is this fault, is not known. Nothing on
   it found in Efinix's data sheets and user guide, in the titles of the core's fixes since 2020 or of its issues (part of the
   lists only: GitHub's search limit). The clocks are within the data sheet's (800 and 200 MHz of 1000 and 250 for a C4).
   Taking single fences away is no cure. Why the kernels built with tracing, a step log or the firmware's readout (41
   cycles in all, without the 1 ms module) have not hung is not known.
   One CPU went 640 s and then 1830 s (2026-12-25) without a hang. If each CPU could hang by itself as often as with
   four, some 6 were to be expected, and none comes about 1 time in 500: it very likely needs more than one CPU at work.
   Not settled by it: onecpu_light's load was lighter than any with four CPUs, and one CPU draws less current.
   **A lower clock is no cure** (2026-12-25): with the CPUs at 600 MHz instead of 800 (SYS_FREQ=600 ./build.sh peri; the
   memory and AXI clocks as before; checked on the card, 576 against 770 million additions a second) two of two hung, the
   first CPU at the same fence. So a CPU clock too fast for the chip or its supply is unlikely, a fault of the logic
   likelier. Not ruled out: the CPUs' memory clock (200 MHz, 250 allowed) and the DDR, which were not changed.
   The card has 3ec10b9's image (800 MHz) again.
   **Two CPUs are enough** (2026-12-25, twocpu): CPU 1 at the same fence, the card nearly idle again after 5 whole
   cycles. During the load the two CPUs were hardly ever idle (2 % in one 8 s sample). It took longer than any run with
   four CPUs (1.6 to 200 s after the load's start or the module's), but it is one run. `maxcpus=2` is no way around it.
   Its log load_yocto_twocpu.txt ends with "no restart": the hang came after it, load_yocto_twocpu.card has it.
   **CPUs woken together by their timers are not needed** (2026-12-25, spread): in all the runs before, the module's
   timers of all CPUs ran within some 50 us of each other, and so do Linux' ticks. Set apart, it hung as before: CPU 1 at
   the same fence, in its own timer interrupt; the others' timers were 250 us and more away. `skew_tick=1` is no cure.
   **The supplies, by the schematic** (2026-12-25, efinix_soc_board e69d9a7; not measured): nothing found that explains it.
   Little margin: 1V8 for VCCAUX, 1.741 to 1.861 V at the parts' tolerances against 1.75 to 1.85, and 1V1, 1.062 V
   against 1.06. Only VCORE is watched, from 0.84 V down (0.92 needed), so a dip would go unseen. To measure through a
   hang: C554 (1V8), C543 and C813 (1V1), C5017 (VCORE), C532 (0V85), C201 (5V0), all on the bottom.
   **A pattern that stops the CPUs at once** (2026-12-25, bringup/cpu_hang_patterns/tz_pat.c, the logs in
   bringup/measurements/2026-12-25_cpu_hang_patterns): one pattern over and over on CPUs 1 to 3, the interrupts off for
   a ms at a time, CPU 0 watching. 32 stores, `fence w,w`, a store: 60 s without a stop, 8.4 million rounds a CPU; the
   same to lines shared by all, and under a lock, too. With the timer set through the firmware (an ecall, in it a store
   to the timer's register) between the 32 stores and the fence, all three CPUs stopped within 0.1 s, after 667, 1070 and
   5748 rounds: the 32 stores had arrived, the one after the fence not.

   The variants, 20 s each on CPUs 1 to 3 (`mark`: a store between the ecall and the fence):

   | Between the 32 stores and the fence | Stopped |
   |---|---|
   | the timer set through the firmware (pat 4); also with `fence rw,rw` and `fence rw,w` | at once, 65 to 27376 rounds |
   | the same on CPU 1 alone, the others at Linux' own work | at once, 385 rounds |
   | the same without the 32 stores | at once, 90 to 5178 rounds |
   | the same without a fence of the module's | the card stood before a report, so where is not known |
   | an ecall that writes no device (pat 5) | no, 2.7 million rounds a CPU |
   | an ecall that sends the CPU an interrupt of its own, one store to the CLINT (pat 7) | no, 1.8 million |
   | 3 stores to a PLIC register from the module, no ecall (pat 6), and with `mark` | no, 3.0 and 2.6 million |

   With `mark` the store after the ecall had arrived in every CPU that stood, the one after the fence not: **the CPU is
   back from the firmware and stands at the fence.** Linux sets the timer this way in nearly
   every timer interrupt. One CPU doing it is enough; that Linux with one CPU went 41 minutes without a hang is not
   explained by this.
   **Not the stores to the timer's register** (2026-12-26, pat 8, direct.txt): the module can write it itself (the CLINT is
   open to Linux; such a store brings the timer's interrupt, reach.txt; the register reads as 0). OpenSBI's three stores
   (mtimer_time_wr32: the low word, the high, the low again) right after each other, spaced, with a fence or a read
   between them, the low word alone, high and low: none stopped in 20 s, 2.4 to 2.8 million rounds a CPU each.
   **It happens inside the firmware's call, and waiting does not undo it** (2026-12-26, parts.txt, parts2.txt): with an
   empty loop of 4000 turns between the call and the next store and fence the CPUs stood all the same, after 31 to 2178
   rounds, and one CPU alone after 53; with the loop before the call after 3526 and 13244. The old clear_ipi call, which
   clears another interrupt in mip, alone and after the direct stores: no stop, 2.4 million rounds a CPU.
   **Plain loads and stores are enough, without the firmware** (2026-12-26, pat 11, fw2.txt): the loads and stores of the
   firmware's call done from the module (the trap's registers and the functions' frames stored to a buffer in the cached
   memory, the three stores to the CLINT, the loads back) stop all three CPUs after 2 to 137 rounds, sooner than anything
   else. No ecall, no csr, no M mode. The stores to the CLINT without the frames around them do not (pat 8).
   **The running firmware changed in the memory** (pat 12, fw.txt, fw2.txt; for the module's own calls only, no flash
   written; 10 s each, 1.2 to 1.4 million rounds a CPU where nothing stopped):

   | In place of sbi_timer_event_start | |
   |---|---|
   | nothing; the three stores; csrc mip; csrs mie; both csr | no stop |
   | stores and csrc mip; stores and csrs mie; both csr, then the stores; the stores, a fence, both csr | no stop |
   | the stores, then both csr | CPUs 1 to 3 went on, but CPU 0, without the pattern, stood after some seconds: not explained, maybe the ordinary hang |
   | the function itself | **stopped after 81 to 5224 rounds** |
   | the function with `fence iorw,iorw` before it, after it, or both | **no stop** |

   **The fence holds in Linux too** (2026-12-26, tz_pat pat=13 how=1: `fence iorw,iorw` before and after
   sbi_timer_event_start for every call, in the running firmware's memory; measurements/2026-12-23_net_burst/
   load_yocto_fw_fence1.txt, load_yocto_fw_nofence1.txt and .card): the usual full load on four CPUs at 800 MHz with the
   1 ms module, which hung 6 of 6 times after 46 to 200 s, went 11 minutes, 6 cycles, 9.1 GB, 30 downs and ups, no stall.
   Then the fence taken out, without a restart, and the same load again: CPU 1 stood after some 80 s, just woken from idle.
   One run each way so far. Not known: how it holds over hours, why a fence before the call is enough (pat 12) when a
   pause after it does nothing, and whether other calls of the firmware need one.
   **A fence in Linux before the ecall is no cure** (2026-12-26, tz_pat's pre=1, pre.txt): the three CPUs with the pattern
   stood at once, and without the 32 stores the card stood too, before a report. After the ecall is too late as well (pat
   4 stands at its fence). So the fence has to be in the firmware, after the trap has stored its registers. The copy
   of the loads and stores (pat 11), which stops after 2 to 137 rounds, goes 2.6 million rounds with a fence before it.
   **30 minutes with the firmware's fence** (pat=13 how=1 again, in the memory only; load_yocto_fw_fence30.txt): 16 cycles,
   23.7 GB, 80 downs and ups, no receive stop, no stall. With the first run 41 minutes under load; without the fence the same
   load hung 7 of 7 times, after 46 to 200 s.
   **The fences for good** (2026-12-26): OpenSBI with `fence iorw,iorw` before and after set_timer
   (linux/meta-tz100/recipes-bsp/opensbi/files/0004), with the U-Boot the card had, installed over the network into the boot code's
   slot B (crc32 4b5ff5df) and confirmed. The timer call's pattern, which stopped three CPUs in 0.1 s, goes 20 s twice, 2.4
   million rounds a CPU (cured.txt). The full load for 30 minutes on it, without tz_pat: 16 cycles,
   24.1 GB, 80 downs and ups, no receive stop, no stall (load_yocto_bootcode_fence.txt).
   **The fewest stores that do it** (2026-12-26, hang.S, tz_pat pat=14; asm.txt, count.txt): 64 ordinary stores in a row,
   then one to the device, stop a CPU after 1 to 64 rounds; 60 seldom, 48 never; no loads needed; without the device's store or
   with it first never. It fits the 64 places in which the public VexRiscv source keeps the kind of its open writes
   (CPU_HANG.md). So other code can do it too.
   **The fence right before the device's store** (2026-12-26, 4b6aa43): the shortest code with `fence w,o` there goes 2.7 million
   rounds a CPU; a register of the interrupt controller stops a CPU like the timer's does (device.txt). In OpenSBI it is now
   at the timer's and the IPI clear's stores, with a full fence before the return from a trap; in psud in the function that
   writes the FPGA's registers; Linux' writel has it. The boot code in slot B (crc32 77aeffae, the U-Boot as before) and the
   Yocto bundle 4b6aa43 in Linux slot A, both over the network. The full load on them: 30 and 21 minutes, 27 cycles, 38.8 GB,
   135 downs and ups, no stall; 4 receive stops, which the driver's watchdog cured; for 31 minutes the scope started and stopped beside it,
   3368 times (load_fence2_30.txt, load_fence2_scope20.txt).
   Left: longer use; the report to Efinix (the boot code's slot A has the fences since 2026-12-26). 1 GHz and Yocto's boot code tried the
   same day: `POWER_STAGE_TESTS.md`, session A.
   The logs yocto_second_restart.card (a hang on an idle card, the old psud) and yocto_third_restart.card (a restart with
   no report in it, not explained) are from the same evening (2026-12-23).
   **psud's memory after psud** (found 2026-12-23, corrected 2026-12-24): the FPGA wrote the scope's ring and the
   measurement log (516 MB) on when psud ended, by `S01psud stop` or `restart` and at each shutdown, into memory Linux
   had taken back. psud now stops both as it ends (a signal, or its servers' end) and looks that they stand, the stop
   given again while the scope's state is not idle (it drops one that comes as its state changes); at its start it stops
   what a killed psud left. `S01psud stop` waits until psud has ended. On the card (from RAM, 3ec10b9's image): 5 stops,
   after each the scope idle, the log refused and both counts still for a second; the restart too. Not covered: psud
   killed (kill -KILL) or crashed, until it starts again. No sign that it had to do with the hangs.
   **psud got no memory for its ring** (seen three times, 2026-12-24 and 25): at the start after that hang's forced restart the kernel
   refused the 512 MB ("cma: alloc failed, req-size: 131072 pages, ret: -16") with some 516 of the area's 528 MB free,
   and psud ended. Two starts by hand failed the same way, the second after the file cache was dropped; an ordinary
   restart of the card cured it (yocto_psud_no_cma.card). The second and the third time it came after an ordinary restart,
   and another one cured it. After the file cache was dropped 14 pages of the filesystem's buffers were left in the area, three of
   them (0x3ed1e, 0x3ee5e, 0x3ee5f) in every place the ring can take: suspects, not proven. The ring leaves the area only
   16 MB of room, so one such page can be enough. **A fourth time 2026-12-26** (start 549, right after an FPGA reload), and worse: with an image not confirmed yet a psud that
   ends lets the fallback timer run out, so a good image was marked failed and the golden one came back (its boot code
   slot A was without the CPU hang's fences then). Uploaded again the image ran.
   **psud lives with it now** (2026-12-26, 31d834f, on the card in slot A): it asks three times, then for a ring of 256, 128 or
   64 MB, and without any it runs without the scope and says so in its log ("NO SCOPE"); S01psud starts it again 2 s after
   it ended by itself (longer if it goes on ending, 30 s at most). Forced on the card
   (bringup/measurements/2026-12-26_psud_memory): killed, it was back in 2 s; with one MB held in the middle of the area it took
   256 MB, a capture of 12,000,000 samples, a stream of 701 MB and four late triggers right in every record; with the
   area full the page, /update and the supply's state were there, the scope, the stream and the measurement log not. The case
   itself came by itself on 2026-12-26 (start 557, the new image 6cb823c not confirmed yet): 512 MB refused three times, 256 MB
   taken, the image confirmed. The cause stays: what holds a page in the area is not known.

15. **The DHB's secondary leg must be inverted** (2026-12-06): this transformer's winding is the other way round
   from dhb_test's old default. Not inverted, a run's first period at phase 0 drew -50 A (the current reading's
   3.2 us average; the trip latched at -17.8 A); inverted, runs of 2 to 15,000 periods stayed at a few amperes.
   Inverted is now the default in dhb_test (register 7 reads 1 after a reload) and in psud's dhb_test message;
   the supply start and the pages already asked for it. Fixed in 096f7aa, installed on the card 2026-12-06
   (register 787 reads 1 after the reload).
16. **The precharge's stop compares against the sagging primary** (2026-12-06): the primary DC link is fed through
   the precharge resistor and sags 5 to 15 V while the DHB draws, so "charged" (within the margin of the primary,
   both averaged) comes with the secondary well under the primary at rest: 97 V against 110 V after a 500 ms
   burst. With the 5 V default margin a 500 ms burst at 500 ns did not reach it (it ended on its burst length,
   not charged); 15 V (252 counts) did. To settle in task 5 step 3 (the margin in volts).
17. **A page file override on the card** (2026-12-06, resolved): `/var/lib/psud/scope.js` (psud serves
   /var/lib/psud before its built-in pages) carried 0a57640's fix until 096f7aa's bundle; deleted after its
   install. The way to try a page change without a bundle; delete the override afterwards.
18. **A /ws client must read what psud sends** (2026-12-06): psud sends a new client the last capture before it
   reads the client's messages; a script that sends a config and hangs up without reading a capture of megabytes
   (1,000,000 samples: 16 MB) is never heard. The pages read everything; scripts must too.
19. **The aux supply needs more than 91 V on the input** (2026-12-06): at 91 V a 200 ns burst left the card's
   userspace stuck (pings answered, psud and SSH not) until a power cycle; at 120 V nothing of the kind in about
   40 bursts and runs. The aux supply is fed from the DC link, which sags under the DHB through the precharge
   resistor.
20. **Q7 is on a flywire** (2026-12-06): the baseboard's fix from the Ti60 card, its wires moved to this card's
   connectors the same way: the output bridge's leg 2 high side (Q7) comes from the face panel header's T_DO pin
   (the card's t_do net, J5 pin 2, GPIOL_26; the user checked the pin). Builds up to 096f7aa's drove Q7 on J3
   pin 37 (not the gate driver's on this baseboard) and read the flywire's pin as the touch data: Q7 floated, and
   the first output bridge test (100 ms, 0 V then 10 V open loop) switched leg 2's low side alone. e0718c4 and
   the commit after d54ab80: Q7 out on GPIOL_26, J3 pin 37 held low, the touch data read on J5 pin 1 (t_irq,
   GPIOR_129) as on the Ti60 (d54ab80 had the two swapped, wrongly). The touch first read J5 pin 1 as the
   panel's pen interrupt: one of the moved wires was unconnected; with it connected (the user, 2026-12-06,
   80d4db7) the touch reads (Z1 about 750 touched, X and Y following) and Q7 has pin 2 to itself.
21. **The output's readings jump at a duty of 0.5** (2026-12-07): the sync voltage and the mid current are each
   taken a set time after one of leg 1's edges: its rising edge for a duty from 0.5, its falling edge under 0.5.
   Open loop steps -15 .. +15 V (6ceaf6b, the mid delay 216 clocks) read v = u + 2.9 V from 0.5 and u - 5.4 V
   under it (an 8.3 V jump), the mid current +0.04 A and -0.15 A; the real output follows u (a 0 -> -1 V step
   moved the reading 8.8 V in 0.1 ms with the current under 0.33 A: no L-C ring). At 25 MS/s the current stream
   has +-3 A spikes of opposite sign after the two edges, still decaying 5 us on, and the ripple's slope flips:
   each reading's error flips with the edge. In the closed loop (+-10 V square wave) the observer took the jumps
   as a disturbance (du +-7 V) and the true output settled at ~+3 V and ~-0.3 V. output_voltage_control_tb's
   the_bench (the plant fitted to the open loop step and these reading errors) reproduces the bench's closed
   loop; readings after both edges, averaged (the errors a constant), give peaks of 10 V and halves ending
   within the remaining 1.25 V offset. The observer's bandwidths alone don't fix it (300 Hz: ends 3.7 .. 7.3 V).
   Fixed in beaecb9 (readings after both edges, averaged; checked on the card 2026-12-07): the open loop steps
   read one line, v = 1.064 u - 1.01 V (residuals under 0.8 V), the mid current a constant -0.035 .. -0.08 A;
   the +-10 V closed loop settles at +-10 V (the observer within 0.5 V of the reading, du a constant -0.6 ..
   -1.7 V, peaks ~2 V over in the readings' 4 sample mean). Left: one edge's reading again where a part of the
   period is under 10 us (above ~+-20 V out at 107 V); the voltage reading's -1 V zero.
22. **The card's userspace froze** (2026-12-08, on 260ce4b, the bridges idle, the gate supplies on, 110 V in): right
   after a /ws config message (control_i_max 4.0) psud's port refused connections, SSH connections were closed at
   once, pings were answered, the panel's screen stood still; a power cycle brought it back. Like issue 19's (there
   with the input at 91 V) and perhaps the eMMC hang of 12-06 night ("Card stuck being busy"). What is known: the
   settings file was not written (still 5.0, its directory's time the freeze's), the root file system needed its
   journal recovered at the next start, psud's log on /data has nothing after its start lines, the watchdog did
   not bite (its daemon only fed it), and the kernel's messages went with the power cycle. Not reproduced: 3000
   synced writes on both file systems idle, 12,000 with the gate supplies on, the same config message again.
   To catch the next one: the watchdog daemon now runs storage_check every 25 s (a synced write on both file
   systems, 20 s to do it), so a stalled eMMC restarts the card with the kernel's messages kept (tried with
   /tmp/storage_check_fail: restarted, start-000208 has the console to the pretimeout's panic); while at the
   bench, an SSH session that follows the kernel's messages (`card.sh 'dmesg -w'`) keeps them on the PC. If it
   freezes again: don't power cycle before two minutes are over, and read /data/log/starts' newest.
23. **The face panel's button colours flicker while the input boost runs** (2026-12-08, 030bf21f; not a problem
   now, to fix later): the backgrounds of START, OUTPUT and STOP change colour while the boost switches; the
   text and the voltages on the screen stay right, and nothing of it with the DHB alone or the supply off.
   Ruled out: psud and the FPGA's registers (the buttons' colour and area registers polled 4 times a second
   through a start held idle 12 s: constant, changing only with the supply's state), the SPI's speed (the same
   at 12.5 MHz and at 62.5 MHz, register 1315), the touch screen (no touch, no press counted in 39 looks at
   idle), the FPGA's timing (the report's slacks all positive). Most likely: a glitch on the LCD's SCK from
   the boost's switching, an edge gained or lost, which shifts the rest of the transfer by a bit: black and
   white (the text, the background: all zeros and ones) read the same shifted, the buttons' colours do not;
   lcd_display sends a whole screen in one transfer, so a slip spoils every button after it until the next
   draw. Not measured (the scope on the panel's SCK and MOSI during a boost run would show it); what the wrong
   colours look like was not noted (a whole button or all below a line in another colour fits a slip, dots do
   not). Fixes: hardware (the panel cable's routing and ground against the input bridge, a series resistor on
   SCK at the FPGA); a mitigation in lcd_display, each row a transfer of its own (chip select high after a
   row, the addresses and memory write sent again: a slip then spoils one row): a draft with its testbench (the
   panel's model with the window and a slip) is in the git stash "lcd_display: each row a transfer of its
   own", not finished (its step counter runs past its range in simulation).
24. **vac_in reads with heavy noise while the DHB and the boost switch** (2026-12-08; not a problem now): the
   input voltage's single readings scatter 80 .. 180 V around a steady mean (121 V): sd 1.1 V with the supply
   off, 6.4 V with the boost alone (through the precharge resistor), 14.3 V at idle (the boost and the DHB, the
   bypass relay closed), where vfilt_in (the same node past the relay) has 1.9 V and vdc_in 1.2 V. Sorted by
   the switching phase (a 12.5 MS/s capture at idle) the reading's mean moves 101 .. 139 V over the DHB's
   period and 116 .. 126 V over the boost's: mostly the DHB's switching. Likely common mode pickup in the
   bipolar (AC) measurement of the input, not a real swing (vfilt_in would show it). The boost uses the
   reading only for the input's polarity before it starts; an AC input's control will need it clean (a period
   mean, or the channel's filter looked at).
25. (fixed 2026-12-10) **The watchdog restarted the card in the middle of a Linux install** (twice in five
   installs that day): "watchdog pretimeout event" while RAUC wrote the other slot; the card came back on the
   slot it ran, the other half written and marked bad until the next install. The daemon fed the watchdog
   every 25 s against a pretimeout of 30 s: a turn of its loop 5 s late was the panic, and under the install's
   writes it came late (no eMMC error in the kernel's messages; the first of the two did have "Card stuck being
   busy" on /data during the upload: a real stall, which the watchdog is there for). Now every 10 s, and
   storage_check passes unrun while a rauc younger than ten minutes is there (its synced write beside 512 MB of
   slot can take longer than its 20 s). Three installs in a row with the watchdog running came through, a start
   each; /tmp/storage_check_fail still restarts the card, 90 s later, the kernel's messages kept.
26. **No lease in the 4 s after the link comes up** (2026-12-10): discovers sent every second from the link's
   carrier get no offer for about 4.2 s, then one is answered in 0.2 s (the same from an `ifconfig eth0 up` on
   the running card). Not known: the switch's port (not forwarding yet) or the MAC's receive side. With the
   link's 3.1 s this is most of the time from Linux's start to the card answering.
27. **Linux stopped at the SPI flash under 8c2af89's FPGA image, after a cold start** (2026-12-15; the cause not
   known, not repeated). The card had been unpowered since 12-10, with 8c2af89 in slot A (application image 21,
   crc32 2bddf39d: the FPGA built in a tree without IPs, every IP generated by Efinity 2026.2) and e2972cd in
   slot B. Powered on: the golden image started Linux from slot A and psud reloaded the application image, as
   it should; under that image the kernel stopped at 0.289 s, its last line the SPI's "IRQ index 0 not found"
   (the LCD's photo and the kept log, `bringup/measurements/2026-12-15_cold_start`). On a good start the next
   line, 5 ms later, is the SPI flash found and its partitions: the kernel hung probing the flash. Slot A's
   three tries were used up (BOOT_A_LEFT 0, RAUC's A "bad"), the fallback timer brought the golden image back,
   U-Boot took slot B, whose psud wrote its own FPGA image (application image 22, crc32 55d82633) and started
   at once: the card found its way back by itself, and runs e2972cd from slot B (confirmed, marked good).
   - Not Linux by itself: both slots hold the same kernel build (7.3.8, #2 of 12-10 23:11), and it starts under
     the golden image and under e2972cd's. What differs is the FPGA image, 8c2af89's with the IPs of 2026.2.
   - 8c2af89's image did start Linux on 12-10 (starts 278 and 283), both after a reload on a card that had been
     running; this was its first start after a power-on. Whether that is the difference is not known.
   - The fdt_high warning and "reserving fdt memory region failed" on the LCD are on every start, not this.
   - It is the second time: on 2026-12-11 the first cold start with this same image (then application image
     19, the same crc32) did not reach Linux's root either, that time with "mmc0: Card stuck being busy" at
     11.5 and 21.6 s, and the card fell back to slot B the same way (branch kernel_update, e18e931, not on main:
     its issues.md entry is also numbered 27). 8c2af89 was installed again after it and ran, warm. Two cold
     starts, two failures, in two different drivers (the eMMC, the SPI flash).
   - NOT 8c2af89's image alone (2026-12-15, the day's third power-on, after the network had gone again with the
     card idle): Linux from slot B under e2972cd's image (application image 22) hung the same way, "mmc0: Card
     stuck being busy" at 11.4 and 21.5 s in the kept log, slot B ran out of its tries, U-Boot refilled both
     and slot A started, put 8c2af89's image back (image 23) and ran, confirmed. The day's second power-on
     (after a short time off) had started e2972cd's image at the first try. So: a start of the application
     image after a power-on fails some of the time on either image, in the eMMC or the SPI flash, and the same
     image runs minutes later; which image is in the flash is not it. What the failed starts share is not
     known (the time off, the card's temperature, the supply's rise are not recorded).
   - Only starts where psud runs are counted, so how many starts hung is known from the tries alone (the golden
     image's start took one of the three).
   - To do, with the user at the card: several power-ons with the time off noted (seconds, minutes, a night),
     the starts counted that hang, on one image; what the eMMC's and the SPI flash's drivers wait for then.
     2026-12-15: a6275b0's bundle installed (the new psud, e2972cd's FPGA image copied from the card, now
     application image 24), running from slot B. Until then the card stays on slot B: 43d80f9's Linux and psud with e2972cd's FPGA image (no FPGA change
     between the two), so it lacks 8c2af89's FPGA build alone; the next install overwrites slot A.
28. **The freezes gathered** (2026-12-15): the eMMC's stalls ("Card stuck being busy": 12-06, issues 19, 22, 25
   and 27), the hung first start of the application image after a power-on (issue 27: three of four power-ons,
   on two FPGA images, in the eMMC or the SPI flash) and the card leaving the network (issue 13) are open, none
   with a known cause. `FREEZES.md` has them side by side with the evidence, what is ruled out, what the card
   keeps of a hang and where to start. Each event stays in its own entry here.
29. **Our eMMC host is not tried warm** (cold: good, 2026-12-23, below). One start (411, the card just powered) found the
   strobe's edge at -5.0 where the starts before and after have -3.5, a step being 208 ps; some minutes later
   the driver had followed it back to -3.5. No error. The cold is the likely cause but not shown: nothing
   records a temperature, and a power cycle with a short time off (417) gave -3.5. The driver follows the edge
   only while the card is read.
   After less than eight minutes off (420, the same day) the edge was found at -4.0, the receive point the usual
   one (clock shift 5, point 15). Read from 9 s after the start on: at step -4 the strobe was high 94 % of the
   time at 14 s, 98 to 99 % by 20 s, 100 % from 40 s to the end of the watch at two minutes, and at step -3
   never: the edge goes later in the first seconds, by less than a step here. No error, 8000 MiB read, no new
   tuning asked for. Not a cold start.
   **After a night off** (2026-12-23, about 14 hours; the power switched on, off and on again, so starts 421 to
   423): 422 and 423 both found the edge at -4.5 (clock shift 6, point 15, latency 4). Followed from 16 s after
   423's start: just before step -4 until 26 s, passing it from about 30 to 50 s, between -4 and -3 from 90 s
   on and still there at 3.5 minutes. So it goes about a step (0.2 ns) later as the card runs, and the point
   taken cold stayed good: 8000 MiB read, no error, no new tuning asked for. The longer the time off the
   earlier the edge (-5.0 and -4.5, -4.0 after minutes, -3.5 warm): the temperature by all signs, not measured.
   To do, with the user at the card: warm.
   (421 was cut by the power soon after its start. 422 then ran under the golden image, U-Boot not having
   switched, and its psud switched to the application image, 423. An interrupted start can do that: U-Boot asks
   for the application image once, and the word it clears is written again only by that image's psud.)
30. (tried 2026-12-22, good) **Linux's slot B (our host) started under the golden image**, by the boot code's slot A
   (Efinix's controller): HS400, the strobe's edge at -3.5, 64 MiB written and read back the same, 8000 MiB read
   at 245 MiB/s, no error; psud, held back for the test, then switched to the application image by itself.
   The golden image was asked for by hand (`EMMC_HOST_PLAN.md`), not reached by an application image that fails.
31. (fixed in the source 2026-12-23, not on the card yet) **`ethtool -d eth0` restarts the card**: a kernel panic in
   the driver's register dump (tsemac_ethtools_get_regs), run by hand on 3a9597a with the supply off. It read
   every address from 0, and the MAC answers those without a register (0x4 the first) with a bus error; it would
   also have written past its buffer. Patch 0021 reads the 19 registers there are; it compiles for 7.3.8, and was
   run against a stand-in for the MAC, not on the card. **Not to be run on a bundle without it** (3a9597a and
   all before). The registers one by one: `devmem` at 0xe9100000 (0x70 the CRC errors, 0x88 the in-errors).
32. (fixed and measured on the card 2026-12-26) **The output current's mid reading scatters at a high output voltage** (2026-12-26, no load, 130 V link): "sdm iac_out mid"
   is (a + 2 b + c) / 4 of samples in the middles of both parts of the bridge's period (beaecb9, issue 21), whatever their
   width. The shorter part is (1 - |u| / Vdc) / 2 of 25 us: its middle comes nearer its two edges with the voltage, and the
   edges' spikes (still decaying 5 us on) are in the sample. A reading against its two neighbours: 0.07 A rms with the
   shorter part 12 us wide, 0.4 A at 7 us, 1.0 at 5.3, 2.0 at 3.4, 2.4 at 2.4 us (negative outputs less than half of these).
   That it is the shorter part's sample: at positive outputs it is b, once with the weight 1/2, at negative ones a and c,
   each twice with 1/4. For a scatter independent from period to period this gives correlations of -0.67, 0.17, 0 (positive)
   and -0.25, -0.5, 0.25 (negative) at 1, 2, 3 periods; the captures above 75 V: -0.69, 0.25, -0.11 and -0.24, -0.53, 0.24.
   The sample itself scatters by about 3 A rms. The control follows it: the reference jitters 5 to 10 V, the output is
   up to 11 V off at a 100 V sine's tops (how much of that is this reading: to be seen with it fixed). **Fixed in
   6cb823c** (image d36a8f5a; in slot A's place for its FPGA image, slot B still has e5e445d6)**:** the bridge gives the start's sample's weight with the samples (full_bridge_pkg's
   get_mid_weight): half each with both parts from 9.2 us, in steps to none for a part under 6.1 us. output_sine_tb, the
   100 V sine in closed loop with the samples' errors by width as above: half each, the output 4.1 V rms off and the
   reference's jitter 1.7 V rms (the card: 3.5 to 3.8 and 1.5); weighted, 1.0 and 0.2. On the card: the scatter at 100 V
   1.0 -> 0.1 A, the reference's jitter 1.6 -> 0.2 V, the output's error 3.8 -> 1.8 V rms. The protection's current is another
   reading (the filtered stream), its spikes as they were: single ones to 13.5 A at 100 V, three in a row to 3.4 A of the 5 A trip.

## Bench setup (differs from the board repo's notes)

- FT4232H MiniModule: JTAG on channel B (`load.sh` and `flash.sh` find the URL), console on channel C
  (/dev/ttyUSB2). JTAG loads detach the serial ports for a moment.
- The card is on the LAN (DHCP, 192.168.1.248); WSL is NAT but reaches the card. Files for U-Boot come from a
  read-only TFTP server under Windows Python (`%TEMP%\tz100_tftpd.py`, started by `%TEMP%\tz100_tftpd_start.ps1`,
  serving `%TEMP%\tz100_tftp`, PC 192.168.1.175).
- The card's address: `bringup/find_card.sh` (mDNS name `tz100-psu.local`, else a scan); from Windows the name
  works directly (`http://tz100-psu.local/`). SSH: `ssh admin@tz100-psu.local` (password admin, `sudo` for root).
- Console tools in `bringup/console/`: `conlog.py` (run in the background), `con.sh 'cmd' ...`, `reload.sh`.
- Updates from the PC: `curl -X POST --data-binary @linux/output/images/update.raucb http://192.168.1.248/update`
  (or `fpga/tz100_soc/images/application_update.bin`); then a request within 180 s confirms it.
