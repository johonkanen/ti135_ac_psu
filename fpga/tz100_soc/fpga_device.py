#!/usr/bin/env python3
"""The FPGA on the card, for every script of this design. The card (efinix_soc_board, designed for the Ti135N484)
takes either chip with no board change (PLAN.md, facts checked): the first board has a Ti135N484 C4, later ones
may have the Tz100N484 C3.

    FPGA_DEVICE=ti135 (default) or tz100

build.sh peri generates the interface and the IPs for the chip selected and records it in device.txt; build.sh's
compile and bringup/flash.sh take the chip from there (and images/device.txt), so a design is never built or
flashed for the other chip by accident: changing the chip is FPGA_DEVICE=... ./build.sh.

    python3 fpga_device.py [chip]     prints the settings of the selected chip, or of the one named (ti135, Ti135N484,
                                 ...), as shell variables
"""
import os
import sys

DEVICES = {
    "ti135": {
        "device": "Ti135N484", "family": "Titanium", "speed": "C4", "soc_family": "TITANIUM",
        # JTAG IDCODE (efinix_soc_board/reference/efinix/Ti135N484-v1.0.bsd) and Efinity's flash loader for it
        "idcode": 0x006C0A79, "flash_loader": "titanium/u006C0A79.bit",
    },
    "tz100": {
        "device": "Tz100N484", "family": "Topaz", "speed": "C3", "soc_family": "TOPAZ",
        "idcode": 0x006C9A79, "flash_loader": "topaz/u006C9A79.bit",
    },
}

NAME = os.environ.get("FPGA_DEVICE", "ti135")
if __name__ == "__main__" and len(sys.argv) > 1:
    NAME = next((k for k, c in DEVICES.items() if sys.argv[1] in (k, c["device"])), sys.argv[1])
if NAME not in DEVICES:
    sys.exit(f"FPGA_DEVICE={NAME}: one of {', '.join(DEVICES)}")
CHIP = DEVICES[NAME]
DEVICE, FAMILY, SPEED, SOC_FAMILY = CHIP["device"], CHIP["family"], CHIP["speed"], CHIP["soc_family"]

if __name__ == "__main__":
    print(f"FPGA_DEVICE={NAME} DEVICE={DEVICE} FAMILY={FAMILY} SPEED={SPEED} IDCODE=0x{CHIP['idcode']:08X} "
          f"FLASH_LOADER={CHIP['flash_loader']}")
