#!/bin/bash
# Builds the on-chip boot loader (bootloaderConfig.h) with Efinix's standalone BSP from the hard SoC IP's generated
# embedded_sw: its bootloader project, this directory's bootloaderConfig.h, into build/bootloader.hex. gen_ips.py
# gives the hex to the hard SoC (APP_OVERWRITE) once it exists.
# Compiler: the Zephyr SDK's riscv64-zephyr-elf (RV32 multilibs, picolibc), RV32IMAC/ilp32 (no floating point
# here); RISCV_BIN overrides it. BOOTLOADER_CONFIG names another bootloaderConfig.h (a bring-up test, JTAG only).
set -e
here="$(cd "$(dirname "$0")" && pwd)"
sw="$here/../embedded_sw/efx_hard_soc"
[ -d "$sw/software/standalone/bootloader" ] || { echo "no $sw: generate the hard SoC IP first (../build.sh peri)" >&2; exit 1; }
RISCV_BIN="${RISCV_BIN:-$HOME/zephyr-sdk-1.0.1/gnu/riscv64-zephyr-elf/bin/riscv64-zephyr-elf-}"

work="$here/build/work"
rm -rf "$work"
mkdir -p "$work"
cp -r "$sw/bsp" "$work/"
mkdir -p "$work/software"
cp -r "$sw/software/standalone" "$work/software/"
cp "${BOOTLOADER_CONFIG:-$here/bootloaderConfig.h}" "$work/software/standalone/bootloader/src/bootloaderConfig.h"
# the choice between the boot code's two slots, tried on the PC first
cc -Wall -o "$here/build/test_boot_slot" "$here/test_boot_slot.c" && "$here/build/test_boot_slot"
cp "$here/boot_slot.h" "$work/software/standalone/bootloader/src/boot_slot.h"
# the BSP links with -specs=nosys.specs (newlib); the Zephyr SDK has picolibc, whose libc.a the BSP's -lc takes:
# an empty spec file (picolibc.specs would bring its own linker script)
printf '# nosys.specs: empty, picolibc through -lc\n' > "$work/software/standalone/common/nosys.specs"
# and nano.specs (newlib nano, which 2026.2's makefile asks for): empty as well
printf '# nano.specs: empty, picolibc through -lc\n' > "$work/software/standalone/common/nano.specs"
# and its syscalls.c is newlib's stubs, which picolibc does not use (the boot loader calls no libc I/O)
printf '/* newlib syscall stubs: not used with picolibc */\n' > "$work/software/standalone/common/syscalls.c"
# the linker script as gcc's own -T (through -Wl the Zephyr toolchain adds its default script as well)
sed -i 's/-Wl,-Bstatic,-T,$(LDSCRIPT),/-T $(LDSCRIPT) -Wl,-Bstatic,/' "$work/software/standalone/common/standalone.mk"

# the on-chip RAM's linker script (0xf9000000, 16 kB): 2026.2's bootloader makefile names the application's
sed -i 's|^LDSCRIPT *=.*|LDSCRIPT=${BSP_PATH}/linker/bootloader.ld|' "$work/software/standalone/bootloader/makefile"
make -C "$work/software/standalone/bootloader" BSP=efinix/EfxSapphireSoc RISCV_BIN="$RISCV_BIN" \
    RV_F=no RV_D=no DEBUG=no OBJDIR=build CFLAGS_ARGS="-B$work/software/standalone/common/" \
    U_LDFLAGS="-B$work/software/standalone/common/"
cp "$work/software/standalone/bootloader/build/bootloader."{elf,map} "$here/build/"
# Intel hex for the hard SoC's on-chip RAM (APP_OVERWRITE_PATH); 2026.2's makefile no longer makes it
"${RISCV_BIN}objcopy" -O ihex "$here/build/bootloader.elf" "$here/build/bootloader.hex"
"${RISCV_BIN}size" "$here/build/bootloader.elf"
echo "$here/build/bootloader.hex"
