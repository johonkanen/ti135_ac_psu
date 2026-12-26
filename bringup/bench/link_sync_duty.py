"""The output bridge open loop at a row of duties from idle, a capture at each, with link sync as given.

    link_sync_duty.py HOST OUT_PREFIX [--control 0x201] [--duties 0.5,0.6,...]

Each duty is a run of its own, stepping from the one before (25 V a step at most: the filter keeps its charge
between runs), held a second, the capture forced 0.4 s in. Ends at 0.5 (0 V). The scope: 12.5 MS/s, 60000 samples,
sources dhb test, sec 0 vdc_out, vdc_out sync, vfilt_out sync, sdm iac_out, pri 1 vdc_in, vdc_in sync, sdm i_dab.
The power stage runs: only with someone at the bench."""
import argparse, os, subprocess, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from psud_ws import PsudWs

a = argparse.ArgumentParser(); a.add_argument("host"); a.add_argument("out")
a.add_argument("--control", default="0x201"); a.add_argument("--duties", default="0.5,0.6,0.69,0.6,0.5,0.4,0.31,0.4,0.5")
args = a.parse_args()
here = os.path.dirname(os.path.abspath(__file__))
def reg(r, v=None):
    cmd = f"devmem {0xe8100000 + 4 * r:#x} 32" + (f" {v}" if v is not None else "")
    return subprocess.run([os.path.join(here, "..", "card.sh"), cmd], env=dict(os.environ, CARD=args.host),
                          capture_output=True, text=True, timeout=30).stdout.strip()
iac = None
config = {"divider": 9, "length": 60000, "pre_percent": 10, "trigger_channel": 0, "trigger_edge": 0, "trigger_level": 1,
          "mode": "normal", "sources": [20, 11, 42, 37, 17, 15, 41, 19]}
was = reg(1420)  # link sync as it is on the card: put back at the end
if not was: sys.exit("register 1420 not read: nothing done")
ws = PsudWs(args.host, hold="link_sync_duty"); ws.pump(3)
config["sources"][4] = ws.names.index("sdm iac_out")
ws.send({"type": "config", "config": config}); ws.pump(0.5); ws.captures.clear()
t0 = time.time(); ws.send({"type": "supply_run"})
def show(what): print(f"{time.time() - t0:6.2f} s  {what}: {ws.line()} adc {ws.status.get('adc_rates')} out {ws.status.get('output')}", flush=True)
try:
    ws.pump(5, until=lambda: ws.status.get("supply") == "idle"); ws.pump(1.5); show("start")
    if ws.status.get("supply") != "idle": raise SystemExit("not idle")
    reg(1420, args.control); ws.pump(0.5); show(f"link sync {reg(1420)}")
    before = 0.5
    for i, d in enumerate(float(x) for x in args.duties.split(",")):
        ws.send({"type": "output_test", "before": before, "after": d, "step": 2000, "periods": 40000})
        ws.pump(0.45)
        if (ws.status.get("dhb_trip") or [0])[0]: show("trip"); break
        c = ws.capture()
        if c: ws.save(f"{args.out}_{i}_{d}.npz", c)
        show(f"duty {d} {'captured' if c else 'no capture'} output {reg(1140)}")
        ws.send({"type": "output_stop"}); ws.pump(0.3); before = d
finally:
    ws.send({"type": "output_stop"}); ws.pump(0.2)
    ws.send({"type": "supply_stop"}); ws.pump(1.5); show("stopped")
    ws.send({"type": "supply_power", "on": 0}); ws.pump(1.5); show("off")
    reg(1420, was); print("1420 back:", reg(1420))
