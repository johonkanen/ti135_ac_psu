"""Packets of one byte fragments from the card (net_onebyte.c, running there), read and checked; issues.md 13.

    net_onebyte.py HOST [--port 5555] [--packets 500]

Ends with 0 when all came whole. Before patch 0023 the card's transmitter stood at the first."""
import argparse, socket, sys, time
a = argparse.ArgumentParser(); a.add_argument("host"); a.add_argument("--port", type=int, default=5555)
a.add_argument("--packets", type=int, default=500); args = a.parse_args()
s = socket.create_connection((args.host, args.port), timeout=5); s.settimeout(5); got, t0 = b"", time.time()
try:
    while len(got) < args.packets * 16:
        d = s.recv(65536)
        if not d: break
        got += d
except OSError as e: print("stopped:", repr(e))
whole = got == b"abcdefghijklmnop" * args.packets
print(f"{len(got) // 16} of {args.packets} packets in {time.time() - t0:.1f} s, {'all whole' if whole else 'NOT WHOLE'}")
sys.exit(not whole)
