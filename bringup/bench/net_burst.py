"""The card's network under what came before its dropouts (issues.md 13): connections to /ws opened anew, each sent
the last scope capture, then a forced one of 1 M samples (16 MB). Never starts the supply, and does not run unless
it is off. Starts net_watch.sh on the card, which logs there and tries to bring a lost network back.

    net_burst.py HOST OUT.txt [--seconds 55] [--samples 1000000] [--keep]

Ends at the time given, or when the card has been silent for 5 s; then waits for it to answer. The card's log is
fetched beside OUT (OUT.card). --keep: the watcher is running already, do not start it."""
import argparse, os, subprocess, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from psud_ws import PsudWs

a = argparse.ArgumentParser(); a.add_argument("host"); a.add_argument("out")
a.add_argument("--seconds", type=float, default=55); a.add_argument("--samples", type=int, default=1000000)
a.add_argument("--keep", action="store_true"); args = a.parse_args()
here = os.path.dirname(os.path.abspath(__file__)); out = open(args.out, "a")
def say(s): s = time.strftime("%H:%M:%S ") + s; print(s, flush=True); out.write(s + "\n"); out.flush()
def card(cmd, stdin=None, wait=20):
    return subprocess.run([os.path.join(here, "..", "card.sh"), cmd], env=dict(os.environ, CARD=args.host), input=stdin,
                          capture_output=True, timeout=wait).stdout.decode(errors="replace")
def config(n): return {"type": "config", "config": {"divider": 9, "length": n, "pre_percent": 10, "trigger_channel": 0,
    "trigger_edge": 0, "trigger_level": 1, "mode": "normal", "sources": [20, 11, 42, 37, 21, 15, 41, 19]}}
def off(ws): return ws.status.get("supply") == "off" and not ws.status.get("gate_power")

ws = PsudWs(args.host); ws.pump(15, until=lambda: ws.status)      # the last capture comes before it
if not off(ws): sys.exit(f"the supply is not off: {ws.line()}")
ws.s.close()
if not args.keep:
    card("cat > /tmp/net_watch.sh", open(os.path.join(here, "net_watch.sh"), "rb").read())
    card("sudo TX_DMA=0xe83000ac RX_DMA=0xe830002c setsid sh /tmp/net_watch.sh 1200 > /dev/null 2>&1 < /dev/null &")
end, runs, size, lost = time.time() + args.seconds, 0, 0, None
while time.time() < end and lost is None:
    t0 = time.time()
    try:
        ws = PsudWs(args.host); ws.pump(6, until=lambda: ws.captures and ws.status)     # the last capture, at once
        n = len(ws.captures)
        if ws.status and not off(ws): say("the supply is not off: ended"); break
        ws.send(config(args.samples)); ws.pump(0.1); c = ws.capture(wait=6)
        size += sum(x[1].nbytes for x in ws.captures); runs += 1
        if c is None and time.time() - ws.status_at > 5: lost = "no status for 5 s"
        elif c is None or not n: say(f"run {runs}: {'no forced capture' if c is None else 'no last capture'}, status {time.time() - ws.status_at:.1f} s old")
        ws.s.close()
    except OSError as e: lost = repr(e)
    if time.time() - t0 > 5: say(f"run {runs}: {time.time() - t0:.1f} s")
say(f"{runs} connections, {size / 1e6:.0f} MB" + (f", LOST: {lost}" if lost else ", the network stayed"))
if lost:
    t0 = time.time()
    while time.time() - t0 < 240:
        try:
            if card("echo here", wait=8).strip() == "here": say(f"answers again {time.time() - t0:.0f} s later"); break
        except subprocess.TimeoutExpired: pass
        time.sleep(3)
    else: say("no answer for 4 minutes")
try:
    open(args.out + ".card", "w").write(card("sudo cat /data/log/net_watch.log"))
    ws = PsudWs(args.host); ws.pump(15, until=lambda: ws.status); ws.send(config(60000)); ws.pump(0.5); say(ws.line())
except (OSError, subprocess.TimeoutExpired) as e: say(f"the card's log not fetched: {e!r}")
sys.exit(1 if lost else 0)
