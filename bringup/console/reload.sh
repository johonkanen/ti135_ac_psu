#!/bin/bash
# Loads a bitstream over JTAG (../load.sh, default the golden image) and stops U-Boot's autoboot through conlog.py.
here="$(cd "$(dirname "$0")" && pwd)"
n=$(wc -l < "$here/console.log")
"$here/../load.sh" "$@" 2>&1 | grep "Device ID"
for i in $(seq 1 60); do tail -n +$((n + 1)) "$here/console.log" | grep -q "Hit any key" && break; sleep 0.5; done
printf ' \n' > "$here/cmd.fifo"; sleep 1
tail -2 "$here/console.log"
