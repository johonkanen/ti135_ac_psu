# Efinix's own files (drivers, a board) out of br2-efinix's patches, for a newer Linux or U-Boot than those are made
# for: board/efinix_patches.py writes the patches without their changes to the project's own files, which do not apply
# to the newer version, and they are applied here at the end of do_unpack, before the recipe's patches (SRC_URI) make
# those changes for the version in use and bring the drivers to its interfaces.
#   EFINIX_COMPONENT  linux or uboot: the list in efinix_patches.py
EFINIX_COMPONENT ?= ""

efinix_apply_patches () {
	rm -rf ${WORKDIR}/efinix-patches
	mkdir ${WORKDIR}/efinix-patches
	python3 ${TZ100_BOARD}/efinix_patches.py ${EFINIX_COMPONENT} ${EFINIX_PATCHES} ${WORKDIR}/efinix-patches
	for p in ${WORKDIR}/efinix-patches/*.patch; do
		bbnote "Efinix's $(basename $p)"
		patch -d ${S} -p1 -g0 -E -t -N --no-backup-if-mismatch < $p || bbfatal "$p does not apply"
	done
}
do_unpack[postfuncs] += "efinix_apply_patches"
do_unpack[depends] += "patch-native:do_populate_sysroot"
do_unpack[file-checksums] += "${TZ100_BOARD}/efinix_patches.py:True ${EFINIX_PATCHES}/${EFINIX_COMPONENT}:True"

# the card's patches carry no Upstream-Status lines
ERROR_QA:remove = "patch-status"
