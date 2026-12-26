"""The DHB's command limit raised in steps: with each a start to idle, the whole start captured, idle held, stop, power off.

    dhb_limit.py HOST OUT_PREFIX [--limits 0.05,0.075,0.1] [--peak 4.0]

Ends at the first trip, start current over --peak (A) or link more than 10 V from 130 V at idle, and then sets the limit
back to 0.05; otherwise the last one stays set. The start's capture: 3.125 MS/s, 2.56 s, dhb current, both links.
The power stage runs: only with someone at the bench."""
import argparse, base64, os, signal, socket, sys, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
from psud_ws import PsudWs

a = argparse.ArgumentParser(); a.add_argument("host"); a.add_argument("out")
a.add_argument("--limits", default="0.05,0.075,0.1"); a.add_argument("--peak", type=float, default=4.0)
a.add_argument("--dry", action="store_true", help="the supply never started: the capture only")
args = a.parse_args(); limits = [float(x) for x in args.limits.split(",")]
if not all(0.02 <= x <= 0.15 for x in limits): sys.exit("limits within 0.02 .. 0.15")
signal.signal(signal.SIGTERM, lambda *_: sys.exit("terminated"))
LENGTH, FS = 8_000_000, 3.125e6
link = lambda r: (r + 15.197) / 16.857480
amps = lambda r: (r + 192.8) / -256

def download(number, into):
    s = socket.create_connection((args.host, 5004), timeout=10); k = base64.b64encode(os.urandom(16)).decode()
    s.sendall(f"GET /capture?id={number} HTTP/1.1\r\nHost: {args.host}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {k}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode())
    buf = b""
    while b"\r\n\r\n" not in buf: buf += s.recv(1)
    want = LENGTH * 16 + 10; data = bytearray(want); view = memoryview(data); got = 0
    while got < want:
        n = s.recv_into(view[got:], min(want - got, 1 << 20))
        if n == 0: return
        got += n
    into.append(np.frombuffer(data, dtype="<i2", offset=10).reshape(-1, 8))

ws = PsudWs(args.host, hold="dhb_limit"); ws.pump(3); good = True
trip = lambda: (ws.status.get("dhb_trip") or [0])[0]
def config(**c): ws.send({"type": "config", "config": c}); ws.pump(0.5)
try:
    for x in limits:
        config(divider=39, length=LENGTH, pre_percent=95, trigger_channel=6,  # (output test: a sensor's jump at power on is no trigger)
               trigger_edge=0, trigger_level=32767, mode="normal",
               sources=[19, 15, 11, 41, 42, 20, 21, 33], dhb_limit_high=x, dhb_limit_low=-x)
        ws.captures.clear(); ws.send({"type": "single"}); ws.pump(2.7)  # (the capture's time before the force is 2.43 s: it must have passed)
        t_start = time.time()
        if not args.dry: ws.send({"type": "supply_run"}); ws.pump(5, until=lambda: ws.status.get("supply") in ("idle", "tripped"))
        ws.send({"type": "force"}); reached = ws.status.get("supply"); t_idle = time.time()
        # the command over 3 s of idle, from the statuses
        commands, links, seen = [], [], 0.0
        ws.pump(2.0, until=lambda: ws.captures)
        # downloaded while the supply idles: its power off is a change of the settings, which lets go of the capture
        got = []
        if ws.captures and ws.captures[-1][0].get("download"):
            t = threading.Thread(target=download, args=(ws.captures[-1][0]["capture"], got), daemon=True); t.start()
            while t.is_alive() and time.time() - t_idle < 12: ws.pump(0.1)
        t_idle = time.time()
        while time.time() - t_idle < 3.0 and ws.status.get("supply") == "idle":
            ws.pump(0.1)
            if ws.status_at != seen:
                seen = ws.status_at; commands.append((ws.status.get("dhb_control") or [0])[0]); links.append(ws.status["dc_links"])
        print(f"limit {x}: {reached} after {t_idle - t_start:.2f} s; {ws.line()}", flush=True); tripped = trip() or ws.status.get("supply") != "idle"
        ws.send({"type": "supply_stop"}); ws.pump(1.2); ws.send({"type": "supply_power", "on": 0}); ws.pump(1.0)
        if commands:
            c, l = np.array(commands), np.array(links)
            print(f"   idle: command {c.min():+.4f} .. {c.max():+.4f}, mean {c.mean():+.4f}, at the limit in {np.mean(abs(c) > x * 0.98) * 100:.0f} % of {len(c)} statuses; "
                  f"links {l[:, 0].min():.1f} .. {l[:, 0].max():.1f}, {l[:, 1].min():.1f} .. {l[:, 1].max():.1f} V")
        peak = None
        if ws.captures:
            header = ws.captures[-1][0]
            if not header.get("download"): got = [ws.captures[-1][1]]
            print(f"   captures {len(ws.captures)}, forced {header.get('forced')}, lost {header.get('lost')}, downloaded {bool(got)}")
            if got:
                s = got[0]; i = amps(s[:, 0].astype(np.float32))
                dark = np.flatnonzero(s[:, 0] == -32768); dark = int(dark[-1]) + 1 if len(dark) else 0  # the sensor without its supply reads its end
                i[:dark + 3000] = 0.0; at = int(np.argmax(abs(i))); peak = float(abs(i[at]))
                print(f"   start: sensor alive {(len(i) - dark) / FS:.2f} s before the end; DHB current {i.min():+.2f} .. {i.max():+.2f} A, the largest {(len(i) - at) / FS:.3f} s before the capture's end; primary (single readings) at the most "
                      f"{link(s[:, 1].max()):.1f} V, secondary {link(s[:, 2].astype(float)[:1000].mean()):.1f} V before, {link(s[:, 2].max()):.1f} V at the most")
                a0, a1 = max(0, at - 50000), at + 50000
                np.savez_compressed(f"{args.out}_{x}.npz", around_peak=s[a0:a1], every_100th=s[::100], rate=FS, sources=[19, 15, 11, 41, 42, 20, 21, 33])
        ok = reached == "idle" and not tripped and peak is not None and peak < args.peak and links and all(abs(v - 130) < 10 for l in links for v in l)
        print(f"   {'as expected' if ok else 'LOOK'}", flush=True)
        if not ok: good = False; break
finally:
    ws.send({"type": "supply_stop"}); ws.pump(0.8); ws.send({"type": "supply_power", "on": 0}); ws.pump(1.0)
    if not good: config(dhb_limit_high=0.05, dhb_limit_low=-0.05); print("the limit back at 0.05")
    print("off:", ws.line())
sys.exit(not good)
