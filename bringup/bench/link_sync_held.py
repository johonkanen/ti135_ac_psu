"""The secondary link's synchronous readings with the output held at one duty after another, open loop from idle:
at each the requests and conversions counted on the card and a capture, for link_sync's other ways of reading
(registers 1428, 1429; fpga/psu/link_sync.vhd). LINK_SYNC_BENCH.md has the steps and what to expect.

    link_sync_held.py HOST OUT_PREFIX [--duties 0.5,0.52,...] [--patience 6250] [--dry]

--patience 0 is link_sync as it was before the other ways. --dry never starts the supply: the connection, the
registers, a capture and the summary only. Each duty is a run of its own of 1 s, stepping from the one before.
The run ends at the first trip, or when the supply leaves idle. Whatever happens the supply is stopped and powered
off, 1420 as it was and 1428 to 6250. Without --dry the power stage runs: only with someone at the bench."""
import argparse, os, signal, subprocess, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
from psud_ws import PsudWs

a = argparse.ArgumentParser(); a.add_argument("host"); a.add_argument("out")
a.add_argument("--duties", default="0.5,0.52,0.54,0.56,0.58,0.6,0.65,0.69,0.6,0.5,0.48,0.46,0.44,0.42,0.4,0.35,0.31,0.4,0.5")
a.add_argument("--control", default="0x010201"); a.add_argument("--patience", type=int, default=6250)
a.add_argument("--dry", action="store_true")
args = a.parse_args()
duties = [float(x) for x in args.duties.split(",")]
if any(abs(d - b) > 0.1001 for b, d in zip([0.5] + duties, duties)) or not all(0.3 <= d <= 0.7 for d in duties):
    sys.exit("duties from 0.5 in steps of 0.1 at most, within 0.3 .. 0.7")
signal.signal(signal.SIGTERM, lambda *_: sys.exit("terminated"))
here = os.path.dirname(os.path.abspath(__file__))


class Registers:
    """One SSH session for the whole run: a login takes longer than psud waits for a heartbeat."""
    def __init__(self, host, ws):
        self.ws = ws
        loop = ('while read op r v; do a=$((0xe8100000 + 4 * r)); case $op in w) devmem $a 32 $v; echo ok;; '
                'r) echo $(devmem $a 32);; c) x=$(devmem 0xe810163c 32); y=$(devmem 0xe810164c 32); t=$(cut -d" " -f1 /proc/uptime); '
                'usleep 200000; echo $x $y $t $(devmem 0xe810163c 32) $(devmem 0xe810164c 32) $(cut -d" " -f1 /proc/uptime);; esac; done')
        self.p = subprocess.Popen([os.path.join(here, "..", "card.sh"), loop], env=dict(os.environ, CARD=host),
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        os.set_blocking(self.p.stdout.fileno(), False); self.buf = b""
    def ask(self, line, wait=15):
        self.p.stdin.write((line + "\n").encode()); self.p.stdin.flush()
        end = time.time() + wait
        while b"\n" not in self.buf:
            if time.time() > end or self.p.poll() is not None: raise RuntimeError(f"no answer to '{line}'")
            self.ws.pump(0.02); self.buf += self.p.stdout.read() or b""
        answer, self.buf = self.buf.split(b"\n", 1)
        return answer.decode().strip()
    def write(self, r, v): self.ask(f"w {r} {v}")
    def read(self, r): return int(self.ask(f"r {r}"), 0)
    def rates(self):
        """The secondary's requests and conversions a second (1423, 1427) over about 0.2 s."""
        x0, y0, t0, x1, y1, t1 = self.ask("c").split(); dt = float(t1) - float(t0)
        return [((int(b, 0) - int(a, 0)) & 0xffffffff) / dt for a, b in ((x0, x1), (y0, y1))]


link = lambda r: (r + 15.197) / 16.857480
config = {"divider": 9, "length": 60000, "pre_percent": 10, "trigger_channel": 0, "trigger_edge": 0, "trigger_level": 1,
          "mode": "normal", "sources": [20, 11, 42, 37, 21, 15, 41, 19]}
ws = PsudWs(args.host, hold="link_sync_held"); ws.pump(3)
regs = Registers(args.host, ws)
was = regs.read(1420)  # link sync as it is on the card: put back at the end
print("1420..1429:", [regs.read(r) for r in range(1420, 1430)], flush=True)
ws.send({"type": "config", "config": config}); ws.pump(0.5); ws.captures.clear()
t0 = time.time(); failed = []
def show(what): print(f"{time.time() - t0:6.2f} s  {what}: {ws.line()}", flush=True)
# (off, the current sensors read their full scale and the overcurrent bit is set: a dry run does not look)
def lost(): return time.time() - ws.status_at > 1.5  # the status comes several times a second: the card is gone
def tripped(): return lost() or (not args.dry and ((ws.status.get("dhb_trip") or [0])[0] or ws.status.get("supply") != "idle"))
def summary(name, c, rates):
    s = c[1].astype(float); fs = c[0]["sample_rate"]; sync, free = link(s[:, 2]), link(s[:, 1])
    ch = np.r_[0, np.flatnonzero(np.diff(sync) != 0), len(sync) - 1]; gap = np.diff(ch).max() / fs * 1e6
    if args.dry: print(f"        {name}: requests {rates[0]:.0f}/s, conversions {rates[1]:.0f}/s, {len(s)} samples"); return
    ok = rates[1] > 0 and gap < 500 and abs(sync - np.median(link(s[:, 6]))).max() < 5
    print(f"        {name}: requests {rates[0]:.0f}/s, conversions {rates[1]:.0f}/s; sync {sync.min():.1f} .. {sync.max():.1f} V, "
          f"unchanged for {gap:.0f} us at most; free {free.min():.1f} .. {free.max():.1f} V  {'ok' if ok else 'LOOK'}", flush=True)
    if not ok: failed.append(name)
try:
    if not args.dry:
        ws.send({"type": "supply_run"})
        ws.pump(5, until=lambda: ws.status.get("supply") == "idle"); ws.pump(1.5); show("start")
        if ws.status.get("supply") != "idle": raise SystemExit("not idle")
    regs.write(1428, args.patience); regs.write(1420, args.control); ws.pump(0.5)
    show(f"link sync {regs.read(1420):#x}, patience {regs.read(1428)}")
    before = 0.5
    for i, d in enumerate(duties[:1] if args.dry else duties):
        if tripped(): show("trip or not idle"); failed.append(f"duty {d}: tripped"); break
        if not args.dry: ws.send({"type": "output_test", "before": before, "after": d, "step": 2000, "periods": 40000})
        ws.pump(0.3); rates = regs.rates(); c = ws.capture(wait=3.0)
        show(f"duty {d}"); stopped = tripped()
        if c: ws.save(f"{args.out}_{i:02}_{d}.npz", c); summary(f"duty {d}", c, rates)
        else: print("        no capture"); failed.append(f"duty {d}: no capture")
        if stopped: failed.append(f"duty {d}: tripped"); break
        ws.send({"type": "output_stop"}); ws.pump(0.3); before = d
finally:
    if lost(): print("NO STATUS FROM THE CARD: what follows may not reach it, its state below is old", flush=True)
    ws.send({"type": "output_stop"}); ws.pump(0.2)
    ws.send({"type": "supply_stop"}); ws.pump(1.5); show("stopped")
    ws.send({"type": "supply_power", "on": 0}); ws.pump(1.5); show("off")
    try: regs.write(1420, hex(was)); regs.write(1428, 6250); print("1420, 1428 back:", hex(regs.read(1420)), regs.read(1428))
    except Exception as e: print("REGISTERS NOT SET BACK:", e)
    regs.p.stdin.close()
print("to look at:" if failed else "all as expected", *failed, sep="\n  ")
