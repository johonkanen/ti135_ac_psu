# An eMMC host of our own, with HS400: plan

Written 2026-12-17. The host is built and simulated through its registers, HS400 with the strobe included
("What is built" below); it has not been through Efinity and nothing has been on the card. `issues.md` has the card's state, `BRINGUP.md` step 6 the eMMC as it runs now (Efinix's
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
| `sim/emmc_model` | the eMMC: commands 0, 1, 2, 3, 9, 7, 8, 6, 13, 16, 23, 17, 18, 21, 24, 25, 12; legacy, high speed, HS200 and HS400 timing, the enhanced strobe; setup and hold of the host's bits checked; errors on request |
| `sim/emmc_pins_model`, `sim/emmc_link` | the DDIO pins and the parts joined, for the testbenches |
| `sim/emmc_axi_ram_model` | the system's memory behind the AXI port, its handshakes stalled at random |

Tested through the pins against the model: the initialisation at 400 kHz, reads and writes at 25 MHz, 50 MHz
(high speed) and 200 MHz (HS200) on 1, 4 and 8 lines, the errors (no answer, wrong CRCs, a refused block, no
CRC status), and the tuning block over the eight receive phases (five pass, one window).

HS400, entered as Linux does (HS200, high speed, two bytes a clock, HS400) and with the enhanced strobe (from
high speed, the answers by the strobe): reads, writes, the errors, the card's clock held at random. Each with
the card's clock-to-strobe delay at 0.6, 1.5, 4.4 and 7.3 ns and the strobe's way to the pins' registers at
0.6, 1.25 and 1.9 ns (the lines are valid from 0.4 ns after the strobe's edge to 0.4 ns before the next). With
the strobe at 0.2 or 2.3 ns the tests fail, as they should.

The whole host through its registers, as an sdhci driver drives one (`emmc_host_tb`, the buffer made two
blocks small): the registers themselves; the initialisation; reads and writes by ADMA2 at 25, 50 and 200 MHz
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
  ports: a bridge of two-clock FIFOs on the AXI master's five channels, and the register bus's own. Not built.
- **What SDHCI has and the host does not**, for the glue to tell the sdhci core (the quirks' names from memory
  of Linux, to be checked):
  - no automatic CMD12 or CMD23 (`SDHCI_QUIRK2_ACMD23_BROKEN`, and not `..._MULTIBLOCK_READ_ACMD12`): the
    drivers send them themselves, as U-Boot's does anyway;
  - ADMA2 descriptors with addresses and lengths that are multiples of 4, tables at multiples of 8
    (`SDHCI_QUIRK_32BIT_DMA_ADDR`, `SDHCI_QUIRK_32BIT_DMA_SIZE`: the rest goes by the buffer register); no SDMA;
  - block sizes that are multiples of 4;
  - no tuning of its own (the execute tuning bit does nothing): the glue's tuning steps the PLL's phase and
    reads the tuning block, as the plan has it, and finds the receive latency after it.
- **The vendor registers** (0x100: the receive latency, the enhanced strobe, RST_n; 0x104: the receive phase,
  the strobe's input delay; 0x108: "eMMC"). The phase and the delay are registers only: what steps the PLL and
  sets the pin's delay is not built.

Assumed, to be checked on the card or in the documents:

- the clock pin's register a quarter period behind and taking the previous clock's values (a constraint);
- Efinix's DDIO resync order: out, HI on the pin first; in, HI and LO both changing on the rising edge, LO the
  falling edge before;
- **two ways into the FPGA for DAT0-7 and CMD**: registers on the strobe for HS400 and registers on the tuned
  PLL output for everything else (and in HS400 for busy on DAT0, and for the answers without the enhanced
  strobe). A pin has one input register clock: a clock multiplexer between the two, or an unregistered input
  beside the DDIO one, is to be found in the Titanium documents. The simulation has both sets of registers;
- the crossing from the tuned PLL output's registers to the host's clock (not built; the model takes it as
  given);
- two bytes a clock on the bus (which byte on which edge, the two CRC16s a line, the CRC status a clock a bit)
  is from memory of JESD84-B51, in the host and in the model alike: a wrong reading would pass the simulation.
  To be held against the standard, ZipCPU's host or the card.

- the registers are tested by a sequence written from the SDHCI specification and memory of Linux's sdhci.c,
  not by the drivers themselves: what they insist on beyond it shows on the card.

Next (the plan's step 4): the register bus's AXI slave and its crossing, the AXI master's crossing, the two
ways in for the pins, the PLL's phase and the pin delays, the constraints; an Efinity build with both hosts.

## What is not known

- Whether HS400 is faster on this card by enough: the eMMC's own read rate above 150 MB/s is not measured,
  and writes are likely held by the eMMC, not the bus.
- Whether the device's and the pins' delays leave a strobe window with margin over temperature (no chamber
  here: cold and warm on the bench only).
- How much of SDHCI the stock drivers insist on beyond the list above: found by the simulation of their
  sequence and then on the card.
