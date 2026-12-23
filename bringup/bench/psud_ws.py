"""psud's /ws for bench scripts: one connection kept open, a heartbeat while pumping (psud kicks the output's and
the boost's watchdogs only while a client is heard), the status messages and the captures as they come.

    ws = PsudWs(host); ws.pump(3)                      # the hello (and the last capture, which psud sends first)
    ws.send({"type": "config", "config": {...}})
    ws.capture()                                       # run, force: (header, samples) or None
    ws.save(path, capture)                             # npz: samples, header, names

Keep to one connection a run: a new /ws client is sent the last capture, and bursts of megabytes have dropped
the card off the network (issues.md 13)."""
import base64, json, os, socket, struct, time
import numpy as np


class PsudWs:
    def __init__(self, host):
        self.host = host
        self.s = socket.create_connection((host, 80), timeout=10)
        key = base64.b64encode(os.urandom(16)).decode()
        self.s.sendall((f"GET /ws HTTP/1.1\r\nHost: {host}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                        f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        buf = b""
        while b"\r\n\r\n" not in buf:
            buf += self.s.recv(1)
        self.buf = bytearray(buf.split(b"\r\n\r\n", 1)[1])
        self.s.settimeout(0.05)
        self.names, self.status, self.captures, self.last_beat = None, {}, [], 0.0
        self.status_at = time.time()

    def send(self, obj):
        p = json.dumps(obj).encode(); m = os.urandom(4)
        head = bytes([0x81]) + (bytes([0x80 | len(p)]) if len(p) < 126 else bytes([0x80 | 126]) + len(p).to_bytes(2, "big"))
        self.s.sendall(head + m + bytes(c ^ m[i % 4] for i, c in enumerate(p)))

    def _frames(self):
        buf, out = self.buf, []
        while len(buf) >= 2:
            n, h = buf[1] & 0x7f, 2
            if n == 126:
                if len(buf) < 4: break
                n, h = int.from_bytes(buf[2:4], "big"), 4
            elif n == 127:
                if len(buf) < 10: break
                n, h = int.from_bytes(buf[2:10], "big"), 10
            if len(buf) < h + n: break
            out.append((buf[0] & 0x0f, bytes(buf[h:h + n]))); del buf[:h + n]
        return out

    def pump(self, seconds, until=None):
        """Read for a time (or until until() is true), a heartbeat every half second."""
        end = time.time() + seconds
        while time.time() < end:
            if time.time() - self.last_beat > 0.5:
                self.send({"type": "heartbeat"}); self.last_beat = time.time()
            try:
                d = self.s.recv(1 << 22)
                if not d: return
                self.buf.extend(d)
            except socket.timeout:
                pass
            for op, p in self._frames():
                if op == 1:
                    m = json.loads(p)
                    if m.get("type") == "hello": self.names = m["source_names"]
                    if m.get("type") == "status": self.status, self.status_at = m, time.time()
                elif op == 2:
                    n = struct.unpack("<I", p[:4])[0]; header = json.loads(p[4:4 + n])
                    self.captures.append((header, np.frombuffer(p[4 + n:], dtype="<i2").reshape(-1, header["channels"]).copy()))
            if until and until(): return

    def capture(self, wait=6.0):
        """A forced capture with the scope as configured: (header, samples), None if none came."""
        n0 = len(self.captures)
        self.send({"type": "run"}); self.pump(0.25); self.send({"type": "force"})
        self.pump(wait, until=lambda: len(self.captures) > n0)
        return self.captures[-1] if len(self.captures) > n0 else None

    def save(self, path, capture):
        header, samples = capture
        np.savez(path, samples=samples, header=json.dumps(header),
                 names=json.dumps([self.names[x] for x in header["sources"]]))

    def line(self):
        """The supply's state in a line, from the last status."""
        st = self.status; b = st.get("boost") or [0] * 9; c = st.get("dhb_control") or [0, 0, 0]; d = st.get("dhb") or [0, 0, 0]
        return (f"sequencer {st.get('sequencer', 0):#06x} {st.get('supply')}  links {[round(x, 2) for x in st.get('dc_links', [])]}"
                f"  boost duty {b[2]:.3f}  dhb status {d[0]:#x} command {c[0]:+.4f} phase {c[1]}  trips {(st.get('dhb_trip') or [0])[0]}")
