# capture_check.py host length [divider]: a single capture of `length` samples with the test sources, taken as a
# page takes it (the header over /ws; a long one's samples from the stream port, /capture?id=N), every record
# checked: the counter on channel 7 rising by one from the first to the last.
import socket, os, base64, json, sys, time, struct
from array import array
H = sys.argv[1]; LENGTH = int(sys.argv[2]); DIV = int(sys.argv[3]) if len(sys.argv) > 3 else 16
def ws_connect(port, path):
    s = socket.create_connection((H, port), timeout=20); s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 << 20)
    k = base64.b64encode(os.urandom(16)).decode()
    s.sendall(f"GET {path} HTTP/1.1\r\nHost: {H}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {k}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode())
    buf = b''
    while b'\r\n\r\n' not in buf: buf += s.recv(1)
    return s
def read(s, n):
    data = bytearray(n); view = memoryview(data); got = 0
    while got < n:
        r = s.recv_into(view[got:], min(n - got, 1 << 20))
        if r == 0: raise EOFError(f"closed after {got} of {n} bytes")
        got += r
    return data
def frame(s):
    h = read(s, 2); n = h[1] & 0x7f
    if n == 126: n = struct.unpack('>H', read(s, 2))[0]
    elif n == 127: n = struct.unpack('>Q', read(s, 8))[0]
    return h[0] & 0xf, read(s, n)
def send(s, obj):
    p = json.dumps(obj).encode(); m = os.urandom(4)
    head = bytes([0x81, 0x80 | len(p)]) if len(p) < 126 else bytes([0x81, 0x80 | 126]) + struct.pack('>H', len(p))
    s.sendall(head + m + bytes(c ^ m[i % 4] for i, c in enumerate(p)))
c = ws_connect(80, '/ws')
send(c, {"type": "stop"})
send(c, {"type": "config", "config": {"divider": DIV, "length": LENGTH, "pre_percent": 25, "mode": "normal",
                                      "trigger_channel": 0, "trigger_edge": 0, "trigger_level": 10000,
                                      "sources": list(range(8))}})
time.sleep(0.5)
t0 = time.time(); send(c, {"type": "single"})
while True:
    op, data = frame(c)
    if op != 2: continue
    n = struct.unpack('<I', data[:4])[0]; header = json.loads(bytes(data[4:4 + n]).decode())
    if header.get('type') == 'capture' and header['length'] == LENGTH: break
taken = time.time() - t0
if header['download']:
    d = ws_connect(5004, f"/capture?id={header['capture']}"); t1 = time.time()
    op, samples = frame(d); took = time.time() - t1
    how = f"downloaded from the ring in {took:.2f} s ({len(samples) / took / 1e6:.1f} MB/s)"
else:
    samples = data[4 + n:]; how = "in the /ws message"
assert len(samples) == LENGTH * 16, (len(samples), LENGTH * 16)
a = array('h'); a.frombytes(samples); counter = a[7::8]; sine = a[0::8]; pre = header['pre']
first = counter[0] & 0xffff
pattern = array('h', [((first + i + 0x8000) & 0xffff) - 0x8000 for i in range(65536)])
expected = (pattern * (len(counter) // 65536 + 1))[:len(counter)]
ok = counter == expected
trigger = sine[pre - 1] < 10000 <= sine[pre]
print(f"capture {header['capture']}: {LENGTH} samples at {header['sample_rate'] / 1e6:.3f} MS/s, taken in {taken:.2f} s, "
      f"{how}; lost {header['lost']}; the counter {'continuous through all of them' if ok else 'BROKEN'}; "
      f"the trigger {'at sample ' + str(pre) if trigger else 'NOT at sample ' + str(pre)}")
send(c, {"type": "config", "config": {"divider": 124, "length": 1024}})
