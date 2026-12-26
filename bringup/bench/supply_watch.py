"""psud's supply watch: a start to idle from a script, the /ws connection then closed without a stop; the supply's
state read from /system until it has stopped (psud stops it 3 s after the last message, a page open or not), then powered off.

    supply_watch.py HOST

The power stage runs: only with someone at the bench."""
import json, os, sys, time, urllib.request
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from psud_ws import PsudWs

host = sys.argv[1]
def system():
    return json.load(urllib.request.urlopen(f"http://{host}/system", timeout=3))
ws = PsudWs(host, hold="supply_watch"); ws.pump(2)
t0 = time.time(); ws.send({"type": "supply_run"})
try:
    while time.time() - t0 < 5.0:
        ws.pump(0.5); print(f"{time.time() - t0:6.2f} s  {ws.line()}", flush=True)
    if ws.status.get("supply") != "idle":
        raise SystemExit("not idle: stopped by the script")
    ws.s.close(); t1 = time.time(); print(f"{t1 - t0:6.2f} s  the connection closed, no stop sent", flush=True)
    state = "?"
    while time.time() - t1 < 10.0:
        try: state = system()["supply"]
        except Exception as e: state = f"no answer ({e})"
        print(f"{time.time() - t1:6.2f} s after the close: {state}", flush=True)
        if state in ("stopped", "off"): break
        time.sleep(0.25)
finally:
    ws = PsudWs(host, hold="supply_watch"); ws.pump(0.5)
    ws.send({"type": "supply_stop"}); ws.pump(1.0)
    ws.send({"type": "supply_power", "on": 0}); ws.pump(1.5); print(f"off: {ws.line()}")
    print("\n".join(l for l in system()["log"][-8:]))
