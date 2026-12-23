SUMMARY = "The Tz100 card's root filesystem: a RAUC slot with all of Linux"
LICENSE = "MIT"

inherit image

IMAGE_FEATURES = "empty-root-password"

IMAGE_INSTALL = " \
    base-files base-passwd netbase busybox busybox-syslog \
    tz100-base tz100-fpga-image psud \
    kernel-modules \
    \
    rauc u-boot-fw-utils \
    dropbear openssh-sftp-server sudo \
    avahi-daemon avahi-autoipd \
    watchdog \
    ethtool iproute2 iproute2-tc iproute2-ss iperf3 \
    e2fsprogs e2fsprogs-mke2fs e2fsprogs-e2fsck e2fsprogs-tune2fs util-linux mtd-utils mtd-utils-ubifs \
    htop stress-ng memtester perf \
    libgpiod-tools \
"
# rauc's service and configuration are the card's own: psud marks the slot good, once the network works
BAD_RECOMMENDATIONS = "rauc-mark-good virtual-rauc-conf rauc-conf avahi-libnss-mdns kernel-module-softdog shared-mime-info"

# The kernel and its device tree inside the root filesystem, so that a slot carries all of Linux: U-Boot loads them from
# the booted slot (board/u-boot/tz100_env.txt).
tz100_boot_files () {
	install -D -m 0644 ${DEPLOY_DIR_IMAGE}/Image ${IMAGE_ROOTFS}/boot/Image
	install -D -m 0644 ${DEPLOY_DIR_IMAGE}/linux.dtb ${IMAGE_ROOTFS}/boot/linux.dtb
}
do_rootfs[depends] += "virtual/kernel:do_deploy"

# the SSH server's host keys on the data partition: the same host after an update to the other slot
tz100_dropbear_keys () {
	rm -rf ${IMAGE_ROOTFS}${sysconfdir}/dropbear
	ln -s /data/dropbear ${IMAGE_ROOTFS}${sysconfdir}/dropbear
}

# What the start depends on, looked for in the finished root filesystem: a program a script names and that no package
# brought would only show on the card, where it costs a slot's three tries.
tz100_check_rootfs () {
	for f in sbin/init bin/sh bin/mount sbin/getty sbin/ip sbin/ifup sbin/ifdown sbin/udhcpc sbin/sysctl sbin/syslogd \
	         sbin/klogd sbin/watchdog sbin/reboot sbin/mkfs.ext4 sbin/fsck.ext4 sbin/blkid sbin/start-stop-daemon \
	         usr/sbin/seedrng usr/sbin/ntpd usr/sbin/dropbear usr/sbin/avahi-daemon usr/sbin/avahi-autoipd \
	         usr/sbin/fw_printenv usr/sbin/fw_setenv usr/sbin/ethtool usr/bin/rauc usr/bin/psud usr/bin/sudo \
	         usr/libexec/sftp-server usr/share/udhcpc/default.script etc/rauc/system.conf etc/fw_env.config \
	         etc/tz100_bootenv.txt etc/inittab etc/init.d/rcS boot/Image boot/linux.dtb; do
		p=$(chroot_path $f)
		[ -e "$p" ] || bbfatal "not in the root filesystem: /$f"
	done
	[ "$(basename $(chroot_path bin/sh))" = busybox.nosuid ] || bbfatal "/bin/sh is $(chroot_path bin/sh), not busybox: some package brought bash"
	[ -z "$(ls -A ${IMAGE_ROOTFS}${sysconfdir}/rcS.d ${IMAGE_ROOTFS}${sysconfdir}/rpm-postinsts ${IMAGE_ROOTFS}${sysconfdir}/ipk-postinsts 2>/dev/null)" ] || \
		bbfatal "scripts for the first start, which this card's start does not run"
}
# a path in the root filesystem, its (absolute) links followed inside it
chroot_path () {
	p=${IMAGE_ROOTFS}/$1
	n=0
	while [ -L "$p" ] && [ $n -lt 8 ]; do
		t=$(readlink "$p")
		case "$t" in
		/*) p=${IMAGE_ROOTFS}$t ;;
		*) p=$(dirname "$p")/$t ;;
		esac
		n=$(expr $n + 1)
	done
	echo "$p"
}
ROOTFS_POSTPROCESS_COMMAND += "tz100_boot_files tz100_dropbear_keys tz100_check_rootfs"
