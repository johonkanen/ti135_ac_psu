################################################################################
#
# psud: the Tz100 card's PSU daemon (daemon/), and the web pages (web/)
#
# Built from the repository's daemon/ in place (cargo --manifest-path), its output in this package's build
# directory: the package's own "source" is an empty stub, so Buildroot copies nothing. riscv32gc is a Rust tier 3
# target: the host's rustup nightly of daemon/rust-toolchain.toml builds std from source (rust-src), linked by
# Buildroot's GCC against its glibc.
#
################################################################################

PSUD_VERSION = local
PSUD_SITE = $(BR2_EXTERNAL_TZ100_PATH)/package/psud/stub
PSUD_SITE_METHOD = local
PSUD_LICENSE = MIT
PSUD_REPOSITORY = $(BR2_EXTERNAL_TZ100_PATH)/../..
PSUD_DEPENDENCIES = toolchain

PSUD_CARGO = cd $(PSUD_REPOSITORY)/daemon && env -u RUSTUP_TOOLCHAIN PATH="$(HOME)/.cargo/bin:$(PATH)" \
	CARGO_TARGET_DIR="$(@D)/target" cargo

define PSUD_BUILD_CMDS
	$(PSUD_CARGO) build --release --locked --target riscv32gc-unknown-linux-gnu \
		--config 'target.riscv32gc-unknown-linux-gnu.linker="$(TARGET_CC)"'
endef

define PSUD_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/target/riscv32gc-unknown-linux-gnu/release/psud $(TARGET_DIR)/usr/bin/psud
	$(STRIPCMD) $(TARGET_DIR)/usr/bin/psud
	mkdir -p $(TARGET_DIR)/usr/share/psud/web
	$(INSTALL) -D -m 0644 $(PSUD_REPOSITORY)/daemon/programs/control.prog $(TARGET_DIR)/usr/share/psud/control.prog
	cp -a $(PSUD_REPOSITORY)/web/. $(TARGET_DIR)/usr/share/psud/web/
endef

# its settings directory /var/lib/psud is a link to the data partition (board/tz100_psu/post-build.sh)
define PSUD_INSTALL_INIT_SYSV
	$(INSTALL) -D -m 0755 $(BR2_EXTERNAL_TZ100_PATH)/package/psud/S03psud $(TARGET_DIR)/etc/init.d/S03psud
endef

$(eval $(generic-package))
