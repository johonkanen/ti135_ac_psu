#!/bin/bash
# Buildroot post-image script of the Tz100 card (BINARIES_DIR = output/images):
#   emmc.img        the eMMC image (genimage.cfg): the MBR (slots A and B, data) and slot A, cut after slot A's
#                   root filesystem (slot B and the data partition are only in the table)
#   emmc.img.gz     the same compressed, for U-Boot: tftpboot, then gzwrite to the eMMC (BRINGUP.md step 6)
#   update.raucb    the RAUC bundle of this build (the root filesystem, with the kernel in /boot), signed with the
#                   development key (linux/rauc_keys.sh; RAUC_KEY and RAUC_CERT override it): installed into the
#                   inactive slot over the network (psud's update page, or rauc install on the card)
#   boot_update.bin flash_boot.bin behind a header, for psud's update page (the boot code over the network: psud
#                   writes its two parts into the boot code's second slot, daemon/src/update.rs)
#   flash_boot.bin  OpenSBI and U-Boot as they sit in the SPI flash from 0x600000: fw_jump.bin at 0 (0x600000),
#                   u-boot.bin at 0x80000 (0x680000). The on-chip boot loader copies them to DDR 0x02000000 and
#                   0x02040000 (fpga/tz100_soc boot loader, br2-efinix's bootloaderConfig.h).
set -e
BOARD_DIR="$(dirname "$0")"
LINUX_DIR="$(realpath "$BOARD_DIR/../../..")"

rm -rf "${BUILD_DIR}/genimage.tmp"
genimage --rootpath "${TARGET_DIR}" --tmppath "${BUILD_DIR}/genimage.tmp" --inputpath "${BINARIES_DIR}" \
         --outputpath "${BINARIES_DIR}" --config "${BOARD_DIR}/genimage.cfg"
# slot A starts at 16 MiB (genimage.cfg): keep the table and slot A's file system, drop the empty rest
rootfs_size=$(stat -L -c %s "${BINARIES_DIR}/rootfs.ext4")   # a symlink to rootfs.ext2
truncate -s $((16 * 1024 * 1024 + rootfs_size)) "${BINARIES_DIR}/emmc.img"
gzip -kf "${BINARIES_DIR}/emmc.img"
echo "emmc.img: $(( $(stat -c %s "${BINARIES_DIR}/emmc.img") / 1048576 )) MiB (table and slot A)"

# the RAUC bundle
key="${RAUC_KEY:-$LINUX_DIR/keys/development.key.pem}"
cert="${RAUC_CERT:-$BOARD_DIR/rauc/keyring.pem}"
[ -f "$key" ] || { echo "no RAUC signing key $key: linux/rauc_keys.sh (or RAUC_KEY)" >&2; exit 1; }
version="$(git -C "$LINUX_DIR" describe --always --dirty 2>/dev/null || echo unknown)"
bundle_dir="${BUILD_DIR}/rauc-bundle"
rm -rf "$bundle_dir" "${BINARIES_DIR}/update.raucb"
mkdir -p "$bundle_dir"
cp -L "${BINARIES_DIR}/rootfs.ext4" "$bundle_dir/rootfs.ext4"
cat > "$bundle_dir/manifest.raucm" <<MANIFEST
[update]
compatible=tz100-psu
version=$version
description=Tz100 card Linux, built $(date -u +%Y-%m-%dT%H:%MZ)

[bundle]
format=verity

[image.rootfs]
filename=rootfs.ext4
MANIFEST
"${HOST_DIR}/bin/rauc" bundle --cert="$cert" --key="$key" "$bundle_dir" "${BINARIES_DIR}/update.raucb"
echo "update.raucb: $(( $(stat -c %s "${BINARIES_DIR}/update.raucb") / 1048576 )) MiB, version $version"

opensbi_size=$(stat -c %s "${BINARIES_DIR}/fw_jump.bin")
uboot_size=$(stat -c %s "${BINARIES_DIR}/u-boot.bin")
[ "$opensbi_size" -le $((0x80000)) ] || { echo "fw_jump.bin ($opensbi_size B) exceeds its 512 kB partition" >&2; exit 1; }
[ "$uboot_size" -le $((0x100000)) ] || { echo "u-boot.bin ($uboot_size B) exceeds its 1 MB partition" >&2; exit 1; }
# In memory U-Boot starts 256 kB after OpenSBI (0x02040000: the on-chip boot loader's copy and U-Boot's
# CONFIG_TEXT_BASE). OpenSBI's data, its harts' stacks (four of 8 kB) and its heap (48 kB) lie behind its code, at
# the next power of two of the code's size: code over 128 kB (OpenSBI 1.8 and later) puts them on U-Boot.
opensbi_end=$("${HOST_DIR}/bin/riscv32-buildroot-linux-gnu-nm" "${BINARIES_DIR}/fw_jump.elf" | awk '$3 == "_fw_end" { print $1 }')
[ $((0x$opensbi_end + 4 * 8192 + 0xc000)) -le $((0x02040000)) ] || {
    echo "OpenSBI ends at 0x$opensbi_end, with its stacks and heap past U-Boot's start 0x02040000" >&2; exit 1; }
rm -f "${BINARIES_DIR}/flash_boot.bin"
dd if=/dev/zero bs=1k count=1536 2>/dev/null | tr '\000' '\377' > "${BINARIES_DIR}/flash_boot.bin"
dd if="${BINARIES_DIR}/fw_jump.bin" of="${BINARIES_DIR}/flash_boot.bin" conv=notrunc 2>/dev/null
dd if="${BINARIES_DIR}/u-boot.bin" of="${BINARIES_DIR}/flash_boot.bin" bs=1k seek=512 conv=notrunc 2>/dev/null
echo "flash_boot.bin: OpenSBI $opensbi_size B (ends at 0x$opensbi_end in memory), U-Boot $uboot_size B (write at flash 0x600000)"

# the same for psud's /update (daemon/src/update.rs): "TZ100BOT", the header's size (64), kind 2, the flash address,
# the size and the CRC-32 of flash_boot.bin behind it, little endian
python3 - "${BINARIES_DIR}/flash_boot.bin" "${BINARIES_DIR}/boot_update.bin" <<'EOF'
import struct, sys, zlib
image = open(sys.argv[1], "rb").read().rstrip(b"\xff")
header = struct.pack("<8sIIIII", b"TZ100BOT", 64, 2, 0x600000, len(image), zlib.crc32(image)).ljust(64, b"\0")
open(sys.argv[2], "wb").write(header + image)
print(f"boot_update.bin: {len(image)} bytes, CRC-32 {zlib.crc32(image):08x}")
EOF
