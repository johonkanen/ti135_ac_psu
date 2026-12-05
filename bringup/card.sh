#!/bin/bash
# Runs a command on the card over SSH as root (the admin login and its sudo: PLAN.md), the card found by
# find_card.sh (or CARD=address). The work that used the serial console, without it.
#   card.sh 'command'        e.g. card.sh 'devmem 0xe81014e0 32; tail /var/log/psud.log'
#   card.sh -put file path   copies a file to the card (as admin: /tmp, /home/admin)
here="$(cd "$(dirname "$0")" && pwd)"
card=${CARD:-$("$here/find_card.sh")} || exit 1
pass=$(mktemp); printf '#!/bin/sh\necho admin\n' > "$pass"; chmod +x "$pass"; trap 'rm -f "$pass"' EXIT
options="-o StrictHostKeyChecking=accept-new -o PreferredAuthentications=password -o ConnectTimeout=8 -o LogLevel=ERROR"
run() { SSH_ASKPASS="$pass" SSH_ASKPASS_REQUIRE=force DISPLAY=none setsid -w "$@"; }
if [ "$1" = -put ]; then
    run scp $options "$2" "admin@$card:$3"
else
    run ssh $options "admin@$card" "sudo sh -c $(printf '%q' "$*")"
fi
