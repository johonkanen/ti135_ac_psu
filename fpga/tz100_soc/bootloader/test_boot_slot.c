// SPDX-License-Identifier: MIT
// boot_slot.h on the PC (build.sh runs it before the boot loader is built): which slot for which role and header.
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "boot_slot.h"

static void header_of(unsigned *h, unsigned opensbi, unsigned uboot, unsigned crc)
{
    h[0] = BOOT_B_MAGIC_0; h[1] = BOOT_B_MAGIC_1; h[2] = opensbi; h[3] = uboot; h[4] = crc;
    h[5] = boot_b_check(h);
}

int main(void)
{
    unsigned h[BOOT_B_HEADER_WORDS], erased[BOOT_B_HEADER_WORDS];
    struct boot_choice c;
    memset(erased, 0xff, sizeof erased);
    assert(memcmp("TZ100BTB", (unsigned[]){ BOOT_B_MAGIC_0, BOOT_B_MAGIC_1 }, 8) == 0);
    assert(memcmp("TZBI", (unsigned[]){ BOOT_INFO_MAGIC }, 4) == 0);
    header_of(h, 133884, 623288, 0x087c09d7);

    // the golden image and a design without remote_update: slot A whatever slot B holds
    c = boot_choose(0x52550000u, h);
    assert(c.slot == BOOT_SLOT_A && c.reason == BOOT_REASON_GOLDEN && c.opensbi_flash == 0x600000
           && c.opensbi_size == 0x40000 && c.uboot_flash == 0x680000 && c.uboot_size == 0xc0000);
    assert(boot_choose(0, h).slot == BOOT_SLOT_A && boot_choose(0xffffffffu, h).slot == BOOT_SLOT_A);

    // the application image: slot B with a whole header, in the sizes it gives (to a word)
    c = boot_choose(BOOT_ROLE_APPLICATION, h);
    assert(c.slot == BOOT_SLOT_B && c.reason == BOOT_REASON_B_VALID && c.opensbi_flash == 0xe11000
           && c.opensbi_size == 133884 && c.uboot_flash == 0xe51000 && c.uboot_size == 623288 && c.crc == 0x087c09d7);
    header_of(h, 133885, 623289, 1);
    c = boot_choose(BOOT_ROLE_APPLICATION, h);
    assert(c.opensbi_size == 133888 && c.uboot_size == 623292);

    // an erased slot, an erased or half written header, sizes that do not fit: slot A
    c = boot_choose(BOOT_ROLE_APPLICATION, erased);
    assert(c.slot == BOOT_SLOT_A && c.reason == BOOT_REASON_B_EMPTY && c.uboot_size == 0xc0000);
    for (int word = 0; word < BOOT_B_HEADER_WORDS; word++) {
        header_of(h, 133884, 623288, 7);
        h[word] = 0xffffffffu;                   // not written yet
        assert(boot_choose(BOOT_ROLE_APPLICATION, h).slot == BOOT_SLOT_A);
        header_of(h, 133884, 623288, 7);
        h[word] ^= 0x100;                        // a wrong bit
        assert(boot_choose(BOOT_ROLE_APPLICATION, h).slot == BOOT_SLOT_A);
    }
    header_of(h, BOOT_OPENSBI_MAX + 4, 623288, 7);
    assert(boot_choose(BOOT_ROLE_APPLICATION, h).slot == BOOT_SLOT_A);
    header_of(h, 133884, BOOT_B_UBOOT_MAX + 4, 7);
    assert(boot_choose(BOOT_ROLE_APPLICATION, h).slot == BOOT_SLOT_A);
    header_of(h, 100, 623288, 7);
    assert(boot_choose(BOOT_ROLE_APPLICATION, h).slot == BOOT_SLOT_A);
    header_of(h, BOOT_OPENSBI_MAX, BOOT_B_UBOOT_MAX, 7);
    assert(boot_choose(BOOT_ROLE_APPLICATION, h).slot == BOOT_SLOT_B);
    assert(BOOT_B_UBOOT_OFFSET + BOOT_B_UBOOT_MAX == 0x1f0000 && BOOT_B_OPENSBI_OFFSET + BOOT_OPENSBI_MAX == BOOT_B_UBOOT_OFFSET);
    puts("boot_slot.h: slot A for the golden image and for an empty or broken slot B, slot B otherwise");
    return 0;
}
