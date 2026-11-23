#!/bin/bash
# Loads a bitstream into the FPGA over JTAG (nothing is written to the flash): the first bring-up step, and for
# trying a design before flashing it. Only with the power stage off (J3 translators are held off by the design,
# but JTAG reconfigures the FPGA under a running power stage otherwise).
#   ./load.sh [file.bit]     default: fpga/tz100_soc/images/golden.bit
#                            (the golden image: the application image goes back to the golden one from the flash
#                            180 s after it starts unless psud stops its fallback timer)
# JTAG_URL selects the Efinix cable (FTDI), as Efinity's programmer lists it: python3 ftdi_program.py -l
set -e
here="$(cd "$(dirname "$0")" && pwd)"
BIT=$(realpath "${1:-$here/../fpga/tz100_soc/images/golden.bit}")
unset NO_PROXY no_proxy
source "${EFINITY_SETUP:-$HOME/efinity/2026.1/bin/setup.sh}" > /dev/null
export EFINITY_USER_DIR=${EFINITY_USER_DIR:-$HOME/.efinity}
JTAG_URL=${JTAG_URL:-ftdi://0x0403:0x6010/1}
"$EFINITY_HOME/bin/python3" "$EFXPGM_HOME/bin/efx_pgm/ftdi_program.py" "$BIT" -m jtag -u "$JTAG_URL"
