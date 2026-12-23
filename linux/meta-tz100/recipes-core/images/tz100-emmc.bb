SUMMARY = "The Tz100 card's eMMC image and initramfs for a first installation"
DESCRIPTION = "emmc.img: the MBR (slots A and B, data) and slot A (board/genimage.cfg), cut after slot A's file system: \
slot B and the data partition are only in the table. emmc.img.gz: the same compressed, for U-Boot (BRINGUP.md step 6). \
The root filesystem as an initramfs for U-Boot's bootm and booti: tz100-image's .cpio.uboot."
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

inherit deploy nopackages

COMPATIBLE_MACHINE = "tz100-psu"
INHIBIT_DEFAULT_DEPS = "1"
DEPENDS = "genimage-native u-boot-tools-native e2fsprogs-native"
FILESEXTRAPATHS:prepend := "${TZ100_BOARD}:"
SRC_URI = "file://genimage.cfg"
S = "${UNPACKDIR}"
ROOTFS = "${DEPLOY_DIR_IMAGE}/tz100-image-${MACHINE}.rootfs"

do_configure[noexec] = "1"
do_install[noexec] = "1"
do_compile[cleandirs] = "${B}/in ${B}/out ${B}/root ${B}/tmp"
do_compile[depends] += "tz100-image:do_image_complete"
do_compile () {
	cp -L --sparse=always ${ROOTFS}.ext4 ${B}/in/rootfs.ext4
	rm -rf ${B}/tmp
	genimage --rootpath ${B}/root --tmppath ${B}/tmp --inputpath ${B}/in --outputpath ${B}/out --config ${UNPACKDIR}/genimage.cfg
	# slot A starts at 16 MiB (genimage.cfg)
	truncate -s $(expr 16 \* 1048576 + $(stat -c %s ${B}/in/rootfs.ext4)) ${B}/out/emmc.img
	gzip -n -k -f ${B}/out/emmc.img
	mkimage -A riscv -O linux -T ramdisk -C none -n "Tz100 card initramfs" -d ${ROOTFS}.cpio ${B}/out/rootfs.cpio.uboot
}
do_deploy () {
	cp --sparse=always ${B}/out/emmc.img ${DEPLOYDIR}/emmc.img
	install -m 0644 ${B}/out/emmc.img.gz ${B}/out/rootfs.cpio.uboot ${DEPLOYDIR}/
}
addtask deploy after do_compile before do_build
