"""A start held at idle, a capture with link sync off, link sync enabled (register 1420), a second capture,
stop and power off, link sync as it was before. One /ws connection; the register by card.sh (SSH).

    link_sync_idle.py HOST OUT_PREFIX [--control 0x101,0x201] [--delay CLOCKS] [--sources 20,15,...]

The scope: 12.5 MS/s, 60000 samples, sources dhb test, pri 1 vdc_in, sec 0 vdc_out, sdm i_dab, vdc_in sync,
vdc_out sync, vfilt_out sync, input test. The power stage runs: only with someone at the bench."""
import argparse, os, subprocess, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from psud_ws import PsudWs

a = argparse.ArgumentParser(); a.add_argument("host"); a.add_argument("out")
a.add_argument("--control", default="0x101", help="comma separated: a capture with each")
a.add_argument("--sources", default="20,15,11,19,41,42,37,33"); a.add_argument("--delay", default=None)
args = a.parse_args()
here = os.path.dirname(os.path.abspath(__file__))
def reg(r, v=None):
    cmd = f"devmem {0xe8100000 + 4 * r:#x} 32" + (f" {v}" if v is not None else "")
    return subprocess.run([os.path.join(here, "..", "card.sh"), cmd], env=dict(os.environ, CARD=args.host),
                          capture_output=True, text=True, timeout=30).stdout.strip()
config = {"divider": 9, "length": 60000, "pre_percent": 10, "trigger_channel": 0, "trigger_edge": 0, "trigger_level": 1,
          "mode": "normal", "sources": [int(x) for x in args.sources.split(",")]}
was = reg(1420)  # link sync as it is on the card: put back at the end
if not was: sys.exit("register 1420 not read: nothing done")
ws = PsudWs(args.host, hold="link_sync_idle"); ws.pump(3)
ws.send({"type": "config", "config": config}); ws.pump(0.5); ws.captures.clear()
t0 = time.time(); ws.send({"type": "supply_run"})
def show(what): print(f"{time.time() - t0:6.2f} s  {what}: {ws.line()}", flush=True)
def take(name):
    c = ws.capture()
    if c: ws.save(f"{args.out}_{name}.npz", c); show(f"capture {name}")
    else: show(f"no capture {name}")
try:
    ws.pump(5, until=lambda: ws.status.get("supply") == "idle"); ws.pump(1.5); show("start")
    if ws.status.get("supply") != "idle": raise SystemExit("not idle")
    reg(1420, "0x10200"); ws.pump(0.6)  # (the card keeps it on: link_sync_control)
    take("off")
    if args.delay: reg(1421, args.delay)
    for control in args.control.split(","):
        reg(1420, control); ws.pump(1.0); show(f"link sync {reg(1420)} delay {reg(1421)} requests {reg(1422)}")
        take(f"on_{control}")
    ws.pump(0.5); show("held")
finally:
    ws.send({"type": "supply_stop"}); ws.pump(1.5); show("stopped")
    ws.send({"type": "supply_power", "on": 0}); ws.pump(1.5); show("off")
    reg(1420, was); print("1420 back:", reg(1420))
