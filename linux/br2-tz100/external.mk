include $(sort $(wildcard $(BR2_EXTERNAL_TZ100_PATH)/package/*/*.mk))

# U-Boot's default environment (board/tz100_psu/u-boot/tz100_env.txt: the A/B boot of RAUC's slots), named by
# CONFIG_DEFAULT_ENV_FILE relative to U-Boot's source, where this puts it
define UBOOT_COPY_TZ100_ENV
	$(INSTALL) -m 0644 $(BR2_EXTERNAL_TZ100_PATH)/board/tz100_psu/u-boot/tz100_env.txt $(@D)/tz100_env.txt
endef
UBOOT_POST_PATCH_HOOKS += UBOOT_COPY_TZ100_ENV

# OpenSBI's platform of the card (board/tz100_psu/opensbi) into OpenSBI's source, where BR2_TARGET_OPENSBI_PLAT
# looks for it (what br2-efinix's opensbi-ext package did while br2-efinix was an external tree here)
define OPENSBI_COPY_TZ100_PLATFORM
	rm -rf $(@D)/platform/tz100_psu
	cp -r $(BR2_EXTERNAL_TZ100_PATH)/board/tz100_psu/opensbi $(@D)/platform/tz100_psu
endef
OPENSBI_POST_PATCH_HOOKS += OPENSBI_COPY_TZ100_PLATFORM

# The kernel's patches. Efinix's drivers come from br2-efinix's patches for Linux 6.6, without their changes to
# the kernel's own Kconfig files and Makefiles, which do not apply to a newer kernel (efinix_drivers.py writes them
# so into the build directory). Then the card's patches (board/tz100_psu/linux/patches): efinix_tse's offloads
# and fixes, the drivers in this kernel's Kconfig files and Makefiles, the drivers for its interfaces.
TZ100_LINUX_DIR = $(BR2_EXTERNAL_TZ100_PATH)/board/tz100_psu/linux
define LINUX_APPLY_TZ100_PATCHES
	rm -rf $(@D)/.efinix-drivers && mkdir $(@D)/.efinix-drivers
	$(TZ100_LINUX_DIR)/efinix_drivers.py $(BR2_EXTERNAL_EFINIX_PATH)/patches/linux/6.6 $(@D)/.efinix-drivers
	$(APPLY_PATCHES) $(@D) $(@D)/.efinix-drivers \*.patch
	$(APPLY_PATCHES) $(@D) $(TZ100_LINUX_DIR)/patches \*.patch
endef
LINUX_POST_PATCH_HOOKS += LINUX_APPLY_TZ100_PATCHES
