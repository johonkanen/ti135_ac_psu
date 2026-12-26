# Bring-up of the Tz100 card

The order to wake the card up in, each step with what to look for. The board-level checks (rails, sequencing,
CRESET_N) come from `efinix_soc_board` (STATUS.md, ORDER_CHECKLIST.md); this file starts at the FPGA.
**Keep the power stage off (baseboard unpowered or disconnected) until step 9.**

The first card has already been brought up with Efinix's reference SoC design and br2-efinix Linux
(`efinix_soc_board/BRINGUP.md`, 2026-12-03): JTAG, the console, the QSPI boot, LPDDR4 (1600 and 3300 Mbps),
Ethernet at 1000 Mb/s and the eMMC in HS200 all work, and every pin used so far is sound. Our design uses the same
pins (all 92 checked against its pin plan), the same LPDDR4 swizzle and the same U-Boot 2025.01, and takes over
its fixes (steps 5 and 6). The baseboard interfaces (J3, the face panel) have not been exercised yet.

**Results on the first card (2026-12-04):** steps 1-8 pass except step 8's corrupted image (not yet run) and step 9
(power stage) not started; details and open issues in `issues.md`. Since then the card needs neither JTAG nor
the console: Linux and FPGA updates go over psud's /update, since 2026-12-05 the golden image and the boot code
too, with SSH and the system page for looking at the card (`next.md`). **This file is the first installation of a
card** (and the way back for one that does not start): steps 1 to 8 with JTAG and the console, after which
neither is needed.

Builds: `fpga/tz100_soc/build.sh` (the golden and application images and the flash image in `images/`),
`linux/build.sh` (images in
`linux/output/images/`).

Bench setup, as on the first bring-up:
- An FT4232H module: channel B is JTAG (`JTAG_URL`, default `ftdi://0x0403:0x6011/2`, with Efinity's
  "Generic Board Profile Using FT4232H", `JTAG_BOARD`; `ftdi_program.py -l` lists cables), channel C the console
  (`/dev/ttyUSB2` there): its CD0 to J2 pin 1 (FPGA RX), CD1 to J2 pin 2 (FPGA TX). 115200 8N1.
- Ethernet cabled straight to the PC, a TFTP server on it (U-Boot steps 5 and 6).
- The bench supply's power limit: under a full memory stress the card draws its peak, and a supply at its limit
  hung the card once (no console output at all).

## 1. Power and JTAG

- Rails and sequence as the board repo's checklist; CDONE low, CRESET_N released.
- `bringup/load.sh` loads the golden image over JTAG (the application image would go back to the golden one
  from the flash after 180 s without psud). With psud running on the card load the application image instead
  (`load.sh .../images/application.bit`): psud on a golden image asks the FPGA to reload, which it cannot do
  after a JTAG load, and the Ethernet is dead from then on (issues.md 9). The programmer must find IDCODE **0x006C0A79** (Ti135N484, the first
  board) or **0x006C9A79** (Tz100N484), and it must be the chip the images were built for (`images/device.txt`,
  `fpga/tz100_soc/fpga_device.py`).
- **LED0 blinks at 1.5 Hz**: configuration done, PLL_BL1 (ref R3) runs, the fabric clocks. It does not need the
  hard SoC or the DDR. **The first card has no LEDs fitted**: there the programmer's "done" and step 2's console
  output are the checks.
- J3 translators stay disabled (`j3_oe_n` high): the gate drive outputs on J3 must not toggle.

If the programmer finds no device: JTAG wiring, VCCIO of bank BR1_BL3 (3.3 V), TEST_N pulled up.

## 2. On-chip boot loader and the console

With the flash still empty (or from step 3 on), the on-chip boot loader prints on the console after `load.sh`:

```
Tz100 card boot loader, built ...
OpenSBI: flash 0x600000 -> 0x02000000
```

- Nothing at all: the hard SoC does not leave reset. PLL_BL0 (ref N7) must lock (it clocks the CPU and the DDR);
  check the 25 MHz reference on N7 and VCC_SOC.
- The line `OpenSBI: ...` appears and nothing follows: expected until the flash holds OpenSBI (step 3). If it
  stops there with the flash written, the DDR is the suspect (step 4).

## 3. The SPI flash

`bringup/flash.sh` writes `images/flash.hex` (the golden image at 0, the application image at 0x800000, psud's
record of it at 0xe00000) and OpenSBI + U-Boot at 0x600000 (`flash_boot.bin`), through Efinix's flash loader for
the chip the images are for (from the golden image's header: `pgm/fli/titanium/u006C0A79.bit` for the Ti135N484,
`topaz/u006C9A79.bit` for the Tz100N484), then loads the golden image. From now on the card boots
without JTAG: power-cycle and watch the console.

## 4. DDR, OpenSBI, U-Boot

Expected: the boot loader's three lines, the OpenSBI banner (platform "Tz100 AC PSU card", 4 harts), then U-Boot
and its prompt.

- No OpenSBI banner: the copy to DDR or the jump failed, so the LPDDR4 is not working. The DDR runs at 400 MHz
  (gen_ips.py `DDR_FREQ`, PLL_BL0: 1600 Mbps, the first card's first working rate; 3300 Mbps also passed there,
  with a 10 min stress test); its calibration is the hard controller's. Things to look at: the swizzle and
  drive in `fpga/tz100_soc/fix_peri.py` (from the board repo's `lpddr4_swizzle.json`), the 1V1/0V85 rails,
  DDR_CAL (R801), and the controller status inputs `ddr_inst1_CTRL_*` (bring them to the LEDs or a debug core if
  needed). The SoC's debug module is on the FPGA JTAG TAP (USER1): OpenOCD with
  `fpga/tz100_soc/embedded_sw/efx_hard_soc/bsp/efinix/EfxSapphireSoc/openocd` can halt the CPU and read memory.
- In U-Boot: `sf probe` (the IS25WP128, 16 MB), `mtdparts`, `md 0x08000000` after `mw` to check DDR at a few
  addresses.

## 5. Ethernet (U-Boot)

```
mii info                       # the RTL8211F at address 1 (ID 001c c916)
dhcp                           # or: setenv ipaddr ...; setenv serverip ...
ping ${serverip}
```

The PHY comes out of reset when the MAC's reset register releases it (`eth_rst_n`, through U902). The link must be
1000 Mb/s: the transmit clock is a fixed 125 MHz (no clock switching per speed), and at 100 Mb/s the first card
sent nothing either.

What the first bring-up found, and what this design does about it:
- **Receive delay: none in the PHY.** RXC goes straight onto a global clock pin, whose insertion delay already
  moves the sampling point; the PHY's 2 ns on top of it fails. `phy-mode = "rgmii-txid"`: the PHY delays only
  TXC (TXC leaves the FPGA edge-aligned on io_tseClk). The Realtek driver sets both delays from phy-mode, over the
  straps (RXDLY 1, TXDLY 0). U-Boot's efinix_tse forced the RX delay on whatever the mode: patch
  `linux/meta-tz100/board/u-boot/patches/0100-...` (from the first bring-up).
- **Receive nibble pairing.** The DDIO resync inputs give a byte as {LO(n+1), HI(n)}; with the MAC's
  `RGMII_RXC_EDGE = 1` it took {LO(n), HI(n)} and never saw a frame. This design uses `RGMII_RXC_EDGE = 0`
  (gen_ips.py, as the Ti60 card, which found the same thing), the pairing the first card's fix arrived at.
- If transmit fails (the PC never learns the card's MAC in its ARP table): the first card used no PHY TX delay
  and a 90 degree TXC from the FPGA (PLL output io_tseClk_90, a fabric register on it before the TXC pad), with
  `phy-mode = "rgmii"`.
- Debugging: the MAC's statistics registers (0x68 frames sent, 0x6c received, 0x70 CRC errors, 0x88 input
  errors; efinix_tse.h); reading MAC registers outside the documented ones faults and resets U-Boot.

## 6. First eMMC programming

The eMMC starts empty. HS200 needs two fixes from the first bring-up, both in this tree: the tuning takes the
first good window (Linux `tuning_first_half_sample`, U-Boot `efinix,sampling-window = "left_half"`; Efinix's
default rejected every good point), and U-Boot's eMMC writes poll the controller's state (it never raises the
buffer-write-ready interrupt; patch `0101-...`, which also restores the receive phase after a failed tuning).
HS400 is not used (no data strobe). `mmc rescan <mode>` forces a speed mode (4 = DDR52, 10 = HS200).

The image (`linux/output/images/emmc.img`, 528 MiB): an MBR with RAUC's slots A and B and the data partition,
slot A filled (the root filesystem with the kernel in /boot), the rest empty (the data partition is formatted on
the first boot). Write it from Linux booted from RAM: U-Boot's `gzwrite` reported success on this card while most
of the image never reached the eMMC (with the older eMMC controller; issues.md).

Boot Linux from RAM over the network once and write the eMMC image from Linux.
On a TFTP server: `Image`, `linux.dtb`, `rootfs.cpio.uboot` from `linux/output/images/`.

```
dhcp
tftpboot 0x08000000 Image
tftpboot 0x09000000 linux.dtb
tftpboot 0x0a000000 rootfs.cpio.uboot
setenv bootargs console=ttySL0,115200 earlycon
booti 0x08000000 0x0a000000 0x09000000
```

In that Linux (`root`, no password; bootargs without `root=`):

```
cd /tmp && tftp -g -b 1468 -r emmc.img.gz -l emmc.img.gz <pc>
gunzip -c emmc.img.gz | dd of=/dev/mmcblk0 bs=1M conv=fsync     # 44 s on the first card
sync; echo 3 > /proc/sys/vm/drop_caches
dd if=/dev/mmcblk0 bs=1M count=528 | md5sum                     # against md5sum of emmc.img on the host
```

Reboot: U-Boot's boot command (u-boot/tz100_env.txt) picks the RAUC slot, loads `/boot/Image` and
`/boot/linux.dtb` from it and Linux mounts that slot. The eMMC runs HS200 at most (no data strobe for HS400); if tuning fails, take
`mmc-hs200-1_8v` out of `linux/meta-tz100/board/tz100_psu.dtsi` to fall back to high speed (52 MHz).

## 7. Linux checks

- `cat /proc/cpuinfo`: 4 harts. `free`: about 1 GB. `memtester 256M 1` for the DDR.
- `ip link`, `ethtool eth0` (1000 Mb/s full), `iperf3 -c <host>` both ways.
- `cat /proc/mtd` (the flash partitions), `cat /sys/class/mmc_host/mmc0/mmc0:*/name`.
- LED1 follows the heartbeat trigger (GPIO0 bit 0), where the LEDs are fitted.
- `ls /sys/class/uio/*/name`: `psu` (the PSU register window at 0xe8100000). The capture ring is not a UIO device since
  2026-12-05: psud allocates it from the contiguous memory area (`ls /dev/dma_heap`: `linux,cma`; psud's log:
  "the capture ring: 64 MB at ...").
- psud runs (`/etc/init.d/S01psud`, log in `/var/log/psud.log`): `http://<card>/` shows the scope page. Until the
  PSU logic is in the FPGA its registers read 0: no source names, no captures. `daemon/tests/test_end_to_end.py
  <card>:80` checks the pages, /files and, once the scope is in, the captures and the stream (test signal
  sources selected).

## 8. Updates without JTAG

The FPGA's remote update (PLAN.md phase 6b, `daemon/src/update.rs`), in this order:

- Golden image from the flash at power-up: `/var/log/psud.log` says "golden FPGA image: switching to application
  image 1, a first try", and the console shows **the boot loader, OpenSBI, U-Boot and Linux again**: the internal
  reconfiguration restarts the hard SoC. If Linux hangs instead (the SoC not restarted), the scheme needs a
  reset of the SoC around the reconfiguration: stop here.
- The application image: `curl http://<card>/update` shows `"role":"application"` and the fallback seconds
  counting down until the network works (the gateway answers psud, or a request), then 5 s later the image
  confirmed and `fallback_s` 0. Time Linux's
  boot to psud: it must stay well within the 30 s fallback (`FALLBACK_SECONDS` in `fpga/tz100_soc/build.sh`).
- An upload from the update page (`images/application_update.bin`): written, the card restarts on it.
- A hang: stop psud before its confirmation (`/etc/init.d/S01psud stop` within 5 s of psud's "the network works"); 30 s
  after the start the FPGA goes back to the golden image, which then stays ("tried and never confirmed").
- A bad image (the application partition corrupted on purpose: zeros over its first 4 kB, `dd if=/dev/zero
  of=/dev/mtdN bs=4k count=1` on fpga_application, mtdN from /proc/mtd):
  the FPGA retries, then loads the golden image with its error flag; GET /update shows `"fell_back":true`.

U-Boot and Linux can write the other partitions (`sf update`, `flashcp`): the boot images. The golden image at 0
is written only over JTAG.

The boot code has two slots (fpga/tz100_soc/bootloader/boot_slot.h): slot A at 0x600000, which bringup/flash.sh
writes and the golden image always starts from, and slot B at 0xe10000 (partition `boot_b`), which psud's /update
writes and the application image starts from when it holds a whole boot code. The boot loader's first line after
its banner says which: "boot code: slot B", "slot A, no boot code in slot B" or "slot A, the golden image".

## 9. Power stage

With the PSU logic in the design (PLAN.md phase 6), before the power stage is connected or powered:

- `fpga/tz100_soc/check_card_pins.py` passes (the pins against the card's PCB).
- J3 with the power board disconnected: every gate drive (PWM_G1..G4, PWM_Q5..Q8, DAB_PWM_*) low, the gate supply
  PWMs (PWM_TRANS1..6) off, the relays off; j3_oe_n goes low about 10 ms after configuration, high (pull-up)
  while unconfigured and during JTAG loads.
  Skipped (the user, 2026-12-06): the gate driver supplies are fed through series capacitors, so a PWM_TRANS held
  high does not power the gate drivers, and without their supplies the gate drives cannot switch anything.
- psud's scope shows source names and takes captures (the generator sources); the ADCs' conversion rates in the
  status (adc_rates, sdm_rate). The card's muxed ADCs are ADS7046 (12 bit) in the ADS7056's place: read
  unchanged, the code times 4 (issues.md 14).
- The face panel (J5): the LCD shows the title, link, address, state, psud's and the FPGA's commits. Touching
  shows "touch raw x y" until calibrated: send `{"type": "touch_calibrate"}` on /ws (the browser console on the
  scope page: `send({type: 'touch_calibrate'})`), touch and hold each "+", the result in
  pixels of error; then the touch row in pixels, START green with the supply off. STOP pressed: "stopped
  (panel)", the presses counter in the status's touch (its last number) up.
  [OUTPUT] in the title's row opens the output view (needs the calibration; psud alone, no FPGA image of its own): the
  shape, a 50 Hz sine or DC, and the AC (V rms) and DC levels, 1 V a touch, held repeated. At most 100 V peak, or
  the control's bridge voltage limit. OUT ON there puts these on the output, from 0 V at 100 V/s; with the output on it
  follows the levels. On the card since 2026-12-26 (bf12794), its keys and the output with it not yet tried.
- The supply's tests one at a time on a current-limited source, as on the Ti60 card (ti60_ac_inout_psu's
  OPEN_ITEMS.md): gate supplies, DHB precharge, boost, output. The leg mapping follows the Ti60 card's schematic;
  check the output's polarity against the measured current before closing the loop.
  Done 2026-12-06 at 120 V input (91 V is too little for the aux supply under load, issues.md 19): the gate
  supplies; the DHB's precharge (500 ns pulses), its run and its voltage control at no load. The DHB needs its
  secondary inverted (issues.md 15), now the default. The web scope triggers on `dhb test` rising through level 1
  (the lanes read 0 idle: level 0 never fires). The output bridge's Q7 is on the Ti60 baseboard's flywire, on the
  face panel header's T_DO pin (issues.md 20). The touch calibrated (error 3.3 px, the axes swapped and
  mirrored as on the Ti60) and STOP counted with the supply off (9 presses, "stopped by the face panel's STOP
  button"); STOP during a controlled 10 s DHB run (120 V input, no load) ended it at once after 2.8 s, no
  trip, the links held at 108.4 V.
