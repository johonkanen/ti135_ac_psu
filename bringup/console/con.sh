#!/bin/bash
# Sends commands to the card's console through conlog.py and prints the log lines each produced.
#   con.sh [-t secs] 'cmd' ...      (secs: how long to wait after each command, default 4)
here="$(cd "$(dirname "$0")" && pwd)"; t=4
[ "$1" = -t ] && { t=$2; shift 2; }
for c in "$@"; do
    n=$(wc -l < "$here/console.log")
    printf '%s\n' "$c" > "$here/cmd.fifo"
    sleep "$t"
    tail -n +$((n + 1)) "$here/console.log"
done
