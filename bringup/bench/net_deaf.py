#!/usr/bin/env python3
"""Makes the card's receive side go deaf, or shows that it no longer does (issues.md 13): a burst of 64 small UDP
packets, as many as one receive poll takes, then silence. The driver before patch 0022 then lost its place in the ring
and heard nothing until the ring had gone round. After a hit it sends more packets until the card answers again.

    net_deaf.py HOST [--seconds 40]

The power supply must be off: a card gone deaf cannot be told to stop. Exit code 1: it went deaf.
"""
import argparse
import random
import socket
import subprocess
import sys
import time

p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
p.add_argument("host")
p.add_argument("--seconds", type=float, default=40)
a = p.parse_args()
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.connect((a.host, 9))


def burst(n):
    for _ in range(n):
        try:
            s.send(b"x")
        except OSError:         # the ICMP answer: nothing listens there
            pass


def heard(n):
    out = subprocess.run(["ping", "-c", str(n), "-i", "0.2", "-W", "1", a.host], capture_output=True, text=True).stdout
    return int(out.split(" received")[0].split()[-1]) if " received" in out else 0


if heard(3) < 3:
    sys.exit("the card does not answer to begin with")
end = time.time() + a.seconds
tries = 0
while time.time() < end:
    for n in (64, 63, 65, 128, random.randint(1, 700)):
        burst(n)
        time.sleep(0.02)
        tries += 1
        if heard(1) or heard(5):        # a single ping lost is not it
            continue
        print(f"deaf after a burst of {n}, try {tries}")
        t = time.time()
        while time.time() - t < 60:
            burst(random.randint(100, 900))
            time.sleep(0.1)
            if heard(3) >= 2:
                sys.exit(f"back after {time.time() - t:.0f} s of more packets")
        sys.exit("still deaf after 60 s of more packets")
print(f"{tries} bursts, the card answered after each")
