SUMMARY = "psud, the Tz100 card's PSU daemon, and the web pages"
DESCRIPTION = "Built from the repository's daemon/ and web/ in place: the oscilloscope and supply web pages, the scope \
and the supply over WebSocket, the stream on port 5004. Started by /etc/init.d/S01psud (tz100-base)."
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

inherit cargo

# The crates and their checksums as daemon/Cargo.lock has them: a change of the daemon's dependencies needs no change
# here. (cargo-update-recipe-crates writes the same into an include file.)
python () {
    import re
    lock = os.path.join(d.getVar('TZ100_REPO'), 'daemon', 'Cargo.lock')
    bb.parse.mark_dependency(d, lock)
    uris = []
    for package in open(lock, encoding='utf-8').read().split('[[package]]')[1:]:
        field = dict(re.findall(r'^(\w+) = "([^"]*)"$', package, re.M))
        if 'source' not in field:
            continue            # psud itself
        if field['source'] != 'registry+https://github.com/rust-lang/crates.io-index':
            bb.fatal('%s: %s is not from crates.io' % (lock, field['name']))
        uris.append('crate://crates.io/%(name)s/%(version)s' % field)
        d.setVarFlag('SRC_URI', '%(name)s-%(version)s.sha256sum' % field, field['checksum'])
    d.setVar('SRC_URI', ' '.join(uris))
}

inherit externalsrc
EXTERNALSRC = "${TZ100_REPO}/daemon"
EXTERNALSRC_BUILD = "${WORKDIR}/build"
# no oe-logs and oe-workdir links in the daemon's directory
EXTERNALSRC_SYMLINKS = ""

# build.rs asks git for the commit, which the pages and the face panel show: built again when it changes
do_compile[vardeps] += "TZ100_COMMIT"

do_install () {
	install -D -m 0755 ${B}/target/${CARGO_TARGET_SUBDIR}/psud ${D}${bindir}/psud
	install -D -m 0644 ${S}/programs/control.prog ${D}${datadir}/psud/control.prog
	install -d ${D}${datadir}/psud/web
	cp -r --no-preserve=ownership ${TZ100_REPO}/web/. ${D}${datadir}/psud/web/
	# its settings are on the data partition
	install -d ${D}${localstatedir}/lib
	ln -s /data/psud ${D}${localstatedir}/lib/psud
}
do_install[file-checksums] += "${TZ100_REPO}/web:True"

RDEPENDS:${PN} = "tz100-base ethtool iproute2"
