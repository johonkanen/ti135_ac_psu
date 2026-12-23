SUMMARY = "All images of the Tz100 card (linux/build.sh copies them to linux/output/images)"
LICENSE = "MIT"
INHIBIT_DEFAULT_DEPS = "1"
inherit nopackages
do_fetch[noexec] = "1"
do_unpack[noexec] = "1"
do_patch[noexec] = "1"
do_configure[noexec] = "1"
do_compile[noexec] = "1"
do_install[noexec] = "1"
do_build[depends] += "tz100-bundle:do_deploy tz100-boot-images:do_deploy tz100-emmc:do_deploy tz100-image:do_image_complete \
                      virtual/kernel:do_deploy"
