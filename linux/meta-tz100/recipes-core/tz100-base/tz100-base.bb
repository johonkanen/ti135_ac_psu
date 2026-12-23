SUMMARY = "The Tz100 card's start scripts, settings and users"
DESCRIPTION = "board/rootfs_overlay as it is, U-Boot's boot scripts for tz100-bootenv, the certificate RAUC checks \
updates against, and the maintenance login."
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

inherit useradd

FILESEXTRAPATHS:prepend := "${TZ100_BOARD}:"
SRC_URI = "file://rootfs_overlay file://u-boot/tz100_env.txt file://rauc/keyring.pem"
S = "${UNPACKDIR}"
PACKAGE_ARCH = "${MACHINE_ARCH}"

# another certificate than the repository's: the image's keyring has to be the one its bundles are signed for
RAUC_CERT ??= "${TZ100_BOARD}/rauc/keyring.pem"
RAUC_CERT[vardepvalue] = ""
do_install[file-checksums] += "${RAUC_CERT}:True"

do_configure[noexec] = "1"
do_compile[noexec] = "1"
do_install () {
	cp -r --no-preserve=ownership ${S}/rootfs_overlay/. ${D}/
	# sudo reads its rules only from files nobody else can write
	chmod 0750 ${D}${sysconfdir}/sudoers.d
	chmod 0440 ${D}${sysconfdir}/sudoers.d/admin

	install -D -m 0644 ${RAUC_CERT} ${D}${sysconfdir}/rauc/keyring.pem

	# U-Boot's boot scripts for /usr/sbin/tz100-bootenv (psud runs it from a slot marked good): the lines of
	# u-boot/tz100_env.txt that are scripts, as "name value" (fw_setenv -s). Not the slots' state.
	grep -E '^(bootdelay|rauc_select|rauc_boot|fpga_switch|phy_advert|bootcmd)=' ${S}/u-boot/tz100_env.txt \
		| sed 's/=/ /' > ${D}${sysconfdir}/tz100_bootenv.txt
	[ "$(wc -l < ${D}${sysconfdir}/tz100_bootenv.txt)" = 6 ] || bbfatal "tz100_bootenv.txt: not six lines"

	ln -s ../run/resolv.conf ${D}${sysconfdir}/resolv.conf
	# ifup's and ifdown's hooks: none, but they look for the directories
	for d in if-pre-up.d if-up.d if-down.d if-post-down.d; do install -d ${D}${sysconfdir}/network/$d; done
	# where S01data mounts the data partition
	install -d ${D}/data
}

# admin / admin for SSH: the user's choice for a prototype on a bench network (PLAN.md). root has no password and so no
# SSH login (dropbear refuses it), only the console's; admin has sudo for everything (/etc/sudoers.d).
USERADD_PACKAGES = "${PN}"
USERADD_PARAM:${PN} = "--create-home --home-dir /home/admin --shell /bin/sh --user-group \
                       --comment 'maintenance login' --password '\$6\$tz100psu\$LbPo3TCcikHLNkuU6czjInqEIBZ.BqEBJxLKDCo7DAQubGFkoIfZimWyNalFLdAff/zYlDh3hoXo7jUygoASK.' admin"

FILES:${PN} = "/"
# the scripts and settings are for these
RDEPENDS:${PN} = "busybox iproute2 e2fsprogs-mke2fs e2fsprogs-e2fsck util-linux-blkid avahi-daemon avahi-autoipd \
                  dropbear sudo rauc u-boot-fw-utils watchdog"
