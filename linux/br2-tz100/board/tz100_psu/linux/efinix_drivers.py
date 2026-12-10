#!/usr/bin/env python3
"""Efinix's kernel drivers out of br2-efinix's patches for Linux 6.6, for a newer kernel.

    efinix_drivers.py <br2-efinix>/patches/linux/6.6 <output directory>

Each patch adds a driver's files and a few lines to the kernel's Kconfig files and Makefiles (the UART's also to
serial_core.h). The added lines do not apply to a newer kernel, the drivers' own files do: this writes each patch
of PATCHES without its changes to Kconfig files, Makefiles and serial_core.h. The card's patches (patches/) add
those lines for the kernel in use and bring the drivers to its interfaces. br2-tz100/external.mk runs this.
Not taken: 0005 (SDHCI), 0009 (DMA), 0010 (frame buffer), 0012 (the IPI for AMP): not used on the card; 0011
(cpuinfo's extra lines): does not apply.
"""
import os
import re
import sys

PATCHES = [
    "0001-driver-tty-add-serial-spinal-uart-driver.patch",
    "0002-drivers-spi-add-spi-spinal-lib-driver.patch",
    "0003-drivers-add-spinal-lib-gpio-driver.patch",
    "0006-drivers-add-efinix-tsemac-driver.patch",
    "0007-drivers-add-efinix-watchdog-driver.patch",
    "0008-mmc-Add-Efinix-eMMC-driver.patch",
    "0013-mmc-host-efx_emmc-support-eMMC-v1.3.patch",
]
# the kernel's own files: left to the card's patches. A driver's own Kconfig or Makefile (in a directory the
# patch creates) is a new file and is kept.
LEFT_OUT = re.compile(r"(^|/)(Kconfig|Makefile)$|^include/uapi/linux/serial_core\.h$")


def main(source, output):
    for name in PATCHES:
        text = open(os.path.join(source, name), encoding="utf-8", errors="surrogateescape").read()
        parts = re.split(r"(?m)^(?=diff --git )", text)
        kept = [parts[0]]
        for part in parts[1:]:
            path = re.match(r"diff --git a/(\S+) ", part).group(1)
            new_file = part.split("\n", 2)[1].startswith("new file mode")
            if new_file or not LEFT_OUT.search(path):
                kept.append(part)
        if len(kept) < 2:
            sys.exit(f"{name}: no driver files found")
        with open(os.path.join(output, name), "w", encoding="utf-8", errors="surrogateescape") as file:
            file.write("".join(kept))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
