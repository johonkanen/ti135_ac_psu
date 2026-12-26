"""One way of stopping the supply during a 20 V, 50 Hz sine from idle, no load: what stops, how fast, what psud's log says.

    stops.py HOST script|panel|killed|trip [--volts 20] [--trip-at 125]

script: this script's supply_stop. panel: someone presses STOP within 20 s. killed: the process that started the supply is
killed (-9), nothing sent. trip: the DHB's overvoltage limit lowered under the link's 130 V, set back afterwards. Whatever
happens the supply is stopped and powered off at the end. The power stage runs: only with someone at the bench."""
import argparse, json, math, os, signal, subprocess, sys, time, urllib.request
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from psud_ws import PsudWs

a = argparse.ArgumentParser(); a.add_argument("host"); a.add_argument("way", choices=["script", "panel", "killed", "trip"])
a.add_argument("--volts", type=float, default=20.0); a.add_argument("--trip-at", type=float, default=125.0)
a.add_argument("--child", action="store_true", help=argparse.SUPPRESS)
args = a.parse_args()
SECONDS = 25.0
points = [[round(args.volts * math.sin(2 * math.pi * i / 400), 4), 2] for i in range(400)]
passes = round(SECONDS / 0.02)
def system(): return json.load(urllib.request.urlopen(f"http://{args.host}/system", timeout=3))
def start(ws):
    """Idle, then the sine: True when it runs."""
    ws.pump(3); ws.send({"type": "supply_run"}); ws.pump(5, until=lambda: ws.status.get("supply") == "idle"); ws.pump(1.0)
    print("idle:   ", ws.line(), flush=True)
    if ws.status.get("supply") != "idle" or (ws.status.get("dhb_trip") or [0])[0]: return False
    ws.send({"type": "waveform_load", "points": points, "passes": passes}); ws.pump(0.3)
    ws.send({"type": "waveform_run", "periods": passes * 800 + 10}); ws.pump(1.5)
    print("sine:   ", ws.line(), "output", ws.status.get("output"), flush=True)
    return bool((ws.status.get("output") or [0])[0] & 1)
def standing(st): return st.get("supply") in ("stopped", "off", "tripped") and not (st.get("output") or [0])[0] & 1 and not (st.get("dhb") or [0])[0] & 3

if args.child:  # the one that is killed
    ws = PsudWs(args.host, hold="stops")
    print("RUNNING" if start(ws) else "NOT RUNNING", flush=True)
    ws.pump(60); sys.exit()

ok, limit, ws, child = False, None, None, None
try:
    if args.way == "killed":
        child = subprocess.Popen([sys.executable, __file__, args.host, "killed", "--volts", str(args.volts), "--child"], stdout=subprocess.PIPE, text=True)
        running = False
        for line in child.stdout:
            print(line, end="")
            if "RUNNING" in line: running = line.startswith("RUNNING"); break
        if not running: raise SystemExit("the sine did not start")
        before = system()["supply"]; child.kill(); t0 = time.time(); print(f"killed; before it: {before}", flush=True); state = before
        while time.time() - t0 < 10 and state not in ("stopped", "off", "tripped"):
            time.sleep(0.2); state = system()["supply"]
        took = time.time() - t0; ok = state in ("stopped", "off") and took < 4.5
        print(f"{took:.2f} s after it: {state}")
    else:
        ws = PsudWs(args.host, hold="stops"); hello = {}
        if not start(ws): raise SystemExit("the sine did not start")
        if args.way == "script": ws.send({"type": "supply_stop"}); wait = 3
        if args.way == "trip": limit = 150.0; ws.send({"type": "config", "config": {"dhb_overvoltage": args.trip_at}}); wait = 3
        if args.way == "panel": print("\a>>> PRESS STOP ON THE PANEL NOW (20 s)", flush=True); wait = 20
        t0 = time.time(); ws.pump(wait, until=lambda: standing(ws.status)); took = time.time() - t0
        print(f"after {took:.2f} s: {ws.line()} output {ws.status.get('output')} dhb {ws.status.get('dhb')} trip {ws.status.get('dhb_trip')}", flush=True)
        ok = standing(ws.status) and ((ws.status["dhb_trip"][0] != 0) == (args.way == "trip"))
finally:
    if child: child.kill()
    try:
        end = ws or PsudWs(args.host, hold="stops")
        end.send({"type": "supply_stop"}); end.pump(1.0)
        if limit: end.send({"type": "config", "config": {"dhb_overvoltage": limit}}); end.pump(0.5)
        end.send({"type": "supply_power", "on": 0}); end.pump(1.5); print("off:    ", end.line())
        print("psud:   ", "\n         ".join([l for l in system()["log"] if any(w in l for w in ("start:", "stopped", "ended", "nothing heard", "trip"))][-3:]))
    except Exception as e: print("THE STOP AT THE END DID NOT GET THROUGH:", e, "- press STOP on the panel")
print(f"{args.way}: {'as expected' if ok else 'LOOK'}")
sys.exit(not ok)
