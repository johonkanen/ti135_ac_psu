#!/bin/bash
# The Tz100 card's SoC design (hard RISC-V for Linux), from scripts:
#   ./build.sh peri      -> gen_peri.py (pins), gen_ips.py (the hard SoC IP, which adds its PLLs, DDR and SoC
#                           blocks), bootloader/build.sh (the on-chip boot loader), fix_peri.py (DDR swizzle and
#                           drive, boot loader, design check, constraints), make_project.py
#   ./build.sh ips [ip]  -> regenerate the IPs only
#   ./build.sh compile   -> synthesis, place and route, bitstream: outflow/tz100_soc.{hex,bit}
#   ./build.sh           -> peri, then compile
set -e
cd "$(dirname "$0")"

EFINITY_SETUP=${EFINITY_SETUP:-$HOME/efinity/2026.1/bin/setup.sh}
JAVA_HOME=${JAVA_HOME:-$HOME/.local/opt/temurin17-jre}
export PATH="$JAVA_HOME/bin:$PATH"
unset NO_PROXY no_proxy   # Efinity's configparser chokes on both no_proxy and NO_PROXY being set
source "$EFINITY_SETUP" > /dev/null

peri() {
    python3 make_project.py           # the IP generator needs the project file
    python3 gen_peri.py
    python3 gen_ips.py hard_soc
    bootloader/build.sh               # the on-chip boot loader, from the BSP the hard SoC IP generates
    python3 fix_peri.py
    python3 make_project.py
}

# the commit built, for the PSU logic's version register (1335): 7 hex digits of its hash, dirty when the tree had
# changes
build_info() {
    local hash dirty=0
    hash=$(git rev-parse HEAD 2>/dev/null | cut -c1-7)
    [ -n "$hash" ] || hash=0000000
    git diff --quiet HEAD -- .. 2>/dev/null || dirty=1
    printf '%s\n' "-- written by build.sh: the commit this bitstream was built from" \
        "package build_info_pkg is" \
        "    constant build_git_hash  : natural := 16#$hash#;" \
        "    constant build_git_dirty : natural := $dirty;" \
        "end package build_info_pkg;" > build_info_pkg.vhd
}

compile() {
    [ -f ip/hard_soc/hard_soc.v ] || { echo "no IPs yet: ./build.sh peri" >&2; exit 1; }
    build_info
    rm -f outflow/tz100_soc.err.log    # Efinity writes it only on errors: no stale one
    python3 make_project.py
    efx_run --prj tz100_soc.xml --output_dir outflow
    ls -l outflow/tz100_soc.hex outflow/tz100_soc.bit
}

case "$1" in
peri) peri ;;
ips) shift; python3 gen_ips.py "$@" ;;
compile) compile ;;
"") peri; compile ;;
*) echo "unknown command: $1" >&2; exit 1 ;;
esac
