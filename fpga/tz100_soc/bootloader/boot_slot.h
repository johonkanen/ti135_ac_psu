// SPDX-License-Identifier: MIT
//
// Which copy of the boot code (OpenSBI and U-Boot) the on-chip boot loader takes: the card's SPI flash holds two.
//
//   slot A  0x600000 OpenSBI, 0x680000 U-Boot: as br2-efinix lays them out, each copied whole (256 kB, 768 kB).
//           The golden FPGA image always takes it. Written at the bench only (bringup/flash.sh).
//   slot B  0xe10000 (the partition boot_b): a header, OpenSBI at +0x1000, U-Boot at +0x41000, each copied in the
//           size the header gives. The application FPGA image takes it when its header is whole; psud writes
//           it over the network (daemon/src/update.rs: the header erased first and written last).
//
// A boot code in slot B that does not start Linux leaves the application image's fallback timer running
// (fpga/psu/remote_update): the FPGA reloads the golden image, whose boot loader takes slot A. So a boot code
// installed over the network cannot leave a card that needs JTAG.
//
// The role comes from remote_update's register 800 (0x5255_00RR at 0xe8100c80, RR 1 the application image); any
// other value, as from a design without remote_update, is slot A.
//
// What was taken is left for Linux in a page of the DDR that the device tree keeps free (boot_info, linux.dts):
// psud reads it (daemon/src/update.rs, BootInfo) to know that this image's boot loader takes slot B at all.
//
// No libc and no I/O here: build.sh's test compiles this file on the PC.
#pragma once

#define BOOT_ROLE_REGISTER      0xe8100c80u
#define BOOT_ROLE_APPLICATION   0x52550001u

#define BOOT_A_OPENSBI_FLASH    0x00600000u
#define BOOT_A_UBOOT_FLASH      0x00680000u
#define BOOT_OPENSBI_MAX        0x00040000u     // U-Boot's place in the memory starts there
#define BOOT_A_UBOOT_SIZE       0x000C0000u

#define BOOT_B_FLASH            0x00e10000u
#define BOOT_B_OPENSBI_OFFSET   0x00001000u
#define BOOT_B_UBOOT_OFFSET     0x00041000u
#define BOOT_B_UBOOT_MAX        0x001af000u     // to the partition's end (0x1f0000)
#define BOOT_B_MAGIC_0          0x30315a54u     // "TZ100BTB", little endian
#define BOOT_B_MAGIC_1          0x42544230u
#define BOOT_B_HEADER_WORDS     6               // magic, magic, OpenSBI's size, U-Boot's size, CRC-32, check
#define BOOT_MINIMUM            1024u

#define BOOT_INFO_MEMORY        0x1edff000u     // linux.dts: reserved-memory boot_info
#define BOOT_INFO_MAGIC         0x49425a54u     // "TZBI"
#define BOOT_INFO_WORDS         7               // magic, version 1, slot, reason, OpenSBI's size, U-Boot's size, CRC-32

enum { BOOT_SLOT_A = 0, BOOT_SLOT_B = 1 };
enum { BOOT_REASON_GOLDEN = 0, BOOT_REASON_B_VALID = 1, BOOT_REASON_B_EMPTY = 2 };

struct boot_choice {
    unsigned slot, reason;
    unsigned opensbi_flash, opensbi_size;
    unsigned uboot_flash, uboot_size;
    unsigned crc;       // slot B: the CRC-32 its header carries (psud's, of the file installed); slot A: 0
};

// the check word of slot B's header: the other five folded and inverted, so that neither an erased header
// (all ones) nor a half written one passes
static inline unsigned boot_b_check(const unsigned *header)
{
    return ~(header[0] ^ header[1] ^ header[2] ^ header[3] ^ header[4]);
}

static inline int boot_b_valid(const unsigned *header)
{
    return header[0] == BOOT_B_MAGIC_0 && header[1] == BOOT_B_MAGIC_1
        && header[2] >= BOOT_MINIMUM && header[2] <= BOOT_OPENSBI_MAX
        && header[3] >= BOOT_MINIMUM && header[3] <= BOOT_B_UBOOT_MAX
        && header[5] == boot_b_check(header);
}

// role: the role register's word; header: slot B's first BOOT_B_HEADER_WORDS words (read only when the role is
// the application image's: pass anything otherwise)
static inline struct boot_choice boot_choose(unsigned role, const unsigned *header)
{
    struct boot_choice c = { BOOT_SLOT_A, BOOT_REASON_GOLDEN, BOOT_A_OPENSBI_FLASH, BOOT_OPENSBI_MAX,
                             BOOT_A_UBOOT_FLASH, BOOT_A_UBOOT_SIZE, 0 };
    if (role != BOOT_ROLE_APPLICATION)
        return c;
    if (!boot_b_valid(header)) {
        c.reason = BOOT_REASON_B_EMPTY;
        return c;
    }
    c.slot = BOOT_SLOT_B;
    c.reason = BOOT_REASON_B_VALID;
    c.opensbi_flash = BOOT_B_FLASH + BOOT_B_OPENSBI_OFFSET;
    c.opensbi_size = (header[2] + 3u) & ~3u;
    c.uboot_flash = BOOT_B_FLASH + BOOT_B_UBOOT_OFFSET;
    c.uboot_size = (header[3] + 3u) & ~3u;
    c.crc = header[4];
    return c;
}
