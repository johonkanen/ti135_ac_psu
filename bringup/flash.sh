#!/bin/bash
# Writes the card's SPI flash over JTAG, so it boots on power-up: the bitstream at 0 (with the on-chip boot loader
# in it) and OpenSBI + U-Boot at 0x600000 (linux/output/images/flash_boot.bin). The flash is not on an FTDI
# channel: Efinix's flash loader for the Tz100 (JTAG IDCODE 0x006C9A79) is put into the FPGA over JTAG and
# writes the flash ("jtag_bridge"), then the design is loaded again to run it. As the Ti60 card's flash.sh.
# Flash layout: linux/br2-tz100/board/tz100_psu/tz100_psu.dtsi (partitions). Only with the power stage off.
#   ./flash.sh [bitstream.hex] [flash_boot.bin]
#   ./flash.sh --fpga-only [bitstream.hex]      only the bitstream (0..6 MB)
# JTAG_URL selects the cable (ftdi_program.py -l lists them).
set -e
here="$(cd "$(dirname "$0")" && pwd)"
FPGA_ONLY=
[ "$1" = --fpga-only ] && { FPGA_ONLY=1; shift; }
FPGA_HEX=$(realpath "${1:-$here/../fpga/tz100_soc/outflow/tz100_soc.hex}")
FPGA_BIT="${FPGA_HEX%.hex}.bit"
BOOT_BIN=$(realpath "${2:-$here/../linux/output/images/flash_boot.bin}")
[ -f "$FPGA_HEX" ] || { echo "no $FPGA_HEX: fpga/tz100_soc/build.sh" >&2; exit 1; }
[ -n "$FPGA_ONLY" ] || [ -f "$BOOT_BIN" ] || { echo "no $BOOT_BIN: linux/build.sh" >&2; exit 1; }

unset NO_PROXY no_proxy
source "${EFINITY_SETUP:-$HOME/efinity/2026.1/bin/setup.sh}" > /dev/null
export EFINITY_USER_DIR=${EFINITY_USER_DIR:-$HOME/.efinity}
JTAG_URL=${JTAG_URL:-ftdi://0x0403:0x6010/1}
PROGRAM="$EFINITY_HOME/bin/python3 $EFXPGM_HOME/bin/efx_pgm/ftdi_program.py"
FLASH_LOADER="$EFINITY_HOME/pgm/fli/topaz/u006C9A79.bit"

work="$here/work"
rm -rf "$work" && mkdir -p "$work"
fpga_size=$(( $(grep -c . "$FPGA_HEX") ))
[ "$fpga_size" -le $((0x600000)) ] || { echo "the bitstream ($fpga_size B) does not fit below 0x600000" >&2; exit 1; }
if [ -n "$FPGA_ONLY" ]; then
    cp "$FPGA_HEX" "$work/combined.hex"
else
    python3 "$EFINITY_HOME/pgm/bin/efx_pgm/export_bitstream.py" bin_to_hex "$BOOT_BIN" "$work/flash_boot.hex"
    python3 "$EFINITY_HOME/pgm/bin/multi_image_merger.py" -m generic_comb_image \
        -ifile "$FPGA_HEX" -iaddr 0x0 -ifile "$work/flash_boot.hex" -iaddr 0x00600000 -o "$work/combined.hex"
fi
if [ -n "$FPGA_ONLY" ]; then echo "flash: $FPGA_HEX at 0"; else echo "flash: $FPGA_HEX at 0, $BOOT_BIN at 0x600000"; fi
$PROGRAM "$FLASH_LOADER" -m jtag -u "$JTAG_URL"
$PROGRAM "$work/combined.hex" -m jtag_bridge -u "$JTAG_URL"
$PROGRAM "$FPGA_BIT" -m jtag -u "$JTAG_URL"
