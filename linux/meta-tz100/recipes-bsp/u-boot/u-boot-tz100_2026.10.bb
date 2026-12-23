SUMMARY = "U-Boot for the Tz100 card"
DESCRIPTION = "U-Boot in supervisor mode behind OpenSBI: Efinix's board and drivers (efinix-patches.bbclass), the \
card's patches, device tree and default environment, which holds the A/B start of RAUC's slots (board/u-boot)."

require u-boot-tz100.inc
require recipes-bsp/u-boot/u-boot.inc
inherit efinix-patches pkgconfig

DEPENDS += "bc-native dtc-native flex-native bison-native python3-setuptools-native python3-pyelftools-native \
            xxd-native"

EFINIX_COMPONENT = "uboot"
FILESEXTRAPATHS:prepend := "${TZ100_BOARD}:${TZ100_BOARD}/u-boot:"
SRC_URI += "file://patches/0100-net-efinix_tse-RX-delay-only-for-rgmii-id-rxid.patch \
            file://patches/0101-mmc-efx_emmc-PIO-writes-and-tuning-failure-fallback.patch \
            file://patches/0102-Efinix-changes-to-U-Boot-s-own-files-for-2026.10.patch \
            file://patches/0110-mmc-tz100_sdhci-the-card-s-own-eMMC-host.patch \
            file://uboot.dts;subdir=dts \
            file://uboot-emmc-efinix.dts;subdir=dts \
            file://tz100_psu.dtsi;subdir=dts \
            file://tz100_psu.config;subdir=config \
            file://tz100_env.txt \
            "

# The configuration: br2-efinix's and the card's in one file, the later one counting
UBOOT_MACHINE = "tz100_psu_defconfig"
UBOOT_BINARY = "u-boot.bin"
do_configure:prepend () {
	: > ${S}/configs/tz100_psu_defconfig
	for f in uboot_base_defconfig uboot_32_defconfig uboot_eth_defconfig; do
		cat ${EFINIX_COMMON}/u-boot/$f >> ${S}/configs/tz100_psu_defconfig
		echo >> ${S}/configs/tz100_psu_defconfig
	done
	cat ${UNPACKDIR}/config/tz100_psu.config >> ${S}/configs/tz100_psu_defconfig

	cp ${UNPACKDIR}/dts/*.dts ${UNPACKDIR}/dts/*.dtsi ${S}/arch/riscv/dts/
	# named by CONFIG_ENV_DEFAULT_ENV_TEXT_FILE, relative to the source
	install -m 0644 ${UNPACKDIR}/tz100_env.txt ${S}/tz100_env.txt
}
do_configure[file-checksums] += "${EFINIX_COMMON}/u-boot:True"
