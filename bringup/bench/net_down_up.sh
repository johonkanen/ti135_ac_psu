#!/bin/sh
# On the card, as root, the power supply off: eth0 down and up up to $1 times (5), until the transmit side stands
# (issues.md 13). Then the DMA's and the MAC's registers and what brings it back, into /data/log/net_down_up.log, and
# the card restarted. A restart comes after 4 minutes whatever happens. Start it with setsid: the connection goes.
LOG=/data/log/net_down_up.log; exec >> $LOG 2>&1; echo "==== $(date), up $(cut -d' ' -f1 /proc/uptime)"
(sleep 240; echo "the time is over"; sync; reboot; sleep 20; reboot -f) & SAFETY=$!
GW=$(ip route | awk '/^default/ {print $3; exit}')
r() { echo "$1=$(devmem $1 32)"; }
regs() {
    echo "-- $*, up $(cut -d' ' -f1 /proc/uptime)"
    # the transmit DMA: status, interrupts pending, bytes done, next descriptor; the receive DMA's status
    echo "dma $(r 0xe83000ac) $(r 0xe83000d4) $(r 0xe83000e0) $(r 0xe83000f0) rx $(r 0xe830002c)"
    echo "mac $(r 0xe9100008) sent $(r 0xe9100068) received $(r 0xe910006c) cut $(r 0xe910008c)"
    echo "resets $(r 0xe9100200) $(r 0xe9100204) $(r 0xe9100208) $(r 0xe910020c)"
    # an image with eth_tx_path's status (eth_mac_soc.vhd): twice, to see what moves
    for i in 1 2; do echo "path $(r 0xe9100220) $(r 0xe9100224) $(r 0xe9100228) $(r 0xe910022c) mac $(r 0xe9100230)"; done
    echo "driver sent $(cat /sys/class/net/eth0/statistics/tx_packets) irq $(awk '/eth tx/ {print $2}' /proc/interrupts)"
    h=$(($(devmem 0xe83000f0 32) & 0xffff8000)); for i in 0 1 2 3 4 5; do a=$((h + i * 64)); echo -n " d$i $(devmem $a 32)/$(devmem $((a + 4)) 32)"; done; echo
}
answers() { for i in 1 2 3 4 5 6; do ping -c1 -W1 $GW > /dev/null 2>&1 && return 0; done; return 1; }
n=0; regs before
while [ $n -lt ${1:-5} ]; do
    n=$((n + 1)); ip link set eth0 down; regs "down $n"; sleep 1; ip link set eth0 up
    ip route add default via $GW dev eth0 2> /dev/null; regs "up $n"
    if answers; then echo "round $n: the gateway answers"; continue; fi
    regs "round $n: STANDS"; sleep 2; regs "2 s later"; dmesg | grep -v Promisc | tail -5; sync
    devmem 0xe910020c 32 1; sleep 1; devmem 0xe910020c 32 0; sleep 1; regs "the transmit stream's reset again"
    answers && echo "BACK by the stream's reset"
    devmem 0xe83000ac 32 4; sleep 1; regs "the transmit DMA stopped"
    answers && echo "BACK by the DMA's stop"; regs "after it"
    ip link set eth0 down; sleep 1; ip link set eth0 up; ip route add default via $GW dev eth0 2> /dev/null
    answers && echo "BACK by down and up again"; regs "down and up again"
    echo "restart"; sync; reboot; exit
done
kill $SAFETY; echo "never stood in $n rounds"; sync
