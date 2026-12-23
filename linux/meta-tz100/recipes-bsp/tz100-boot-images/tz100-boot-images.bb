SUMMARY = "The Tz100 card's boot code as one image: OpenSBI and U-Boot"
DESCRIPTION = "flash_boot.bin and boot_update.bin, by board/make_boot_images.sh"
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

inherit deploy nopackages python3native

DEPENDS = "virtual/cross-binutils"
COMPATIBLE_MACHINE = "tz100-psu"
FILESEXTRAPATHS:prepend := "${TZ100_BOARD}:"
SRC_URI = "file://make_boot_images.sh"
S = "${UNPACKDIR}"

do_configure[noexec] = "1"
do_install[noexec] = "1"
do_compile () {
	bash ${UNPACKDIR}/make_boot_images.sh ${DEPLOY_DIR_IMAGE} ${B} ${TARGET_PREFIX}nm
}
do_compile[depends] += "opensbi-tz100:do_deploy u-boot-tz100:do_deploy"
do_deploy () {
	install -m 0644 ${B}/flash_boot.bin ${B}/boot_update.bin ${DEPLOYDIR}/
}
addtask deploy after do_compile before do_build
