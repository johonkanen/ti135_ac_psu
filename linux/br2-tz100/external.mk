include $(sort $(wildcard $(BR2_EXTERNAL_TZ100_PATH)/package/*/*.mk))

# U-Boot's default environment (board/tz100_psu/u-boot/tz100_env.txt: the A/B boot of RAUC's slots), named by
# CONFIG_DEFAULT_ENV_FILE relative to U-Boot's source, where this puts it
define UBOOT_COPY_TZ100_ENV
	$(INSTALL) -m 0644 $(BR2_EXTERNAL_TZ100_PATH)/board/tz100_psu/u-boot/tz100_env.txt $(@D)/tz100_env.txt
endef
UBOOT_POST_PATCH_HOOKS += UBOOT_COPY_TZ100_ENV
