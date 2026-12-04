#!/bin/bash
# Loads a bitstream into the FPGA over JTAG (nothing is written to the flash): the first bring-up step, and for
# trying a design before flashing it. Only with the power stage off (J3 translators are held off by the design,
# but JTAG reconfigures the FPGA under a running power stage otherwise).
#   ./load.sh [file.bit]     default: fpga/tz100_soc/images/golden.bit
#                            (the golden image: the application image goes back to the golden one from the flash
#                            180 s after it starts unless psud stops its fallback timer)
# JTAG_URL and JTAG_BOARD select the cable (FTDI) and its pinout profile; Efinity's programmer lists the cables:
# python3 ftdi_program.py -l
set -e
here="$(cd "$(dirname "$0")" && pwd)"
BIT=$(realpath "${1:-$here/../fpga/tz100_soc/images/golden.bit}")
unset NO_PROXY no_proxy
source "${EFINITY_SETUP:-$HOME/efinity/2026.1/bin/setup.sh}" > /dev/null
export EFINITY_USER_DIR=${EFINITY_USER_DIR:-$HOME/.efinity}
# the card's cable: an FT4232H module, JTAG on its channel B (channel C is the console UART), and Efinity's pinout
# profile for it
JTAG_URL=${JTAG_URL:-ftdi://0x0403:0x6011/2}
JTAG_BOARD=${JTAG_BOARD:-Generic Board Profile Using FT4232H}
"$EFINITY_HOME/bin/python3" "$EFXPGM_HOME/bin/efx_pgm/ftdi_program.py" "$BIT" -m jtag -u "$JTAG_URL" -b "$JTAG_BOARD"
