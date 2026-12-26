SUMMARY = "OpenSBI for the Tz100 card"
DESCRIPTION = "1.7 is the newest that fits: the FPGA's boot loader puts U-Boot 256 kB after OpenSBI (0x02040000), and \
from 1.8 on OpenSBI's code is over 128 kB, which moves its data to that address (tz100-boot-images checks). Efinix's \
patches for 1.6 apply to it as they are; the card's platform is board/opensbi. files/0004 keeps the cores from hanging \
(CPU_HANG.md)."
HOMEPAGE = "https://github.com/riscv-software-src/opensbi"
LICENSE = "BSD-2-Clause"
LIC_FILES_CHKSUM = "file://COPYING.BSD;md5=42dd9555eb177f35150cf9aa240b61e5"

inherit deploy python3native

FILESEXTRAPATHS:prepend := "${TZ100_BOARD}:${EFINIX_PATCHES}/opensbi/1.6:"
SRC_URI = "git://github.com/riscv-software-src/opensbi.git;protocol=https;branch=master;tag=v${PV} \
           file://0001-lib-utils-add-serial-spinal-uart-driver.patch \
           file://0002-firmware-fw_base.S-add-guard-to-set-mstatush-csr-reg.patch \
           file://0003-remove-checking-hpm-for-CSR_TIME.patch \
           file://0004-stores-to-devices-only-after-those-to-memory.patch \
           file://opensbi \
           "
SRCREV = "a32a91069119e7a5aa31e6bc51d5e00860be3d80"
ERROR_QA:remove = "patch-status"

COMPATIBLE_MACHINE = "tz100-psu"

# FW_OPTIONS=0x2: no banner and no table at each start (SBI_SCRATCH_NO_BOOT_PRINTS), 3 kB through the 115200 baud console
EXTRA_OEMAKE = 'REPRODUCIBLE=y CROSS_COMPILE=${TARGET_PREFIX} CC="${TARGET_PREFIX}gcc ${TOOLCHAIN_OPTIONS} ${DEBUG_PREFIX_MAP}" \
                PLATFORM=tz100_psu FW_OPTIONS=0x2'

do_configure () {
	rm -rf ${S}/platform/tz100_psu
	cp -r ${UNPACKDIR}/opensbi ${S}/platform/tz100_psu
}
# OpenSBI's Makefile sets its own flags
do_compile () {
	unset CFLAGS CPPFLAGS LDFLAGS
	oe_runmake
}
do_install[noexec] = "1"
do_deploy () {
	for f in fw_jump.bin fw_jump.elf; do
		install -m 0644 ${B}/build/platform/tz100_psu/firmware/$f ${DEPLOYDIR}/
	done
}
addtask deploy after do_compile before do_build

inherit nopackages
