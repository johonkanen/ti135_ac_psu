#!/bin/sh
# On the card, as root: a line a second about eth0 to /data/log/net_watch.log, for the network's dropouts
# (issues.md 13); bringup/bench/net_burst.py starts it. When the gateway has not answered for 8 s: what the kernel
# has to say, 45 s later the link negotiated again (ethtool -r), 45 s after that the interface down and up, each
# with how it went. Ends by itself after $1 seconds (1200).
#   the counters are the MAC's own: sent, received, in-errors, out-errors, pause frames sent and received
[ -f /tmp/net_watch.pid ] && kill $(cat /tmp/net_watch.pid) 2>/dev/null; echo $$ > /tmp/net_watch.pid
LOG=/data/log/net_watch.log; END=$(($(cut -d. -f1 /proc/uptime) + ${1:-1200})); S=/sys/class/net/eth0
GW=$(ip route | awk '/^default/ {print $3; exit}'); D=${TX_DMA:?}; R=${RX_DMA:?}
m() { devmem $((0xe9100000 + $1)) 32 2>/dev/null || echo -; }
up() { cut -d' ' -f1 /proc/uptime; }
say() { echo "$(up) == $*" >> $LOG; }
state() { { echo "$(up) == state"; ip -s link show eth0; ip neigh; tc -s qdisc show dev eth0; netstat -tn; grep eth /proc/interrupts; dmesg | tail -15; } >> $LOG 2>&1; sync; }
echo "$(up) start, gateway $GW, $(cat /proc/version)" > $LOG
echo "# uptime ping carrier | driver tx rx | mac cmd tx rx inerr outerr pausetx pauserx | dma tx rx | irq rx tx | backlog" >> $LOG
bad=0; since=0; stage=0
while [ $(cut -d. -f1 /proc/uptime) -lt $END ]; do
    if ping -c1 -W1 $GW > /dev/null 2>&1; then ok=1; else ok=0; fi
    echo "$(up) $ok $(cat $S/carrier 2>/dev/null) | $(cat $S/statistics/tx_packets) $(cat $S/statistics/rx_packets) | $(m 0x08) $(m 0x68) $(m 0x6c) $(m 0x88) $(m 0x8c) $(m 0x80) $(m 0x84) | $(devmem $D 32) $(devmem $R 32) | $(awk '/eth rx/ {r=$2+$3+$4+$5} /eth tx/ {t=$2+$3+$4+$5} END {print r, t}' /proc/interrupts) | $(tc -s qdisc show dev eth0 | awk '/backlog/ {print $2, $3; exit}')" >> $LOG
    if [ $ok = 1 ]; then
        [ $stage != 0 ] && { say "BACK after stage $stage, $bad pings lost"; state; }
        bad=0; stage=0; sleep 1; continue
    fi
    bad=$((bad + 1)); now=$(cut -d. -f1 /proc/uptime)
    if [ $stage = 0 ] && [ $bad -ge 8 ]; then stage=1; since=$now; say LOST; state
        # the sent and received counters stop at 65535: from zero again, now that nothing is lost by it (the
        # driver's rx_errors makes a jump), to see whether the MAC still sends
        c=$(m 0x08); [ "$c" = - ] || { devmem 0xe9100008 32 $((c | 0x80000000)); devmem 0xe9100008 32 $c; say "MAC counters from zero"; }
    elif [ $stage = 1 ] && [ $((now - since)) -ge 45 ]; then stage=2; since=$now; state; say "ethtool -r"; ethtool -r eth0 >> $LOG 2>&1
    elif [ $stage = 2 ] && [ $((now - since)) -ge 45 ]; then
        stage=3; since=$now; state; say "down and up"
        ip link set eth0 down; sleep 1; ip link set eth0 up; ip route add default via $GW dev eth0 2>> $LOG
    elif [ $stage = 3 ] && [ $((now - since)) -ge 45 ]; then stage=4; state; say "still lost"; fi
    sleep 1
done
say end; sync
