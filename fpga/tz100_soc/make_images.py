#!/usr/bin/env python3
"""The flash images of the remote update scheme (fpga/psu/remote_update, daemon/src/update.rs), from
images/golden.hex and images/application.hex (build.sh golden, build.sh compile):

  images/flash.hex                 the FPGA part of the card's flash, combined by Efinix's merger as a remote
                                   update (internal reconfiguration) image: the golden image at 0, the application
                                   image at 0x800000, and psud's record of that image (untried) at 0xe00000 (the
                                   fpga_state partition). bringup/flash.sh adds OpenSBI and U-Boot at 0x600000.
  images/application_update.bin    the application image as it is in that flash image (the golden image's header
                                   holds the image addresses), behind a header of our own, for psud's /update.

The flash layout is the device tree's (linux/br2-tz100/board/tz100_psu/tz100_psu.dtsi, partitions).

The update header, little endian: "TZ100FPG", header size (64), role (1, application), flash address, payload
size, payload CRC-32, then the device and design ("Ti135N484 tz100_soc", the device from the bitstreams' own
headers, both images for the same chip), NUL padded, and as the header's last word the build's version register
value (the commit's hash, bit 31 for changed sources: build.sh's build_info_pkg). psud takes only these, never a
bare bitstream, and only for the chip of the golden image in the card's flash.
  images/golden_update.bin         the golden image likewise (role 0, address 0), for a card that runs this same
                                   build as its application image (daemon/src/update.rs: nothing stands behind
                                   the golden image, so only what has been seen working is written).

    python3 make_images.py
"""
import os
import struct
import subprocess
import sys
import zlib

GOLDEN_MAX = 0x600000               # OpenSBI from there
APPLICATION_ADDRESS = 0x800000
APPLICATION_MAX = 0x600000
STATE_ADDRESS = 0xE00000
STATE_SIZE = 0x10000
HEADER_SIZE = 64
MAGIC = b"TZ100FPG"
DESIGN = "tz100_soc"

STATE_MAGIC = 0x53475046            # "FPGS"
STATE_VERSION = 1

HERE = os.path.dirname(os.path.abspath(__file__))
IMAGES = os.path.join(HERE, "images")


def hex_bytes(path):
    with open(path) as f:
        return bytes(int(x, 16) for x in f.read().split())


def bitstream_device(image):
    """the device a bitstream's text header names: "Device: Ti135N484" """
    for line in image[:1024].decode("latin-1").splitlines():
        if line.startswith("Device: "):
            return line[len("Device: "):].strip()
    sys.exit("no Device: line in the bitstream's header")


def build_version(role):
    """the version register's value of an image: build.sh's build_info_pkg_<role>.vhd"""
    import re
    with open(os.path.join(HERE, f"build_info_pkg_{role}.vhd")) as f:
        text = f.read()
    commit = int(re.search(r"build_git_hash\s*:\s*natural\s*:=\s*16#([0-9a-fA-F]+)#", text).group(1), 16)
    dirty = int(re.search(r"build_git_dirty\s*:\s*natural\s*:=\s*(\d+)", text).group(1))
    return (0x80000000 if dirty else 0) | commit


def update_file(name, role, address, payload, device, version):
    crc = zlib.crc32(payload)
    header = struct.pack("<8sIIIII", MAGIC, HEADER_SIZE, role, address, len(payload), crc)
    header += f"{device} {DESIGN}".encode().ljust(HEADER_SIZE - 4 - len(header), b"\0") + struct.pack("<I", version)
    path = os.path.join(IMAGES, name)
    with open(path, "wb") as f:
        f.write(header + payload)
    print(f"{path}: {len(payload)} bytes, CRC-32 {crc:08x}, for the {device}, build {version:08x}")


def state_record(size, crc, sequence):
    """daemon/src/update.rs's record: magic, version, size, CRC-32, sequence, header CRC, two reserved words;
    the tried, confirmed and failed words stay all ones (erased)"""
    record = struct.pack("<IIIII", STATE_MAGIC, STATE_VERSION, size, crc, sequence)
    return record + struct.pack("<I", zlib.crc32(record))


def main():
    golden = os.path.join(IMAGES, "golden.hex")
    application = os.path.join(IMAGES, "application.hex")
    for path in (golden, application):
        if not os.path.isfile(path):
            sys.exit(f"{path} missing: ./build.sh golden and ./build.sh compile")

    combined = os.path.join(IMAGES, "flash.hex")
    merger = os.path.join(os.environ["EFINITY_HOME"], "pgm", "bin", "multi_image_merger.py")
    subprocess.run([sys.executable, merger, "-m", "selectable_flash_image", "-t", "internal",
                    "-ifile", golden, "-iaddr", "0x00000000",
                    "-ifile", application, "-iaddr", f"0x{APPLICATION_ADDRESS:08x}",
                    "-o", combined], check=True, stdout=subprocess.DEVNULL)
    flash = hex_bytes(combined)
    golden_part = flash[:APPLICATION_ADDRESS].rstrip(b"\xff")
    if len(golden_part) > GOLDEN_MAX:
        sys.exit(f"the golden image is {len(golden_part)} bytes, more than fits below 0x{GOLDEN_MAX:x} (OpenSBI)")
    payload = flash[APPLICATION_ADDRESS:].rstrip(b"\xff")
    if len(payload) > APPLICATION_MAX:
        sys.exit(f"the application image is {len(payload)} bytes, more than {APPLICATION_MAX}")
    if not payload.startswith(b"Version: "):
        sys.exit("no bitstream at the application address of the combined image")
    crc = zlib.crc32(payload)
    device = bitstream_device(golden_part)
    if bitstream_device(payload) != device:
        sys.exit(f"the golden image is for the {device}, the application image for the {bitstream_device(payload)}")

    flash = golden_part.ljust(APPLICATION_ADDRESS, b"\xff") + payload
    flash = flash.ljust(STATE_ADDRESS, b"\xff") + state_record(len(payload), crc, 1).ljust(STATE_SIZE, b"\xff")
    with open(combined, "w", newline="\n") as f:
        f.write("".join(f"{b:02X}\n" for b in flash))

    print(f"{combined}: golden {len(golden_part)} bytes at 0, application {len(payload)} at "
          f"0x{APPLICATION_ADDRESS:x}, state at 0x{STATE_ADDRESS:x}")
    update_file("application_update.bin", 1, APPLICATION_ADDRESS, payload, device, build_version("application"))
    update_file("golden_update.bin", 0, 0, golden_part, device, build_version("golden"))


if __name__ == "__main__":
    main()
