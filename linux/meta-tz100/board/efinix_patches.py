#!/usr/bin/env python3
"""Efinix's own files out of br2-efinix's patches, for a newer Linux or U-Boot than they are made for.

    efinix_patches.py linux|uboot <br2-efinix>/patches <output directory>

br2-efinix has patches for Linux 6.6 and U-Boot 2025.01. Each adds files of Efinix's own (drivers, a
board) and changes files the project already has (Kconfig files, Makefiles, a few sources). The changes to the
project's files do not apply to a newer version, the new files do: this writes each patch of the list without its
changes to files that neither it nor an earlier patch of the list creates. The card's patches
(linux/patches, u-boot/patches) make those changes for the version in use and bring the drivers
to its interfaces. meta-tz100/classes/efinix-patches.bbclass runs this.
"""
import os
import re
import sys

PATCHES = {
    # not taken: 0005 (SDHCI), 0009 (DMA), 0010 (frame buffer), 0012 (the IPI for AMP): not used on the card;
    # 0011 (cpuinfo's extra lines): changes only the kernel's own files
    "linux": ("linux/6.6", [
        "0001-driver-tty-add-serial-spinal-uart-driver.patch",
        "0002-drivers-spi-add-spi-spinal-lib-driver.patch",
        "0003-drivers-add-spinal-lib-gpio-driver.patch",
        "0006-drivers-add-efinix-tsemac-driver.patch",
        "0007-drivers-add-efinix-watchdog-driver.patch",
        "0008-mmc-Add-Efinix-eMMC-driver.patch",
        "0013-mmc-host-efx_emmc-support-eMMC-v1.3.patch",
    ]),
    "uboot": ("uboot/2025.01", None),       # all of them
}


def main(component, patches, output):
    directory, names = PATCHES[component]
    directory = os.path.join(patches, directory)
    if names is None:
        names = sorted(name for name in os.listdir(directory) if name.endswith(".patch"))
    created = set()
    for name in names:
        text = open(os.path.join(directory, name), encoding="utf-8", errors="surrogateescape").read()
        parts = re.split(r"(?m)^(?=diff --git )", text)
        kept = [parts[0]]
        for part in parts[1:]:
            path = re.match(r"diff --git a/(\S+) ", part).group(1)
            if part.split("\n", 2)[1].startswith("new file mode"):
                created.add(path)
            if path in created:
                kept.append(part)
        if len(kept) > 1:       # a patch that only changes the project's files leaves nothing
            with open(os.path.join(output, name), "w", encoding="utf-8", errors="surrogateescape") as file:
                file.write("".join(kept))


if __name__ == "__main__":
    main(*sys.argv[1:4])
