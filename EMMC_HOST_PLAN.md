# An eMMC host of our own, with HS400: plan

Written 2026-12-17. The host is built and simulated through its registers, HS400 with the strobe included, and
an application image with both hosts builds in Efinity with its timing met ("What is built" and "In the FPGA"
below). Linux's and U-Boot's glue are written and compile ("Linux's glue", "U-Boot's glue"). Nothing has been
on the card: the trials there and the change of hosts are what is left. `issues.md` has the card's state, `BRINGUP.md` step 6 the eMMC as it runs now (Efinix's
controller, HS200).

"Driver" is taken here as the whole of it: the host controller in the FPGA and the software that drives it.
A driver alone cannot do it: Efinix's controller is encrypted, has no data strobe input and samples HS400's
2.5 ns bits with a PLL phase in steps of 625 ps (the check of 2026-12-10: reads worked at hand-set phases,
writes corrupted blocks; Efinix's own range for HS400 is -10 to 60 C).

## Where it stands

- The card is ready for HS400: `emmc_ds` goes to ball B2 (`GPIOB_P_21_CLK7_P`, a global clock pin of bank 4A),
  delay-matched with CLK, CMD and DAT0-7 (348.5 ps each), 47 k pull-down. No design uses the pin yet.
- The eMMC (KIOXIA THGAMVG7T13BAIL, eMMC 5.1) entered HS400 in the trial of 12-03. Whether it has the enhanced
  strobe (EXT_CSD 184) is not read yet.
- HS200 with Efinix's controller reads 127 MB/s (1 MiB requests) and 152 MB/s (4 MiB), the processors nearly
  idle; U-Boot reads 13 MB/s (its driver moves the data by PIO).
- The platform has the two ports a host needs: slot 4 of the SoC's AXI switch (0xe9300000, registers) and
  port 1 of the DDR's master interconnect (128 bit, the data); PLIC 21.

## What is to be decided first

1. **The register set: SDHCI's.** The host looks to software like a standard SD host controller (version 3,
   ADMA2, 32 bit addresses). Linux's `sdhci` core and U-Boot's then do the protocol, the transfers and the error
   handling, and our part of the software is a glue file of some 200 lines in each. A register set of our own
   would need a whole host driver (Efinix's is 2400 lines in Linux alone) and would have its own faults to find.
   The price: SDHCI's registers have to be honoured exactly where the stock driver uses them.
2. **Our own VHDL**, as the rest of `fpga/source`: packages, record ports, VUnit testbenches with nvc, within
   what Efinity's synthesis takes (no out ports read, no `'range` of out parameters). An open core to read
   beside it and perhaps to test against: ZipCPU's `sdspi` repository has an SDIO/eMMC host said to do HS400
   with the strobe (from memory: Verilog, GPLv3, its own registers; to be checked before leaning on it).
3. **Enhanced strobe from the start, if the eMMC has it.** With it the answers on CMD come with the strobe too,
   Linux goes from high speed straight to HS400 and nothing is tuned: no PLL phase scan at all in the mode the
   card runs in. Plain HS400 (HS200 tuned with CMD21 first, the strobe for the data only) stays as the second
   mode, and HS200 as the third.

## The host

`fpga/source/emmc_host/`, one clock (200 MHz, PLL_BR1's `clk_200m`) for everything but the strobe's registers.

| part | what it does |
|---|---|
| registers | SDHCI's set on the AXI slot: command, argument, response, block size and count, transfer mode, present state, host controls 1 and 2, clock control, timeout, software reset, interrupt status / enable / signal, capabilities, ADMA address and error; beside them (vendor area) the receive phase, the strobe's delay, the eMMC's RST_n, a version |
| clock | the card's clock from a DDIO pin: 400 kHz, 25, 50, 200 MHz by counting, stopped between blocks without a short pulse; the pin on a second PLL output 90 degrees behind, so that DDR data sits in the middle of the clock's halves and SDR data (sent from the other edge) has its setup and hold |
| command | 48 bit commands with CRC7, answers of 48 and 136 bits, the timeout, busy on DAT0 |
| data out | 1, 4 and 8 lines, SDR and DDR, CRC16 a line (two a line in DDR), the CRC status and busy after each block |
| data in, clocked | the pins' DDIO registers on the phase-shifted PLL output (as now): legacy, high speed, HS200, tuned by CMD21 through SDHCI's tuning |
| data in, strobed | DAT0-7 and CMD in DDIO registers clocked by `emmc_ds` from its global clock pin; a small two-clock FIFO into the 200 MHz side |
| buffer | two-clock block RAM for some blocks each way; a read stops the card's clock at a block's end when the buffer is full |
| ADMA2 | the descriptor table walked and the data moved on the 128 bit AXI master |

The strobed input is the part that is new and the one to get right:

- The eMMC sends the strobe edge-aligned with its data (within 0.4 ns either side), so at the registers the
  strobe has to arrive about a quarter period (1.25 ns) after the data. The global clock network's own delay
  does part or all of it (as `rgmii_rxc` does for the Ethernet's receive side); the rest is trimmed with the
  pins' static input delay (`INDELAY` 0..63) and, if needed, the dynamic one. The numbers come from Efinity's
  timing report and the data sheet's delay step (not in the primitives guide: to look up).
- The strobe only runs while the eMMC sends. The last bits of a block have no strobe edge after them to move
  them on: the receive side counts the block's bits and takes the end from the held registers. The CRC status
  of a written block comes with the strobe, busy after it does not: DAT0 needs both paths.
- The path from the strobe's pin to the nine registers is constrained in the SDC as a source-synchronous
  input (it is not covered by any clock group now).

## Testing before the card

- A model of the eMMC in VHDL for the testbenches: the commands of an initialisation and of block reads and
  writes (0, 1, 2, 3, 7, 8, 6, 13, 16, 17, 18, 23, 24, 25, 12, 21), CRCs checked and made, the strobe with its
  skew, busy, a wrong CRC and a missing answer on request.
- Testbenches a part (CRC7, CRC16, command, data out, each data-in path, buffer, ADMA2 against an AXI memory
  model), then the whole host driven through its registers by the sequence Linux's sdhci uses, in each mode.
- Efinix's controller cannot be simulated here (encrypted for Efinity), so nothing is compared against it.

## Software

- Linux: `sdhci-tz100.c` on `sdhci-pltfm` (a patch directory for the kernel in `br2-tz100`): the clock, the
  HS400 and enhanced strobe bits of host control 2, HS200's tuning (the PLL phase scan, CMD21), RST_n.
  Device tree: `mmc-hs200-1_8v`, `mmc-hs400-1_8v`, `mmc-hs400-enhanced-strobe`.
- U-Boot: its sdhci driver with the same glue, high speed or HS200. A gain by itself: transfers by DMA where
  Efinix's driver has 13 MB/s.
- The watchdog's `storage_check` and RAUC stay as they are.

## Onto the card, over the network

The card must start from its eMMC through every step, so the new host is brought up beside Efinix's:

1. An application image with both hosts and a multiplexer on the eMMC's pins, Efinix's owning them after
   reset: the card starts as it does now, the golden image and U-Boot are not touched.
2. Linux started once from RAM (a one-shot U-Boot variable set with `fw_setenv`: Image, a test device tree and
   `rootfs.cpio.uboot` over TFTP; the normal start if TFTP fails), the eMMC not mounted, the test device tree
   naming our host, whose glue takes the pins. Tests write only above the partitions (from 6 GiB up).
3. In order: initialisation at 400 kHz; high speed 52 MHz, 8 lines; HS200 with tuning; HS400; enhanced strobe.
   For each: reads of data written in a mode already proven, writes read back in a proven mode, then both in
   the mode itself. For the strobe: the input delay swept and its window recorded, cold and warm.
4. Gate: clean passes over the whole scratch area in HS400, a strobe window with margin both sides, and a
   read rate worth the change against 152 MB/s. If not, the card stays as it is and nothing is lost but the
   work.
5. The change of hosts: Linux (a RAUC slot with the new driver and an application image without Efinix's
   controller, in one bundle; the other slot is the way back), then U-Boot and the golden image, which have to
   change together (a failed write there is a JTAG session). Decided when step 4 is passed.

## Order of work

1. Read EXT_CSD on the card (strobe support, the data sheet's rates) and the delay figures; settle the three
   decisions above.
2. The eMMC model and the command and data parts with their testbenches.
3. Registers, buffer, ADMA2; the whole host against the sdhci sequence in simulation.
4. The strobed input; timing constraints; an Efinity build with both hosts (size, timing at 200 MHz).
5. The glue for Linux; steps 1 to 4 of the card's part.
6. U-Boot's glue; the change of hosts.

It is the largest block in the FPGA sources so far (Efinix's controller is some 7,000 logic elements); the
model and the testbenches are about half of it.

## What is built

2026-12-17, in `fpga/source/emmc_host/`, simulation only (30 runs of 20 tests in clocked testbenches,
`python3 vunit_run.py 'lib.emmc_*'`; GHDL synthesises `emmc_host`, the buffer as a RAM):

| file | what |
|---|---|
| `emmc_host_pkg` | the parts' records, CRC7 and CRC16 (checked against known commands and blocks) |
| `emmc_clock` | the card's clock by counting (SDHCI's divider: 0 is 200 MHz), whole periods only |
| `emmc_sampler` | the lines as samples, one a rising edge of the card's clock |
| `emmc_strobe_in` | the lines as the data strobe clocked them in, as samples too: a two-clock FIFO, and the burst's last sample from the pins' registers |
| `emmc_command` | a command, its answer of 48 or 136 bits (clocked, or by the strobe), the timeout, CRC, index, busy on DAT0 |
| `emmc_data_out` | a block out on 1, 4 or 8 lines or two bytes a clock, its CRC status (clocked, or by the strobe) and busy |
| `emmc_data_in` | a block in on 1, 4 or 8 lines or two bytes a clock, block after block two clocks apart |
| `emmc_fifo` | the data buffer: 32 bit words in a block RAM, one clock |
| `emmc_adma` | ADMA2 (32 bit addresses): the descriptor table walked, the buffer's words to and from the memory on an AXI4 master of 128 bit beats, bursts to the 4 kB pages' ends, byte strobes |
| `emmc_sdhci` | SDHCI's registers (3.00), the interrupts, a transfer's blocks by ADMA2 or by the buffer register, the data timeout, the software resets; the vendor registers |
| `emmc_host` | all of them: the bus, the AXI master port, the pins' records |
| `emmc_rx_sync` | the pins' input registers (on the tuned clock) brought to the host's clock, on either edge |
| `emmc_pll_shift` | the receive clock's and the clock pin's phases set in the PLL |
| `emmc_bus_axi` | the registers on an AXI4-Lite slave in the peripheral clock |
| `emmc_axi_bridge` | the AXI master port in the memory port's clock (five two-clock FIFOs) |
| `emmc_host_soc` | the host as `tz100_soc_platform.v` takes it: plain ports, Efinix's pin names |
| `sim/emmc_model` | the eMMC: commands 0, 1, 2, 3, 9, 7, 8, 6, 13, 16, 23, 17, 18, 21, 24, 25, 12; legacy, high speed, HS200 and HS400 timing, the enhanced strobe; setup and hold of the host's bits checked; errors on request |
| `sim/emmc_pins_model`, `sim/emmc_link` | the DDIO pins and the parts joined, for the testbenches |
| `sim/emmc_axi_ram_model` | the system's memory behind the AXI port, its handshakes stalled at random |
| `sim/emmc_card_pins_model` | the card's pins as they are (one input register pair a pin, the receive clock's multiplexer with a short pulse when it turns) and the eMMC PLL's phase shift |

Tested through the pins against the model: the initialisation at 400 kHz, reads and writes at 25 MHz, 50 MHz
(high speed) and 200 MHz (HS200) on 1, 4 and 8 lines, the errors (no answer, wrong CRCs, a refused block, no
CRC status), and the tuning block over the eight receive phases (five pass, one window).

HS400, entered as Linux does (HS200, high speed, two bytes a clock, HS400) and with the enhanced strobe (from
high speed, the answers by the strobe): reads, writes, the errors, the card's clock held at random. Each with
the card's clock-to-strobe delay at 0.6, 1.5, 4.4 and 7.3 ns and the strobe's way to the pins' registers at
0.6, 1.25 and 1.9 ns (the lines are valid from 0.4 ns after the strobe's edge to 0.4 ns before the next). With
the strobe at 0.2 or 2.3 ns the tests fail, as they should.

The whole host through its registers, as an sdhci driver drives one (`emmc_host_tb`: `emmc_host_soc` with its
three clocks, the registers by AXI4-Lite, the card's pins as they are, the buffer made two blocks small): the registers themselves; the initialisation; reads and writes by ADMA2 at 25, 50 and 200 MHz
on 1, 4 and 8 lines and in HS400 both ways, with tables of pieces, links, data not at a beat's start and across
pages, more blocks than the buffer holds and a slow memory (the card's clock is held); reads and writes by the
buffer register; the errors (no answer, a wrong answer CRC, a wrong block CRC, a refused block, no CRC status,
a descriptor that is not valid, a table shorter than the blocks, data that never comes, a reset of the data
side in the middle of a read) and the transfers after each. Bytes beside the data in the memory are checked to
be untouched.

What came out differently from the plan above:

- **The clock is held at any whole period, not at a block's end.** The receiving parts count samples, not
  clocks: each rising edge the host launches gives one sample, taken `rx_latency` clocks later. A held clock
  then loses or doubles nothing, and the buffer can hold the card whenever it is full. The strobed input of
  HS400 can feed the same samples (the strobe stands when the clock does).
- **`rx_latency` has to be found in HS200.** The eMMC's output delay alone spans two clocks, so the latency is
  not known from the design. Without holds any value reads right; with holds only the true one and one clock
  less do (tested). The glue's tuning finds it after the phase: reads of the tuning block with the clock held,
  the largest latency that passes. At the divided clocks one setting a mode serves.
- **A block is a number of 16 bit words**: odd block lengths are not served (no eMMC command has one).
- **A transfer's start bit goes out on the same strobe as every other bit** (found in simulation: begun while
  the card's clock was high it was lost).
- **`emmc_data_out` counts the two clocks a block is owed after the write command's answer** (found with the
  clock held: the clocks that pass by themselves at a running clock were not there).
- **The strobed input knows nothing of blocks.** The plan had the receive side count a block's bits to find
  the end left in the pins' registers. Instead `emmc_strobe_in` gives the registers' content as the burst's last
  sample when the FIFO has stayed empty, and drops it when the strobe's next edge writes it after all. It then
  serves blocks, the CRC status and the answers alike, and a held clock is just a burst's end.
- **In HS400 the timeouts count the card's clocks**, not samples: without an answer there is no strobe and no
  sample.

- **The buffer has one clock.** The memory port is on `io_ddrMasters_0_clk` and the register bus on
  `io_peripheralClk`, the host on `clk_200m`; the plan had the buffer's RAM as the crossing. The host is one
  clock now (the buffer register needs the buffer on the bus's side as well), and the crossings are at its two
  ports: a bridge of two-clock FIFOs on the AXI master's five channels (`emmc_axi_bridge`), and the register
  bus's own (`emmc_bus_axi`).
- **What SDHCI has and the host does not**, for the glue to tell the sdhci core (the quirks' names from memory
  of Linux, to be checked):
  - no automatic CMD12 or CMD23 (`SDHCI_QUIRK2_ACMD23_BROKEN`, and not `..._MULTIBLOCK_READ_ACMD12`): the
    drivers send them themselves, as U-Boot's does anyway;
  - ADMA2 descriptors with addresses and lengths that are multiples of 4, tables at multiples of 8
    (`SDHCI_QUIRK_32BIT_DMA_ADDR`, `SDHCI_QUIRK_32BIT_DMA_SIZE`: the rest goes by the buffer register); no SDMA;
  - block sizes that are multiples of 4;
  - no tuning of its own (the execute tuning bit does nothing): the glue's tuning steps the PLL's phase and
    reads the tuning block, as the plan has it, and finds the receive latency after it.
- **The vendor registers**: 0x100 the receive latency (3..0), the enhanced strobe (8), RST_n (16, not wired
  on this card: the control register has it), the pins taken from the other host (24); 0x104 the receive
  clock's phase (2..0), the lines on its falling edge (3), the pins' registers taken on the host clock's
  falling edge (4), the clock pin's phase (10..8), a write sets the PLL; 0x108 "eMMC".

Assumed, to be checked on the card or in the documents:

- Efinix's DDIO resync order: out, HI on the pin first; in, HI and LO both changing on the rising edge, LO the
  falling edge before;
- the PLL's dynamic phase shift as `emmc_pll_shift` drives it (from memory of Efinix's Titanium interfaces
  guide, which is not at hand);
- the clock multiplexer's turning: taken as possibly giving a short pulse (the simulation gives one), not as
  glitch free;
- two bytes a clock on the bus (which byte on which edge, the two CRC16s a line, the CRC status a clock a bit)
  is from memory of JESD84-B51, in the host and in the model alike: a wrong reading would pass the simulation.
  To be held against the standard, ZipCPU's host or the card.

- the registers are tested by a sequence written from the SDHCI specification and memory of Linux's sdhci.c,
  not by the drivers themselves: what they insist on beyond it shows on the card.

## In the FPGA (step 4, 2026-12-17)

`tz100_soc_platform.v` has both hosts: Efinix's controller as before (slot 4, PLIC 21) and `emmc_host_soc` on
slot 6 (0xe9500000) with `userInterruptV`. The card's pins, the eMMC PLL's phase shift and the DDR master port
M_EMMC_HC are Efinix's after reset and ours when bit 24 of our vendor register 0x100 is set: a driver sets it
when the other host is at rest. The eMMC's RST_n stays the control register's (slot 5).

**The pins stay as they are for Efinix's controller**, which is also what our parts want: the lines' output
registers on `clk_200m` inverted and the clock pin's on `clk_200m_shift` inverted put the clock pin a quarter
period behind the lines with a clock shift of 6 of the PLL's steps (the steps are 15 degrees on this card,
208 ps: main's `bringup/emmc_timing.py`; 6 is our vendor register 0x104's reset value, Efinix's driver uses
3).

**One receive clock, by a clock multiplexer.** A pin has one input register clock. The bottom clock
multiplexer's dynamic multiplexer 0 makes `emmc_rx_clk` of the tuned `clk_200m_cal` (as before) or of the
strobe on its global clock pin (`emmc_ds`, GPIOB_P_21). Found with Efinity's interface checks:

- the chip takes the strobe pin and PLL_BR1's output 2 on one dynamic multiplexer: this is in `gen_peri.py`;
- a second one (CMD on its own) does not fit: with both, PLL_BL2's outputs 1 to 3 (`io_tseClk`,
  `psu_clk_200`) cannot be routed, only its outputs 0 and 4. So CMD and DAT share the clock;
- the multiplexer has eight clocks to give and they are all taken: `clk_200m_cal` is no clock of the fabric
  any more, Efinix's controller has `emmc_rx_clk` for it.

The host turns the multiplexer to the strobe only while something comes by it: a read's blocks, a written
block's CRC status (from the block's start), and with the enhanced strobe a command's answer. Busy and, without
the enhanced strobe, the answers are read by the tuned clock. What follows for the modes:

- **with the enhanced strobe everything timed comes by the strobe**, and the tuned clock only reads levels
  (busy): nothing needs tuning, as the plan hoped;
- **without it** a read's answer comes by the tuned clock and its blocks by the strobe: the multiplexer is
  turned when the answer is in, and the card must not start the data in the some 20 clocks (100 ns) after the
  answer's end that it takes. The standard allows a card to (N_AC from 2 clocks); a card that reads NAND does
  not. If this one's EXT_CSD has no enhanced strobe, this is the first thing to measure.

**The receive phase**: 8 steps of 208 ps reach 1.46 ns of the 5 ns. Bit 3 of 0x104 takes the lines on the
receive clock's falling edge instead (2.5 ns on), bit 4 takes the pins' registers on the host clock's falling
edge: with them a sampling point is within 0.52 ns of any place in the period.

**The strobe's delay to the pins' registers**, from Efinity's interface timing report (C4, minimum and
maximum): the pin to the clock network 0.58 to 1.40 ns, the network to the registers 1.15 to 1.77 ns, less the
lines' own way in (0.41 to 0.62 ns): the lines are taken 1.3 ns (fast) to 2.55 ns (slow) after the strobe's
edge, where they are valid from 0.4 to 2.1 ns. The fast corner is inside, the slow corner is not: the lines
need an input delay of some 0.5 to 0.7 ns (the pins' `INDELAY`, 0 to 63 steps; the step's size is not in the
documents at hand, and the interface report does not show it). It is 0 now, because a delay moves Efinix's
controller's tuning window too, whose scan sees only 1.46 ns.

**The build** (`./build.sh peri`, `ips`, `compile` on this branch with main's fix to `make_project.py`; Efinity
2026.2, Ti135N484 C4, application image): all steps pass, the timing is met on every clock.

| | |
|---|---|
| the host of our own (`emmc_host_soc`) | 4900 logic elements, 27 memory blocks (8 the data buffer, 19 the AXI bridge's FIFOs) |
| Efinix's controller | 7496 logic elements, 15 memory blocks |
| the whole design | 81973 of 129600 logic elements (63 %), 411 of 960 memory blocks |
| `clk_200m`, the worst setup slack | 0.37 ns: a line's output enable to its pin's register, half a period (rising to falling edge) through the two hosts' multiplexer; 0.90 ns within the fabric |
| `emmc_rx_clk` | 2.07 ns |
| hold, every clock | met |

Not constrained yet: the way from the pins' input registers to `emmc_rx_sync`'s registers (the receive clock
and `clk_200m` are in asynchronous groups, as Efinix's design has them). It has to be short and known for the
software's choice of the capture edge (0x104 bit 4) to mean something: a maximum delay there, and the edge for
each phase from the timing report.

## Linux's glue (step 5, 2026-12-17)

The branch has main now (merged 2026-12-17: Linux 7.3.8, the eMMC's 15 degree fix, the build scripts' fixes).

- **`sdhci-tz100`**, kernel patch 0030 (`linux/br2-tz100/board/tz100_psu/linux/patches`): on `sdhci-pltfm`,
  250 lines. It checks the host's "eMMC" register, takes the pins (0x100 bit 24), sets the PLL's phases, and
  tells the sdhci core what the host does not have: `SDHCI_QUIRK_32BIT_ADMA_SIZE` (a request whose pieces are
  not whole 32 bit words at such addresses goes by the buffer register), `SDHCI_QUIRK2_ACMD23_BROKEN` (the core
  sends CMD23 itself; the automatic CMD12 is off without its quirk), `SDHCI_QUIRK2_PRESET_VALUE_BROKEN`.
  Compiled against main's Linux 7.3.8 tree without a warning; the patch applies there. Not built into an
  image and not run.
- **Its tuning** (HS200): the tuning block read at the receive clock's 16 points (8 PLL steps in each half of
  the period), the middle of the longest run taken; then the receive latency: the host's hold test on (0x100
  bit 12: a read's card clock held one clock in four at random), the tuning block read at each latency from
  15 down, the first that reads right taken. Simulated as the driver does it (`emmc_host_tb`, "the receive
  latency is found"): with the hold test only the true latency and one less read right, without it all do. A
  hold test of every fourth clock let the latencies four apart through as well: found there, hence at random.
- **The enhanced strobe**: the core's `hs400_enhanced_strobe` sets 0x100 bit 8; leaving HS400 clears it.
- **Device tree**: `emmc1` (0xe9500000, PLIC 22) in `tz100_psu.dtsi`, disabled; `linux-emmc-own.dts` is
  `linux.dts` with `emmc1` in `emmc0`'s place, built beside it as `linux-emmc-own.dtb`. Its properties for
  what the card has to tell: `tz100,clock-shift` (6), `tz100,rx-point` and `tz100,rx-latency` for the modes
  without a tuning (11 and 4, the simulation's), `tz100,capture-falling` (0).
- **Kernel configuration**: `CONFIG_MMC_SDHCI`, `_PLTFM`, `_TZ100` beside Efinix's driver.

What the glue's defaults do not know, and the card will tell:

- the receive point and latency at 400 kHz to 50 MHz (legacy, high speed): any point reads at 400 kHz, so an
  initialisation shows itself; high speed's window is to be scanned by hand (the properties);
- which capture edge goes with which point (the unconstrained way from the pins' registers, above);
- Efinix's own tuning on the card reads 00011111 over the first half's 8 points with its clock shift of 3
  (main's device tree): our scan should find the same edge about three steps later with our shift of 6.

## U-Boot's glue (step 6, 2026-12-17)

- **`tz100_sdhci`**, U-Boot patch 0110 (`linux/br2-tz100/board/tz100_psu/u-boot/patches`): on U-Boot's sdhci
  with ADMA2, 200 lines. The same pins, phases and tuning as Linux's driver; up to HS200. It gives the pins
  back to Efinix's controller before the operating system starts (a Linux with Efinix's driver still works
  after it; `sdhci-tz100` takes them itself). Compiled with the card's U-Boot 2026.10 configuration without a
  warning; the patch applies. Not built into a U-Boot, not run.
- **Device tree**: `uboot-emmc-own.dts` is `uboot.dts` with `emmc1` in `emmc0`'s place and without HS400. The
  defconfig builds `uboot.dts` as before: the card's U-Boot does not change until the change of hosts.
- **U-Boot's configuration**: `CONFIG_MMC_SDHCI`, `_ADMA`, `_TZ100` beside Efinix's driver.
- Found while reading U-Boot's sdhci: it stops reading the buffer register at transfer complete, so the host
  gives transfer complete to such a read when the software has taken the last word, not when the card has
  sent it (`emmc_sdhci`; Linux reads the buffer first either way).
- U-Boot's ADMA2 takes a buffer as it is: one at an address that is not a multiple of 4 ends in the host's
  ADMA error (Linux sends those by the buffer register). The kernel's and the bundles' load addresses are
  whole words.

**The change of hosts** (not done: it is decided at the gate below, with the card):

1. Linux: a bundle whose slot has `emmc1` in `linux.dts` (what `linux-emmc-own.dts` is now), with the
   application image of both hosts. The other slot, with Efinix's driver, is the way back, and U-Boot still
   reads the eMMC by Efinix's controller: nothing in the flash changes.
2. U-Boot, tried from RAM first: a U-Boot built with `uboot-emmc-own.dts`, loaded by the card's own U-Boot
   over TFTP and started with `go` under the application image. It shows the driver, HS200's tuning and the
   read rate (Efinix's: 13 MB/s) without a write to the flash.
3. U-Boot and the golden image in the flash, together: a U-Boot that names `emmc1` finds no host in a golden
   image without one (an access to the empty slot 6 is never answered), and the card then does not start. A
   failed step here is a JTAG session, so it comes last, when the application image has run with our host for
   a while; until then the golden image and U-Boot stay as they are and the card always starts by Efinix's
   controller.
4. Efinix's controller out of the images (7500 logic elements, the pins' and the memory port's multiplexers),
   when nothing starts by it any more.

## On the card, when it is powered (the plan's "Onto the card", steps 1 to 4)

Nothing of this is done. In order:

1. `mmc extcsd read /dev/mmcblk0` on the running card (or the kernel's `ext_csd` in debugfs when it has one):
   byte 184, the enhanced strobe. It decides between the two HS400 modes above.
2. The application image of this branch in a bundle with the root filesystem it has now (both hosts, Efinix's
   owning the pins): the card must start and run as before. This alone tries what the image changes for
   Efinix's controller: its input registers on the clock multiplexer's output. Its tuning map tells (the kept
   log).
3. Linux from RAM with `linux-emmc-own.dtb` and this branch's kernel (a one-shot U-Boot variable, TFTP; the
   normal start if anything fails): the eMMC not mounted, `sdhci-tz100` bound. The initialisation at 400 kHz,
   then each mode in the plan's order, reads and writes above 6 GiB only.
4. With HS400 running: the lines' input delay (`INDELAY` in `gen_peri.py`, a build a value until its step is
   known) against read errors, cold and warm.

## What is not known

- Whether HS400 is faster on this card by enough: the eMMC's own read rate above 150 MB/s is not measured,
  and writes are likely held by the eMMC, not the bus.
- Whether the device's and the pins' delays leave a strobe window with margin over temperature (no chamber
  here: cold and warm on the bench only).
- How much of SDHCI the stock drivers insist on beyond the list above: found by the simulation of their
  sequence and then on the card.
