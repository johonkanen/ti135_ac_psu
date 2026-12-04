// SPDX-License-Identifier: MIT
//
// The Tz100 card's on-chip boot loader (16 kB at 0xf9000000, in the bitstream as the hard SoC's OCR file): copies
// OpenSBI and U-Boot from the SPI flash to DDR and starts OpenSBI on every hart. The flash layout and the load
// addresses are br2-efinix's for the RV32 hard SoC (boards/efinix/common/bootloaderConfig.h), which OpenSBI's
// platform (FW_TEXT_START 0x02000000, FW_JUMP_ADDR 0x02040000) and U-Boot (TEXT_BASE 0x02040000) expect:
//   flash 0x600000 OpenSBI (fw_jump.bin, up to 256 kB) -> 0x02000000
//   flash 0x680000 U-Boot  (u-boot.bin,  up to 768 kB) -> 0x02040000
// Built by build.sh with Efinix's standalone BSP (efx_hard_soc's embedded_sw), replacing its bootloaderConfig.h.
// The legacy BSP (spiFlash_init/spiFlash_f2m): Efinity 2026.2 generates it for HP32_MODEL 0 (gen_ips.py), and its
// new HAL (HAL_V1.0) only for the HP32 map.
#pragma once

#include "bsp.h"
#include "io.h"
#include "start.h"
#include "spiFlash.h"

#define SPI                     SYSTEM_SPI_0_IO_CTRL
#define SPI_CS                  0
#define OPENSBI_FLASH           0x00600000
#define OPENSBI_MEMORY          0x02000000
#define OPENSBI_SIZE            0x00040000
#define UBOOT_FLASH             0x00680000
#define UBOOT_MEMORY            0x02040000
#define UBOOT_SIZE              0x000C0000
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
    bsp_printf_s("OpenSBI: flash 0x600000 -> 0x02000000\r\n");
    spiFlash_f2m(SPI, SPI_CS, OPENSBI_FLASH, OPENSBI_MEMORY, OPENSBI_SIZE);
    bsp_printf_s("U-Boot: flash 0x680000 -> 0x02040000\r\n");
    spiFlash_f2m(SPI, SPI_CS, UBOOT_FLASH, UBOOT_MEMORY, UBOOT_SIZE);
    bsp_printf_s("starting OpenSBI\r\n");
    void (*userMain)(u32, u32, u32) = (void (*)(u32, u32, u32))OPENSBI_MEMORY;
#ifdef SMP
    smp_unlock(userMain);
#endif
    userMain(0, 0, 0);
}
