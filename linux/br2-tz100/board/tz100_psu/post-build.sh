#!/bin/bash
# Buildroot post-build script of the Tz100 card (after br2-efinix's, which makes Image from vmlinux):
#   /boot/Image, /boot/linux.dtb   the kernel and its device tree inside the root filesystem, so that a RAUC slot
#                                  carries all of Linux (U-Boot loads them from the booted slot: u-boot/tz100_env.txt)
#   /etc/rauc/keyring.pem          the certificate RAUC checks bundles against (rauc/keyring.pem)
#   /usr/share/psud/fpga/application_update.bin
#                                  the FPGA application image built with this Linux (fpga/tz100_soc/images), if there
#                                  is one: psud installs it into the SPI flash when it differs from the one there
#   /etc/tz100_bootenv.txt         U-Boot's boot scripts (u-boot/tz100_env.txt) for /usr/sbin/tz100-bootenv
#   /var/lib/psud -> /data/psud    psud's settings on the data partition (S01data), kept across updates
#   /etc/dropbear -> /data/dropbear  the SSH server's host keys, likewise
set -e
BOARD_DIR="$(dirname "$0")"
REPO="$(realpath "$BOARD_DIR/../../../..")"

install -D -m 0644 "$BINARIES_DIR/Image" "$TARGET_DIR/boot/Image"
install -D -m 0644 "$BINARIES_DIR/linux.dtb" "$TARGET_DIR/boot/linux.dtb"
install -D -m 0644 "$BOARD_DIR/rauc/keyring.pem" "$TARGET_DIR/etc/rauc/keyring.pem"

# Start scripts under their earlier names stay in a build tree that was not cleaned (the overlay only adds):
# S90psud started a second psud, which failed on the capture ring's memory.
rm -f "$TARGET_DIR/etc/init.d/S90psud" "$TARGET_DIR/etc/init.d/S02bootlog"

FPGA="$REPO/fpga/tz100_soc/images/application_update.bin"
rm -rf "$TARGET_DIR/usr/share/psud/fpga"
if [ -f "$FPGA" ]; then
    install -D -m 0644 "$FPGA" "$TARGET_DIR/usr/share/psud/fpga/application_update.bin"
    echo "post-build: FPGA application image $(stat -c %y "$FPGA" | cut -d. -f1) in the root filesystem"
else
    echo "post-build: WARNING: no $FPGA (fpga/tz100_soc/build.sh): no FPGA image in the root filesystem"
fi

# U-Boot's boot scripts for /usr/sbin/tz100-bootenv (psud runs it from a slot marked good): the lines of
# u-boot/tz100_env.txt that are scripts, as "name value" (fw_setenv -s). Not the slots' state.
grep -E '^(bootdelay|rauc_select|rauc_boot|fpga_switch|phy_advert|bootcmd)=' "$BOARD_DIR/u-boot/tz100_env.txt" \
    | sed 's/=/ /' > "$TARGET_DIR/etc/tz100_bootenv.txt"
[ "$(wc -l < "$TARGET_DIR/etc/tz100_bootenv.txt")" = 6 ] || { echo "post-build: tz100_bootenv.txt: not six lines" >&2; exit 1; }

# sudo reads its rules only from files nobody else can write (git keeps no such mode)
chmod 0440 "$TARGET_DIR/etc/sudoers.d/admin"

# dropbear's host keys on the data partition: the same host after an update to the other slot
rm -rf "$TARGET_DIR/etc/dropbear"
ln -s /data/dropbear "$TARGET_DIR/etc/dropbear"

rm -rf "$TARGET_DIR/var/lib/psud"
ln -s /data/psud "$TARGET_DIR/var/lib/psud"
