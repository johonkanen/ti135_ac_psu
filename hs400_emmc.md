# HS400 on the card's eMMC

Written 2026-12-17, from the checks of 2026-12-10. The eMMC runs HS200 with Efinix's controller (`BRINGUP.md`
step 6, `issues.md`). This is what stands between the card and HS400, and the two ways to it.
`EMMC_HOST_PLAN.md` has the second way in full.

## What HS400 is

| | HS200 | HS400 |
|---|---|---|
| clock | 200 MHz | 200 MHz |
| data | 8 lines, one byte a clock: 200 MB/s | 8 lines, a byte on each edge: 400 MB/s |
| a bit lasts | 5 ns | 2.5 ns |
| the host samples the eMMC's data | at a phase found by tuning (CMD21) | on the eMMC's data strobe (DS), which comes with the data |
| commands and answers | one bit a clock | the same; with the enhanced strobe (eMMC 5.1) the answers come with the strobe too and nothing is tuned |

Linux gets there by HS200 first (tuned), then high speed, then HS400; CMD21 is allowed in HS200 only. With the
enhanced strobe it goes from high speed straight to HS400.

## What the card has

- **The strobe is connected.** `emmc_ds` goes from the eMMC's ball H5 through R1022 to the FPGA's ball B2
  (`GPIOB_P_21_CLK7_P`, a global clock pin of bank 4A), with a 47 k pull-down, and is delay-matched with CLK,
  CMD and DAT0-7 (348.5 to 348.6 ps each, efinix_soc_board STATUS.md). No design uses the pin.
  The comments that say otherwise (`tz100_psu.dtsi`, `BRINGUP.md`: "no data strobe connection") are wrong: the
  controller has no input for it.
- **The eMMC** is a KIOXIA THGAMVG7T13BAIL (016G01, 14.5 GiB, eMMC 5.1, 1.8 V I/O). It entered HS400 in the
  trial of 2026-12-03. Whether it has the enhanced strobe (EXT_CSD 184) is not read: the kernel on the card has
  no debugfs.
- **The partitions** end at 6 GiB (two slots of 1 GiB, 4 GiB of data); the rest is free for write tests.

## What stops it now

1. **Efinix's controller (v1.3, efinix_ess 97dbe2e) has no strobe input**, and its source is encrypted. Its
   HS400 samples the data with a PLL output shifted in steps of 45 degrees (625 ps): of a 2.5 ns bit, two or
   three steps are good at best. Efinix's guide gives -10 to 60 C for HS400 (HS200: -20 to 80 C), shows the
   sampling point drifting with temperature, and the controller does not re-tune.
2. **Its drivers tune HS400 with CMD21 in HS400.** The KIOXIA refuses that, as JEDEC says it may (the guide:
   "only eMMC chips that support CMD21 commands in HS400 mode are supported"). Linux's driver then takes its
   fallback (receive phase 2, the clock pin's shift 2); the trial found reads working at shift 6 to 7, receive
   0 to 1.
3. **Writes corrupted in the trial** (efinix_soc_board BRINGUP.md, 12-03, U-Boot, the same controller version):
   whole blocks shifted or zeroed, the same blocks each time. U-Boot moves data by PIO; Linux (ADMA) has not
   been tried in HS400. An eMMC throws away a block whose CRC is wrong, so blocks that are stored wrong
   without an error point at the host's side (the PIO path, or how it takes the CRC status and busy in DDR)
   more than at the write timing. That is a guess; the cause is not known.

## What there is to gain

Measured on the card in HS200 on 2026-12-10 (direct reads of 256 MiB, nothing written):

| read | rate | note |
|---|---|---|
| 1 MiB requests | 127 MB/s | |
| 4 MiB requests | 152 MB/s | the processors about 6 % busy |
| through the page cache | 122 MB/s | |

The bus carries 200 MB/s in HS200, so reads are near what it gives, and HS400 adds whatever the eMMC itself
reads above 150 MB/s (not measured; not found in the notes). Writes are likely held by the eMMC, not the bus
(not measured). U-Boot reads 13 MB/s in any mode: its driver is PIO. Nothing in the project needs more than
HS200 today: the kernel is 7.8 MB, captures and the stream go over the network.

## Two ways

### A. Efinix's controller, the driver mended (days)

No strobe: HS400 by a sampling phase, found in a way the eMMC allows.

1. Linux started once from RAM over the network, the eMMC not mounted: a one-shot U-Boot variable set with
   `fw_setenv` (Image, a test device tree, `rootfs.cpio.uboot` by TFTP; the normal start if TFTP fails). The
   TFTP server on the Windows side (WSL is behind NAT).
2. A kernel patch to Efinix's driver (a kernel patch directory in `meta-tz100`): no CMD21 in HS400; the clock
   pin's shift and the receive phase settable by hand; a scan of the 8 by 8 phases with a read that is
   allowed in HS400 (CMD8, EXT_CSD against its HS200 copy). `mmc-hs400-1_8v` in the test device tree only.
3. Reads over the grid: EXT_CSD many times and 64 MB of data written in HS200, cold and with the card warm.
4. Writes at the phases that read well: written in HS400, read back in HS200, above 6 GiB only.
5. Gate: three good phases side by side at least, writes clean over several passes, and a rate worth it
   against 152 MB/s. Wrong writes again: the pins' signals around a bad block captured with the on-chip
   scope and sent to Efinix; HS400 is not shipped.
6. If it passes: the scan at every start with the window's middle taken, back to HS200 when the scan fails or
   CRC errors come, U-Boot left at HS200, one RAUC slot at a time, a night of verified writes.

What it cannot give: a margin over temperature. The window is two or three steps and nothing follows the
drift.

### B. A host of our own, with the strobe (`EMMC_HOST_PLAN.md`)

The eMMC's data and answers are taken in pin registers clocked by `emmc_ds`: the sampling point moves with the
eMMC, which is what the strobe is for. In short:

- SDHCI's registers, so that Linux's and U-Boot's `sdhci` drivers do the protocol and our software is a glue
  file in each; U-Boot gets DMA with it.
- Our own VHDL with an eMMC model and testbenches; the enhanced strobe first if the eMMC has it.
- Brought up beside Efinix's controller (both in the application image, a multiplexer on the pins, Efinix's
  after reset), tested from the same RAM-started Linux, and only then put in its place.

It is the largest block in the FPGA sources so far, about half of it the model and the testbenches.

### Between the two

A strobe front for Efinix's controller (the data taken with the strobe in our logic and handed to its
inputs) helps reads only, and how the encrypted controller takes delayed data, the CRC status and busy on
DAT0 can only be found by trying. Not recommended before A has shown that reads are the weak side.

A support case to Efinix costs little beside either: CMD21 in HS400 against JEDEC, and whether a controller
with a strobe input is coming.

## Which

A first: it is days, it needs the RAM start and the test area that B needs too, and its measurements (what
the eMMC reads in HS400, whether writes fail in Linux as well) say whether B is worth building. B if HS400
has to hold over the card's temperature range, or if A's writes fail in the controller.

## To look up

- EXT_CSD of the eMMC: the enhanced strobe (184), the device's rates in its data sheet.
- Titanium's HSIO input delay step and the global clock's delay from pin B2 (the data sheet and Efinity's
  timing report), for the strobe's quarter period.
- ZipCPU's `sdspi` (an open SDIO/eMMC host said to do HS400 with the strobe; from memory, not checked).
