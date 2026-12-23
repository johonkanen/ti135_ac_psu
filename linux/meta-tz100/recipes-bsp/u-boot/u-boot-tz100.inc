HOMEPAGE = "https://www.denx.de/wiki/U-Boot"
SECTION = "bootloaders"
LICENSE = "GPL-2.0-or-later"
LIC_FILES_CHKSUM = "file://Licenses/README;md5=2ca5f2c35c8cc335f0a19756634782f1"
CVE_PRODUCT = "u-boot:u-boot denx:u-boot"

SRC_URI = "https://ftp.denx.de/pub/u-boot/u-boot-${PV}.tar.bz2;name=uboot"
SRC_URI[uboot.sha256sum] = "3f856da3cbbc93af51ff95fde18588a348b4a26723b01d9841e999d988481015"
S = "${UNPACKDIR}/u-boot-v${PV}"
B = "${WORKDIR}/build"
do_configure[cleandirs] = "${B}"

COMPATIBLE_MACHINE = "tz100-psu"
