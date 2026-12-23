#!/bin/bash
# Linux for the Tz100 card: Yocto 6.0 LTS (wrynose; linux/yocto: BitBake, OpenEmbedded-Core, meta-openembedded,
# meta-rauc) with the card's layer meta-tz100 and files of br2-efinix (Efinix's patches and common configurations, which
# the recipes take from there: Efinix publishes them for Buildroot only).
#   ./build.sh                 everything -> output/images/ (what has not changed is not built again)
#   ./build.sh config          only makes the build directory (build/conf)
#   ./build.sh <bitbake args>  bitbake, e.g. linux-tz100, psud, -c menuconfig linux-tz100, -c devshell u-boot-tz100
#                              (the results stay in the build directory: ./build.sh puts them in output/images)
# Images (output/images):
#   update.raucb       the update a card takes over the network: the root filesystem with the kernel, psud, the web pages
#                      and the FPGA application image, signed with keys/development.key.pem (RAUC_KEY and RAUC_CERT
#                      override it)
#   boot_update.bin    OpenSBI and U-Boot for psud's update page; flash_boot.bin the same for the SPI flash (0x600000)
#   emmc.img(.gz)      the eMMC image of a first installation (board/genimage.cfg)
#   rootfs.cpio.uboot  initramfs for the first programming; rootfs.cpio, rootfs.tar, rootfs.ext4 the same root filesystem
#   Image, linux.dtb, vmlinux, fw_jump.bin, fw_jump.elf, u-boot.bin
# BUILD_DIR is the build directory (build/), about 20 GB; the downloads and the shared state are in ~/.yocto-dl and
# ~/.yocto-sstate for all checkouts (build/conf/local.conf).
set -e
here="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="${BUILD_DIR:-$here/build}"
images="$here/output/images"
# under WSL, without the Windows directories (their programs are not the build's, and looking in them is slow)
PATH="$(printf '%s' "$PATH" | tr ':' '\n' | grep -v -e '[[:space:]]' -e '^/mnt/' | paste -sd: -)"
export PATH

# BitBake asks the Yocto Project's server which built tools it can fetch, with Python's websockets module: from
# ~/.yocto-venv if the PC has none of its own (python3 -m venv ~/.yocto-venv; ~/.yocto-venv/bin/pip install websockets).
# Without it the compilers are built here, which only takes longer.
if ! python3 -c 'import websockets' 2>/dev/null && [ -x "$HOME/.yocto-venv/bin/python3" ]; then
    PATH="$HOME/.yocto-venv/bin:$PATH"
fi

for m in bitbake openembedded-core meta-openembedded meta-rauc; do
    [ -e "$here/yocto/$m/.git" ] || { echo "no linux/yocto/$m: git submodule update --init linux/yocto/$m" >&2; exit 1; }
done
[ -d "$here/br2-efinix/patches" ] || { echo "no linux/br2-efinix: git submodule update --init linux/br2-efinix" >&2; exit 1; }

# the version of the update and what psud shows; the signing key
TZ100_COMMIT="$(git -C "$here" describe --always --dirty 2>/dev/null || echo unknown)"
RAUC_KEY="$(realpath -m "${RAUC_KEY:-$here/keys/development.key.pem}")"
RAUC_CERT="$(realpath -m "${RAUC_CERT:-$here/meta-tz100/board/rauc/keyring.pem}")"
export TZ100_COMMIT RAUC_KEY RAUC_CERT
export BB_ENV_PASSTHROUGH_ADDITIONS="$BB_ENV_PASSTHROUGH_ADDITIONS TZ100_COMMIT RAUC_KEY RAUC_CERT"
if [ $# = 0 ] && [ ! -f "$RAUC_KEY" ]; then
    echo "no RAUC signing key $RAUC_KEY: linux/rauc_keys.sh (or RAUC_KEY)" >&2; exit 1
fi

export TEMPLATECONF="$here/meta-tz100/conf/templates/default" BITBAKEDIR="$here/yocto/bitbake"
# shellcheck disable=SC1091
set -- "$BUILD_DIR" "$@"
build_args=("${@:2}")
set +e; . "$here/yocto/openembedded-core/oe-init-build-env" "$BUILD_DIR" > /dev/null || exit 1; set -e

case "${build_args[0]}" in
config) exit 0 ;;
"") ;;
*) exec bitbake "${build_args[@]}" ;;
esac

# Twice if the first ends with an error: BitBake also does so when all is built but the Yocto Project's server did not have
# a file it had announced (built here instead). The second run then has nothing to do; a real error stops it again.
bitbake tz100-images || { echo "build.sh: once more, for what the first run left" >&2; bitbake tz100-images; }
deploy="$(bitbake-getvar -q --value -r tz100-images DEPLOY_DIR_IMAGE)"
mkdir -p "$images"
put() { cp -L --reflink=auto --sparse=always "$deploy/$1" "$images/${2:-$1}"; }
put tz100-bundle-tz100-psu.raucb update.raucb
for f in boot_update.bin flash_boot.bin emmc.img emmc.img.gz rootfs.cpio.uboot Image linux.dtb vmlinux fw_jump.bin \
         fw_jump.elf u-boot.bin; do
    put "$f"
done
for t in ext4 cpio tar; do
    put "tz100-image-tz100-psu.rootfs.$t" "rootfs.$t"
done
ls -l "$images"
