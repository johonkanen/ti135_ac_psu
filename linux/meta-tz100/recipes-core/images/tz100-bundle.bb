SUMMARY = "The Tz100 card's update: a RAUC bundle of the root filesystem"
DESCRIPTION = "Installed into the slot not running over the network (psud's update page, or rauc install on the card), \
signed with the development key (linux/rauc_keys.sh; linux/build.sh sets RAUC_KEY and RAUC_CERT)."

inherit bundle

RAUC_BUNDLE_COMPATIBLE = "tz100-psu"
RAUC_BUNDLE_VERSION = "${TZ100_COMMIT}"
RAUC_BUNDLE_DESCRIPTION = "Tz100 card Linux (Yocto ${DISTRO_VERSION})"
RAUC_BUNDLE_FORMAT = "verity"
RAUC_BUNDLE_SLOTS = "rootfs"
RAUC_SLOT_rootfs = "tz100-image"
RAUC_SLOT_rootfs[fstype] = "ext4"
RAUC_SLOT_rootfs[rename] = "rootfs.ext4"

RAUC_KEY ??= ""
RAUC_CERT ??= "${TZ100_BOARD}/rauc/keyring.pem"
RAUC_KEY_FILE = "${RAUC_KEY}"
RAUC_CERT_FILE = "${RAUC_CERT}"
RAUC_KEYRING_FILE = "${RAUC_CERT}"
