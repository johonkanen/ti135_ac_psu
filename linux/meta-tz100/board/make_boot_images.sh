#!/bin/bash
# The card's boot code as one image.
#   make_boot_images.sh <directory with fw_jump.bin, fw_jump.elf, u-boot.bin> <output directory> <nm>
#   flash_boot.bin  OpenSBI and U-Boot as they sit in the SPI flash from 0x600000: fw_jump.bin at 0 (0x600000),
#                   u-boot.bin at 0x80000 (0x680000). The on-chip boot loader copies them to DDR 0x02000000 and
#                   0x02040000 (fpga/tz100_soc boot loader, br2-efinix's bootloaderConfig.h).
#   boot_update.bin flash_boot.bin behind a header, for psud's update page (the boot code over the network: psud
#                   writes its two parts into the boot code's second slot, daemon/src/update.rs)
set -e
in=$1 out=$2 nm=$3
opensbi_size=$(stat -L -c %s "$in/fw_jump.bin")
uboot_size=$(stat -L -c %s "$in/u-boot.bin")
[ "$opensbi_size" -le $((0x80000)) ] || { echo "fw_jump.bin ($opensbi_size B) exceeds its 512 kB partition" >&2; exit 1; }
[ "$uboot_size" -le $((0x100000)) ] || { echo "u-boot.bin ($uboot_size B) exceeds its 1 MB partition" >&2; exit 1; }
# In memory U-Boot starts 256 kB after OpenSBI (0x02040000: the on-chip boot loader's copy and U-Boot's
# CONFIG_TEXT_BASE). OpenSBI's data, its harts' stacks (four of 8 kB) and its heap (48 kB) lie behind its code, at
# the next power of two of the code's size: code over 128 kB (OpenSBI 1.8 and later) puts them on U-Boot.
opensbi_end=$("$nm" "$in/fw_jump.elf" | awk '$3 == "_fw_end" { print $1 }')
[ $((0x$opensbi_end + 4 * 8192 + 0xc000)) -le $((0x02040000)) ] || {
    echo "OpenSBI ends at 0x$opensbi_end, with its stacks and heap past U-Boot's start 0x02040000" >&2; exit 1; }
rm -f "$out/flash_boot.bin"
dd if=/dev/zero bs=1k count=1536 2>/dev/null | tr '\000' '\377' > "$out/flash_boot.bin"
dd if="$in/fw_jump.bin" of="$out/flash_boot.bin" conv=notrunc 2>/dev/null
dd if="$in/u-boot.bin" of="$out/flash_boot.bin" bs=1k seek=512 conv=notrunc 2>/dev/null
echo "flash_boot.bin: OpenSBI $opensbi_size B (ends at 0x$opensbi_end in memory), U-Boot $uboot_size B (write at flash 0x600000)"

# the same for psud's /update (daemon/src/update.rs): "TZ100BOT", the header's size (64), kind 2, the flash address,
# the size and the CRC-32 of flash_boot.bin behind it, little endian
python3 - "$out/flash_boot.bin" "$out/boot_update.bin" <<'EOF'
import struct, sys, zlib
image = open(sys.argv[1], "rb").read().rstrip(b"\xff")
header = struct.pack("<8sIIIII", b"TZ100BOT", 64, 2, 0x600000, len(image), zlib.crc32(image)).ljust(64, b"\0")
open(sys.argv[2], "wb").write(header + image)
print(f"boot_update.bin: {len(image)} bytes, CRC-32 {zlib.crc32(image):08x}")
EOF
