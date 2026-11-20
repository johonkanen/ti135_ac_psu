#!/bin/bash
# Copies the SoC's register map from the FPGA build (fpga/tz100_soc, efx_hard_soc's BSP) to the Linux board
# (linux/br2-tz100/board/tz100_psu/soc.h and its copy in opensbi/), with what br2-efinix's init.sh adds to it:
# SYSTEM_CORES_COUNT (the cores that have PLIC contexts; OpenSBI's platform.c starts that many harts) and the DDR
# size capped at the 1 GB fitted. Run after a change of the SoC's IP settings; commit the result.
set -e
here="$(cd "$(dirname "$0")" && pwd)"
src="$here/../fpga/tz100_soc/embedded_sw/efx_hard_soc/bsp/efinix/EfxSapphireSoc/include/soc.h"
dst="$here/br2-tz100/board/tz100_psu"
[ -f "$src" ] || { echo "no $src: build the FPGA's IPs first (fpga/tz100_soc/build.sh peri)" >&2; exit 1; }

cores=1
for i in 4 3 2 1; do
    if grep -q "SYSTEM_PLIC_SYSTEM_CORES_$((i - 1))_EXTERNAL_INTERRUPT" "$src"; then cores=$i; break; fi
done
ddr_size=$(awk '/#define SYSTEM_DDR_BMB_SIZE /{print $3}' "$src")

sed -e "s/^#define SYSTEM_DDR_BMB_SIZE $ddr_size/#define SYSTEM_DDR_BMB_SIZE 0x40000000/" \
    -e "s|^#endif.*|#define SYSTEM_CORES_COUNT $cores\n&|" "$src" > "$dst/soc.h"
cp "$dst/soc.h" "$dst/opensbi/soc.h"
echo "soc.h: $cores cores, DDR window $ddr_size -> 0x40000000"
