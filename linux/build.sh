#!/bin/bash
# Linux for the Tz100 card: Buildroot 2026.11 (linux/buildroot) with the external tree br2-tz100 (the card) and
# files of br2-efinix (Efinix's patches and common configs). br2-efinix is made for Buildroot 2025.02 and is not
# used as an external tree itself (its uthash package is defined again by a newer Buildroot, which stops the
# build): the card's configuration names its files through BR2_EXTERNAL_EFINIX_PATH, set here.
#   ./build.sh            configure (if needed) and build -> output/images/ (psud always built again)
#   ./build.sh config     configure only (tz100_psu_defconfig)
#   ./build.sh <target>   any Buildroot target, e.g. linux-rebuild, uboot-menuconfig, savedefconfig
# Images (output/images): emmc.img (eMMC: FAT boot partition with Image and linux.dtb, ext4 root),
# flash_boot.bin (OpenSBI + U-Boot for SPI flash 0x600000), rootfs.cpio.uboot (initramfs for the first
# programming), fw_jump.bin, u-boot.bin, Image, linux.dtb.
set -e
here="$(cd "$(dirname "$0")" && pwd)"
O="${O:-$here/output}"
# Buildroot refuses a PATH with spaces: under WSL, drop the Windows directories
PATH="$(printf '%s' "$PATH" | tr ':' '\n' | grep -v -e '[[:space:]]' -e '^/mnt/' | paste -sd: -)"
export PATH
make_br() { make -C "$here/buildroot" O="$O" BR2_EXTERNAL="$here/br2-tz100" BR2_EXTERNAL_EFINIX_PATH="$here/br2-efinix" "$@"; }

case "$1" in
config) make_br tz100_psu_defconfig ;;
"")
    [ -f "$O/.config" ] || make_br tz100_psu_defconfig
    # psud is built from the repository's daemon/ in place (a local package): Buildroot does not see its changes,
    # so it is built again every time (seconds when nothing changed)
    [ -d "$O/build/psud-local" ] && make_br psud-rebuild
    make_br
    ;;
*) make_br "$@" ;;
esac
