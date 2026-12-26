"""A 50 Hz sine on the output in closed loop from idle, a capture of a whole cycle with link sync off and one with
it as given, then stop and power off. One /ws connection; register 1420 by card.sh (SSH).

    sine_50hz.py HOST OUT_PREFIX [--amplitude 50] [--seconds 1.0] [--control 0x010201] [--regs 1421=395,...] [--sources ...]

The waveform: 400 points of two 25 us periods each (20 ms), repeated for the time. The scope: 1.5625 MS/s, 40000
samples (25.6 ms), sources output test, sec 0 vdc_out, vdc_out sync, vfilt_out sync, control u_ref, sdm iac_out mid,
vdc_in sync, dhb test. The power stage runs: only with someone at the bench."""
import argparse, math, os, subprocess, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from psud_ws import PsudWs

a = argparse.ArgumentParser(); a.add_argument("host"); a.add_argument("out")
a.add_argument("--amplitude", type=float, default=50.0); a.add_argument("--seconds", type=float, default=1.0)
a.add_argument("--control", default="0x010201")
a.add_argument("--regs", default="", help="registers set before link sync is enabled: 1421=395,1424=375"); a.add_argument("--sources", default="21,11,42,37,31,39,41,20")
args = a.parse_args()
here = os.path.dirname(os.path.abspath(__file__))
def reg(r, v=None):
    cmd = f"devmem {0xe8100000 + 4 * r:#x} 32" + (f" {v}" if v is not None else "")
    return subprocess.run([os.path.join(here, "..", "card.sh"), cmd], env=dict(os.environ, CARD=args.host),
                          capture_output=True, text=True, timeout=30).stdout.strip()
def live(on):  # captures for the pages, not while measuring
    ws.live = 0.5 if on else None
points = [[round(args.amplitude * math.sin(2 * math.pi * i / 400), 4), 2] for i in range(400)]
passes = max(1, round(args.seconds / 0.02))
config = {"divider": 79, "length": 40000, "pre_percent": 10, "trigger_channel": 0, "trigger_edge": 0, "trigger_level": 1,
          "mode": "normal", "sources": [int(x) for x in args.sources.split(",")]}
was = reg(1420)  # link sync as it is on the card: put back at the end
if not was: sys.exit("register 1420 not read: nothing done")
ws = PsudWs(args.host, hold="sine_50hz"); ws.pump(3)
ws.send({"type": "config", "config": config}); ws.pump(0.5); ws.captures.clear()
t0 = time.time(); ws.send({"type": "supply_run"})
def show(what): print(f"{time.time() - t0:6.2f} s  {what}: {ws.line()} out {ws.status.get('output')} control {ws.status.get('control')}", flush=True)
def ready():
    """The supply idle, no trip, and the status fresh (it comes several times a second)."""
    return (time.time() - ws.status_at < 1.5 and ws.status.get("supply") == "idle"
            and not (ws.status.get("dhb_trip") or [0])[0])
def sine(name):
    if not ready(): show(f"sine {name} not run: a trip, not idle or no status"); return False
    live(False); ws.pump(0.2)
    ws.send({"type": "waveform_load", "points": points, "passes": passes}); ws.pump(0.3)
    ws.send({"type": "waveform_run", "periods": passes * 800 + 10}); ws.pump(min(0.4, args.seconds / 2))
    if (ws.status.get("dhb_trip") or [0])[0]: show("trip"); return False
    c = ws.capture()
    if c: ws.save(f"{args.out}_{name}.npz", c)
    show(f"sine {name} {'captured' if c else 'no capture'}")
    live(True); ws.pump(args.seconds, until=lambda: not ((ws.status.get("output") or [0])[0] & 1)); ws.pump(0.3); show(f"sine {name} ended")
    return not (ws.status.get("dhb_trip") or [0])[0]
try:
    ws.pump(5, until=lambda: ws.status.get("supply") == "idle"); ws.pump(1.5); show("start")
    if ws.status.get("supply") != "idle": raise SystemExit("not idle")
    reg(1420, "0x10200"); ws.pump(0.6)  # (the card keeps it on: link_sync_control)
    if sine("sync_off") and args.control not in ("0", "0x100"):
        for item in filter(None, args.regs.split(",")):
            r, v = item.split("="); reg(int(r), v); ws.pump(0.6)
        reg(1420, args.control); ws.pump(0.6); value = reg(1420); ws.pump(0.6); show(f"link sync {value}")
        sine("sync_on")
finally:
    live(False)
    if time.time() - ws.status_at > 1.5: print("NO STATUS FROM THE CARD: what follows may not reach it", flush=True)
    ws.send({"type": "output_stop"}); ws.pump(0.2)
    ws.send({"type": "supply_stop"}); ws.pump(1.5); show("stopped")
    ws.send({"type": "supply_power", "on": 0}); ws.pump(1.5); show("off")
    reg(1420, was); print("1420 back:", reg(1420))
