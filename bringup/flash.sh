#!/bin/bash
# Writes the card's SPI flash over JTAG, so it boots on power-up: the FPGA images of the remote update scheme
# (fpga/tz100_soc/images/flash.hex from build.sh images: the golden image at 0 with the on-chip boot loader in it,
# the application image at 0x800000, its state record at 0xe00000) and OpenSBI + U-Boot at 0x600000
# (linux/output/images/flash_boot.bin). The flash is not on an FTDI channel: Efinix's flash loader for the chip
# is put into the FPGA over JTAG and writes the flash ("jtag_bridge"), then the golden image is loaded again to
# run it. As the Ti60 card's flash.sh. The chip (Ti135N484 or Tz100N484, fpga/tz100_soc/fpga_device.py) and so the
# loader are the ones the images were built for: the golden image's header ("Device: ") in flash.hex.
# Flash layout: linux/br2-tz100/board/tz100_psu/tz100_psu.dtsi (partitions). Only with the power stage off.
#   ./flash.sh [flash.hex] [flash_boot.bin]
#   ./flash.sh --fpga-only [flash.hex]      only the FPGA images and their state (0..0xe10000, OpenSBI and
#                                           U-Boot erased: write them too unless they were never there)
# JTAG_URL and JTAG_BOARD select the cable and its pinout profile (ftdi_program.py -l lists the cables).
set -e
here="$(cd "$(dirname "$0")" && pwd)"
FPGA_ONLY=
[ "$1" = --fpga-only ] && { FPGA_ONLY=1; shift; }
FPGA_HEX=$(realpath "${1:-$here/../fpga/tz100_soc/images/flash.hex}")
FPGA_BIT="$(dirname "$FPGA_HEX")/golden.bit"
BOOT_BIN=$(realpath "${2:-$here/../linux/output/images/flash_boot.bin}")
[ -f "$FPGA_HEX" ] || { echo "no $FPGA_HEX: fpga/tz100_soc/build.sh images" >&2; exit 1; }
[ -n "$FPGA_ONLY" ] || [ -f "$BOOT_BIN" ] || { echo "no $BOOT_BIN: linux/build.sh" >&2; exit 1; }

unset NO_PROXY no_proxy
source "${EFINITY_SETUP:-$HOME/efinity/2026.2/bin/setup.sh}" > /dev/null
export EFINITY_USER_DIR=${EFINITY_USER_DIR:-$HOME/.efinity}
# the card's cable: an FT4232H module, JTAG on its channel B (channel C is the console UART), and Efinity's pinout
# profile for it
# (the programmer matches whole URLs, serial number included: the first FT4232H's channel B, as it lists it)
JTAG_URL=${JTAG_URL:-$("$EFINITY_HOME/bin/python3" "$EFXPGM_HOME/bin/efx_pgm/ftdi_program.py" -l 2>/dev/null |
                      grep -o 'ftdi://0x0403:0x6011:[^/]*/2' | head -1)}
[ -n "$JTAG_URL" ] || { echo "no FT4232H found: set JTAG_URL (ftdi_program.py -l)" >&2; exit 1; }
echo "JTAG: $JTAG_URL"
JTAG_BOARD=${JTAG_BOARD:-Generic Board Profile Using FT4232H}
PROGRAM="$EFINITY_HOME/bin/python3 $EFXPGM_HOME/bin/efx_pgm/ftdi_program.py"
# the chip the images are for, from the golden image's header at the start of flash.hex, and its flash loader
CHIP=$(python3 -c '
import sys
head = bytes(int(x, 16) for x in open(sys.argv[1]).read(3 * 1024).split())
print(next(l[8:] for l in head.decode("latin-1").splitlines() if l.startswith("Device: ")))' "$FPGA_HEX")
eval "$(python3 "$here/../fpga/tz100_soc/fpga_device.py" "$CHIP")"
FLASH_LOADER="$EFINITY_HOME/pgm/fli/$FLASH_LOADER"
echo "the images are for the $DEVICE (JTAG IDCODE $IDCODE): flash loader $FLASH_LOADER"
[ -f "$FLASH_LOADER" ] || { echo "no $FLASH_LOADER" >&2; exit 1; }

work="$here/work/flash"
rm -rf "$work" && mkdir -p "$work"
# OpenSBI and U-Boot into the gap of flash.hex at 0x600000..0x800000 (all ones there)
python3 - "$FPGA_HEX" "${FPGA_ONLY:+-}${FPGA_ONLY:-$BOOT_BIN}" "$work/combined.hex" <<'PY'
import sys
flash = bytearray(int(x, 16) for x in open(sys.argv[1]).read().split())
if sys.argv[2] != "-":
    boot = open(sys.argv[2], "rb").read()
    assert len(boot) <= 0x200000 and all(b == 0xff for b in flash[0x600000:0x600000 + len(boot)]), \
        "OpenSBI and U-Boot do not fit the gap at 0x600000"
    flash[0x600000:0x600000 + len(boot)] = boot
open(sys.argv[3], "w", newline="\n").write("".join(f"{b:02X}\n" for b in flash))
PY
if [ -n "$FPGA_ONLY" ]; then echo "flash: $FPGA_HEX"; else echo "flash: $FPGA_HEX, $BOOT_BIN at 0x600000"; fi
$PROGRAM "$FLASH_LOADER" -m jtag -u "$JTAG_URL" -b "$JTAG_BOARD"
$PROGRAM "$work/combined.hex" -m jtag_bridge -u "$JTAG_URL" -b "$JTAG_BOARD"
$PROGRAM "$FPGA_BIT" -m jtag -u "$JTAG_URL" -b "$JTAG_BOARD"
