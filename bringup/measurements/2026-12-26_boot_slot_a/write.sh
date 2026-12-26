#!/bin/sh
# the new OpenSBI into the boot code's slot A (/dev/mtd1, "opensbi"), compared; the old one back if it does not read back
cd /tmp/slota || exit 1
trap '' HUP INT TERM
exec > log 2>&1
grep -q '^mtd1: 00080000 00001000 "opensbi"$' /proc/mtd || { echo "REFUSED: mtd1 is not opensbi"; echo DONE; exit 1; }
sha256sum -c sums || { echo "REFUSED: the files are not whole"; echo DONE; exit 1; }
dd if=/dev/mtd1 bs=4096 count=33 2>/dev/null | cmp - sa_old.bin || { echo "REFUSED: slot A is not what was saved"; echo DONE; exit 1; }
put() { for n in 1 2 3; do flashcp "$1" /dev/mtd1; sync; echo 3 > /proc/sys/vm/drop_caches; dd if=/dev/mtd1 bs=4096 count=33 2>/dev/null | cmp - "$1" && { echo "$1 written and read back, try $n"; return 0; }; echo "$1: try $n does not read back"; done; return 1; }
cut -d' ' -f1 /proc/uptime
if put sa_new.bin; then echo "RESULT new"; elif put sa_old.bin; then echo "RESULT the old one back"; else echo "RESULT BROKEN: DO NOT POWER OFF"; fi
cut -d' ' -f1 /proc/uptime
echo DONE
