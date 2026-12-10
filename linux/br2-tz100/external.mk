include $(sort $(wildcard $(BR2_EXTERNAL_TZ100_PATH)/package/*/*.mk))

# br2-efinix's patches are for Linux 6.6, U-Boot 2025.01 and OpenSBI 1.6; the versions built here are newer, so
# Buildroot does not find them by version and they are applied here, after the package's own patch step.
# Linux and U-Boot: Efinix's own files (drivers, the board) come from br2-efinix's patches, without their changes
# to the project's files, which do not apply to the newer version (efinix_patches.py writes them so into the
# build directory); then the card's patches make those changes for the version in use, and its own.
TZ100_BOARD_DIR = $(BR2_EXTERNAL_TZ100_PATH)/board/tz100_psu
define TZ100_APPLY_EFINIX_PATCHES
	rm -rf $(@D)/.efinix-patches && mkdir $(@D)/.efinix-patches
	$(TZ100_BOARD_DIR)/efinix_patches.py $(1) $(BR2_EXTERNAL_EFINIX_PATH)/patches $(@D)/.efinix-patches
	$(APPLY_PATCHES) $(@D) $(@D)/.efinix-patches \*.patch
endef

# U-Boot: the patches (board/tz100_psu/u-boot/patches: efinix_tse and efx_emmc fixes, Efinix's changes to U-Boot's
# own files for this U-Boot), and the default environment (board/tz100_psu/u-boot/tz100_env.txt: the A/B boot
# of RAUC's slots), named by CONFIG_ENV_DEFAULT_ENV_TEXT_FILE relative to U-Boot's source, where this puts it
define UBOOT_APPLY_TZ100_PATCHES
	$(call TZ100_APPLY_EFINIX_PATCHES,uboot)
	$(APPLY_PATCHES) $(@D) $(TZ100_BOARD_DIR)/u-boot/patches \*.patch
	$(INSTALL) -m 0644 $(TZ100_BOARD_DIR)/u-boot/tz100_env.txt $(@D)/tz100_env.txt
endef
UBOOT_POST_PATCH_HOOKS += UBOOT_APPLY_TZ100_PATCHES

# OpenSBI: br2-efinix's patches as they are (they apply to 1.7), and the card's platform
# (board/tz100_psu/opensbi) into OpenSBI's source, where BR2_TARGET_OPENSBI_PLAT looks for it (what br2-efinix's
# opensbi-ext package did while br2-efinix was an external tree here)
define OPENSBI_APPLY_TZ100_PATCHES
	$(APPLY_PATCHES) $(@D) $(BR2_EXTERNAL_EFINIX_PATH)/patches/opensbi/1.6 \*.patch
	rm -rf $(@D)/platform/tz100_psu
	cp -r $(TZ100_BOARD_DIR)/opensbi $(@D)/platform/tz100_psu
endef
OPENSBI_POST_PATCH_HOOKS += OPENSBI_APPLY_TZ100_PATCHES

# The kernel: the card's patches (board/tz100_psu/linux/patches) are efinix_tse's offloads and fixes, the drivers
# in this kernel's Kconfig files and Makefiles, the drivers for its interfaces.
define LINUX_APPLY_TZ100_PATCHES
	$(call TZ100_APPLY_EFINIX_PATCHES,linux)
	$(APPLY_PATCHES) $(@D) $(TZ100_BOARD_DIR)/linux/patches \*.patch
endef
LINUX_POST_PATCH_HOOKS += LINUX_APPLY_TZ100_PATCHES
