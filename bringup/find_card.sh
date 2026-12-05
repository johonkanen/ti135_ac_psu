#!/bin/bash
# Prints the card's IPv4 address (its DHCP lease changes): by its mDNS name first, else by a scan.
#   find_card.sh [name] [subnet]     default tz100-psu and the first three numbers of the PC's LAN address,
#                                    or CARD_SUBNET (e.g. 192.168.1)
# The name is asked through Windows when this runs under WSL (WSL's NAT does not pass multicast), else through
# the system's resolver; a link-local answer (169.254.x.x, which WSL cannot reach) is passed over. The scan asks every address of the /24 for psud's /system and takes the one whose
# hostname is the name. Exit status 1 when the card is not found.
name=${1:-tz100-psu}
address=""
if command -v powershell.exe > /dev/null 2>&1; then
    address=$(cd /mnt/c 2> /dev/null && powershell.exe -NoProfile -Command \
        "(Resolve-DnsName $name.local -Type A -ErrorAction SilentlyContinue).IPAddress" \
        2> /dev/null | tr -d '\r' | grep -E '^[0-9.]+$' | grep -v '^169\.254\.' | head -1)
else
    address=$(getent ahostsv4 "$name.local" 2> /dev/null | awk '$1 !~ /^169\.254\./ { print $1; exit }')
fi
if [ -z "$address" ]; then
    subnet=${2:-$CARD_SUBNET}
    if [ -z "$subnet" ] && command -v powershell.exe > /dev/null 2>&1; then
        # the PC's address on its LAN (the interface with the default route), not WSL's own
        subnet=$(cd /mnt/c 2> /dev/null && powershell.exe -NoProfile -Command \
            "(Get-NetIPConfiguration | Where-Object { \$_.IPv4DefaultGateway } | Select-Object -First 1).IPv4Address.IPAddress" \
            2> /dev/null | tr -d '\r' | grep -E '^[0-9.]+$' | cut -d. -f1-3)
    fi
    [ -n "$subnet" ] || subnet=$(ip -4 route get 1.1.1.1 2> /dev/null | grep -o 'src [0-9.]*' | cut -d' ' -f2 | cut -d. -f1-3)
    address=$(for n in $(seq 1 254); do
        ( curl -s -m 2 "http://$subnet.$n/system" 2> /dev/null | grep -q "\"hostname\":\"$name\"" && echo "$subnet.$n" ) &
    done; wait)
    address=$(echo "$address" | head -1)
fi
[ -n "$address" ] || { echo "no card named $name found" >&2; exit 1; }
echo "$address"
