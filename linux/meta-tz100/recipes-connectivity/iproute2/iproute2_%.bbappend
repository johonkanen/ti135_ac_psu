# the bridge from tc to iptables is not used: without it no iptables and its hundred modules
PACKAGECONFIG:remove = "iptables"
