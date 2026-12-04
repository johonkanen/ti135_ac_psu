#!/bin/bash
# Buildroot post-image script of the Tz100 card (BINARIES_DIR = output/images):
#   emmc.img        the eMMC image (genimage.cfg): FAT boot partition (Image, linux.dtb) and the root filesystem
#   emmc.img.gz     the same compressed, for U-Boot: tftpboot, then gzwrite to the eMMC (BRINGUP.md step 6)
#   flash_boot.bin  OpenSBI and U-Boot as they sit in the SPI flash from 0x600000: fw_jump.bin at 0 (0x600000),
#                   u-boot.bin at 0x80000 (0x680000). The on-chip boot loader copies them to DDR 0x02000000 and
#                   0x02040000 (fpga/tz100_soc boot loader, br2-efinix's bootloaderConfig.h).
set -e
BOARD_DIR="$(dirname "$0")"

rm -rf "${BUILD_DIR}/genimage.tmp"
genimage --rootpath "${TARGET_DIR}" --tmppath "${BUILD_DIR}/genimage.tmp" --inputpath "${BINARIES_DIR}" \
         --outputpath "${BINARIES_DIR}" --config "${BOARD_DIR}/genimage.cfg"
gzip -kf "${BINARIES_DIR}/emmc.img"

opensbi_size=$(stat -c %s "${BINARIES_DIR}/fw_jump.bin")
uboot_size=$(stat -c %s "${BINARIES_DIR}/u-boot.bin")
[ "$opensbi_size" -le $((0x80000)) ] || { echo "fw_jump.bin ($opensbi_size B) exceeds its 512 kB partition" >&2; exit 1; }
[ "$uboot_size" -le $((0x100000)) ] || { echo "u-boot.bin ($uboot_size B) exceeds its 1 MB partition" >&2; exit 1; }
rm -f "${BINARIES_DIR}/flash_boot.bin"
dd if=/dev/zero bs=1k count=1536 2>/dev/null | tr '\000' '\377' > "${BINARIES_DIR}/flash_boot.bin"
dd if="${BINARIES_DIR}/fw_jump.bin" of="${BINARIES_DIR}/flash_boot.bin" conv=notrunc 2>/dev/null
dd if="${BINARIES_DIR}/u-boot.bin" of="${BINARIES_DIR}/flash_boot.bin" bs=1k seek=512 conv=notrunc 2>/dev/null
echo "flash_boot.bin: OpenSBI $opensbi_size B, U-Boot $uboot_size B (write at flash 0x600000)"
