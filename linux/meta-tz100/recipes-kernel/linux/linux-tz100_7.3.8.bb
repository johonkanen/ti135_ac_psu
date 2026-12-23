SUMMARY = "Linux for the Tz100 card, with Efinix's drivers"
DESCRIPTION = "Efinix's patches are for 6.6 (br2-efinix has nothing newer): efinix-patches.bbclass takes the drivers' \
files from them, and the card's patches (board/linux/patches) add the drivers to this kernel's Kconfig files and \
Makefiles, bring them to its interfaces, and make the card's own changes."
SECTION = "kernel"
LICENSE = "GPL-2.0-only"
LIC_FILES_CHKSUM = "file://COPYING;md5=6bc538ed5bd9a7fc9398086aedcd7e46"

inherit kernel efinix-patches

EFINIX_COMPONENT = "linux"
FILESEXTRAPATHS:prepend := "${TZ100_BOARD}:${TZ100_BOARD}/linux:"

SRC_URI = "https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-${PV}.tar.xz;name=kernel \
           file://linux.dts;subdir=dts \
           file://linux-emmc-efinix.dts;subdir=dts \
           file://tz100_psu.dtsi;subdir=dts \
           file://tz100_psu.config;subdir=config \
           file://yocto.config;subdir=config \
           file://patches/0001-efinix_tse-transmit-checksums-by-the-FPGA-s-inserter.patch \
           file://patches/0003-efinix_tse-look-for-the-DMA-s-head-only-when-it-has-stopped.patch \
           file://patches/0004-efinix_tse-TSO-by-the-FPGA-s-segmenter.patch \
           file://patches/0005-efinix_tse-restart-the-transmit-DMA-from-its-completion.patch \
           file://patches/0006-efinix_tse-a-watchdog-for-a-stopped-receive-DMA.patch \
           file://patches/0007-efinix_tse-transmit-completions-per-descriptor.patch \
           file://patches/0008-efinix_tse-multicast.patch \
           file://patches/0009-Efinix-drivers-in-7.3-Kconfig-and-Makefiles.patch \
           file://patches/0010-efinix_tse-for-Linux-7.3.patch \
           file://patches/0011-serial_spinal_lib-for-Linux-7.3.patch \
           file://patches/0012-spi-spinal-lib-for-Linux-7.3.patch \
           file://patches/0013-gpio-spinal-lib-for-Linux-7.3.patch \
           file://patches/0014-efx_emmc-for-Linux-7.3.patch \
           file://patches/0015-perf-bench-futex-on-rv32.patch \
           file://patches/0016-efinix_tse-the-PHY-s-link-kept-through-the-start.patch \
           file://patches/0017-efx_emmc-no-sleep-under-the-host-s-lock.patch \
           file://patches/0018-cma_heap-the-buffer-mapped-as-pages.patch \
           file://patches/0019-printk-every-message-to-the-console-kept-in-memory.patch \
           file://patches/0020-efx_emmc-HS200-timing-for-a-PLL-with-steps-under-45-degrees.patch \
           file://patches/0021-efinix_tse-the-register-dump-reads-only-the-MAC-s-registers.patch \
           file://patches/0022-efinix_tse-the-receive-poll-keeps-its-place-in-the-ring.patch \
           file://patches/0023-efinix_tse-a-fragment-of-one-byte-does-not-stop-the-transmitter.patch \
           file://patches/0030-mmc-sdhci-tz100-the-card-s-own-eMMC-host.patch \
           "
SRC_URI[kernel.sha256sum] = "92e118f37ec9971bb20f91144cc5907fac4af7899f60109681ce2462e0e22eec"

S = "${UNPACKDIR}/linux-${PV}"
LINUX_VERSION = "${PV}"
KERNEL_VERSION_SANITY_SKIP = "1"

COMPATIBLE_MACHINE = "tz100-psu"

# The configuration: br2-efinix's common one and its fragments, then the card's, the later one counting. In this order
# in one file, and what they leave open at the kernel's defaults.
EFINIX_KERNEL_CONFIGS = "linux.config linux_rv32.config spi.config gpio.config watchdog.config ethernet.config emmc.config"
do_configure:prepend () {
	: > ${B}/.config
	for f in ${EFINIX_KERNEL_CONFIGS}; do
		cat ${EFINIX_COMMON}/kernel/$f >> ${B}/.config
		echo >> ${B}/.config
	done
	cat ${UNPACKDIR}/config/yocto.config ${UNPACKDIR}/config/tz100_psu.config >> ${B}/.config

	cp ${UNPACKDIR}/dts/*.dts ${UNPACKDIR}/dts/*.dtsi ${S}/arch/riscv/boot/dts/
}
do_configure[file-checksums] += "${EFINIX_COMMON}/kernel:True"

# a line of the card's fragment that the kernel did not take (a renamed option, a missing dependency)
do_configure:append () {
	grep -E '^(CONFIG_[A-Z0-9_]+=|# CONFIG_[A-Z0-9_]+ is not set)' ${UNPACKDIR}/config/tz100_psu.config | while read -r line; do
		case "$line" in
		"#"*) o=$(echo "$line" | cut -d' ' -f2); if grep -q "^$o=" ${B}/.config; then bbwarn "kernel: $o is set"; fi ;;
		*) grep -qxF "$line" ${B}/.config || bbwarn "kernel: not in the configuration: $line" ;;
		esac
	done
}

do_deploy:append () {
	install -m 0644 ${B}/vmlinux ${DEPLOYDIR}/vmlinux
}

# the kernel and its device tree are put into /boot by the image (tz100-image.bb), not by packages
RRECOMMENDS:${KERNEL_PACKAGE_NAME}-base = ""
