"""A start from power off recorded, then 50 Hz sines at one level after another from idle, and the output's distortion at each
from the card's measurement log (/measurements/log). No load. For link sync's effect on the output (register 1420, which this
script only reads: bringup/card.sh).

    sine_levels.py HOST OUT_PREFIX [--levels 7,14,35,50,64] [--seconds 3] [--expect 0x010201] [--dry]

Levels in V rms, 71 at most (100 V peak). An output that is on is switched off first, and the supply stopped and powered off. Ends
at a trip, the supply leaving idle, a link more than 10 V from 130 V or no status for 1.5 s; whatever happens the supply is
stopped and powered off and 0 V loaded in place of the last sine. --dry starts and stops nothing: the log as it is.
The power stage runs: only with someone at the bench."""
import argparse, json, math, os, signal, subprocess, sys, threading, time, types, urllib.request
here = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, here)
import numpy as np
import psud_ws
psud_ws.time = types.SimpleNamespace(time=time.monotonic, monotonic=time.monotonic)  # (the PC's wall clock steps back)

a = argparse.ArgumentParser(); a.add_argument("host"); a.add_argument("out")
a.add_argument("--levels", default="7,14,35,50,64"); a.add_argument("--seconds", type=float, default=3.0)
a.add_argument("--expect", default="0x010201"); a.add_argument("--dry", action="store_true"); args = a.parse_args()
levels = [float(x) for x in args.levels.split(",")]
if any(not 0 < v <= 70.7 for v in levels) or not 2 <= args.seconds <= 20: sys.exit("levels to 70.7 V rms, 2 to 20 s each")
signal.signal(signal.SIGTERM, lambda *_: sys.exit("terminated"))
RECORD = [("c", "<u8"), ("v", "<i4"), ("l", "<u4")]
url = f"http://{args.host}/measurements/log"
info = json.load(urllib.request.urlopen(url + "/status", timeout=5)); names = {c["channel"]: c["source"] for c in info["channels"]}
def newest(): return json.load(urllib.request.urlopen(url + "/status", timeout=5))["written"]
def fetch(first):
    r = urllib.request.urlopen(f"{url}?from={first}", timeout=5); b = r.read(); return b, int(r.headers["x-log-next"])
def split(parts):
    d = np.frombuffer(b"".join(parts), dtype=RECORD); t = (d["c"] - d["c"][0]) / 125e6; v = d["v"] / 2**20; ch = d["l"] & 255
    return {n: (t[ch == k], v[ch == k]) for k, n in names.items()}
def last(records=190000):
    at, parts = newest() - records, []
    for _ in range(3): b, at = fetch(at); parts.append(b)
    return split(parts)
def save(path, data): np.savez_compressed(path, **{n.replace(" ", "_") + s: x for n, tv in data.items() for s, x in zip(("_t", "_v"), tv)})
def summary(name, data):
    t, v = data["vfilt_out sync"]
    A = np.column_stack([np.ones_like(t)] + [f(2 * np.pi * 50 * h * t) for h in range(1, 40) for f in (np.sin, np.cos)])
    c, *_ = np.linalg.lstsq(A, v, rcond=None); h = np.hypot(c[1::2], c[2::2]); link = data["sec 0 vdc_out"][1]; dab = data["sdm i_dab"][1]
    print(f"{name:>8}: {h[0] / math.sqrt(2):6.2f} V rms, offset {c[0]:+.2f} V, THD {100 * math.sqrt((h[1:]**2).sum()) / h[0]:5.2f} %, harmonics "
          + " ".join(f"{n}: {h[n - 1]:.2f}" for n in range(2, 8)) + f" V, rest {(v - A @ c).std():.2f} V rms | sec link {link.min():.1f} .. {link.max():.1f} V"
          f" | i_dab {dab.min():.1f} .. {dab.max():.1f} A", flush=True)

if args.dry:
    d = last(); save(args.out + "_dry.npz", d); summary("as it is", d); sys.exit()
sync = subprocess.run([os.path.join(here, "..", "card.sh"), "devmem 0xe8101630 32"], env=dict(os.environ, CARD=args.host), capture_output=True,
                      text=True, timeout=30).stdout.strip()
print("link sync, 1420:", sync, flush=True)
if int(sync or "0", 16) != int(args.expect, 16): sys.exit(f"not {args.expect}: nothing done")
ws = psud_ws.PsudWs(args.host, hold="sine_levels"); ws.pump(3, until=ws.held)
if not ws.held(): sys.exit(f"the card is held by {ws.status.get('held')}")
t0 = time.monotonic(); say = lambda what: print(f"{time.monotonic() - t0:6.2f} s  {what}: {ws.line()}", flush=True)
def wrong():
    st = ws.status
    if time.monotonic() - ws.status_at > 1.5: return "no status from the card"
    if (st.get("dhb_trip") or [0])[0]: return "a trip"
    if st.get("supply") != "idle": return f"the supply is {st.get('supply')}"
    if any(abs(x - 130) > 10 for x in st["dc_links"]): return f"a link at {st['dc_links']}"
def watch(seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        ws.pump(0.1)
        if wrong(): raise SystemExit(f"STOPPED: {wrong()}")
output = lambda: (ws.status.get("output") or [0])[0] & 5
runs, start = [], []
try:
    if output():
        ws.send({"type": "output_off"}); ws.pump(2, until=lambda: not output())
        if output(): raise SystemExit("STOPPED: the output does not go off")
    ws.send({"type": "supply_stop"}); ws.pump(1.0); ws.send({"type": "supply_power", "on": 0}); ws.pump(3.0); say("off")
    if ws.status.get("supply") != "off": raise SystemExit("STOPPED: not off")
    recording = True
    def record():
        at = newest()
        while recording:
            b, at = fetch(at); start.append(b); time.sleep(0.05)
    recorder = threading.Thread(target=record, daemon=True); recorder.start()
    ws.send({"type": "supply_run"}); ws.pump(6, until=lambda: ws.status.get("supply") == "idle"); ws.pump(0.7)
    recording = False; ws.pump(1.0); say("started")
    watch(0.5)
    for v in levels:
        passes = round(args.seconds * 50); peak = v * math.sqrt(2)
        ws.send({"type": "waveform_load", "points": [[round(peak * math.sin(2 * math.pi * n / 400), 4), 2] for n in range(400)], "passes": passes})
        watch(0.2); ws.send({"type": "waveform_run", "periods": passes * 800 + 10}); watch(1.0)
        if not output(): raise SystemExit("STOPPED: the output is not on")
        runs.append((v, last())); watch(0.3); ws.send({"type": "output_stop"}); watch(0.3); say(f"{v:g} V rms done")
finally:
    if time.monotonic() - ws.status_at > 1.5: print("NO STATUS FROM THE CARD: what follows may not reach it - press STOP on the panel", flush=True)
    ws.send({"type": "output_stop"}); ws.pump(0.2); ws.send({"type": "supply_stop"}); ws.pump(1.5)
    ws.send({"type": "supply_power", "on": 0}); ws.pump(1.5); ws.send({"type": "waveform_load", "points": [[0, 40]], "passes": 0}); ws.pump(0.5); say("off")
    ws.send({"type": "release"})
    if start:
        d = split(start); save(args.out + "_start.npz", d); t, i = d["sdm i_dab"]; s, l = d["sec 0 vdc_out"]; p, q = d["pri 1 vdc_in"]
        print(f"   start: {t[-1]:.1f} s recorded, i_dab {i.min():.2f} .. {i.max():.2f} A, sec link {l[:200].mean():.1f} V before, {l.min():.1f} .. {l.max():.1f} V,"
              f" at its end {l[-2000:].mean():.1f} V; pri {q.min():.1f} .. {q.max():.1f} V")
    for v, d in runs: save(f"{args.out}_{v:g}v.npz", d); summary(f"{v:g} V", d)
