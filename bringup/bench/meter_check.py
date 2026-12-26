"""The card's readings while the output is held at one voltage after another in closed loop, to compare with a multimeter
(POWER_STAGE_TESTS.md, B4). No load. psud's pages may be open: they get a capture each half second.

    meter_check.py HOST OUT.json [--levels 0,50,-50] [--hold 20] [--dry]

Each level is reached in a ramp of 0.25 s and held; the readings are means over the hold but its first 2 s and last 1 s.
The meter's leads go on, and come off, with the supply off, the source off and the links measured empty. Ends at a trip, the
supply leaving idle, a link more than 10 V from 130 V or the output more than 5 V from what is asked. Whatever happens the
supply is stopped and powered off. --dry never starts the supply: 5 s of readings as they are.
The power stage runs: only with someone at the bench."""
import argparse, json, os, signal, sys, time, urllib.request
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
from psud_ws import PsudWs

a = argparse.ArgumentParser(); a.add_argument("host"); a.add_argument("out")
a.add_argument("--levels", default="0,50,-50"); a.add_argument("--hold", type=float, default=20.0); a.add_argument("--dry", action="store_true")
args = a.parse_args()
levels = [float(x) for x in args.levels.split(",")]
if any(abs(v) > 50 for v in levels) or not 5 <= args.hold <= 60: sys.exit("levels within +-50 V, a hold of 5 to 60 s")
signal.signal(signal.SIGTERM, lambda *_: sys.exit("terminated"))
RATE, RAMP = 40000, 0.25  # switching periods a second; a ramp's time
SHOWN = ["pri 1 vdc_in", "vdc_in sync", "sec 0 vdc_out", "vdc_out sync", "vfilt_out sync", "sec 1 vac_out", "sdm iac_out mid", "output test"]
scaling = json.load(urllib.request.urlopen(f"http://{args.host}/scaling", timeout=5))

ws = PsudWs(args.host, hold="meter_check"); ws.pump(3)
config = {"divider": 79, "length": 16000, "pre_percent": 10, "trigger_channel": 7, "trigger_edge": 0, "trigger_level": 30000,
          "mode": "normal", "sources": [ws.names.index(n) for n in SHOWN]}
ws.send({"type": "config", "config": config}); ws.pump(0.5)
def means(capture):
    m = capture[1].astype(float).mean(axis=0)
    return {n: (m[i] - scaling[n]["zero"]) / scaling[n]["perUnit"] for i, n in enumerate(SHOWN) if n in scaling}
def wrong(level):
    st = ws.status
    if time.time() - ws.status_at > 1.5: return "no status from the card"
    if (st.get("dhb_trip") or [0])[0]: return "a trip"
    if st.get("supply") != "idle": return f"the supply is {st.get('supply')}"
    if any(abs(x - 130) > 10 for x in st["dc_links"]): return f"a link at {st['dc_links']}"
    if level is not None and not (st.get("output") or [0])[0] & 1: return "the output is off"
def hold(level, seconds):
    """The means of the captures in a hold; stops the script at the first thing wrong."""
    taken, t0 = [], time.time(); n = ws.taken
    while time.time() - t0 < seconds:
        ws.pump(0.1); why = None if args.dry else wrong(level)
        if ws.taken > n:
            n = ws.taken; m = means(ws.captures[-1])
            if level is not None and time.time() - t0 > 1.0 and abs(m["vfilt_out sync"] - level) > 5: why = f"the output at {m['vfilt_out sync']:.1f} V"
            if 2.0 < time.time() - t0 < seconds - 1.0: taken.append(m)
        if why: raise SystemExit(f"STOPPED: {why}")
    if not taken: raise SystemExit("STOPPED: no captures")
    return {k: (float(np.mean([m[k] for m in taken])), float(np.std([m[k] for m in taken]))) for k in taken[0]} | {"captures": len(taken)}
def show(name, r):
    print(f"{name:>8}  " + "  ".join(f"{k} {v[0]:.2f} (sd {v[1]:.2f})" for k, v in r.items() if k != "captures") + f"  {r['captures']} captures", flush=True)

results = {}
try:
    if args.dry:
        ws.send({"type": "run"}); ws.live = 0.5; results["dry"] = hold(None, 5.0); show("dry", results["dry"])
    else:
        ws.send({"type": "supply_run"}); ws.pump(5, until=lambda: ws.status.get("supply") == "idle"); ws.pump(1.5); print(ws.line(), flush=True)
        if wrong(None): raise SystemExit(f"STOPPED: {wrong(None)}")
        points, before = [], 0.0
        for v in levels + [0.0]:  # (back to 0 V at the end)
            points += [[round(before + (v - before) * (i + 1) / 50, 3), round(RAMP * RATE / 50)] for i in range(50)]
            if len(points) < 51 * len(levels) + 1: points.append([v, round(args.hold * RATE)])
            before = v
        ws.send({"type": "waveform_load", "points": points, "passes": 1}); ws.pump(0.3)
        ws.send({"type": "run"}); ws.live = 0.5
        ws.send({"type": "waveform_run", "periods": sum(p[1] for p in points) + 10}); t0 = time.time(); ws.pump(RAMP)
        for i, v in enumerate(levels):
            print(f"\a>>> HELD AT {v:+.0f} V: READ THE METER NOW ({args.hold:.0f} s)", flush=True)
            end = t0 + (i + 1) * (RAMP + args.hold)
            results[f"{v:+g} V"] = hold(v, end - time.time() - 0.3); show(f"{v:+.0f} V", results[f"{v:+g} V"])
            ws.pump(max(0.0, end + RAMP - time.time()))
finally:
    ws.live = None
    if time.time() - ws.status_at > 1.5: print("NO STATUS FROM THE CARD: what follows may not reach it - press STOP on the panel", flush=True)
    if not args.dry:
        ws.send({"type": "output_stop"}); ws.pump(0.2); ws.send({"type": "supply_stop"}); ws.pump(1.5)
        ws.send({"type": "supply_power", "on": 0}); ws.pump(1.5); print("off:", ws.line())
    json.dump(results, open(args.out, "w"), indent=1)
