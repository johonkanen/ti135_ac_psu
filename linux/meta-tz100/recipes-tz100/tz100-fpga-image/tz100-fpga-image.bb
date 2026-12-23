SUMMARY = "The FPGA application image built with this Linux"
DESCRIPTION = "fpga/tz100_soc/images/application_update.bin (fpga/tz100_soc/build.sh; not in git): psud installs it into \
the SPI flash when it differs from the one there. Without the file an empty package, and the card keeps its FPGA image."
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

PACKAGE_ARCH = "${MACHINE_ARCH}"
INHIBIT_DEFAULT_DEPS = "1"

FPGA_IMAGE = "${TZ100_REPO}/fpga/tz100_soc/images/application_update.bin"
FPGA_IMAGE[vardepvalue] = ""
# looked at in every build
do_install[nostamp] = "1"

do_configure[noexec] = "1"
do_compile[noexec] = "1"
do_install () {
	if [ -f ${FPGA_IMAGE} ]; then
		install -D -m 0644 ${FPGA_IMAGE} ${D}${datadir}/psud/fpga/application_update.bin
	else
		bbwarn "no ${FPGA_IMAGE} (fpga/tz100_soc/build.sh): no FPGA image in the root filesystem"
	fi
}

FILES:${PN} = "${datadir}/psud/fpga"
ALLOW_EMPTY:${PN} = "1"
