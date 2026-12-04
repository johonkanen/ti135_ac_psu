include $(sort $(wildcard $(BR2_EXTERNAL_TZ100_PATH)/package/*/*.mk))

# U-Boot's default environment (board/tz100_psu/u-boot/tz100_env.txt: the A/B boot of RAUC's slots), named by
# CONFIG_DEFAULT_ENV_FILE relative to U-Boot's source, where this puts it
define UBOOT_COPY_TZ100_ENV
	$(INSTALL) -m 0644 $(BR2_EXTERNAL_TZ100_PATH)/board/tz100_psu/u-boot/tz100_env.txt $(@D)/tz100_env.txt
endef
UBOOT_POST_PATCH_HOOKS += UBOOT_COPY_TZ100_ENV

# The card's kernel patches (board/tz100_psu/linux/patches): after br2-efinix's (BR2_LINUX_KERNEL_PATCH, applied by
# linux.mk's own post-patch hook, registered before this one), since they change its efinix_tse driver
define LINUX_APPLY_TZ100_PATCHES
	$(APPLY_PATCHES) $(@D) $(BR2_EXTERNAL_TZ100_PATH)/board/tz100_psu/linux/patches \*.patch
endef
LINUX_POST_PATCH_HOOKS += LINUX_APPLY_TZ100_PATCHES
