# The card's start (rcS, rcK: the scripts S??* in /etc/init.d), udhcpc's script, and the applets the card uses beyond
# OpenEmbedded-Core's (tz100.cfg).
FILESEXTRAPATHS:prepend := "${THISDIR}/files:"
SRC_URI += "file://tz100.cfg"
