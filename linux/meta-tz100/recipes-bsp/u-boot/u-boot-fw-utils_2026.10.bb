SUMMARY = "fw_printenv and fw_setenv: U-Boot's environment in the SPI flash, from Linux"
DESCRIPTION = "U-Boot's own tools and not libubootenv, which OpenEmbedded-Core has for them: tz100-bootenv sets the \
card's boot scripts from a file of 'name value' lines (fw_setenv -s), whose values have = signs in them."

require u-boot-tz100.inc

DEPENDS = "bison-native flex-native"

EXTRA_OEMAKE = 'CROSS_COMPILE="${TARGET_PREFIX}" CC="${CC} ${CFLAGS} ${LDFLAGS}" STRIP=true V=1 \
                HOSTCC="${BUILD_CC} ${BUILD_CFLAGS} ${BUILD_LDFLAGS}"'

do_configure () {
	oe_runmake -C ${S} O=${B} tools-only_defconfig
}
do_compile () {
	oe_runmake -C ${S} O=${B} envtools
}
do_install () {
	install -D -m 0755 ${B}/tools/env/fw_printenv ${D}${sbindir}/fw_printenv
	ln -s fw_printenv ${D}${sbindir}/fw_setenv
}
