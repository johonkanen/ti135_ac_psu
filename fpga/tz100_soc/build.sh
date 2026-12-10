#!/bin/bash
# The Tz100 card's SoC design (hard RISC-V for Linux), from scripts:
#   ./build.sh peri      -> gen_peri.py (pins), gen_ips.py (the hard SoC IP, which adds its PLLs, DDR and SoC
#                           blocks), bootloader/build.sh (the on-chip boot loader), fix_peri.py (DDR swizzle and
#                           drive, boot loader, design check, constraints), make_project.py
#   ./build.sh ips [ip]  -> regenerate the IPs only
#   ./build.sh compile   -> synthesis, place and route, bitstream of the application image: images/application.*
#   ./build.sh golden    -> the same for the golden image: images/golden.{hex,bit}
#   ./build.sh images    -> make_images.py: images/flash.hex (both images and the state record, for
#                           bringup/flash.sh) and images/application_update.bin (for psud's /update)
#   ./build.sh both      -> both images at once, then images
#   ./build.sh           -> peri, then both
# The chip: FPGA_DEVICE=ti135 (default, Ti135N484 C4) or tz100 (Tz100N484 C3), fpga_device.py. peri generates for it and
# records it in device.txt; every other command builds for the recorded chip (FPGA_DEVICE, if given, must match:
# FPGA_DEVICE=tz100 ./build.sh switches). The images carry it in images/device.txt for bringup/flash.sh.
# The two images are the same design, built as golden (flash 0, loaded at power-up, written only over JTAG) or
# application (flash 0x800000, replaced over the network): fpga/psu/remote_update, daemon/src/update.rs.
set -e
cd "$(dirname "$0")"

EFINITY_SETUP=${EFINITY_SETUP:-$HOME/efinity/2026.2/bin/setup.sh}
JAVA_HOME=${JAVA_HOME:-$HOME/.local/opt/temurin17-jre}
export PATH="$JAVA_HOME/bin:$PATH"
unset NO_PROXY no_proxy   # Efinity's configparser chokes on both no_proxy and NO_PROXY being set
source "$EFINITY_SETUP" > /dev/null

# the chip: peri (and the full build) take FPGA_DEVICE or the default and record it; the rest use the recorded one
case "$1" in
peri|"")
    export FPGA_DEVICE=${FPGA_DEVICE:-ti135}
    python3 fpga_device.py > /dev/null
    echo "$FPGA_DEVICE" > device.txt ;;
*)
    [ -f device.txt ] || { echo "no device.txt: ./build.sh peri first" >&2; exit 1; }
    recorded=$(cat device.txt)
    if [ -n "$FPGA_DEVICE" ] && [ "$FPGA_DEVICE" != "$recorded" ]; then
        echo "the IPs and interface are for $recorded: FPGA_DEVICE=$FPGA_DEVICE ./build.sh peri (or ./build.sh) first" >&2
        exit 1
    fi
    export FPGA_DEVICE=$recorded ;;
esac
echo "$(python3 fpga_device.py)"

peri() {
    python3 make_project.py           # the IP generator needs the project file
    python3 gen_peri.py
    python3 gen_ips.py hard_soc
    bootloader/build.sh               # the on-chip boot loader, from the BSP the hard SoC IP generates
    python3 fix_peri.py
    python3 make_project.py
}

# the image of a role (fpga/psu/remote_update): its build_info_pkg (the commit built, for the version register 1335:
# 7 hex digits of its hash, dirty when the tree had changes; the role; the application's fallback time), its
# interface file and project (make_project.py)
# Linux and psud up and the network working within this, or the application image goes back to golden. psud
# serves about 9 s after the image's start and confirms a new image 5 s after its gateway answered
# (daemon/src/update.rs); 180 s until 2026-12-10, when only a request served counted.
FALLBACK_SECONDS=30
project_of() {
    local role=$1 number=0 fallback=0 hash dirty=0
    [ "$role" = application ] && { number=1; fallback=$FALLBACK_SECONDS; }
    hash=$(git rev-parse HEAD 2>/dev/null | cut -c1-7)
    [ -n "$hash" ] || hash=0000000
    git diff --quiet HEAD -- .. 2>/dev/null || dirty=1
    printf '%s\n' "-- written by build.sh: the image this bitstream is and the commit it was built from" \
        "package build_info_pkg is" \
        "    constant build_git_hash  : natural := 16#$hash#;" \
        "    constant build_git_dirty : natural := $dirty;" \
        "    constant image_role : natural := $number;  -- $role" \
        "    constant image_fallback_seconds : natural := $fallback;" \
        "end package build_info_pkg;" > "build_info_pkg_$role.vhd"
    sed -e "s/name=\"tz100_soc\"/name=\"tz100_soc_$role\"/" tz100_soc.peri.xml > "tz100_soc_$role.peri.xml"
    python3 make_project.py "$role"
}

compile() {
    local role=$1
    [ -f ip/hard_soc/hard_soc.v ] || { echo "no IPs yet: ./build.sh peri" >&2; exit 1; }
    project_of "$role"
    rm -f "outflow_$role/tz100_soc_$role.err.log"    # Efinity writes it only on errors: no stale one
    efx_run --prj "tz100_soc_$role.xml" --output_dir "outflow_$role"
    mkdir -p images
    cp "outflow_$role/tz100_soc_$role.hex" "images/$role.hex"
    cp "outflow_$role/tz100_soc_$role.bit" "images/$role.bit"
    cp device.txt images/device.txt
    ls -l "images/$role.hex" "images/$role.bit"
}

# both roles at once, each in its own log
compile_both() {
    local start status=0 golden application
    start=$(date +%s)
    compile golden > build_golden.log 2>&1 & golden=$!
    compile application > build_application.log 2>&1 & application=$!
    wait $golden || { echo "the golden image failed: build_golden.log" >&2; status=1; }
    wait $application || { echo "the application image failed: build_application.log" >&2; status=1; }
    [ $status = 0 ] || exit 1
    echo "both images in $(( $(date +%s) - start )) s"
}

case "$1" in
peri) peri ;;
ips) shift; python3 gen_ips.py "$@" ;;
compile) compile application ;;
golden) compile golden ;;
both) compile_both; python3 make_images.py ;;
images) python3 make_images.py ;;
"") peri; compile_both; python3 make_images.py ;;
*) echo "unknown command: $1" >&2; exit 1 ;;
esac
