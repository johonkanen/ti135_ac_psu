#!/bin/bash
# Buildroot post-build script of the Tz100 card (after br2-efinix's, which makes Image from vmlinux):
#   /boot/Image, /boot/linux.dtb   the kernel and its device tree inside the root filesystem, so that a RAUC slot
#                                  carries all of Linux (U-Boot loads them from the booted slot: u-boot/tz100_env.txt)
#   /etc/rauc/keyring.pem          the certificate RAUC checks bundles against (rauc/keyring.pem)
#   /usr/share/psud/fpga/application_update.bin
#                                  the FPGA application image built with this Linux (fpga/tz100_soc/images), if there
#                                  is one: psud installs it into the SPI flash when it differs from the one there
#   /var/lib/psud -> /data/psud    psud's settings on the data partition (S01data), kept across updates
#   /etc/dropbear -> /data/dropbear  the SSH server's host keys, likewise
set -e
BOARD_DIR="$(dirname "$0")"
REPO="$(realpath "$BOARD_DIR/../../../..")"

install -D -m 0644 "$BINARIES_DIR/Image" "$TARGET_DIR/boot/Image"
install -D -m 0644 "$BINARIES_DIR/linux.dtb" "$TARGET_DIR/boot/linux.dtb"
install -D -m 0644 "$BOARD_DIR/rauc/keyring.pem" "$TARGET_DIR/etc/rauc/keyring.pem"

FPGA="$REPO/fpga/tz100_soc/images/application_update.bin"
rm -rf "$TARGET_DIR/usr/share/psud/fpga"
if [ -f "$FPGA" ]; then
    install -D -m 0644 "$FPGA" "$TARGET_DIR/usr/share/psud/fpga/application_update.bin"
    echo "post-build: FPGA application image $(stat -c %y "$FPGA" | cut -d. -f1) in the root filesystem"
else
    echo "post-build: WARNING: no $FPGA (fpga/tz100_soc/build.sh): no FPGA image in the root filesystem"
fi

# sudo reads its rules only from files nobody else can write (git keeps no such mode)
chmod 0440 "$TARGET_DIR/etc/sudoers.d/admin"

# dropbear's host keys on the data partition: the same host after an update to the other slot
rm -rf "$TARGET_DIR/etc/dropbear"
ln -s /data/dropbear "$TARGET_DIR/etc/dropbear"

rm -rf "$TARGET_DIR/var/lib/psud"
ln -s /data/psud "$TARGET_DIR/var/lib/psud"
