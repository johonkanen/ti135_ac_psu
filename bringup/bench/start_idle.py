"""A supply start held at idle, a forced capture, then stop and power off, all on one /ws connection.

    start_idle.py HOST OUT.npz [--hold S] [--capture-at S] [--config JSON]

The scope: 12.5 MS/s, 60000 samples (4.8 ms), sources dhb test, pri 1 vdc_in, sec 0 vdc_out, sdm i_dab, input test,
pri 0 vac_in, pri 3 vfilt_in, vdc_in sync, unless --config gives others. The power stage runs: only with someone
at the bench."""
import argparse, json, os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from psud_ws import PsudWs

a = argparse.ArgumentParser(); a.add_argument("host"); a.add_argument("out")
a.add_argument("--hold", type=float, default=9.0); a.add_argument("--capture-at", type=float, default=4.0)
a.add_argument("--config", default="{}")
args = a.parse_args()
config = {"divider": 9, "length": 60000, "pre_percent": 10, "trigger_channel": 0, "trigger_edge": 0, "trigger_level": 1,
          "mode": "normal", "sources": [20, 15, 11, 19, 33, 14, 16, 41]}
config.update(json.loads(args.config))
ws = PsudWs(args.host, hold="start_idle"); ws.pump(3)
ws.send({"type": "config", "config": config}); ws.pump(0.5); ws.captures.clear()
t0 = time.time(); ws.send({"type": "supply_run"}); taken = False
try:
    while time.time() - t0 < args.hold:
        ws.pump(0.5); print(f"{time.time() - t0:6.2f} s  {ws.line()}", flush=True)
        if not taken and time.time() - t0 >= args.capture_at:
            taken = True
            if ws.status.get("supply") != "idle":
                print("not idle: no capture"); break
            c = ws.capture()
            if c: ws.save(args.out, c); print(f"{time.time() - t0:6.2f} s  capture {c[0]['capture']} to {args.out}")
            else: print("no capture")
finally:
    ws.send({"type": "supply_stop"}); ws.pump(1.5); print(f"{time.time() - t0:6.2f} s  stopped: {ws.line()}")
    ws.send({"type": "supply_power", "on": 0}); ws.pump(1.5); print(f"{time.time() - t0:6.2f} s  off: {ws.line()}")
