// SPDX-License-Identifier: MIT
//
// The Tz100 card's on-chip boot loader (16 kB at 0xf9000000, in the bitstream as the hard SoC's OCR file): copies
// OpenSBI and U-Boot from the SPI flash to DDR and starts OpenSBI on every hart. The flash layout and the load
// addresses are br2-efinix's for the RV32 hard SoC (boards/efinix/common/bootloaderConfig.h), which OpenSBI's
// platform (FW_TEXT_START 0x02000000, FW_JUMP_ADDR 0x02040000) and U-Boot (TEXT_BASE 0x02040000) expect:
//   flash 0x600000 OpenSBI (fw_jump.bin, up to 256 kB) -> 0x02000000
//   flash 0x680000 U-Boot  (u-boot.bin,  up to 768 kB) -> 0x02040000
// That is the boot code's slot A. The application FPGA image takes slot B (flash 0xe10000) when it holds a
// whole boot code, the golden image always slot A: boot_slot.h, which also says why.
// Built by build.sh with Efinix's standalone BSP (efx_hard_soc's embedded_sw), replacing its bootloaderConfig.h.
// The legacy BSP (spiFlash_init/spiFlash_f2m): Efinity 2026.2 generates it for HP32_MODEL 0 (gen_ips.py), and its
// new HAL (HAL_V1.0) only for the HP32 map.
#pragma once

#include "bsp.h"
#include "io.h"
#include "start.h"
#include "spiFlash.h"
#include "boot_slot.h"

#define SPI                     SYSTEM_SPI_0_IO_CTRL
#define SPI_CS                  0
#define OPENSBI_MEMORY          0x02000000
#define UBOOT_MEMORY            0x02040000
#define UART_0_SAMPLE_PER_BAUD  8
#define UART_0_BAUD_RATE        115200

static void configure_uart(void)
{
    Uart_Config uart0;
    uart0.dataLength = BITS_8;
    uart0.parity = NONE;
    uart0.stop = ONE;
    uart0.clockDivider = BSP_CLINT_HZ / (UART_0_BAUD_RATE * UART_0_SAMPLE_PER_BAUD) - 1;
    uart_applyConfig(BSP_UART_TERMINAL, &uart0);
}

void bspMain(void)
{
    configure_uart();
    bsp_printf_s("\r\nTz100 card boot loader, built " __DATE__ " " __TIME__ "\r\n");
    spiFlash_init(SPI, SPI_CS);
    spiFlash_wake(SPI, SPI_CS);
    // slot B's header only on the application image; it is read into the page that then takes the record
    // for Linux (the DDR is up: the copies below go there too)
    volatile u32 *info = (volatile u32 *)BOOT_INFO_MEMORY;
    unsigned header[BOOT_B_HEADER_WORDS];
    u32 role = read_u32(BOOT_ROLE_REGISTER);
    for (int i = 0; i < BOOT_B_HEADER_WORDS; i++)
        header[i] = 0xffffffff;
    if (role == BOOT_ROLE_APPLICATION) {
        spiFlash_f2m(SPI, SPI_CS, BOOT_B_FLASH, BOOT_INFO_MEMORY, 4 * BOOT_B_HEADER_WORDS);
        for (int i = 0; i < BOOT_B_HEADER_WORDS; i++)
            header[i] = info[i];
    }
    struct boot_choice boot = boot_choose(role, header);
    info[0] = BOOT_INFO_MAGIC;
    info[1] = 1;
    info[2] = boot.slot;
    info[3] = boot.reason;
    info[4] = boot.opensbi_size;
    info[5] = boot.uboot_size;
    info[6] = boot.crc;
    if (boot.slot == BOOT_SLOT_B)
        bsp_printf_s("boot code: slot B (flash 0xe10000)\r\n");
    else if (boot.reason == BOOT_REASON_B_EMPTY)
        bsp_printf_s("boot code: slot A (flash 0x600000), no boot code in slot B\r\n");
    else
        bsp_printf_s("boot code: slot A (flash 0x600000), the golden image\r\n");
    spiFlash_f2m(SPI, SPI_CS, boot.opensbi_flash, OPENSBI_MEMORY, boot.opensbi_size);
    spiFlash_f2m(SPI, SPI_CS, boot.uboot_flash, UBOOT_MEMORY, boot.uboot_size);
    bsp_printf_s("starting OpenSBI\r\n");
    void (*userMain)(u32, u32, u32) = (void (*)(u32, u32, u32))OPENSBI_MEMORY;
#ifdef SMP
    smp_unlock(userMain);
#endif
    userMain(0, 0, 0);
}
